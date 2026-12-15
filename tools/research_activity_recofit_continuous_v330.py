"""V325–V328: pinned original RecoFit continuous archive, disjoint-person export.

Data source: Microsoft Exercise Recognition from Wearable Sensors,
CDLA-Permissive-2.0. Morris et al., CHI 2014, doi:10.1145/2556288.2557116.
No sensor samples or subject identifiers are published in the aggregate report.
"""
import argparse
import csv
import hashlib
import json
from pathlib import Path
from collections import Counter
import numpy as np
from scipy.io import loadmat

SOURCE_SHA = "d14a8fa3a6ddb6740ff09f7aa4a3039d3ee5524513a8d4b65ac66e00d14ab509"
SOURCE_SIZE = 1571881721
CSV_SHA = "bc7179fcec292eb46aadf4d3988e07eaaa6667f8"
TARGETS = {"Chest Press (rack)", "Lateral Raise", "Squat Rack Shoulder Press"}
MAX_PEOPLE = 12
MAX_VISITS = 24
MAX_VISIT_ROWS = 180000


def sha_file(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(8 * 1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def unwrap(x):
    while isinstance(x, np.ndarray) and x.dtype == object and x.size == 1:
        x = x.item()
    return x


def scalar(x):
    x = unwrap(x)
    if isinstance(x, np.ndarray):
        if x.size == 0:
            return None
        if x.dtype.kind in "SU":
            return "".join(str(v) for v in x.ravel())
        if x.size == 1:
            return scalar(x.item())
        raise ValueError("not a scalar")
    if isinstance(x, np.generic):
        return x.item()
    return x


def field(x, name):
    x = unwrap(x)
    if isinstance(x, np.ndarray) and x.dtype.names and x.size == 1:
        x = x.ravel()[0]
    if not isinstance(x, np.void) or name not in (x.dtype.names or ()):
        raise ValueError("missing source field: " + name)
    return unwrap(x[name])


def sid(x):
    v = scalar(x)
    if v is None or isinstance(v, bool):
        raise ValueError("missing subject identity")
    # Match the converted CSV's numeric representation without rounding IDs.
    return format(v, ".17g") if isinstance(v, float) else str(v)


def prior_subjects(path):
    b = path.read_bytes()
    if hashlib.sha1(b"blob " + str(len(b)).encode() + b"\0" + b).hexdigest() != CSV_SHA:
        raise ValueError("prior metadata hash mismatch")
    rows = {}
    for r in csv.DictReader(b.decode().splitlines()):
        k, v = int(r["subject_row_index"]), r["subject_id"]
        if k in rows and rows[k] != v:
            raise ValueError("inconsistent previous identity")
        rows[k] = v
    if len(rows) != 43 or len(set(rows.values())) != 43:
        raise ValueError("prior cohort census")
    return rows


def annotation_census(rec, raw_labels, shapes, errors):
    a = field(rec, "activityStartMatrix")
    shapes[str(getattr(a, "shape", None))] += 1
    if not isinstance(a, np.ndarray) or a.ndim != 2 or a.shape[1] != 5:
        errors["annotation_schema"] += 1
        return
    for row in a:
        try:
            label = scalar(row[0])
            if isinstance(label, str):
                raw_labels[label.strip() or "(empty)"] += 1
            else:
                raw_labels["(non-string)"] += 1
        except (ValueError, TypeError):
            raw_labels["(invalid-scalar)"] += 1


def annotations(rec, repairs=None):
    if repairs is None:
        repairs = Counter()
    a = field(rec, "activityStartMatrix")
    if not isinstance(a, np.ndarray) or a.ndim != 2 or a.shape[1] != 5:
        raise ValueError("annotation_schema")
    out = []
    canonical = {" ".join(k.split()).casefold(): k for k in TARGETS}
    for label, start, end, notes, reps in a:
        label = scalar(label)
        start, end = float(scalar(start)), float(scalar(end))
        if not isinstance(label, str) or not label.strip() or not np.isfinite([start, end]).all() or end < start:
            raise ValueError("annotation_value")
        label = " ".join(label.split())
        label = canonical.get(label.casefold(), label)
        if end == start:
            if label in TARGETS:
                raise ValueError("zero_duration_target")
            repairs["zero_duration_non_target"] += 1
            continue
        n = scalar(reps)
        count = None
        if n is not None:
            try:
                x = float(n)
                if np.isfinite(x) and x.is_integer() and x >= 0:
                    count = int(x)
            except (TypeError, ValueError):
                pass
        out.append({"label": label, "start": start, "end": end, "reps": count})
    out.sort(key=lambda a: (a["start"], a["end"]))
    # A non-exercise interval can share a boundary with an exercise. Preserve
    # target truth, but discard any ambiguous negative-only coverage. Never
    # turn an overlapping target interval into a confident exercise label.
    targets = [x for x in out if x["label"] in TARGETS]
    if any(b["start"] < a["end"] - 1e-6 for a,b in zip(targets,targets[1:])):
        raise ValueError("overlapping_targets")
    clean = []
    for x in out:
        if x["label"] in TARGETS:
            # Conflicting exercise annotations invalidate the whole visit.
            if any(y["label"] not in TARGETS and y["label"].casefold() != "non-exercise"
                   and min(x["end"],y["end"])-max(x["start"],y["start"]) > 1e-6 for y in out):
                raise ValueError("target_other_exercise_overlap")
            clean.append(x)
            continue
        # Remove entire non-target intervals which overlap any other
        # annotation, rather than fabricating negative truth.
        if any(y is not x and min(x["end"],y["end"])-max(x["start"],y["start"]) > 1e-6 for y in out):
            repairs["ambiguous_negative_interval_removed"] += 1
            continue
        clean.append(x)
    return clean


def align(a, g):
    # Exact nearest timestamp pair within 5ms, one-to-one. Do not fill,
    # interpolate or reuse a sensor sample. Irregular clocks split runs.
    a, g = np.asarray(a, dtype=float), np.asarray(g, dtype=float)
    if a.ndim != 2 or g.ndim != 2 or a.shape[1] != 4 or g.shape[1] != 4:
        raise ValueError("sensor matrix schema")
    if not len(a) or not len(g):
        return [], {"accel":len(a),"gyro":len(g),"paired":0}
    for m in (a,g):
        if not np.isfinite(m[:,0]).all() or np.any(np.diff(m[:,0]) <= 0):
            raise ValueError("nonmonotonic sensor clock")
    right = np.searchsorted(g[:,0], a[:,0])
    lo, hi = np.clip(right-1,0,len(g)-1), np.clip(right,0,len(g)-1)
    j = np.where(abs(g[lo,0]-a[:,0]) <= abs(g[hi,0]-a[:,0]),lo,hi)
    good = (abs(g[j,0]-a[:,0]) <= .005) & np.isfinite(a).all(axis=1) & np.isfinite(g[j]).all(axis=1)
    ix = np.flatnonzero(good)
    # Reject duplicate candidates altogether, rather than assigning the
    # same gyro row twice or favoring an arbitrary accel row.
    unique, counts = np.unique(j[ix], return_counts=True)
    ix = ix[np.isin(j[ix],unique[counts==1])]
    if not len(ix):
        return [], {"accel":len(a),"gyro":len(g),"paired":0}
    gj=j[ix]
    delta_a,delta_g=np.diff(a[ix,0]),np.diff(g[gj,0])
    cuts=np.flatnonzero((np.diff(ix)!=1)|(np.diff(gj)!=1)|(delta_a<.015)|(delta_a>.025)|(delta_g<.015)|(delta_g>.025))+1
    runs=[]
    for indexes in np.split(np.arange(len(ix)),cuts):
        ai,gi=ix[indexes],gj[indexes]
        t=a[ai,0]
        # No assumption that 50Hz sample index equals wall time. Preserve
        # every measured timestamp; the replay uses actual edges.
        rows=np.column_stack((a[ai,1:],g[gi,1:]))
        runs.append({"times":t.tolist(),"rows":rows.tolist()})
    return runs, {"accel":len(a),"gyro":len(g),"paired":len(ix)}


def choose(rows, previous):
    # Metadata-only deterministic selection before scoring. Exclude ALL
    # previously used 43 participants, not just old training people.
    old=set(previous.values())
    selected=[]
    for person,identity,visits in rows:
        if person in previous or identity in old:
            continue
        if any(any(a["label"] in TARGETS for a in v["annotations"]) for v in visits):
            selected.append((person,visits))
        if len(selected)>=MAX_PEOPLE:
            break
    return selected


def export(mat_path, metadata, out):
    if mat_path.stat().st_size != SOURCE_SIZE or sha_file(mat_path) != SOURCE_SHA:
        raise ValueError("original LFS archive size/SHA-256 mismatch")
    previous=prior_subjects(metadata)
    data=loadmat(mat_path,variable_names=["subject_data"],squeeze_me=False,struct_as_record=True)["subject_data"]
    if data.ndim!=2 or data.shape[1]!=1:
        raise ValueError("expected continuous subject_data Nx1")
    records=[]; identities=set(); errors=Counter(); seen_old=set(); raw_labels=Counter(); shapes=Counter(); repairs=Counter()
    for i in range(data.shape[0]):
        cell=unwrap(data[i,0])
        if not isinstance(cell,np.ndarray) or not cell.size:
            continue
        if not cell.dtype.names:
            errors["invalid_struct"]+=1;continue
        visits=[]; who=None
        for j,rec in enumerate(cell.ravel(order="F"),1):
            identity=sid(field(rec,"subjectID"))
            if who is None: who=identity
            if identity!=who: raise ValueError("inconsistent original row identity")
            try:
                annotation_census(rec,raw_labels,shapes,errors)
                ann=annotations(rec,repairs)
            except (ValueError,TypeError,OverflowError) as exc:
                reason=str(exc)
                known={"annotation_schema","annotation_value","zero_duration_target","overlapping_targets","target_other_exercise_overlap"}
                errors[reason if reason in known else "annotation_integrity"]+=1
                continue
            visits.append({"visit":j,"record":rec,"annotations":ann})
        if who is None: continue
        if who in identities: raise ValueError("duplicate original subject identity")
        identities.add(who)
        person=i+1
        if person in previous:
            if who!=previous[person]: raise ValueError("original/converted subject mapping mismatch")
            seen_old.add(person)
        records.append((person,who,visits))
    if seen_old!=set(previous): raise ValueError("cannot establish disjoint cohort mapping")
    chosen=choose(records,previous)
    # Keep the original unseen-person criterion. A separate secondary arm
    # may use prior dev subjects ONLY (never prior train or calibration).
    # It is explicitly reused-person evidence, not independent validation.
    mode="unseen"
    eligible_people=sum(any(any(a["label"] in TARGETS for a in v["annotations"]) for v in vs) for _,_,vs in records)
    raw_target_counts={k:sum(v for label,v in raw_labels.items() if " ".join(label.split()).casefold()==k.casefold()) for k in sorted(TARGETS)}
    census={"subjectRows":int(data.shape[0]),"subjectIdentities":len(identities),
            "previousIdentitiesVerified":len(seen_old),"validAnnotatedVisits":sum(len(vs) for _,_,vs in records),
            "peopleWithValidTargetAnnotations":eligible_people,"annotationMatrixShapes":dict(shapes),
            "rawTargetLabelCounts":raw_target_counts,"annotationErrors":dict(errors),"annotationRepairs":dict(repairs),
            "rawLabelCensus":dict(raw_labels.most_common(100))}
    print("SOURCE_CENSUS "+json.dumps(census,sort_keys=True),file=__import__("sys").stderr)
    if not chosen:
        mode="reused-development"
        chosen=[(p,vs) for p,identity,vs in records if p in previous and p%5==0
                and any(any(a["label"] in TARGETS for a in v["annotations"]) for v in vs)][:MAX_PEOPLE]
    if not chosen:
        raise ValueError("no valid target visits after source census")
    summary={"sourceSha256":SOURCE_SHA,"sourceBytes":SOURCE_SIZE,"sourceSubjectRows":int(data.shape[0]),"sourceIdentities":len(identities),"priorIdentitiesVerified":len(seen_old),"priorTrainCalExcluded":sum(p%5!=0 for p in previous),
             "cohortMode":mode,"sourceCensus":census,"selectedPeople":len(chosen),"visits":0,"qualifiedPeople":0,"samples":{"accel":0,"gyro":0,"paired":0},"targetSets":0,"otherExerciseIntervals":0,"nonExerciseIntervals":0,"excludedVisits":dict(errors),"targetClasses":{}}
    emitted=set()
    with out.open("x",encoding="utf-8") as f:
        for person,visits in chosen:
            for v in visits:
                if summary["visits"]>=MAX_VISITS: break
                rec=v["record"]
                try:
                    d=field(rec,"data");a=field(d,"accelDataMatrix");g=field(d,"gyroDataMatrix")
                    if max(len(a),len(g))>MAX_VISIT_ROWS:
                        errors["visit_size_cap"]+=1;continue
                    runs,n=align(a,g)
                except (ValueError,TypeError,OverflowError):
                    errors["sensor_integrity"]+=1;continue
                # Include short/partial runs in coverage census, not only
                # activity intervals with successful detection.
                if not runs:
                    errors["empty_sensor_pairing"]+=1;continue
                ann=v["annotations"]
                row={"person":person,"visit":v["visit"],"cohortMode":mode,"runs":runs,"annotations":ann}
                f.write(json.dumps(row,separators=(",",":"),allow_nan=False)+"\n")
                emitted.add(person);summary["visits"]+=1
                for k in n: summary["samples"][k]+=int(n[k])
                for x in ann:
                    if x["label"] in TARGETS:
                        summary["targetSets"]+=1
                        summary["targetClasses"][x["label"]]=summary["targetClasses"].get(x["label"],0)+1
                    elif x["label"].lower()=="non-exercise": summary["nonExerciseIntervals"]+=1
                    else:summary["otherExerciseIntervals"]+=1
    summary["qualifiedPeople"]=len(emitted);summary["excludedVisits"]=dict(errors)
    if not summary["visits"]:raise ValueError("no usable continuous recordings")
    return summary


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("source",type=Path);p.add_argument("prior_metadata",type=Path);p.add_argument("output",type=Path)
    args=p.parse_args()
    print(json.dumps(export(args.source,args.prior_metadata,args.output),indent=2))

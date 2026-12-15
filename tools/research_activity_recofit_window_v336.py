"""V331-V336: real continuous RecoFit window recognition, participant-held-out.

Research only. Source: Microsoft RecoFit, CDLA-Permissive-2.0,
Morris et al. CHI 2014, doi:10.1145/2556288.2557116.
No fitted model export, raw data export, native MG accuracy or release claim.
"""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path

import numpy as np
from scipy.io import loadmat
from sklearn.ensemble import RandomForestClassifier
from tools.research_activity_recofit_continuous_v330 import (
    SOURCE_SHA, SOURCE_SIZE, sha_file, prior_subjects, unwrap, field,
    sid, annotations, align,
)
from tools.benchmark_activity_recofit import rep_count

WINDOW, STRIDE = 200, 50
BACKGROUND = {"non-exercise", "rest", "device on table", "arm band adjustment"}
UNSCORED = {"<initial activity>", "note", "invalid", "unlisted exercise",
            "tap imu device", "tap left device", "tap right device", "arm straight up"}
BG, OTHER = "@background", "@other"
KEYS = ("raw", "combined")


def role(person):
    return "test" if person % 5 == 0 else "cal" if person % 5 == 1 else "train"


def source_label(label):
    k = label.casefold()
    if k in BACKGROUND:
        return BG
    if k in UNSCORED:
        return None
    return label


def label_of(label, targets):
    k = source_label(label)
    return k if k is None or k == BG or k in targets else OTHER


def source_visits(file, metadata):
    if file.stat().st_size != SOURCE_SIZE or sha_file(file) != SOURCE_SHA:
        raise ValueError("original archive identity")
    old = prior_subjects(metadata)
    data = loadmat(file, variable_names=["subject_data"],
                   squeeze_me=False, struct_as_record=True)["subject_data"]
    if data.shape != (94, 1):
        raise ValueError("original subject census changed")
    identities, verified, selected = set(), set(), []
    for i in range(data.shape[0]):
        person = i + 1
        cell = unwrap(data[i, 0])
        if not isinstance(cell, np.ndarray) or not cell.size or not cell.dtype.names:
            raise ValueError("missing source subject")
        rs = list(cell.ravel(order="F"))
        ids = {sid(field(rec, "subjectID")) for rec in rs}
        if len(ids) != 1 or identities & ids:
            raise ValueError("duplicate or inconsistent subject identity")
        identities |= ids
        if person in old:
            if ids != {old[person]}:
                raise ValueError("prior identity mapping mismatch")
            verified.add(person)
            continue
        if ids & set(old.values()):
            raise ValueError("prior identity outside its source row")
        for visit, rec in enumerate(rs, 1):
            ann = annotations(rec)
            selected.append({"person":person,"visit":visit,"split":role(person),
                             "record":rec,"annotations":ann})
    if verified != set(old) or len(identities) != 94:
        raise ValueError("identity verification incomplete")
    return selected


def supported(visits):
    support = {k:defaultdict(set) for k in ("train","cal")}
    for s in visits:
        if s["split"] not in support:
            continue
        for a in s["annotations"]:
            label = source_label(a["label"])
            if label is not None and label != BG and a["end"]-a["start"] >= 5:
                support[s["split"]][label].add(s["person"])
    # No held-out annotation or outcome is used to choose classes.
    return sorted(k for k,v in support["train"].items()
                  if len(v)>=4 and len(support["cal"].get(k,set()))>=2)


def descriptors(rows):
    """4-second windows, 1-second stride; 10Hz averaged feature series."""
    rows = np.asarray(rows, dtype=np.float64)
    if rows.ndim != 2 or rows.shape[1] != 6 or not np.isfinite(rows).all():
        raise ValueError("invalid measured run")
    starts = np.arange(0, len(rows)-WINDOW+1, STRIDE)
    chunks = []
    for start in range(0,len(starts),256):
        ix = starts[start:start+256,None] + np.arange(WINDOW)[None,:]
        x = rows[ix].reshape(-1,40,5,6).mean(axis=2)
        x[:,:,3:] /= 100.0
        a,w = x[:,:,:3], x[:,:,3:]
        g = a.mean(axis=1)
        unit = g / np.maximum(np.linalg.norm(g,axis=1,keepdims=True),.1)
        ap = np.einsum("bti,bi->bt",a,unit)
        wp = np.einsum("bti,bi->bt",w,unit)
        an,wn = np.linalg.norm(a,axis=2),np.linalg.norm(w,axis=2)
        q = np.stack((an,wn,ap,np.sqrt(np.maximum(0,an**2-ap**2)),
                      wp,np.sqrt(np.maximum(0,wn**2-wp**2))),axis=2)
        v = np.concatenate((x,q),axis=2)
        d = v-v.mean(axis=1,keepdims=True)
        energy = np.maximum(np.sum(d*d,axis=1),1e-10)
        stats = [v.mean(axis=1),v.std(axis=1),np.ptp(v,axis=1),
                 np.mean(np.abs(np.diff(v,axis=1)),axis=1)]
        stats += [np.sum(d[:,lag:]*d[:,:-lag],axis=1)/energy for lag in (5,10,15,20)]
        # Keep identical raw-feature columns for the controlled ablation.
        raw = np.concatenate([s[:,:6] for s in stats],axis=1)
        invariant = np.concatenate([s[:,6:] for s in stats],axis=1)
        chunks.append(np.concatenate((raw,invariant),axis=1).astype(np.float32))
    return starts, np.concatenate(chunks) if chunks else np.empty((0,96),dtype=np.float32)


def pure_labels(starts, times, ann, targets):
    labels = np.full(len(starts),None,dtype=object)
    if not len(starts):
        return labels
    lo,hi = times[starts],times[starts+WINDOW-1]+.02
    for a in ann:
        label = label_of(a["label"],targets)
        if label is not None:
            labels[(lo>=a["start"]-.001)&(hi<=a["end"]+.001)] = label
    return labels


def prepare(s, targets):
    rec=s["record"];d=field(rec,"data")
    rr,n=align(field(d,"accelDataMatrix"),field(d,"gyroDataMatrix"))
    runs=[]
    for r in rr:
        rows=np.asarray(r["rows"],dtype=np.float32)
        times=np.asarray(r["times"],dtype=np.float64)
        starts,x=descriptors(rows)
        runs.append({"rows":rows,"times":times,"starts":starts,"x":x,
                     "y":pure_labels(starts,times,s["annotations"],targets)})
    return {"person":s["person"],"visit":s["visit"],"split":s["split"],
            "annotations":s["annotations"],"runs":runs,"samples":n}


def training(sessions,targets):
    x,y,people=[],[],[]
    for s in sessions:
        if s["split"]!="train":raise ValueError("training split")
        for r in s["runs"]:
            mask=r["y"]!=None
            x.append(r["x"][mask]);y.extend(r["y"][mask])
            people.extend([s["person"]]*int(mask.sum()))
    y=np.asarray(y,dtype=str);p=np.asarray(people)
    if not len(y):raise ValueError("no qualified training windows")
    x=np.concatenate(x)
    # Each participant/class contributes equal aggregate training weight.
    census=Counter(zip(p.tolist(),y.tolist()))
    weight=np.asarray([1/census[(int(i),l)] for i,l in zip(p,y)])
    weight*=len(weight)/weight.sum()
    if not set(targets)<=set(y) or BG not in y:
        raise ValueError("target or negative training coverage")
    return x,y,weight


def matrix(r,key):
    return r["x"][:,:48] if key=="raw" else r["x"]


def infer(sessions,model,key):
    for s in sessions:
        for r in s["runs"]:
            p=model.predict_proba(matrix(r,key)) if len(r["x"]) else np.empty((0,len(model.classes_)))
            order=np.argsort(-p,axis=1)
            r["rank"]=model.classes_[order[:,0]]
            r["confidence"]=p[np.arange(len(p)),order[:,0]]
            r["margin"]=r["confidence"]-p[np.arange(len(p)),order[:,1]]


def calibrate(sessions,targets):
    out={}
    for label in targets:
        obs=[]
        for s in sessions:
            if s["split"]!="cal":raise ValueError("calibration split")
            for r in s["runs"]:
                for i in np.flatnonzero((r["rank"]==label)&(r["y"]!=None)):
                    obs.append((s["person"],r["y"][i]==label,r["confidence"][i],r["margin"][i]))
        best=None
        for floor in (.4,.5,.6,.7,.8,.9):
            for margin in (.05,.15,.25):
                keep=[z for z in obs if z[2]>=floor and z[3]>=margin]
                good=[z for z in keep if z[1]]
                bad=len(keep)-len(good)
                n=len({z[0] for z in good})
                if len(good)<5 or n<2 or bad>0:
                    continue
                choice={"floor":floor,"margin":margin,"windows":len(good),"people":n,"wrong":bad}
                if best is None or (len(good),-floor,-margin)>(best["windows"],-best["floor"],-best["margin"]):
                    best=choice
        if best is not None:out[label]=best
    return out


def segments(run,targets,gates,minimum):
    starts,ts=run["starts"],run["times"]
    if not len(starts):return []
    accepted=[]
    for l,p,m in zip(run["rank"],run["confidence"],run["margin"]):
        g=gates.get(l)
        accepted.append(l if l in targets and g and p>=g["floor"] and m>=g["margin"] else None)
    # Every decision covers its center's one-second cell; no rest filling,
    # no linking across missing samples or unsupported labels.
    out=[];i=0
    while i<len(accepted):
        j=i+1
        while j<len(accepted) and accepted[j]==accepted[i]:j+=1
        if accepted[i] is not None and j-i>=minimum:
            lo=int(starts[i]+WINDOW//2-STRIDE//2)
            hi=int(starts[j-1]+WINDOW//2+STRIDE//2)
            out.append({"start":float(ts[lo]),"end":float(ts[hi-1]+.02),
                        "label":str(accepted[i]),"raw":run["rows"][lo:hi],
                        "runStart":float(ts[0]),"runEnd":float(ts[-1]+.02)})
        i=j
    return out


def intersect(a,b):
    return max(0.,min(a["end"],b["end"])-max(a["start"],b["start"]))


def match(pred,truth):
    pairs=[]
    for i,a in enumerate(pred):
        for j,b in enumerate(truth):
            n=intersect(a,b)
            if n:
                iou=n/(a["end"]-a["start"]+b["end"]-b["start"]-n)
                if iou>=.5:pairs.append((iou,i,j))
    usedp,usedt,m=set(),set(),{}
    for _,i,j in sorted(pairs,key=lambda z:(-z[0],z[1],z[2])):
        if i not in usedp and j not in usedt:
            usedp.add(i);usedt.add(j);m[i]=truth[j]
    return m


def collected(sessions,targets,gates,minimum):
    out=[]
    for s in sessions:
        truth=[a for a in s["annotations"] if a["label"] in targets]
        pred=[a for r in s["runs"] for a in segments(r,targets,gates,minimum)]
        pairs=match(pred,truth)
        known=[a for a in s["annotations"] if source_label(a["label"]) is not None]
        for i,a in enumerate(pred):
            a["truth"]=pairs.get(i)
            t=a["truth"]
            a["completeTruth"]=bool(t is not None and a["runStart"]<=t["start"]+.025
                                    and a["runEnd"]>=t["end"]-.025)
            duration=a["end"]-a["start"]
            a["scored"]=i in pairs or sum(intersect(a,b) for b in known)>=.8*duration
            a["negative"]=sum(intersect(a,b) for b in known if source_label(b["label"])==BG)>=.5*duration
            a["other"]=sum(intersect(a,b) for b in known if label_of(b["label"],targets)==OTHER)>=.5*duration
        out.append({"person":s["person"],"truth":truth,"pred":pred})
    return out


def count_candidates(raw):
    if len(raw)<250 or len(raw)>15000:
        return [None]*12
    n=len(raw)//5
    cols=np.asarray(raw[:n*5]).reshape(n,5,6).mean(axis=1).T.tolist()
    out=[]
    for axis in range(6):
        for sign in (1,-1):
            value=rep_count(cols,axis,sign)
            out.append(value if value>=2 else None)
    return out


def fit_counts(sessions,targets):
    rows=defaultdict(list)
    for s in sessions:
        for t in s["annotations"]:
            if t["label"] not in targets or not isinstance(t["reps"],int) or t["reps"]<3:
                continue
            for r in s["runs"]:
                ts=r["times"]
                if len(ts) and ts[0]<=t["start"]+.025 and ts[-1]+.02>=t["end"]-.025:
                    a,b=np.searchsorted(ts,[t["start"],t["end"]])
                    c=count_candidates(r["rows"][a:b])
                    rows[t["label"]].append((s["person"],t["reps"],c))
                    break
    out={}
    for label,rs in rows.items():
        people={r[0] for r in rs}
        if len(people)<3:continue
        candidates=[]
        for k in range(12):
            observed={p for p,n,c in rs if c[k] is not None}
            if len(observed)<3:continue
            loss=np.mean([np.mean([abs(c[k]-n) if c[k] is not None else 5
                                   for p,n,c in rs if p==person]) for person in people])
            candidates.append((float(loss),k))
        if candidates:out[label]=min(candidates)[1]
    return out


def calibrate_counts(ss,policies):
    out={}
    for label,k in policies.items():
        good,people,bad,miss=0,set(),0,0
        for s in ss:
            for p in s["pred"]:
                if not p["scored"] or p["label"]!=label:continue
                n=count_candidates(p["raw"])[k]
                if n is None:continue
                t=p["truth"]
                if t is None or t["label"]!=label or not p["completeTruth"] or not isinstance(t["reps"],int) or t["reps"]<3:
                    bad+=1;continue
                good+=1;people.add(s["person"]);miss+=abs(n-t["reps"])>1
        if good>=3 and len(people)>=2 and not bad and not miss:
            out[label]=k
    return out


def metrics(ss,targets,counts=None):
    m=Counter({k:0 for k in ("truthSets","matched","predictedSets","scoredPredictions",
                "correctNames","wrongOrUnmatchedNames","unscoredPredictions",
                "backgroundFalseNames","otherExerciseFalseNames","countEligibleTruth",
                "qualifiedCounts","exactCounts","withinOneCounts","wrongCounts")})
    by={l:{"truth":0,"matched":0,"correct":0,"exact":0} for l in targets}
    for s in ss:
        m["truthSets"]+=len(s["truth"])
        for t in s["truth"]:
            by[t["label"]]["truth"]+=1
            m["countEligibleTruth"]+=isinstance(t["reps"],int) and t["reps"]>=3
        for p in s["pred"]:
            m["predictedSets"]+=1
            if not p["scored"]:
                m["unscoredPredictions"]+=1;continue
            m["scoredPredictions"]+=1
            t=p["truth"];ok=t is not None and p["label"]==t["label"]
            if t is not None:
                m["matched"]+=1;by[t["label"]]["matched"]+=1
            if ok:
                m["correctNames"]+=1;by[t["label"]]["correct"]+=1
            else:
                m["wrongOrUnmatchedNames"]+=1
                m["backgroundFalseNames"]+=p["negative"]
                m["otherExerciseFalseNames"]+=p["other"]
            if counts is None or p["label"] not in counts:continue
            n=count_candidates(p["raw"])[counts[p["label"]]]
            if n is None:continue
            if not ok or not p["completeTruth"] or not isinstance(t["reps"],int) or t["reps"]<3:
                m["wrongCounts"]+=1;continue
            m["qualifiedCounts"]+=1
            m["exactCounts"]+=n==t["reps"];m["withinOneCounts"]+=abs(n-t["reps"])<=1
            by[t["label"]]["exact"]+=n==t["reps"]
    z=dict(m)
    z["jointNameF1"]=2*m["correctNames"]/(m["truthSets"]+m["scoredPredictions"] or 1)
    z["byExercise"]=by
    return z


def evaluate(file,metadata):
    visits=source_visits(file,metadata)
    targets=supported(visits)
    if len(targets)<2:raise ValueError("insufficient independent training classes")
    groups={k:[prepare(s,targets) for s in visits if s["split"]==k] for k in ("train","cal")}
    x,y,weight=training(groups["train"],targets)
    fit_policies=fit_counts(groups["train"],targets)
    results={};models={};selection=[]
    for key in KEYS:
        model=RandomForestClassifier(n_estimators=96,max_depth=18,min_samples_leaf=4,
                    max_features="sqrt",n_jobs=2,random_state=331)
        model.fit(x[:,:48] if key=="raw" else x,y,sample_weight=weight)
        infer(groups["cal"],model,key)
        gates=calibrate(groups["cal"],targets)
        choices=[]
        for minimum in (2,3,4):
            rows=collected(groups["cal"],targets,gates,minimum)
            q=metrics(rows,targets)
            choices.append((q["jointNameF1"],-q["backgroundFalseNames"],-q["wrongOrUnmatchedNames"],minimum))
        minimum=max(choices)[3]
        rows=collected(groups["cal"],targets,gates,minimum)
        count_gates=calibrate_counts(rows,fit_policies)
        cal=metrics(rows,targets,count_gates)
        results[key]={"nameGates":gates,"minimumWindows":minimum,"countGates":count_gates,"calibration":cal}
        models[key]=(model,gates,minimum,count_gates)
        selection.append((cal["jointNameF1"],-cal["backgroundFalseNames"],-cal["wrongOrUnmatchedNames"],key))
    selected=max(selection)[3]
    # Test sensor features are first prepared after all model and gate choices
    # have been frozen. No reused prior subject enters this entire cohort.
    groups["test"]=[prepare(s,targets) for s in visits if s["split"]=="test"]
    for key,(model,gates,minimum,count_gates) in models.items():
        infer(groups["test"],model,key)
        results[key]["test"]=metrics(collected(groups["test"],targets,gates,minimum),targets,count_gates)
    census={k:{"people":len({s["person"] for s in ss}),"visits":len(ss),
               "pairedSamples":sum(s["samples"]["paired"] for s in ss),
               "windows":sum(len(r["starts"]) for s in ss for r in s["runs"])}
            for k,ss in groups.items()}
    return {"scope":"Original natural RecoFit visits, 43 previously used participants excluded; no native MG or rep timestamp ground truth",
            "productionEligible":False,"sourceSha256":SOURCE_SHA,"excludedPreviousPeople":43,
            "trainingWindows":len(y),"trainingLabels":dict(Counter(y.tolist())),
            "targetClasses":targets,"cohorts":census,"selectedFromCalibration":selected,
            "counterTrainingPolicies":fit_policies,"results":results}


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("source",type=Path);p.add_argument("previous_metadata",type=Path)
    a=p.parse_args()
    print(json.dumps(evaluate(a.source,a.previous_metadata),indent=2,allow_nan=False))

"""Natural-workout fragment recovery and repetition evidence replay.

Microsoft RecoFit, CDLA-Permissive-2.0, Morris et al. CHI 2014.
Same original V336/V342 people; repeated development, not fresh validation.
Retains previous decoders and counters; no production inference or weight export.
"""
import argparse
import itertools
import json
from pathlib import Path
import numpy as np
from sklearn.ensemble import RandomForestClassifier
from tools import research_activity_recofit_window_v336 as base
from tools import research_activity_recofit_seeded_v342 as seeded
from tools import research_activity_recofit_temporal_benchmark_v348 as temporal
from tools import research_activity_recofit_temporal_segments_v345 as temporal_decoder
from tools import research_activity_validation_v360 as cycles
from tools import research_activity_recofit_center_labels as center

# A bounded gap must have evidence in EVERY measured cell. Never merge
# across a background/unsupported top class, a confident rival, or a run.
GRID=tuple(itertools.product((1,2,4),(.12,.20),(.35,.55),(.45,)))
ARMS=("baseline","temporal","bridge","temporal-bridge")


def validate_evidence(run):
    starts=np.asarray(run["starts"])
    p=np.asarray(run["posterior"])
    labels=list(run["classes"])
    if (p.shape!=(len(starts),len(labels)) or len(set(labels))!=len(labels)
        or not np.isfinite(p).all() or np.any((p<0)|(p>1))
        or len(starts)>1 and np.any(np.diff(starts)!=base.STRIDE)):
        raise ValueError("invalid contiguous posterior")
    if len(p) and not np.allclose(p.sum(axis=1),1,atol=1e-6):
        raise ValueError("invalid posterior normalization")
    return starts,p,labels


def merge_fragments(run,pred,policies,targets):
    if not pred:return []
    starts,p,labels=validate_evidence(run)
    ts=run["times"];rows=run["rows"]
    if len(ts)!=len(rows) or not len(ts):raise ValueError("sensor bounds")
    lo=starts+base.WINDOW//2-base.STRIDE//2
    hi=starts+base.WINDOW//2+base.STRIDE//2
    if len(lo) and (lo[0]<0 or hi[-1]>len(ts)):raise ValueError("cell bounds")
    # Every seed boundary originates from an exact measured cell in the
    # existing decoders. The same timestamp map recovers its sample index.
    start_index={float(ts[i]):j for j,i in enumerate(lo)}
    end_index={float(ts[i-1]+.02):j+1 for j,i in enumerate(hi)}
    out=[];targets=set(targets)
    for item in sorted(pred,key=lambda a:(a["start"],a["end"],a["label"])):
        a=dict(item);a.setdefault("bridgeCells",0)
        if a["start"] not in start_index or a["end"] not in end_index:
            raise ValueError("non-cell seed boundary")
        if out and a["start"]<out[-1]["end"]-.005:
            raise ValueError("overlapping source segments")
        if not out or out[-1]["label"]!=a["label"] or a["label"] not in policies:
            out.append(a);continue
        b=out[-1]
        i,j=end_index[b["end"]],start_index[a["start"]]
        max_gap,floor,ratio,cap=policies[a["label"]]
        if not 0<j-i<=max_gap:
            out.append(a);continue
        k=labels.index(a["label"])
        block=p[i:j]
        rank=np.argmax(block,axis=1)
        top=block[np.arange(len(block)),rank]
        own=block[:,k]
        allowed=all(labels[z] in targets for z in rank)
        supported=np.all((own>=floor)&(own>=ratio*top)&((rank==k)|(top<=cap)))
        if not allowed or not supported:
            out.append(a);continue
        # New duration is the measured union including a supported gap.
        # No samples, class confidence, or repetitions are synthesized.
        begin=start_index[b["start"]];end=end_index[a["end"]]
        out[-1]={**b,"end":a["end"],"raw":rows[int(lo[begin]):int(hi[end-1])],
                 "bridgeCells":b["bridgeCells"]+a["bridgeCells"]+j-i}
    return out


def evidence(sessions,model,targets):
    temporal.prepare_evidence(sessions,model,targets)
    for s in sessions:
        for r in s["runs"]:
            r["classes"]=list(map(str,model.classes_))
            r["posterior"]=model.predict_proba(base.matrix(r,"combined")) if len(r["x"]) else np.empty((0,len(model.classes_)))


def materialize(sessions,targets,gates,minimum,policies,repair):
    out=[]
    for s in sessions:
        runs=[]
        for r in s["runs"]:
            original=r["baselineEvidence"]
            pred=[a for a in base.segments(original,targets,gates,minimum) if a["label"] not in policies]
            for label in sorted(set(r["rank"] if repair else original["rank"])&policies.keys()):
                pred.extend(temporal_decoder.segments(r,label,policies[label]) if repair else seeded.seed_segments(original,label,policies[label]))
            runs.append((r,pred))
        out.append((s,runs))
    return out


def collect(material,targets,policies):
    return [seeded.annotate(s,[a for r,pred in runs for a in merge_fragments(r,pred,policies,targets)],targets)
            for s,runs in material]


def fit_bridge(material,targets):
    if any(s["split"]!="cal" for s,_ in material):raise ValueError("bridge fit split")
    baseline=collect(material,targets,{})
    result={}
    for label in targets:
        b=seeded.evidence(baseline,label)
        # No possible adjacent same-label fragments => no policy search.
        possible=any(any(a["label"]==c["label"]==label for a,c in zip(p,p[1:]))
                     for _,runs in material for _,pred in runs
                     for p in [sorted(pred,key=lambda x:x["start"])])
        if not possible:continue
        best=None
        for policy in GRID:
            q=seeded.evidence(collect(material,targets,{label:policy}),label)
            if (q["good"]<=b["good"] or q["good"]<3 or q["people"]<2
                or q["wrong"] or q["unknown"]>b["unknown"]):continue
            rank=(q["good"],q["people"],-q["unknown"],policy)
            if best is None or rank>best[0]:best=(rank,policy,q)
        if best:result[label]={"policy":best[1],"evidence":best[2],"baseline":b}
    return result


def training_cycles(sessions,targets):
    out=[]
    for s in sessions:
        if s["split"]!="train":raise ValueError("cycle training split")
        for t in s["annotations"]:
            if t["label"] not in targets or not isinstance(t["reps"],int) or t["reps"]<3:continue
            for r in s["runs"]:
                ts=r["times"]
                if len(ts) and ts[0]<=t["start"]+.025 and ts[-1]+.02>=t["end"]-.025:
                    a,b=np.searchsorted(ts,[t["start"],t["end"]])
                    out.append({"person":s["person"],"split":"train","label":t["label"],"reps":t["reps"],"raw":r["rows"][a:b]})
                    break
    return out


def cycle_rows(ss,old,split):
    out=[]
    for s in ss:
        for a in s["pred"]:
            label=a["label"]
            # Existing qualified estimate has priority; never overwrite.
            if label in old and base.count_candidates(a["raw"])[old[label]] is not None:continue
            t=a["truth"]
            out.append({"person":s["person"],"split":split,"label":label,
                        "raw":a["raw"],"truthLabel":t["label"] if t else None,
                        "reps":t["reps"] if t else None,"scored":a["scored"],
                        "completeTruth":a["completeTruth"]})
    return out


def report(ss,targets,old,policies,split):
    q=center.score(ss,targets,old)
    c=cycles.score(cycle_rows(ss,old,split),policies)
    joint={"exact":q["exactCounts"]+c["exact"],"withinOne":q["withinOneCounts"]+c["withinOne"],
           "wrongOrUnscored":q["wrongCounts"]+c["wrongRoute"]+c["unscored"]}
    return {"nameAndLegacy":q,"cycleFallback":c,"combinedCount":joint,
            "bridgedSegments":sum(a.get("bridgeCells",0)>0 for s in ss for a in s["pred"])}


def better(b,c):
    return (seeded.select(b["nameAndLegacy"],c["nameAndLegacy"])
            and c["combinedCount"]["exact"]>=b["combinedCount"]["exact"]
            and c["combinedCount"]["withinOne"]>=b["combinedCount"]["withinOne"]
            and c["combinedCount"]["wrongOrUnscored"]<=b["combinedCount"]["wrongOrUnscored"])


def evaluate(source,metadata):
    visits=base.source_visits(source,metadata);targets=base.supported(visits)
    train=[base.prepare(s,targets) for s in visits if s["split"]=="train"]
    cal=[base.prepare(s,targets) for s in visits if s["split"]=="cal"]
    x,y,w=base.training(train,targets)
    oldfit=base.fit_counts(train,targets)
    cyclefit=cycles.fit(training_cycles(train,targets))
    model=RandomForestClassifier(n_estimators=96,max_depth=18,min_samples_leaf=4,max_features="sqrt",n_jobs=2,random_state=331)
    model.fit(x,y,sample_weight=w)
    base.infer(cal,model,"combined")
    gates=base.calibrate(cal,targets)
    options=[]
    for minimum in (2,3,4):
        q=base.metrics(base.collected(cal,targets,gates,minimum),targets)
        options.append((q["jointNameF1"],-q["backgroundFalseNames"],-q["wrongOrUnmatchedNames"],minimum))
    minimum=max(options)[3]
    policies={k:v["policy"] for k,v in seeded.fit(cal,targets,gates,minimum).items()}
    evidence(cal,model,targets)
    original=materialize(cal,targets,gates,minimum,policies,False)
    repaired=materialize(cal,targets,gates,minimum,policies,True)
    chosen={"bridge":fit_bridge(original,targets),"temporal-bridge":fit_bridge(repaired,targets)}
    rules={k:{label:v["policy"] for label,v in chosen.get(k,{}).items()} for k in ARMS}
    calrows={k:collect(repaired if k.startswith("temporal") else original,targets,rules[k]) for k in ARMS}
    old={k:base.calibrate_counts(calrows[k],oldfit) for k in ARMS}
    count={k:cycles.calibrate(cycle_rows(calrows[k],old[k],"cal"),cyclefit) for k in ARMS}
    calibration={k:report(calrows[k],targets,old[k],count[k],"cal") for k in ARMS}
    b=calibration["baseline"]["nameAndLegacy"]
    if (len(y),b["truthSets"],b["correctNames"],b["wrongOrUnmatchedNames"])!=(60263,152,19,28):
        raise ValueError("V342 calibration reproduction mismatch")
    accepted=[k for k in ARMS[1:] if better(calibration["baseline"],calibration[k])]
    selected=max(accepted,key=lambda k:calibration[k]["nameAndLegacy"]["jointNameF1"]) if accepted else "baseline"
    # Policies frozen before development sensor preparation. Same prior dev.
    dev=[base.prepare(s,targets) for s in visits if s["split"]=="test"]
    evidence(dev,model,targets)
    original=materialize(dev,targets,gates,minimum,policies,False)
    repaired=materialize(dev,targets,gates,minimum,policies,True)
    development={k:report(collect(repaired if k.startswith("temporal") else original,targets,rules[k]),targets,old[k],count[k],"test") for k in ARMS}
    b=development["baseline"]["nameAndLegacy"]
    if (b["truthSets"],b["correctNames"],b["wrongOrUnmatchedNames"])!=(130,12,40):
        raise ValueError("V342 development reproduction mismatch")
    return {"scope":"Repeated original RecoFit development, no new participant or native MG validation",
            "productionEligible":False,"sourceSha256":base.SOURCE_SHA,"matchedV342":True,
            "targets":targets,"gridSize":len(GRID),"bridgePolicies":chosen,
            "cycleTrainingPolicies":cyclefit,"cycleCalibrationPolicies":count,"legacyCountPolicies":old,
            "selectedFromCalibration":selected,"calibration":calibration,"development":development}


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("source",type=Path);p.add_argument("metadata",type=Path)
    a=p.parse_args()
    print(json.dumps(evaluate(a.source,a.metadata),indent=2,allow_nan=False))

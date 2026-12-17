"""V338-V342: calibrated seed/growth decoding on original continuous RecoFit.

Same V336 subjects, now reused development. Prior 43 excluded.
Research only. Source Microsoft RecoFit, CDLA-Permissive-2.0.
"""
import argparse
import itertools
import json
from pathlib import Path
import numpy as np
from sklearn.ensemble import RandomForestClassifier
from tools import research_activity_recofit_window_v336 as base

GRID=tuple(itertools.product((.15,.25),(.02,.08),(.35,.45,.55),(3,5)))


def seed_segments(run,label,policy):
    low,margin,seed,minimum=policy
    starts,ts=run["starts"],run["times"]
    if len(starts)!=len(run["rank"]) or len(starts)!=len(run["confidence"]) or len(starts)!=len(run["margin"]):
        raise ValueError("evidence length")
    if len(starts)>1 and np.any(np.diff(starts)!=base.STRIDE):
        raise ValueError("noncontiguous evidence")
    if not np.isfinite(run["confidence"]).all() or not np.isfinite(run["margin"]).all():
        raise ValueError("nonfinite evidence")
    mask=(run["rank"]==label)&(run["confidence"]>=low)&(run["margin"]>=margin)
    edges=np.flatnonzero(np.diff(np.r_[False,mask,False].astype(np.int8)))
    out=[]
    for i,j in edges.reshape(-1,2):
        if j-i<minimum or not np.any(run["confidence"][i:j]>=seed):continue
        lo=int(starts[i]+base.WINDOW//2-base.STRIDE//2)
        hi=int(starts[j-1]+base.WINDOW//2+base.STRIDE//2)
        out.append({"start":float(ts[lo]),"end":float(ts[hi-1]+.02),"label":str(label),
                    "raw":run["rows"][lo:hi],"runStart":float(ts[0]),"runEnd":float(ts[-1]+.02)})
    return out


def annotate(s,pred,targets):
    truth=[a for a in s["annotations"] if a["label"] in targets]
    pred=sorted(pred,key=lambda x:(x["start"],x["end"],x["label"]))
    pairs=base.match(pred,truth)
    known=[a for a in s["annotations"] if base.source_label(a["label"]) is not None]
    for i,a in enumerate(pred):
        t=a["truth"]=pairs.get(i)
        a["completeTruth"]=bool(t and a["runStart"]<=t["start"]+.025 and a["runEnd"]>=t["end"]-.025)
        duration=a["end"]-a["start"]
        a["scored"]=i in pairs or sum(base.intersect(a,b) for b in known)>=.8*duration
        a["negative"]=sum(base.intersect(a,b) for b in known if base.source_label(b["label"])==base.BG)>=.5*duration
        a["other"]=sum(base.intersect(a,b) for b in known if base.label_of(b["label"],targets)==base.OTHER)>=.5*duration
    return {"person":s["person"],"truth":truth,"pred":pred}


def collect(sessions,targets,gates,minimum,policies):
    out=[]
    for s in sessions:
        pred=[]
        for r in s["runs"]:
            pred.extend(a for a in base.segments(r,targets,gates,minimum) if a["label"] not in policies)
            for label in sorted(set(r["rank"])&policies.keys()):
                pred.extend(seed_segments(r,label,policies[label]))
        out.append(annotate(s,pred,targets))
    return out


def evidence(ss,label):
    good=wrong=unknown=0
    people=set()
    for s in ss:
        for p in s["pred"]:
            if p["label"]!=label:continue
            if not p["scored"]:unknown+=1;continue
            t=p["truth"]
            if t and t["label"]==label and p["completeTruth"]:
                good+=1;people.add(s["person"])
            else:wrong+=1
    return {"good":good,"people":len(people),"wrong":wrong,"unknown":unknown}


def fit(sessions,targets,gates,minimum):
    if any(s["split"]!="cal" for s in sessions):raise ValueError("calibration split")
    baseline=base.collected(sessions,targets,gates,minimum)
    result={}
    for label in targets:
        b=evidence(baseline,label)
        best=None
        for policy in GRID:
            ss=[annotate(s,[p for r in s["runs"] for p in seed_segments(r,label,policy)],targets) for s in sessions]
            a=evidence(ss,label)
            if a["good"]<=b["good"] or a["good"]<3 or a["people"]<2 or a["wrong"] or a["unknown"]>b["unknown"]:continue
            rank=(a["good"],a["people"],-a["unknown"],policy)
            if best is None or rank>best[0]:best=(rank,policy,a)
        if best:result[label]={"policy":best[1],"evidence":best[2],"baseline":b}
    return result


def select(b,c):
    return (c["truthSets"]==b["truthSets"] and c["correctNames"]>b["correctNames"]
            and c["jointNameF1"]>b["jointNameF1"] and
            all(c[k]<=b[k] for k in ("wrongOrUnmatchedNames","backgroundFalseNames","otherExerciseFalseNames","unscoredPredictions","wrongCounts"))
            and c["withinOneCounts"]>=b["withinOneCounts"] and c["exactCounts"]>=b["exactCounts"])


def score(ss,targets,counts):
    q=base.metrics(ss,targets,counts)
    errors=[(abs(p["start"]-p["truth"]["start"]),abs(p["end"]-p["truth"]["end"])) for s in ss for p in s["pred"]
            if p["truth"] and p["label"]==p["truth"]["label"]]
    q["boundary"]={"correctMatched":len(errors),
                   "meanAbsStartSeconds":float(np.mean([x[0] for x in errors])) if errors else None,
                   "meanAbsEndSeconds":float(np.mean([x[1] for x in errors])) if errors else None}
    return q


def evaluate(file,metadata):
    visits=base.source_visits(file,metadata)
    targets=base.supported(visits)
    groups={k:[base.prepare(s,targets) for s in visits if s["split"]==k] for k in ("train","cal")}
    x,y,w=base.training(groups["train"],targets)
    counters=base.fit_counts(groups["train"],targets)
    model=RandomForestClassifier(n_estimators=96,max_depth=18,min_samples_leaf=4,max_features="sqrt",n_jobs=2,random_state=331)
    model.fit(x,y,sample_weight=w)
    base.infer(groups["cal"],model,"combined")
    gates=base.calibrate(groups["cal"],targets)
    choices=[]
    for minimum in (2,3,4):
        q=base.metrics(base.collected(groups["cal"],targets,gates,minimum),targets)
        choices.append((q["jointNameF1"],-q["backgroundFalseNames"],-q["wrongOrUnmatchedNames"],minimum))
    minimum=max(choices)[3]
    b=base.collected(groups["cal"],targets,gates,minimum)
    bg=base.calibrate_counts(b,counters)
    chosen=fit(groups["cal"],targets,gates,minimum)
    policies={k:v["policy"] for k,v in chosen.items()}
    c=collect(groups["cal"],targets,gates,minimum,policies)
    cg=base.calibrate_counts(c,counters)
    cal={"baseline":score(b,targets,bg),"seeded":score(c,targets,cg)}
    eligible=select(cal["baseline"],cal["seeded"])
    # Reproduce actual V336 baseline before interpreting any change.
    if (len(targets),len(y),minimum,cal["baseline"]["truthSets"],cal["baseline"]["correctNames"],cal["baseline"]["wrongOrUnmatchedNames"])!=(29,60263,4,152,12,45):
        raise ValueError("V336 baseline mismatch")
    groups["test"]=[base.prepare(s,targets) for s in visits if s["split"]=="test"]
    base.infer(groups["test"],model,"combined")
    test={"baseline":score(base.collected(groups["test"],targets,gates,minimum),targets,bg),
          "seeded":score(collect(groups["test"],targets,gates,minimum,policies),targets,cg)}
    if (test["baseline"]["truthSets"],test["baseline"]["correctNames"],test["baseline"]["wrongOrUnmatchedNames"])!=(130,11,37):
        raise ValueError("V336 held-out baseline mismatch")
    census={k:{"people":len({s["person"] for s in ss}),"visits":len(ss),"pairedSamples":sum(s["samples"]["paired"] for s in ss)} for k,ss in groups.items()}
    return {"scope":"Same V336 original cohort; repeated development, not a new independent test or native MG",
            "productionEligible":False,"matchedV336":True,"sourceSha256":base.SOURCE_SHA,"cohorts":census,
            "gridSize":len(GRID),"targetClasses":targets,"selectedFromCalibration":"seeded" if eligible else "baseline",
            "classPolicies":chosen,"baselineCountGates":bg,"seededCountGates":cg,"calibration":cal,"test":test}


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("source",type=Path);p.add_argument("metadata",type=Path)
    a=p.parse_args()
    print(json.dumps(evaluate(a.source,a.metadata),indent=2,allow_nan=False))

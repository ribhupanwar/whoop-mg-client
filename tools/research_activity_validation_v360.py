"""V355-V360 research validation helpers. No production activation.
Train/calibrate on disjoint people; evaluate inferred sets, not truth crops.
Native MG inputs must already be decoded, timestamped and unit-verified.
"""
import math
from collections import defaultdict
from statistics import mean
from tools.research_activity_cycles_workout_v354 import cycle_candidates

def fit(rows):
    groups=defaultdict(list)
    for r in rows:
        if r["split"]!="train": raise ValueError("training split required")
        if r["reps"]>=3: groups[r["label"]].append(r)
    out={}
    for label,rs in groups.items():
        people={r["person"] for r in rs}
        if len(people)<3: continue
        evidence=[(r,cycle_candidates(r["raw"])) for r in rs]
        keys=set().union(*(c.keys() for _,c in evidence))
        scores=[]
        for k in keys:
            if len({r["person"] for r,c in evidence if k in c})<3: continue
            loss=mean(mean(abs(c[k]["count"]-r["reps"]) if k in c else 5 for r,c in evidence if r["person"]==p) for p in people)
            scores.append((loss,k))
        if scores: out[label]=min(scores)[1]
    return out

def score(rows,policies):
    result=dict(predictions=0,exact=0,withinOne=0,wrongRoute=0,outsideOne=0,unscored=0)
    people=set()
    for r in rows:
        key=policies.get(r["label"])
        if key is None: continue
        c=cycle_candidates(r["raw"]).get(key)
        if c is None: continue
        result["predictions"]+=1
        if not r["scored"]:
            result["unscored"]+=1
            continue
        if r["truthLabel"]!=r["label"] or not r["completeTruth"] or not isinstance(r["reps"],int) or r["reps"]<3:
            result["wrongRoute"]+=1
            continue
        people.add(r["person"])
        error=abs(c["count"]-r["reps"])
        result["exact"]+=error==0
        result["withinOne"]+=error<=1
        result["outsideOne"]+=error>1
    result["people"]=len(people)
    return result

def calibrate(rows,policies):
    if any(r["split"]!="cal" for r in rows): raise ValueError("calibration split required")
    out={}
    for label,k in policies.items():
        q=score(rows,{label:k})
        if q["withinOne"]>=3 and q["people"]>=2 and not any(q[x] for x in ("wrongRoute","outsideOne","unscored")):
            out[label]=k
    return out

def evaluate(train,cal,test):
    groups=[{r["person"] for r in g} for g in (train,cal,test)]
    if any(groups[i]&groups[j] for i,j in ((0,1),(0,2),(1,2))): raise ValueError("participant leakage")
    if any(r["split"]!="test" for r in test): raise ValueError("test split required")
    policies=calibrate(cal,fit(train))
    return {"policies":policies,"calibration":score(cal,policies),"test":score(test,policies),
            "testRows":len(test),"productionEligible":False}

def align_hr(motion_times,hr_samples,max_age=2.0):
    """Causal HR association; missing/stale values stay None. No interpolation."""
    if not math.isfinite(max_age) or max_age<0: raise ValueError("invalid age")
    if any(not math.isfinite(t) for t in motion_times) or any(b<=a for a,b in zip(motion_times,motion_times[1:])): raise ValueError("motion timestamps")
    if any(not math.isfinite(t) or not math.isfinite(h) or h<=0 for t,h in hr_samples) or any(b[0]<=a[0] for a,b in zip(hr_samples,hr_samples[1:])): raise ValueError("HR samples")
    out=[];j=0;last=None
    for t in motion_times:
        while j<len(hr_samples) and hr_samples[j][0]<=t:
            last=hr_samples[j];j+=1
        out.append(last[1] if last is not None and t-last[0]<=max_age else None)
    return out

"""Whole-set proposal classifier on original continuous RecoFit.

Data: Microsoft Exercise Recognition from Wearable Sensors, CDLA-Permissive-2.0.
Morris et al., CHI 2014, doi:10.1145/2556288.2557116.
Research only. V336/V342 subjects reused for development, not fresh validation.
"""
import argparse
from collections import Counter, defaultdict
import itertools
import json
from pathlib import Path

import numpy as np
from sklearn.ensemble import RandomForestClassifier
from tools import research_activity_recofit_window_v336 as base
from tools import research_activity_recofit_seeded_v342 as seeded
from tools import research_activity_recofit_center_labels as center
from tools import research_activity_recofit_fragment_cycles as fragment
from tools import research_activity_validation_v360 as cycles

FRAGMENT="@fragment"
STRIDE_CELLS=2
CAP_PER_PERSON_CLASS=96
GRID=tuple(itertools.product((.3,.4,.5,.6,.7),(.05,.15)))


def durations(train,targets):
    if any(s["split"]!="train" for s in train):
        raise ValueError("duration fit split")
    sizes=[a["end"]-a["start"] for s in train for a in s["annotations"]
           if a["label"] in targets and a["end"]>a["start"]]
    if not sizes:raise ValueError("no training set durations")
    # One common, label-blind duration bank; no calibration/test duration
    # or exercise schedule is used to generate proposals.
    q=np.quantile(sizes,[.1,.25,.5,.75,.9])
    bank=sorted({int(np.clip(2*round(float(x)/2),6,80)) for x in q})
    if len(bank)<3:
        bank=sorted(set(bank)|{8,16,32})
    return bank


def proposals(run,bank):
    starts=np.asarray(run["starts"]);x=np.asarray(run["x"],dtype=np.float64)
    ts=np.asarray(run["times"])
    if x.ndim!=2 or x.shape!=(len(starts),96) or not np.isfinite(x).all():
        raise ValueError("invalid window features")
    if len(starts)>1 and np.any(np.diff(starts)!=base.STRIDE):
        raise ValueError("noncontiguous window features")
    if len(ts)!=len(run["rows"]) or not np.isfinite(ts).all() or (len(ts)>1 and np.any((np.diff(ts)<.014999)|(np.diff(ts)>.025001))):
        raise ValueError("invalid sensor run")
    if len(starts) and (starts[0]+75<0 or starts[-1]+125>len(ts)):
        raise ValueError("proposal cell bounds")
    if not bank or any(not isinstance(d,int) or not 6<=d<=80 for d in bank):
        raise ValueError("invalid duration bank")
    starts_all=[];ends_all=[]
    for d in bank:
        if d>len(starts):continue
        i=np.arange(0,len(starts)-d+1,STRIDE_CELLS,dtype=int)
        # Cover the final measured decision cell without extending time.
        if len(i) and i[-1]!=len(starts)-d:i=np.r_[i,len(starts)-d]
        starts_all.append(i);ends_all.append(i+d)
    if not starts_all:
        return {"lo":np.empty(0,dtype=int),"hi":np.empty(0,dtype=int),
                "begin":np.empty(0),"end":np.empty(0),"features":np.empty((0,193),dtype=np.float32)}
    i,j=np.concatenate(starts_all),np.concatenate(ends_all)
    n=(j-i)[:,None]
    prefix=np.vstack((np.zeros((1,96)),np.cumsum(x,axis=0)))
    power=np.vstack((np.zeros((1,96)),np.cumsum(x*x,axis=0)))
    mean=(prefix[j]-prefix[i])/n
    sd=np.sqrt(np.maximum(0.,(power[j]-power[i])/n-mean*mean))
    lo=starts[i]+75;hi=starts[j-1]+125
    begin,end=ts[lo],ts[hi-1]+.02
    feats=np.column_stack((mean,sd,np.log1p(end-begin))).astype(np.float32)
    return {"lo":lo,"hi":hi,"begin":begin,"end":end,"features":feats}


def supervised_labels(p,annotations,targets):
    """Assign TRAINING proposals only, retaining background and hard negatives."""
    lo,hi=p["begin"],p["end"];d=hi-lo
    best=np.zeros(len(lo));label=np.full(len(lo),None,dtype=object)
    known=np.zeros(len(lo));bg=np.zeros(len(lo));other=np.zeros(len(lo))
    any_target=np.zeros(len(lo))
    for a in annotations:
        k=base.label_of(a["label"],targets)
        if k is None:continue
        overlap=np.maximum(0.,np.minimum(hi,a["end"])-np.maximum(lo,a["start"]))
        known+=overlap
        if k==base.BG:bg+=overlap;continue
        if k==base.OTHER:other+=overlap;continue
        any_target+=overlap
        iou=overlap/(d+a["end"]-a["start"]-overlap)
        take=iou>best
        best[take]=iou[take];label[take]=k
    # Positive proposals approximate the complete set, not an arbitrary
    # short fragment. Require >= .60 IoU and no excessive mixed target time.
    pos=(best>=.60)&(known>=.8*d)
    out=np.full(len(lo),None,dtype=object);out[pos]=label[pos]
    neg=(~pos)&(known>=.8*d)
    out[neg&(bg>=.8*d)]=base.BG
    out[neg&(other>=.8*d)]=base.OTHER
    out[neg&(out==None)]=FRAGMENT
    return out


def fit(train,targets,bank):
    if any(s["split"]!="train" for s in train):raise ValueError("proposal fit split")
    buckets=defaultdict(list);total=Counter()
    for s in train:
        for r in s["runs"]:
            p=proposals(r,bank);y=supervised_labels(p,s["annotations"],targets)
            for label in sorted(set(y)-{None}):
                f=p["features"][y==label]
                total[label]+=len(f)
                if len(f):buckets[(s["person"],label)].append(f)
    x=[];y=[];w=[];census=Counter()
    # Deterministic coverage sampling within each participant/class.
    # Equal aggregate weight per participant/class, no test-derived weights.
    rng=np.random.default_rng(361)
    for (person,label),blocks in sorted(buckets.items()):
        a=np.concatenate(blocks)
        if len(a)>CAP_PER_PERSON_CLASS:
            a=a[np.sort(rng.choice(len(a),CAP_PER_PERSON_CLASS,replace=False))]
        x.append(a);y.extend([label]*len(a));w.extend([1/len(a)]*len(a))
        census[label]+=len(a)
    if len(set(y)&set(targets))<2 or base.BG not in y or FRAGMENT not in y:
        raise ValueError("insufficient measured proposal classes")
    x=np.concatenate(x);y=np.asarray(y);w=np.asarray(w);w*=len(w)/w.sum()
    model=RandomForestClassifier(n_estimators=80,max_depth=16,min_samples_leaf=4,
                max_features="sqrt",n_jobs=2,random_state=361)
    model.fit(x,y,sample_weight=w)
    return model,{"preCap":dict(total),"fitted":dict(census),"trainingProposals":len(y),
                  "trainedTargets":sorted(set(y)&set(targets))}


def infer(sessions,model,bank,targets):
    out=[]
    for s in sessions:
        candidates=[];geometries=[]
        for r in s["runs"]:
            p=proposals(r,bank)
            geometries.append((p["begin"],p["end"]))
            if not len(p["begin"]):continue
            q=model.predict_proba(p["features"]);rank=np.argsort(-q,axis=1)
            label=model.classes_[rank[:,0]]
            confidence=q[np.arange(len(q)),rank[:,0]]
            margin=confidence-q[np.arange(len(q)),rank[:,1]]
            # Keep all proposed target names above the minimum searched
            # floor. Geometry census retains even non-target proposals.
            for i in np.flatnonzero(np.isin(label,targets)&(confidence>=.3)&(margin>=.05)):
                candidates.append({"start":float(p["begin"][i]),"end":float(p["end"][i]),
                    "label":str(label[i]),"confidence":float(confidence[i]),"margin":float(margin[i]),
                    "raw":r["rows"][p["lo"][i]:p["hi"][i]],"runStart":float(r["times"][0]),
                    "runEnd":float(r["times"][-1]+.02)})
        out.append((s,candidates,geometries))
    return out


def nms(candidates,floor,margin):
    selected=[]
    for p in sorted(candidates,key=lambda a:(-a["confidence"],-a["margin"],
                   -(a["end"]-a["start"]),a["start"],a["label"])):
        if p["confidence"]<floor or p["margin"]<margin:continue
        if any(base.intersect(p,q)>1e-6 for q in selected):continue
        selected.append(dict(p))
    return sorted(selected,key=lambda a:(a["start"],a["end"],a["label"]))


def decode(evidence,targets,policy,classes=None):
    out=[]
    for s,p,_ in evidence:
        accepted=nms(p,*policy)
        # Filter AFTER NMS so removing an unsupported class cannot expose a
        # different, previously suppressed, uncalibrated proposal.
        if classes is not None:accepted=[a for a in accepted if a["label"] in classes]
        out.append(seeded.annotate(s,accepted,targets))
    return out


def geometry(evidence,targets):
    """Annotation-assisted diagnostic upper bound only, never a prediction."""
    total=possible=proposals_count=0
    best=[]
    for s,_,geom in evidence:
        proposals_count+=sum(len(lo) for lo,hi in geom)
        for t in s["annotations"]:
            if t["label"] not in targets:continue
            total+=1;v=0.
            for lo,hi in geom:
                if not len(lo):continue
                ov=np.maximum(0.,np.minimum(hi,t["end"])-np.maximum(lo,t["start"]))
                iou=ov/(hi-lo+t["end"]-t["start"]-ov)
                v=max(v,float(np.max(iou)))
            possible+=v>=.5;best.append(v)
    return {"allProposals":proposals_count,"truthSets":total,"individuallyMatchableAtIoU50":possible,
            "meanBestIoU":float(np.mean(best)) if best else None,
            "notOneToOneOrAccuracy":True}


def class_gates(rows,targets):
    result={}
    for label in targets:
        q=seeded.evidence(rows,label)
        if q["good"]>=3 and q["people"]>=2 and not q["wrong"] and not q["unknown"]:
            result[label]=q
    return result


def calibrate(evidence,targets):
    if any(s["split"]!="cal" for s,_,_ in evidence):raise ValueError("proposal cal split")
    history=[];best=None
    for policy in GRID:
        rows=decode(evidence,targets,policy)
        q=base.metrics(rows,targets)
        summary={k:q[k] for k in ("truthSets","correctNames","wrongOrUnmatchedNames","unscoredPredictions",
                                 "backgroundFalseNames","otherExerciseFalseNames","jointNameF1")}
        history.append({"policy":policy,**summary})
        key=(q["jointNameF1"],-q["backgroundFalseNames"],-q["wrongOrUnmatchedNames"],
             -q["unscoredPredictions"],policy)
        if best is None or key>best[0]:best=(key,policy,rows)
    _,policy,rows=best
    gates=class_gates(rows,targets)
    strict=decode(evidence,targets,policy,set(gates))
    # The strict arm must remain independently qualified after matching
    # on the filtered predictions. Remove any class that loses support.
    while True:
        kept=set(class_gates(strict,targets))&set(gates)
        if kept==set(gates):break
        gates={k:v for k,v in gates.items() if k in kept}
        strict=decode(evidence,targets,policy,kept)
    return policy,gates,history,{"proposal":rows,"strict":strict}


def evaluate(source,metadata):
    visits=base.source_visits(source,metadata);targets=base.supported(visits)
    train=[base.prepare(s,targets) for s in visits if s["split"]=="train"]
    cal=[base.prepare(s,targets) for s in visits if s["split"]=="cal"]
    pure=sum(int((r["y"]!=None).sum()) for s in train for r in s["runs"])
    if (len(targets),pure)!=(29,60263):raise ValueError("V336 source census mismatch")
    bank=durations(train,targets)
    model,training=fit(train,targets,bank)
    oldfit=base.fit_counts(train,targets)
    cyclefit=cycles.fit(fragment.training_cycles(train,targets))
    evidence=infer(cal,model,bank,targets)
    policy,gates,search,rows=calibrate(evidence,targets)
    legacy={k:base.calibrate_counts(v,oldfit) for k,v in rows.items()}
    count={k:cycles.calibrate(fragment.cycle_rows(v,legacy[k],"cal"),cyclefit) for k,v in rows.items()}
    calibration={k:fragment.report(v,targets,legacy[k],count[k],"cal") for k,v in rows.items()}
    if any(v["nameAndLegacy"]["truthSets"]!=152 for v in calibration.values()):
        raise ValueError("calibration denominator mismatch")
    eligible=[k for k,v in calibration.items() if seeded.select(center.V342_CAL,v["nameAndLegacy"])
              and not v["combinedCount"]["wrongOrUnscored"]]
    selected=max(eligible,key=lambda k:calibration[k]["nameAndLegacy"]["jointNameF1"]) if eligible else "retain-v342"
    cal_geometry=geometry(evidence,targets)
    # Freeze all choices before reading development sensor features.
    # These development subjects were used in earlier experiments.
    dev=[base.prepare(s,targets) for s in visits if s["split"]=="test"]
    evidence=infer(dev,model,bank,targets)
    rows={"proposal":decode(evidence,targets,policy),"strict":decode(evidence,targets,policy,set(gates))}
    development={k:fragment.report(v,targets,legacy[k],count[k],"test") for k,v in rows.items()}
    if any(v["nameAndLegacy"]["truthSets"]!=130 for v in development.values()):
        raise ValueError("development denominator mismatch")
    return {"scope":"Original RecoFit repeated development, no native MG or new independent test",
            "productionEligible":False,"sourceSha256":base.SOURCE_SHA,"excludedPreviousPeople":43,
            "targets":targets,"durationsSecondsNominal":bank,"training":training,"gridSize":len(GRID),
            "policy":policy,"classGates":gates,"legacyCountGates":legacy,"cycleCountGates":count,
            "selectedFromCalibration":selected,"referenceCalibration":center.V342_CAL,
            "referenceDevelopment":center.V342_DEV,"geometry":{"cal":cal_geometry,"development":geometry(evidence,targets)},
            "calibrationSearch":search,"calibration":calibration,"development":development}


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("source",type=Path);p.add_argument("metadata",type=Path)
    a=p.parse_args()
    print(json.dumps(evaluate(a.source,a.metadata),indent=2,allow_nan=False))

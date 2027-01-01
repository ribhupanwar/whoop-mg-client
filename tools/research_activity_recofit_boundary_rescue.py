"""Measured whole-set boundary regression and guarded recovery.

Microsoft RecoFit, CDLA-Permissive-2.0, Morris et al., CHI 2014.
Repeated V336 development subjects; not new independent validation.
Research only. No weights exported, no production algorithm changes.
"""
import argparse
from collections import defaultdict
import itertools
import json
from pathlib import Path

import numpy as np
from sklearn.ensemble import RandomForestRegressor
from tools import research_activity_recofit_window_v336 as base
from tools import research_activity_recofit_seeded_v342 as seeded
from tools import research_activity_recofit_whole_sets as whole
from tools import research_activity_recofit_two_stage as two
from tools import research_activity_recofit_fragment_cycles as fragment
from tools import research_activity_validation_v360 as cycles

GUARD=(.75,.55,.15,.15)
GRID=tuple(itertools.product((.55,.65,.75),(.40,.55),(.15,),(.05,.15)))
STRENGTHS=(.5,1.)
MAX_SHIFT=15.
CAP=96


def boundary_examples(train,targets,bank):
    if any(s["split"]!="train" for s in train):raise ValueError("boundary fit split")
    groups=defaultdict(list)
    for s in train:
        for r in s["runs"]:
            p=whole.proposals(r,bank)
            y=whole.supervised_labels(p,s["annotations"],targets)
            t=r["times"]
            for label in sorted(set(y)&set(targets)):
                ix=np.flatnonzero(y==label)
                if not len(ix):continue
                lo,hi=p["begin"][ix],p["end"][ix]
                best=np.zeros(len(ix));offset=np.zeros((len(ix),2))
                for a in s["annotations"]:
                    if a["label"]!=label or a["start"]<t[0]-.025 or a["end"]>t[-1]+.045:continue
                    ov=np.maximum(0.,np.minimum(hi,a["end"])-np.maximum(lo,a["start"]))
                    score=ov/(hi-lo+a["end"]-a["start"]-ov)
                    take=score>best
                    best[take]=score[take]
                    offset[take,0]=a["start"]-lo[take]
                    offset[take,1]=a["end"]-hi[take]
                keep=(best>=.60)&(np.max(np.abs(offset),axis=1)<=MAX_SHIFT)
                if np.any(keep):
                    groups[(s["person"],label)].append((p["features"][ix[keep]],offset[keep]))
    return groups


def encoded(x,labels,targets):
    ix={l:i for i,l in enumerate(targets)}
    hot=np.zeros((len(labels),len(targets)),dtype=np.float32)
    for i,l in enumerate(labels):hot[i,ix[l]]=1.
    return np.concatenate((x,hot),axis=1)


def fit_boundary(train,targets,bank):
    groups=boundary_examples(train,targets,bank)
    x=[];y=[];labels=[];weights=[];people=set()
    rng=np.random.default_rng(363)
    for (person,label),rs in sorted(groups.items()):
        a=np.concatenate([v[0] for v in rs]);b=np.concatenate([v[1] for v in rs])
        if len(a)>CAP:
            ix=np.sort(rng.choice(len(a),CAP,replace=False));a,b=a[ix],b[ix]
        x.append(a);y.append(b);labels.extend([label]*len(a));weights.extend([1/len(a)]*len(a));people.add(person)
    if not x or len(people)<3:raise ValueError("insufficient boundary training")
    z=encoded(np.concatenate(x),labels,targets)
    reg=RandomForestRegressor(n_estimators=80,max_depth=14,min_samples_leaf=5,
            max_features=.7,random_state=363,n_jobs=2)
    reg.fit(z,np.concatenate(y),sample_weight=np.asarray(weights))
    return reg,{"examples":len(labels),"people":len(people),"classes":len(set(labels))}


def plain(s,candidates,targets):
    return seeded.annotate(s,whole.nms([a for a in candidates if two.allowed(a,GUARD)],0.,0.),targets)


def add_rescues(evidence,targets,policies):
    out=[]
    for s,candidates,_ in evidence:
        original=plain(s,candidates,targets)
        fixed=[dict(p) for p in original["pred"]]
        extra=[a for a in candidates if a["label"] in policies and two.allowed(a,policies[a["label"]])
               and not any(base.intersect(a,b)>1e-6 for b in fixed)]
        for a in whole.nms(extra,0.,0.):
            fixed.append({**a,"rescued":True})
        out.append(seeded.annotate(s,fixed,targets))
    return out


def rescue_support(rows,label):
    good=wrong=unknown=0;people=set()
    for s in rows:
        for a in s["pred"]:
            if not a.get("rescued") or a["label"]!=label:continue
            t=a["truth"]
            if not a["scored"]:unknown+=1
            elif t and t["label"]==label and a["completeTruth"]:
                good+=1;people.add(s["person"])
            else:wrong+=1
    return {"good":good,"people":len(people),"wrong":wrong,"unknown":unknown}


def fit_rescue(evidence,targets):
    if any(s["split"]!="cal" for s,_,_ in evidence):raise ValueError("rescue fit split")
    policies={};audit={}
    for label in targets:
        best=None
        for policy in GRID:
            q=rescue_support(add_rescues(evidence,targets,{label:policy}),label)
            if q["good"]<3 or q["people"]<2 or q["wrong"] or q["unknown"]:continue
            rank=(q["good"],q["people"],policy)
            if best is None or rank>best[0]:best=(rank,policy,q)
        if best:policies[label]=best[1];audit[label]=best[2]
    while policies:
        rows=add_rescues(evidence,targets,policies)
        kept={}
        for label,policy in policies.items():
            q=rescue_support(rows,label)
            if q["good"]>=3 and q["people"]>=2 and not q["wrong"] and not q["unknown"]:
                kept[label]=policy;audit[label]=q
        if kept==policies:break
        policies=kept
    return policies,{l:audit[l] for l in policies}


def correction(raw,times,p,offset,strength,lower,upper):
    """Snap offsets to measured rows, reject conflicts and preserve valid run."""
    raw=np.asarray(raw);times=np.asarray(times)
    if (len(raw)!=len(times) or not len(times) or not np.isfinite(times).all()
        or np.any((np.diff(times)<.014999)|(np.diff(times)>.025001))):
        raise ValueError("invalid refinement run")
    if not np.isfinite(offset).all() or np.max(np.abs(offset))>MAX_SHIFT+1e-6:
        return dict(p)
    start=max(times[0],p["start"]+strength*offset[0])
    end=min(times[-1]+.02,p["end"]+strength*offset[1])
    i=int(np.searchsorted(times,start-1e-8));j=int(np.searchsorted(times,end-1e-8))
    if not 0<=i<j<=len(times) or j-i<300:return dict(p)
    lo=float(times[i]);hi=float(times[j-1]+.02)
    if lo<lower-1e-6 or hi>upper+1e-6:return dict(p)
    return {**p,"start":lo,"end":hi,"raw":raw[i:j],"refined":True}


def refine(evidence,rows,model,targets,bank,strength):
    if not strength:return rows
    out=[]
    for (s,_,_),ss in zip(evidence,rows):
        if s["person"]!=ss["person"]:raise ValueError("session mismatch")
        pred=sorted(ss["pred"],key=lambda a:a["start"])
        # Associate candidate with original measured proposal and features;
        # no evaluation labels are consulted for refinement.
        lookup={}
        wanted={(p["start"],p["end"],p["runStart"],p["runEnd"]) for p in pred}
        for r in s["runs"]:
            if not len(r["times"]):continue
            props=whole.proposals(r,bank)
            lo=float(r["times"][0]);hi=float(r["times"][-1]+.02)
            for i,(a,b) in enumerate(zip(props["begin"],props["end"])):
                k=(float(a),float(b),lo,hi)
                if k in wanted:lookup[k]=(r,props["features"][i])
        if not pred:out.append(seeded.annotate(s,[],targets));continue
        keys=[(p["start"],p["end"],p["runStart"],p["runEnd"]) for p in pred]
        if any(k not in lookup for k in keys):raise ValueError("missing original proposal")
        offsets=model.predict(encoded(np.stack([lookup[k][1] for k in keys]),
                                      [p["label"] for p in pred],targets))
        result=[]
        for i,(p,k,offset) in enumerate(zip(pred,keys,offsets)):
            r=lookup[k][0]
            # Previous refined end and next original start are hard
            # boundaries. A rejected correction keeps its original interval.
            lower=result[-1]["end"] if result else -np.inf
            upper=pred[i+1]["start"] if i+1<len(pred) else np.inf
            result.append(correction(r["rows"],r["times"],p,offset,strength,lower,upper))
        out.append(seeded.annotate(s,result,targets))
    return out


def report(rows,targets,old,count,split):
    q=fragment.report(rows,targets,old,count,split)
    # The prior combined wrongOrUnscored field excludes >1 count errors.
    # Report them explicitly, including legacy and cycle errors.
    q["combinedCount"]["outsideOne"]=(q["nameAndLegacy"]["qualifiedCounts"]-q["nameAndLegacy"]["withinOneCounts"]
                                       +q["cycleFallback"]["outsideOne"])
    q["rescuedSets"]=sum(p.get("rescued",False) for s in rows for p in s["pred"])
    q["refinedSets"]=sum(p.get("refined",False) for s in rows for p in s["pred"])
    return q


def veto(b,c):
    a,z=b["nameAndLegacy"],c["nameAndLegacy"]
    if a["truthSets"]!=z["truthSets"] or z["correctNames"]<a["correctNames"] or z["jointNameF1"]<a["jointNameF1"]:return False
    if any(z[k]>a[k] for k in ("wrongOrUnmatchedNames","backgroundFalseNames","otherExerciseFalseNames","unscoredPredictions","wrongCounts")):return False
    x,y=b["combinedCount"],c["combinedCount"]
    if y["exact"]<x["exact"] or y["withinOne"]<x["withinOne"] or y["wrongOrUnscored"]>x["wrongOrUnscored"] or y["outsideOne"]>x["outsideOne"]:return False
    return z["correctNames"]>a["correctNames"] or y["withinOne"]>x["withinOne"] or y["exact"]>x["exact"]


def candidate_rows(evidence,targets,policies,reg,bank):
    baseline=add_rescues(evidence,targets,{})
    rescued=add_rescues(evidence,targets,policies)
    out={"guarded":baseline,"rescue":rescued}
    for key,rows in (("guarded",baseline),("rescue",rescued)):
        for strength in STRENGTHS:out[f"{key}-refine-{strength}"]=refine(evidence,rows,reg,targets,bank,strength)
    return out


def evaluate(source,metadata):
    visits=base.source_visits(source,metadata);targets=base.supported(visits)
    train=[base.prepare(s,targets) for s in visits if s["split"]=="train"]
    cal=[base.prepare(s,targets) for s in visits if s["split"]=="cal"]
    bank=whole.durations(train,targets)
    quality,naming,training=two.fit(train,targets,bank)
    if (len(targets),bank,training["trainingProposals"])!=(29,[28,38,48,64,80],21662):
        raise ValueError("two-stage training census mismatch")
    reg,reg_info=fit_boundary(train,targets,bank)
    oldfit=base.fit_counts(train,targets)
    cyclefit=cycles.fit(fragment.training_cycles(train,targets))
    evidence=two.infer(cal,(quality,naming),bank)
    policies,support=fit_rescue(evidence,targets)
    rows=candidate_rows(evidence,targets,policies,reg,bank)
    old={k:base.calibrate_counts(v,oldfit) for k,v in rows.items()}
    count={k:cycles.calibrate(fragment.cycle_rows(v,old[k],"cal"),cyclefit) for k,v in rows.items()}
    calibration={k:report(v,targets,old[k],count[k],"cal") for k,v in rows.items()}
    b=calibration["guarded"]["nameAndLegacy"]
    if (b["truthSets"],b["correctNames"],b["wrongOrUnmatchedNames"],b["backgroundFalseNames"])!=(152,56,15,0):
        raise ValueError("guarded calibration mismatch")
    selected=[k for k,v in calibration.items() if k!="guarded" and veto(calibration["guarded"],v)]
    selected=max(selected,key=lambda k:(calibration[k]["nameAndLegacy"]["jointNameF1"],
                       calibration[k]["combinedCount"]["withinOne"])) if selected else "guarded"
    # Frozen before preparing reused development features.
    dev=[base.prepare(s,targets) for s in visits if s["split"]=="test"]
    evidence=two.infer(dev,(quality,naming),bank)
    rows=candidate_rows(evidence,targets,policies,reg,bank)
    development={k:report(v,targets,old[k],count[k],"test") for k,v in rows.items()}
    b=development["guarded"]["nameAndLegacy"]
    if (b["truthSets"],b["correctNames"],b["wrongOrUnmatchedNames"],b["backgroundFalseNames"])!=(130,50,9,0):
        raise ValueError("guarded development mismatch")
    return {"scope":"Same RecoFit development people, not native MG or new independent test",
            "productionEligible":False,"sourceSha256":base.SOURCE_SHA,"matchedGuardedBaseline":True,
            "boundaryTraining":reg_info,"rescueGrid":len(GRID),"rescuePolicies":policies,
            "rescueCalibrationSupport":support,"legacyCountGates":old,"cycleCountGates":count,
            "selectedFromCalibration":selected,"calibration":calibration,"development":development}


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("source",type=Path);p.add_argument("metadata",type=Path)
    a=p.parse_args()
    print(json.dumps(evaluate(a.source,a.metadata),indent=2,allow_nan=False))

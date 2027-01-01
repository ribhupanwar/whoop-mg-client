"""Two-stage whole-set recognition on measured RecoFit sessions.

Microsoft Exercise Recognition from Wearable Sensors, CDLA-Permissive-2.0.
Morris et al., CHI 2014. Same reused development cohort. Research only.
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
from tools import research_activity_recofit_whole_sets as whole
from tools import research_activity_recofit_center_labels as center
from tools import research_activity_recofit_fragment_cycles as fragment
from tools import research_activity_validation_v360 as cycles

VALID="@valid"
# Quality probability, conditional name probability, margin, background cap.
GRID=tuple(itertools.product((.35,.55,.75),(.25,.40,.55),(.05,.15),(.05,.15)))
MINIMUM=GRID[0]


def quality_label(label,targets):
    return VALID if label in targets else label


def weights(people,labels):
    people=list(people);labels=list(labels)
    counts=Counter(zip(people,labels))
    w=np.array([1/counts[(p,l)] for p,l in zip(people,labels)],dtype=float)
    return w*len(w)/w.sum()


def samples(train,targets,bank):
    if any(s["split"]!="train" for s in train):
        raise ValueError("two-stage fit split")
    buckets=defaultdict(list)
    for s in train:
        for r in s["runs"]:
            p=whole.proposals(r,bank)
            y=whole.supervised_labels(p,s["annotations"],targets)
            for label in sorted(set(y)-{None}):
                a=p["features"][y==label]
                if len(a):buckets[(s["person"],label)].append(a)
    x=[];y=[];people=[]
    # Reproduce the original whole-set sampling exactly.
    rng=np.random.default_rng(361)
    for (person,label),blocks in sorted(buckets.items()):
        a=np.concatenate(blocks)
        if len(a)>whole.CAP_PER_PERSON_CLASS:
            a=a[np.sort(rng.choice(len(a),whole.CAP_PER_PERSON_CLASS,replace=False))]
        x.append(a);y.extend([label]*len(a));people.extend([person]*len(a))
    if not x:raise ValueError("empty proposal training")
    return np.concatenate(x),np.asarray(y),np.asarray(people)


def fit(train,targets,bank):
    x,y,p=samples(train,targets,bank)
    q=np.asarray([quality_label(l,targets) for l in y])
    valid=q==VALID
    if set(q)!={VALID,base.BG,base.OTHER,whole.FRAGMENT} or len(set(y[valid]))<2:
        raise ValueError("missing positive or negative quality class")
    cfg=dict(n_estimators=96,max_depth=17,min_samples_leaf=4,max_features="sqrt",n_jobs=2,random_state=362)
    quality=RandomForestClassifier(**cfg).fit(x,q,sample_weight=weights(p,q))
    naming=RandomForestClassifier(**cfg).fit(x[valid],y[valid],sample_weight=weights(p[valid],y[valid]))
    return quality,naming,{"trainingProposals":len(y),"validProposals":int(valid.sum()),
                           "qualityLabels":dict(Counter(q.tolist())),
                           "nameLabels":dict(Counter(y[valid].tolist()))}


def infer(sessions,models,bank):
    quality,naming=models
    qi={k:i for i,k in enumerate(quality.classes_)}
    out=[]
    for s in sessions:
        candidates=[];geom=[]
        for r in s["runs"]:
            p=whole.proposals(r,bank)
            geom.append((p["begin"],p["end"]))
            if not len(p["begin"]):continue
            q=quality.predict_proba(p["features"])
            n=naming.predict_proba(p["features"])
            order=np.argsort(-n,axis=1)
            v=q[:,qi[VALID]];bg=q[:,qi[base.BG]]
            name=n[np.arange(len(n)),order[:,0]]
            margin=name-n[np.arange(len(n)),order[:,1]]
            # Discard only proposals impossible under the frozen grid.
            eligible=(v>=.35)&(name>=.25)&(margin>=.05)&(bg<=.15)
            for i in np.flatnonzero(eligible):
                candidates.append({"start":float(p["begin"][i]),"end":float(p["end"][i]),
                    "label":str(naming.classes_[order[i,0]]),"quality":float(v[i]),
                    "conditional":float(name[i]),"background":float(bg[i]),
                    "confidence":float(v[i]*name[i]),"margin":float(margin[i]),
                    "raw":r["rows"][p["lo"][i]:p["hi"][i]],"runStart":float(r["times"][0]),
                    "runEnd":float(r["times"][-1]+.02)})
        out.append((s,candidates,geom))
    return out


def allowed(p,policy):
    q,n,m,b=policy
    return p["quality"]>=q and p["conditional"]>=n and p["margin"]>=m and p["background"]<=b


def decode(evidence,targets,policy=None,per_class=None):
    out=[]
    for s,p,_ in evidence:
        if per_class is None:
            candidates=[a for a in p if allowed(a,policy)]
        else:
            candidates=[a for a in p if a["label"] in per_class and allowed(a,per_class[a["label"]])]
        out.append(seeded.annotate(s,whole.nms(candidates,0.,0.),targets))
    return out


def summary(rows,targets):
    q=base.metrics(rows,targets)
    return {k:q[k] for k in ("truthSets","correctNames","wrongOrUnmatchedNames","scoredPredictions",
             "unscoredPredictions","backgroundFalseNames","otherExerciseFalseNames","jointNameF1")}


def rank(q,policy):
    return (q["jointNameF1"],-q["backgroundFalseNames"],-q["wrongOrUnmatchedNames"],-q["unscoredPredictions"],policy)


def nonregression(q):
    b=center.V342_CAL
    return (q["correctNames"]>b["correctNames"] and q["jointNameF1"]>b["jointNameF1"]
            and all(q[k]<=b[k] for k in ("wrongOrUnmatchedNames","backgroundFalseNames",
                                        "otherExerciseFalseNames","unscoredPredictions")))


def calibrate(evidence,targets):
    if any(s["split"]!="cal" for s,_,_ in evidence):
        raise ValueError("quality calibration split")
    results=[];best=None;guarded=None
    for policy in GRID:
        rows=decode(evidence,targets,policy)
        q=summary(rows,targets)
        results.append({"policy":policy,**q})
        k=rank(q,policy)
        if best is None or k>best[0]:best=(k,policy)
        if nonregression(q) and (guarded is None or k>guarded[0]):guarded=(k,policy)
    # Fit class-specific gates on each label's isolated candidates. Require
    # complete true set support and no wrong/unscored predictions. Then
    # re-evaluate the combined decoder and remove classes losing support.
    policies={};diagnostic={}
    for label in targets:
        isolated=[(s,[a for a in p if a["label"]==label],g) for s,p,g in evidence]
        winner=None
        for policy in GRID:
            q=seeded.evidence(decode(isolated,targets,policy),label)
            if q["good"]<3 or q["people"]<2 or q["wrong"] or q["unknown"]:continue
            k=(q["good"],q["people"],policy)
            if winner is None or k>winner[0]:winner=(k,policy,q)
        if winner:
            policies[label]=winner[1];diagnostic[label]=winner[2]
    while policies:
        rows=decode(evidence,targets,per_class=policies)
        keep={l:p for l,p in policies.items() if l in whole.class_gates(rows,targets)}
        if keep==policies:break
        policies=keep
    spec={"exploratory":best[1],"strictClasses":policies}
    if guarded:spec["guarded"]=guarded[1]
    return spec,results,{k:v for k,v in diagnostic.items() if k in policies}


def decoded(evidence,targets,spec):
    return {k:decode(evidence,targets,per_class=v) if k=="strictClasses"
            else decode(evidence,targets,policy=v) for k,v in spec.items()}


def evaluate(source,metadata):
    visits=base.source_visits(source,metadata);targets=base.supported(visits)
    train=[base.prepare(s,targets) for s in visits if s["split"]=="train"]
    cal=[base.prepare(s,targets) for s in visits if s["split"]=="cal"]
    bank=whole.durations(train,targets)
    quality,naming,training=fit(train,targets,bank)
    if (len(targets),bank,training["trainingProposals"])!=(29,[28,38,48,64,80],21662):
        raise ValueError("whole-set training census mismatch")
    oldfit=base.fit_counts(train,targets)
    cyclefit=cycles.fit(fragment.training_cycles(train,targets))
    evidence=infer(cal,(quality,naming),bank)
    spec,search,class_evidence=calibrate(evidence,targets)
    rows=decoded(evidence,targets,spec)
    old={k:base.calibrate_counts(v,oldfit) for k,v in rows.items()}
    count={k:cycles.calibrate(fragment.cycle_rows(v,old[k],"cal"),cyclefit) for k,v in rows.items()}
    calibration={k:fragment.report(v,targets,old[k],count[k],"cal") for k,v in rows.items()}
    if any(v["nameAndLegacy"]["truthSets"]!=152 for v in calibration.values()):
        raise ValueError("calibration denominator mismatch")
    qualified=[k for k,v in calibration.items() if seeded.select(center.V342_CAL,v["nameAndLegacy"])
               and not v["combinedCount"]["wrongOrUnscored"]]
    selected=max(qualified,key=lambda k:calibration[k]["nameAndLegacy"]["jointNameF1"]) if qualified else "retain-v342"
    # Freeze policies and model before accessing reused development features.
    dev=[base.prepare(s,targets) for s in visits if s["split"]=="test"]
    evidence=infer(dev,(quality,naming),bank)
    development={k:fragment.report(v,targets,old[k],count[k],"test") for k,v in decoded(evidence,targets,spec).items()}
    if any(v["nameAndLegacy"]["truthSets"]!=130 for v in development.values()):
        raise ValueError("development denominator mismatch")
    return {"scope":"Same RecoFit development subjects, not independent or native MG",
            "productionEligible":False,"sourceSha256":base.SOURCE_SHA,"excludedPreviousPeople":43,
            "targets":targets,"durations":bank,"training":training,"gridSize":len(GRID),
            "policies":spec,"strictClassEvidence":class_evidence,"countPolicies":count,"legacyCountPolicies":old,
            "selectedFromCalibration":selected,"referenceWholeSet":{"calCorrect":71,"calWrongOrUnmatched":71,
             "devCorrect":61,"devWrongOrUnmatched":47,"devBackgroundFalseNames":6},
            "referenceV342":center.V342_CAL,"calibrationSearch":search,
            "calibration":calibration,"development":development}


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("source",type=Path);p.add_argument("metadata",type=Path)
    a=p.parse_args()
    print(json.dumps(evaluate(a.source,a.metadata),indent=2,allow_nan=False))

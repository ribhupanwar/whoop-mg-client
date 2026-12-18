#!/usr/bin/env python3
"""CP101-104: nested participant-file HR weighting and target rejection.
Same pinned PAMAP2 subset as CP97. Research only; no model/weights exported.
"""
import argparse
import itertools
import json
import pathlib
from collections import Counter
import numpy as np
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import f1_score, confusion_matrix, balanced_accuracy_score
try:
    from pamap2_wrist_hr_cp97 import PINS, LABELS, sha256, collect
except ImportError:
    from pamap2_wrist_cp97 import PINS, LABELS, sha256, collect

LAB=np.array(LABELS)
ALPHAS=(0.,.5,1.)
THRESHOLDS=(0.,.5,.6,.7,.8,.9,.95,.98)
MIN_CALIB_ACCEPTED=20


def fit_prob(x,y,train,test,balanced=True):
    assert set(y[train])==set(LABELS)
    model=make_pipeline(StandardScaler(),LogisticRegression(C=1.,class_weight="balanced" if balanced else None,
                                                max_iter=1000,random_state=0))
    model.fit(x[train],y[train])
    assert list(model.classes_)==LABELS
    return model.predict_proba(x[test])


def blend(m,h,w):
    z=m*(1.-np.array(w))+h*np.array(w)
    return z/z.sum(axis=1,keepdims=True)


def forced_metrics(y,p):
    pred=LAB[np.argmax(p,axis=1)]
    cm=confusion_matrix(y,pred,labels=LABELS)
    return {"correct":int((pred==y).sum()),"n":len(y),
            "macro_f1":float(f1_score(y,pred,labels=LABELS,average="macro",zero_division=0)),
            "balanced_accuracy":float(balanced_accuracy_score(y,pred)),
            "confusion":cm.tolist(),"background_as_target":int(cm[0,1:].sum())}


def select_weights(m,h,y,kind):
    search=[(a,)*4 for a in ALPHAS] if kind=="global" else list(itertools.product(ALPHAS,repeat=4))
    ranked=[]
    for w in search:
        pred=LAB[np.argmax(blend(m,h,w),axis=1)]
        score=f1_score(y,pred,labels=LABELS,average="macro",zero_division=0)
        # deterministic tie rule: simpler weight vector then lower total HR weight.
        ranked.append((round(float(score),12),-len(set(w)),-sum(w),tuple(-a for a in w),w))
    return max(ranked)[-1]


def accepted_target(p,threshold):
    pred=LAB[np.argmax(p,axis=1)]
    accept=(pred!=0) & (p.max(axis=1)>=threshold)
    return np.where(accept,pred,0)


def threshold_for(y,p,goal):
    candidates=[]
    for q in THRESHOLDS:
        pred=accepted_target(p,q)
        n=int((pred!=0).sum())
        correct=int(((pred==y)&(pred!=0)).sum())
        if n>=MIN_CALIB_ACCEPTED and correct/n>=goal:
            candidates.append((n,correct,-q,q))
    return max(candidates)[-1] if candidates else None


def selective_metrics(y,pred):
    n=int(np.count_nonzero(pred))
    correct=int(np.sum((pred==y)&(pred!=0)))
    return {"accepted_target_names":n,"correct_target_names":correct,
            "target_precision":correct/n if n else None,
            "exact_target_recall":correct/int((y!=0).sum()),
            "non_target_as_target":int(np.sum((y==0)&(pred!=0))),
            "per_class_correct":{str(k):int(np.sum((pred==y)&(y==k))) for k in LABELS[1:]},
            "target_total":int((y!=0).sum()),"non_target_total":int((y==0).sum())}


def evaluate(rows):
    groups=np.array([r[0] for r in rows]);y=np.array([r[1] for r in rows])
    motion=np.array([r[2]+r[3] for r in rows]);fusion=np.array([r[2]+r[3]+r[4] for r in rows])
    assert np.isfinite(motion).all() and np.isfinite(fusion).all()
    names=("motion","fusion","nested_global","nested_class","natural_prior_fusion")
    probs={k:np.zeros((len(y),4)) for k in names}
    accepted={k:{goal:np.zeros(len(y),dtype=int) for goal in (.90,.95)} for k in names}
    fold_reports=[]
    for held in sorted(set(groups)):
        outer_train=groups!=held;outer_test=~outer_train
        train_groups=sorted(set(groups[outer_train]))
        # Inner file-held-out predictions for training fold. Outer subject is never scored here.
        inner_m=np.zeros((len(y),4));inner_h=np.zeros((len(y),4));inner_n=np.zeros((len(y),4));count=np.zeros(len(y),int)
        for val in train_groups:
            inner_test=groups==val
            inner_train=outer_train & ~inner_test
            assert held not in groups[inner_train] and held not in groups[inner_test]
            inner_m[inner_test]=fit_prob(motion,y,inner_train,inner_test)
            inner_h[inner_test]=fit_prob(fusion,y,inner_train,inner_test)
            inner_n[inner_test]=fit_prob(fusion,y,inner_train,inner_test,balanced=False)
            count[inner_test]+=1
        assert (count[outer_train]==1).all() and (count[outer_test]==0).all()
        im,ih,iy=inner_m[outer_train],inner_h[outer_train],y[outer_train]
        wg=select_weights(im,ih,iy,"global")
        wc=select_weights(im,ih,iy,"class")
        tm=fit_prob(motion,y,outer_train,outer_test)
        th=fit_prob(fusion,y,outer_train,outer_test)
        tn=fit_prob(fusion,y,outer_train,outer_test,balanced=False)
        inner={"motion":im,"fusion":ih,"nested_global":blend(im,ih,wg),"nested_class":blend(im,ih,wc),"natural_prior_fusion":inner_n[outer_train]}
        outer={"motion":tm,"fusion":th,"nested_global":blend(tm,th,wg),"nested_class":blend(tm,th,wc),"natural_prior_fusion":tn}
        rep={"held_file":int(held),"windows":int(outer_test.sum()),
             "global_hr_weight":list(wg),"class_hr_weights":list(wc),
             "thresholds":{}}
        for name in names:
            probs[name][outer_test]=outer[name]
            rep["thresholds"][name]={}
            for goal in (.90,.95):
                q=threshold_for(iy,inner[name],goal)
                pred=accepted_target(outer[name],q if q is not None else np.inf)
                accepted[name][goal][outer_test]=pred
                rep["thresholds"][name][str(goal)]=q
        fold_reports.append(rep)
    return {"forced":{name:forced_metrics(y,probs[name]) for name in names},
            "selective":{name:{str(goal):selective_metrics(y,pred) for goal,pred in accepted[name].items()} for name in names},
            "folds":fold_reports}


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument("directory",type=pathlib.Path)
    a=p.parse_args();rows=[]
    for s in range(101,110):
        file=a.directory/f"subject{s}.csv.zip"
        assert sha256(file)==PINS[s],f"Pinned file mismatch: {file.name}"
        data,stats,_=collect(file,s);rows.extend(data)
        print(f"validated file {s}, matched={len(data)}",flush=True)
    assert len(rows)==768
    print(json.dumps(evaluate(rows),indent=2,allow_nan=False))

if __name__=="__main__":
    main()

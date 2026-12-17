"""Research-only local IMU transition evidence for already detected sets.

RecoFit reused development cohort. Learn start/end edge likelihoods on known
training annotations, then adjust guarded proposals using measured context only.
No new exercise names, no gap bridging, no production model or native MG claim.
"""
import argparse
import json
from collections import defaultdict
from pathlib import Path

import numpy as np
from sklearn.ensemble import RandomForestClassifier
from tools import research_activity_recofit_window_v336 as base
from tools import research_activity_recofit_whole_sets as whole
from tools import research_activity_recofit_two_stage as two
from tools import research_activity_recofit_boundary_rescue as boundary
from tools import research_activity_recofit_seeded_v342 as seeded
from tools import research_activity_recofit_count_evidence as count
from tools import research_activity_count_crossfit as cross

CONTEXT = 3
MAX_SHIFT = 12.
TRAIN_RADIUS = 15.
CAP = 96
POLICIES = {"local-0.50":(.50,.10,.015), "local-0.65":(.65,.10,.015)}


def edge_matrix(run):
    """A boundary is between adjacent measured 1s cells, with 3s each side."""
    starts, times, x = map(np.asarray, (run["starts"], run["times"], run["x"]))
    raw = np.asarray(run["rows"],float)
    if (raw.shape != (len(times),6) or x.shape != (len(starts),96)
        or not np.isfinite(x).all() or not np.isfinite(raw).all()
        or not np.isfinite(times).all() or np.any(np.diff(starts)!=50)
        or np.any((np.diff(times)<.014999)|(np.diff(times)>.025001))):
        raise ValueError("invalid contiguous measured run")
    ix=np.arange(CONTEXT,len(starts)-CONTEXT+1,dtype=int)
    if not len(ix):return np.empty(0),np.empty((0,324),np.float32)
    cut=starts[ix]+75
    if np.any(cut-150<0) or np.any(cut+150>len(raw)):
        raise ValueError("context outside measured run")
    prefix=np.vstack((np.zeros((1,96)),np.cumsum(x,axis=0)))
    before=(prefix[ix]-prefix[ix-CONTEXT])/CONTEXT
    after=(prefix[ix+CONTEXT]-prefix[ix])/CONTEXT
    # Sharp raw transition features: independently measured 3s on each side,
    # downsample to 10 Hz, preserve both sensor families.
    def stats(block):
        z=block.reshape(len(block),30,5,6).mean(axis=2)
        z[:,:,3:]/=100.
        return np.column_stack((z.mean(axis=1),z.std(axis=1),
                                np.sqrt(np.mean(np.diff(z,axis=1)**2,axis=1))))
    # Bounded batches avoid a full-run context tensor.
    extra=[]
    for start in range(0,len(cut),256):
        c=cut[start:start+256]
        left=stats(raw[c[:,None]+np.arange(-150,0)[None,:]])
        right=stats(raw[c[:,None]+np.arange(0,150)[None,:]])
        extra.append(np.column_stack((left,right)))
    features=np.column_stack((before,after,after-before,np.concatenate(extra))).astype(np.float32)
    return times[cut],features


def edge_labels(times, truth_edges):
    """Unknown/outside the training neighborhood is not a negative."""
    if not len(truth_edges):return np.full(len(times),-1,dtype=np.int8)
    dist=np.min(np.abs(times[:,None]-np.asarray(truth_edges)[None,:]),axis=1)
    y=np.full(len(times),-1,dtype=np.int8)
    y[dist<=TRAIN_RADIUS]=0
    y[dist<=1.0]=1
    return y


def training_edges(train,targets):
    if any(s["split"]!="train" for s in train):raise ValueError("edge fit split")
    buckets=defaultdict(list)
    for s in train:
        for run in s["runs"]:
            times,x=edge_matrix(run)
            if not len(times):continue
            # Every positive edge must lie in this measured run. All boundaries
            # of the same class contribute, so an adjacent set cannot create
            # a second contradictory label for the same training edge.
            lo,hi=run["times"][0],run["times"][-1]+.02
            for label in targets:
                ann=[a for a in s["annotations"] if a["label"]==label
                     and lo<=a["start"] and a["end"]<=hi]
                for kind in ("start","end"):
                    y=edge_labels(times,[a[kind] for a in ann])
                    for value in (0,1):
                        xx=x[y==value]
                        if len(xx):buckets[(kind,s["person"],label,value)].append(xx)
    return buckets


def fit(train,targets):
    buckets=training_edges(train,targets)
    models={};audit={}
    for kind in ("start","end"):
        rs=[];ys=[];labels=[];weights=[];people=set()
        rng=np.random.default_rng(412)
        for (k,person,label,value),blocks in sorted(buckets.items()):
            if k!=kind:continue
            xx=np.concatenate(blocks)
            if len(xx)>CAP:xx=xx[np.sort(rng.choice(len(xx),CAP,replace=False))]
            rs.append(xx);labels.extend([label]*len(xx));ys.extend([value]*len(xx))
            weights.extend([1/len(xx)]*len(xx));people.add(person)
        if set(ys)!={0,1} or len(people)<3:raise ValueError("edge training support")
        x=boundary.encoded(np.concatenate(rs),labels,targets)
        y=np.asarray(ys);w=np.asarray(weights)
        model=RandomForestClassifier(n_estimators=80,max_depth=14,min_samples_leaf=4,
                    max_features="sqrt",random_state=412,n_jobs=2)
        model.fit(x,y,sample_weight=w)
        models[kind]=model
        audit[kind]={"people":len(people),"examples":len(y),"positive":int(y.sum()),
                     "labels":len(set(labels))}
    return models,audit


def choose_edge(times,prob,original,lower,upper,policy):
    if len(times)!=len(prob) or not np.isfinite(prob).all() or np.any((prob<0)|(prob>1)):
        raise ValueError("invalid boundary probabilities")
    if not len(times):return original
    floor,gain,penalty=policy
    distance=np.abs(times-original)
    near=int(np.argmin(distance))
    # Missing full local context at the original edge is not extrapolated.
    if distance[near]>.05:return original
    eligible=(distance<=MAX_SHIFT)&(times>=lower)&(times<=upper)
    score=prob-penalty*distance
    keep=np.flatnonzero(eligible&(prob>=floor)&(score>=prob[near]+gain))
    if not len(keep):return original
    i=max(keep,key=lambda j:(score[j],-distance[j],-j))
    return float(times[i])


def refine(sessions,guarded,models,targets,policy):
    if len(sessions)!=len(guarded):raise ValueError("session count mismatch")
    out=[]
    for s,ss in zip(sessions,guarded):
        if s["person"]!=ss["person"]:raise ValueError("session mismatch")
        pred=sorted(ss["pred"],key=lambda p:p["start"])
        cached={};result=[]
        for i,p in enumerate(pred):
            # Originating run is part of measured inference evidence, not truth.
            rk=(p["runStart"],p["runEnd"])
            if rk not in cached:
                runs=[r for r in s["runs"] if len(r["times"])
                    and abs(r["times"][0]-rk[0])<1e-6 and abs(r["times"][-1]+.02-rk[1])<1e-6]
                if len(runs)!=1:raise ValueError("missing measured run")
                r=runs[0];times,x=edge_matrix(r);cached[rk]=(r,times,x)
            r,times,x=cached[rk]
            # Restrict model work to the bounded context of this predicted set.
            near=(times>=p["start"]-MAX_SHIFT)&(times<=p["end"]+MAX_SHIFT)
            t=times[near];xx=x[near]
            lower=result[-1]["end"] if result else -np.inf
            upper=pred[i+1]["start"] if i+1<len(pred) else np.inf
            if not len(t):result.append(dict(p));continue
            encoded=boundary.encoded(xx,[p["label"]]*len(xx),targets)
            startprob=models["start"].predict_proba(encoded)[:,1]
            endprob=models["end"].predict_proba(encoded)[:,1]
            start=choose_edge(t,startprob,p["start"],lower,min(p["end"]-6,upper),policy)
            end=choose_edge(t,endprob,p["end"],max(start+6,lower),upper,policy)
            if start==p["start"] and end==p["end"]:
                result.append(dict(p));continue
            # Keep at least half of the original measured interval as anchor.
            if max(0.,min(end,p["end"])-max(start,p["start"]))<.5*(p["end"]-p["start"]):
                result.append(dict(p));continue
            result.append(boundary.correction(r["rows"],r["times"],p,
                              np.asarray([start-p["start"],end-p["end"]]),1.,lower,upper))
        # Annotation joins occur strictly after geometry inference.
        out.append(seeded.annotate(s,result,targets))
    return out


def paired_boundary(reference,candidate):
    def rows(ss):
        out={}
        for i,s in enumerate(ss):
            for p in s["pred"]:
                t=p["truth"]
                if p["scored"] and t and t["label"]==p["label"]:
                    key=(i,s["person"],t["start"],t["end"],t["label"])
                    if key in out:raise ValueError("duplicate matched truth")
                    out[key]=(abs(p["start"]-t["start"]),abs(p["end"]-t["end"]))
        return out
    a,b=rows(reference),rows(candidate)
    common=sorted(a.keys()&b.keys())
    def mean(z):
        if not common:return {"start":None,"end":None}
        x=np.asarray([z[k] for k in common])
        return {"start":float(x[:,0].mean()),"end":float(x[:,1].mean())}
    return {"referenceMatched":len(a),"candidateMatched":len(b),"commonMatched":len(common),
            "reference":mean(a),"candidate":mean(b)}


def qualifies(a,b):
    if not cross.name_safe(a["names"],b["names"]):return False
    q=b["pairedBoundary"]
    if q["commonMatched"]!=q["referenceMatched"] or not q["commonMatched"]:return False
    if any(q["candidate"][k]>q["reference"][k] for k in ("start","end")):return False
    if sum(q["candidate"].values())>=sum(q["reference"].values()):return False
    x,y=a["qualifiedCounts"],b["qualifiedCounts"]
    return (y["withinOne"]>=x["withinOne"] and y["exact"]>=x["exact"]
            and all(y[k]<=x[k] for k in ("wrongRoute","outsideOne","unscored")))


def evaluate(source,metadata):
    visits=base.source_visits(source,metadata);targets=base.supported(visits)
    train=[base.prepare(s,targets) for s in visits if s["split"]=="train"]
    cal=[base.prepare(s,targets) for s in visits if s["split"]=="cal"]
    bank=whole.durations(train,targets)
    quality,naming,census=two.fit(train,targets,bank)
    if (len(targets),bank,census["trainingProposals"])!=(29,[28,38,48,64,80],21662):
        raise ValueError("baseline training census")
    reg,_=boundary.fit_boundary(train,targets,bank)
    models,audit=fit(train,targets)
    policies,medians,_=count.fit(count.describe(count.oracle(train,targets,"train")))
    def candidates(sessions):
        evidence=two.infer(sessions,(quality,naming),bank)
        guarded=boundary.add_rescues(evidence,targets,{})
        out={"guarded":guarded,"global-half":boundary.refine(evidence,guarded,reg,targets,bank,.5)}
        for key,policy in POLICIES.items():
            out[key]=refine(sessions,guarded,models,targets,policy)
        return out
    cal_sets=candidates(cal)
    cal_rows={k:cross.describe(v,"cal") for k,v in cal_sets.items()}
    gates={k:count.calibrate(v,policies,medians)[0] for k,v in cal_rows.items()}
    def report(sessions,sets,rows):
        out={}
        for k,v in sets.items():
            out[k]={"names":base.metrics(v,targets),
                    "pairedBoundary":paired_boundary(sets["guarded"],v),
                    "rawCounts":count.score(rows[k],policies,medians),
                    "qualifiedCounts":count.score(rows[k],gates[k],medians),
                    "sameIntervalDiagnostic":cross.paired_diagnostic(sessions,v,policies,medians)}
        return out
    calibration=report(cal,cal_sets,cal_rows)
    b=calibration["guarded"]["names"]
    if (b["truthSets"],b["correctNames"],b["wrongOrUnmatchedNames"])!=(152,56,15):
        raise ValueError("guarded calibration mismatch")
    good=[k for k,v in calibration.items() if k!="guarded" and qualifies(calibration["guarded"],v)]
    selected=min(good,key=lambda k:(sum(calibration[k]["pairedBoundary"]["candidate"].values()),
               -calibration[k]["qualifiedCounts"]["withinOne"],k)) if good else "guarded"
    dev=[base.prepare(s,targets) for s in visits if s["split"]=="test"]
    dev_sets=candidates(dev)
    development=report(dev,dev_sets,{k:cross.describe(v,"test") for k,v in dev_sets.items()})
    b=development["guarded"]["names"]
    if (b["truthSets"],b["correctNames"],b["wrongOrUnmatchedNames"])!=(130,50,9):
        raise ValueError("guarded development mismatch")
    return {"scope":"RecoFit reused development; local boundary evidence only, no independent MG test",
            "productionEligible":False,"sourceSha256":base.SOURCE_SHA,"edgeTraining":audit,
            "qualifiedCountPolicies":gates,"selectedFromCalibration":selected,
            "calibration":calibration,"development":development}


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("source",type=Path);p.add_argument("metadata",type=Path)
    a=p.parse_args()
    print(json.dumps(evaluate(a.source,a.metadata),indent=2,allow_nan=False))

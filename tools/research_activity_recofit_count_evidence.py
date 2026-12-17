"""Count evidence: oracle-boundary vs blind inferred-interval replay.

Original Microsoft RecoFit, CDLA-Permissive-2.0, Morris et al., CHI 2014.
Prior development participants reused. No anatomical rep event timestamps,
fresh independent test, native MG evidence or production integration.
"""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import numpy as np
from scipy.signal import correlate, find_peaks
from tools import research_activity_recofit_window_v336 as base
from tools import research_activity_recofit_whole_sets as whole
from tools import research_activity_recofit_two_stage as two
from tools import research_activity_recofit_boundary_rescue as boundary
from tools import research_activity_recofit_fragment_cycles as fragment
from tools import research_activity_cycles_workout_v354 as old_cycles
from tools import research_activity_validation_v360 as old_validation


def peaks(signal):
    """Repeated signal peaks, not independently labelled rep completions."""
    s=np.asarray(signal,dtype=float)
    if s.ndim!=1 or len(s)<50 or not np.isfinite(s).all():return None
    # Endpoint holding, no reflected artificial cycles.
    s=np.convolve(np.pad(s,(1,1),mode="edge"),np.ones(3)/3,mode="valid")
    span=float(np.quantile(s,.9)-np.quantile(s,.1))
    if span<=1e-9:return None
    z=s-s.mean();energy=float(z@z)
    if energy<=1e-12:return None
    high=min(80,len(s)//3)
    if high<=9:return None
    ac=correlate(z,z,mode="full",method="fft")[len(z)-1:]/energy
    candidates=find_peaks(ac[7:high+2],height=.35)[0]+7
    candidates=[int(k) for k in candidates if 8<=k<=high]
    if not candidates:return None
    strongest=max(ac[k] for k in candidates)
    lag=min(k for k in candidates if ac[k]>=.9*strongest)
    ix=find_peaks(s,distance=max(4,int(.65*lag)),prominence=.40*span)[0]
    if len(ix)<3:return None
    spacing=np.diff(ix)
    if np.any((spacing<.6*lag)|(spacing>1.5*lag)):return None
    if np.median(np.abs(spacing-lag))/lag>.25:return None
    return {"peaks":ix,"lag":lag}


def agree(a,b):
    if a is None or b is None:return None
    if abs(a["lag"]-b["lag"])>.25*max(a["lag"],b["lag"]):return None
    x,y=a["peaks"],b["peaks"]
    if len(x)!=len(y) or len(x)<3:return None
    # One-to-one chronological correspondence, constant phase shift is
    # allowed but cannot disguise extra cycles or irregular timing.
    delta=x-y
    if abs(np.median(delta))>.5*max(a["lag"],b["lag"]):return None
    if np.max(np.abs(delta-np.median(delta)))>.25*max(a["lag"],b["lag"]):return None
    # Reject accumulating phase drift even when individual residuals
    # fit the broader phase-jitter band. Constant offset is still allowed.
    if np.ptp(delta)>.35*min(a["lag"],b["lag"]):return None
    return int(len(x))


def bank(raw):
    if raw is None:return {}
    a=np.asarray(raw,dtype=float)
    if a.ndim!=2 or a.shape[1]!=6 or not 250<=len(a)<=15000 or not np.isfinite(a).all():return {}
    out={f"legacy:{i}":int(v) for i,v in enumerate(base.count_candidates(a)) if v is not None}
    out.update({f"v354:{k}":int(v["count"]) for k,v in old_cycles.cycle_candidates(a).items()})
    z=a[:len(a)//5*5].reshape(-1,5,6).mean(axis=1)
    events={}
    for key,v in (("accel",z[:,:3]),("gyro",z[:,3:])):
        v=v-np.median(v,axis=0)
        if np.linalg.norm(v)<=1e-9:continue
        axis=np.linalg.svd(v,full_matrices=False)[2][0]
        axis=axis*(1 if axis[np.argmax(np.abs(axis))]>=0 else -1)
        for sign in (1,-1):
            name=f"{key}:{sign}"
            q=peaks(sign*(v@axis))
            if q is not None:events[name]=q;out["peak:"+name]=int(len(q["peaks"]))
    for akey,av in events.items():
        for gkey,gv in events.items():
            if not akey.startswith("accel") or not gkey.startswith("gyro"):continue
            q=agree(av,gv)
            if q is not None:out["agree:"+akey+":"+gkey]=q
    return out


def oracle(sessions,targets,split):
    """All eligible annotation counts, including missing measured coverage."""
    out=[]
    for s in sessions:
        if s["split"]!=split:raise ValueError("oracle split")
        for t in s["annotations"]:
            if t["label"] not in targets or not isinstance(t["reps"],int) or t["reps"]<3:continue
            raw=None
            for r in s["runs"]:
                ts=r["times"]
                if len(ts) and ts[0]<=t["start"]+.025 and ts[-1]+.02>=t["end"]-.025:
                    i,j=np.searchsorted(ts,[t["start"],t["end"]])
                    raw=r["rows"][i:j];break
            out.append({"person":s["person"],"split":split,"label":t["label"],"truthLabel":t["label"],
                        "reps":t["reps"],"scored":True,"completeTruth":raw is not None,"raw":raw})
    return out


def describe(rows):
    return [{**r,"estimates":bank(r["raw"])} for r in rows]


def fit(rows):
    if any(r["split"]!="train" for r in rows):raise ValueError("fit split")
    groups=defaultdict(list)
    for r in rows:
        if r["completeTruth"] and isinstance(r["reps"],int) and r["reps"]>=3:groups[r["label"]].append(r)
    policies={};medians={};support={}
    for label,rs in groups.items():
        people={r["person"] for r in rs}
        if len(people)<3:continue
        median=int(np.floor(np.median([r["reps"] for r in rs])+.5));medians[label]=median
        keys=sorted(set().union(*(r["estimates"].keys() for r in rs)))
        best=None
        for k in keys:
            if len({r["person"] for r in rs if k in r["estimates"]})<3:continue
            loss=np.mean([np.mean([abs(r["estimates"][k]-r["reps"]) if k in r["estimates"] else 5
                                  for r in rs if r["person"]==p]) for p in sorted(people)])
            rank=(float(loss),k)
            if best is None or rank<best:best=rank
        if best:
            policies[label]=best[1]
            support[label]={"sets":len(rs),"people":len(people),"loss":best[0],
                            "median":median,"nonmedianTruth":sum(r["reps"]!=median for r in rs)}
    return policies,medians,support


def valid_route(r):
    return (r["scored"] and r["truthLabel"]==r["label"] and r["completeTruth"]
            and isinstance(r["reps"],int) and r["reps"]>=3)


def score(rows,policies,medians):
    m=Counter({k:0 for k in ("inputIntervals","correctCompleteCountable","predictions","correctRoute",
                 "exact","withinOne","outsideOne","wrongRoute","unscored",
                 "medianExactSameIntervals","medianWithinOneSameIntervals",
                 "nonmedianTruthSameIntervals","nonmedianExact","nonmedianWithinOne",
                 "absoluteError","medianAbsoluteErrorSameIntervals")})
    people=set()
    for r in rows:
        m["inputIntervals"]+=1
        ok=valid_route(r)
        m["correctCompleteCountable"]+=ok
        k=policies.get(r["label"])
        if k is None or k not in r["estimates"]:continue
        n=r["estimates"][k];m["predictions"]+=1
        if not r["scored"]:m["unscored"]+=1;continue
        if not ok:m["wrongRoute"]+=1;continue
        m["correctRoute"]+=1;people.add(r["person"])
        error=abs(n-r["reps"]);median=medians[r["label"]];me=abs(median-r["reps"])
        m["exact"]+=error==0;m["withinOne"]+=error<=1;m["outsideOne"]+=error>1
        m["absoluteError"]+=error;m["medianAbsoluteErrorSameIntervals"]+=me
        m["medianExactSameIntervals"]+=me==0;m["medianWithinOneSameIntervals"]+=me<=1
        if r["reps"]!=median:
            m["nonmedianTruthSameIntervals"]+=1;m["nonmedianExact"]+=error==0;m["nonmedianWithinOne"]+=error<=1
    return {**dict(m),"people":len(people)}


def qualifies(q):
    # Count only when the motion-based method demonstrates value beyond a
    # typical-repetition prior on the very same intervals. Never emit median.
    return (q["withinOne"]>=3 and q["people"]>=2
            and not any(q[k] for k in ("wrongRoute","outsideOne","unscored"))
            and q["nonmedianExact"]>=1 and q["exact"]>=q["medianExactSameIntervals"]
            and q["withinOne"]>=q["medianWithinOneSameIntervals"]
            and q["absoluteError"]<q["medianAbsoluteErrorSameIntervals"])


def calibrate(rows,policies,medians):
    if any(r["split"]!="cal" for r in rows):raise ValueError("calibration split")
    gates={};audit={}
    for l,k in policies.items():
        q=score([r for r in rows if r["label"]==l],{l:k},medians)
        audit[l]=q
        if qualifies(q):gates[l]=k
    return gates,audit


def inferred(evidence,targets,split):
    rows=boundary.add_rescues(evidence,targets,{})
    counts=fragment.cycle_rows(rows,{},split)
    return rows,describe(counts)


def evaluate(source,metadata):
    visits=base.source_visits(source,metadata);targets=base.supported(visits)
    train=[base.prepare(s,targets) for s in visits if s["split"]=="train"]
    cal=[base.prepare(s,targets) for s in visits if s["split"]=="cal"]
    bank_seconds=whole.durations(train,targets)
    quality,naming,training=two.fit(train,targets,bank_seconds)
    if (len(targets),training["trainingProposals"])!=(29,21662):raise ValueError("baseline training census")
    train_rows=describe(oracle(train,targets,"train"))
    policies,medians,support=fit(train_rows)
    cal_oracle=describe(oracle(cal,targets,"cal"))
    cal_sets,cal_inferred=inferred(two.infer(cal,(quality,naming),bank_seconds),targets,"cal")
    baseline=base.metrics(cal_sets,targets)
    if (baseline["truthSets"],baseline["correctNames"],baseline["wrongOrUnmatchedNames"])!=(152,56,15):raise ValueError("guarded calibration mismatch")
    gates,audit=calibrate(cal_inferred,policies,medians)
    # Oracle-qualified policy is diagnostic only, never used for inference.
    oracle_gates,oracle_audit=calibrate(cal_oracle,policies,medians)
    def report(o,i):
        return {"annotatedEligibleSets":len(o),
                "oracleAllTrainingPolicies":score(o,policies,medians),
                "inferredAllTrainingPolicies":score(i,policies,medians),
                "oracleDiagnosticGates":score(o,oracle_gates,medians),
                "inferredQualifiedGates":score(i,gates,medians)}
    calibration=report(cal_oracle,cal_inferred)
    # All candidate policies and gates frozen before development features.
    dev=[base.prepare(s,targets) for s in visits if s["split"]=="test"]
    dev_o=describe(oracle(dev,targets,"test"))
    dev_sets,dev_i=inferred(two.infer(dev,(quality,naming),bank_seconds),targets,"test")
    baseline=base.metrics(dev_sets,targets)
    if (baseline["truthSets"],baseline["correctNames"],baseline["wrongOrUnmatchedNames"])!=(130,50,9):raise ValueError("guarded development mismatch")
    return {"scope":"Original RecoFit reused development; oracle diagnostic only, no native MG or new independent test",
            "productionEligible":False,"sourceSha256":base.SOURCE_SHA,"matchedGuardedBaseline":True,
            "trainingEligibleSets":len(train_rows),"trainingSupport":support,
            "trainingPolicies":policies,"inferredQualifiedPolicies":gates,
            "oracleDiagnosticPolicies":oracle_gates,"inferredCalibrationAudit":audit,"oracleCalibrationAudit":oracle_audit,
            "calibration":calibration,"development":report(dev_o,dev_i)}


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("source",type=Path);p.add_argument("metadata",type=Path)
    a=p.parse_args()
    print(json.dumps(evaluate(a.source,a.metadata),indent=2,allow_nan=False))

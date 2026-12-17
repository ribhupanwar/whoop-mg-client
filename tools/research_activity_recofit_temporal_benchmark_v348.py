"""V346-V348: comparative RecoFit temporal repair benchmark.
Reused development cohort only. Policy selected exclusively on calibration.
"""
import argparse
import json
import numpy as np
from pathlib import Path
from sklearn.ensemble import RandomForestClassifier
from tools import research_activity_recofit_window_v336 as base
from tools import research_activity_recofit_seeded_v342 as seeded
from tools import research_activity_recofit_temporal_v344 as temporal
from tools import research_activity_recofit_temporal_segments_v345 as decoder

from tools import research_activity_validation_v360 as cycle_validation

def prepare_evidence(sessions,model,targets):
    base.infer(sessions,model,"combined")
    for s in sessions:
        for r in s["runs"]:
            r["baselineEvidence"]={k:v for k,v in r.items() if k!="baselineEvidence"}
    temporal.infer_repaired(sessions,model,targets)

def baseline(sessions,targets,gates,minimum,policies):
    result=[]
    for s in sessions:
        copy=dict(s,runs=[r["baselineEvidence"] for r in s["runs"]])
        result.extend(seeded.collect([copy],targets,gates,minimum,policies))
    return result

def count_training_rows(sessions,targets):
    rows=[]
    for s in sessions:
        if s["split"]!="train":
            raise ValueError("training split required")
        for t in s["annotations"]:
            n=t["reps"]
            if t["label"] not in targets or not isinstance(n,int) or n<3:
                continue
            for r in s["runs"]:
                ts=r["times"]
                if len(ts) and ts[0]<=t["start"]+.025 and ts[-1]+.02>=t["end"]-.025:
                    a,b=np.searchsorted(ts,[t["start"],t["end"]])
                    rows.append({"split":"train","person":s["person"],"label":t["label"],"reps":n,"raw":r["rows"][a:b]})
                    break
    return rows

def count_prediction_rows(scored,sessions,split):
    if len(scored)!=len(sessions):
        raise ValueError("session alignment")
    result=[]
    for s,original in zip(scored,sessions):
        if original["split"]!=split or s["person"]!=original["person"]:
            raise ValueError("session identity mismatch")
        for p in s["pred"]:
            t=p["truth"]
            result.append({"split":split,"person":s["person"],"label":p["label"],
                "raw":p["raw"],"scored":p["scored"],"completeTruth":p["completeTruth"],
                "truthLabel":t["label"] if t else None,"reps":t["reps"] if t else None})
    return result

def evaluate(source,metadata):
    visits=base.source_visits(source,metadata)
    targets=base.supported(visits)
    train=[base.prepare(s,targets) for s in visits if s["split"]=="train"]
    cal=[base.prepare(s,targets) for s in visits if s["split"]=="cal"]
    x,y,w=base.training(train,targets)
    counters=base.fit_counts(train,targets)
    model=RandomForestClassifier(n_estimators=96,max_depth=18,min_samples_leaf=4,max_features="sqrt",n_jobs=2,random_state=331)
    model.fit(x,y,sample_weight=w)
    base.infer(cal,model,"combined")
    gates=base.calibrate(cal,targets)
    minimum=max((base.metrics(base.collected(cal,targets,gates,m),targets)["jointNameF1"],
                 -base.metrics(base.collected(cal,targets,gates,m),targets)["backgroundFalseNames"],
                 -base.metrics(base.collected(cal,targets,gates,m),targets)["wrongOrUnmatchedNames"],m) for m in (2,3,4))[3]
    original=base.collected(cal,targets,gates,minimum)
    q=base.metrics(original,targets)
    if (len(targets),len(y),minimum,q["truthSets"],q["correctNames"],q["wrongOrUnmatchedNames"])!=(29,60263,4,152,12,45):
        raise ValueError("V336 baseline mismatch")
    policies={k:v["policy"] for k,v in seeded.fit(cal,targets,gates,minimum).items()}
    prepare_evidence(cal,model,targets)
    b=baseline(cal,targets,gates,minimum,policies)
    c=decoder.collect(cal,targets,gates,minimum,policies)
    bg=base.calibrate_counts(b,counters)
    cg=base.calibrate_counts(c,counters)
    calibration={"baseline":seeded.score(b,targets,bg),"temporal":seeded.score(c,targets,cg)}
    eligible=seeded.select(calibration["baseline"],calibration["temporal"])
    test=[base.prepare(s,targets) for s in visits if s["split"]=="test"]
    prepare_evidence(test,model,targets)
    tb=baseline(test,targets,gates,minimum,policies)
    tc=decoder.collect(test,targets,gates,minimum,policies)
    test_scores={"baseline":seeded.score(tb,targets,bg),"temporal":seeded.score(tc,targets,cg)}
    # Compare the new counter on the calibration-selected naming arm only.
    # Training uses annotated intervals; calibration and evaluation use inferred sets.
    chosen_cal,chosen_test=(c,tc) if eligible else (b,tb)
    cycle_counts=cycle_validation.evaluate(count_training_rows(train,targets),
        count_prediction_rows(chosen_cal,cal,"cal"),count_prediction_rows(chosen_test,test,"test"))
    cycle_counts["eligibleTruth"]={"cal":sum(isinstance(t["reps"],int) and t["reps"]>=3 for z in chosen_cal for t in z["truth"]),
        "test":sum(isinstance(t["reps"],int) and t["reps"]>=3 for z in chosen_test for t in z["truth"])}
    return {"scope":"reused development cohort; not independent MG validation","productionEligible":False,
            "selectedFromCalibration":"temporal" if eligible else "baseline","policies":policies,
            "calibration":calibration,"test":test_scores,"cycleCounter":cycle_counts,
            "repairCensus":{"cal":temporal.repair_census(cal),"test":temporal.repair_census(test)}}

if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("source",type=Path)
    p.add_argument("metadata",type=Path)
    a=p.parse_args()
    print(json.dumps(evaluate(a.source,a.metadata),indent=2,allow_nan=False))

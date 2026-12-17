"""Center-supervised natural session recognition, a paired V336/V342 diagnostic.

Research only. Microsoft RecoFit (CDLA-Permissive-2.0), Morris et al., CHI 2014.
Same reused development cohort as V336; no new independent-test claim.
The MM-Fit centre-label observation is a hypothesis, not imported weights.
"""
import argparse
from collections import Counter
import json
from pathlib import Path
import numpy as np
from sklearn.ensemble import RandomForestClassifier
from tools import research_activity_recofit_window_v336 as base
from tools import research_activity_recofit_seeded_v342 as seeded

# Frozen aggregate references from completed CI, not new predictions.
V336_CAL={"truthSets":152,"correctNames":12,"wrongOrUnmatchedNames":45,
          "scoredPredictions":57,"unscoredPredictions":1,"backgroundFalseNames":0,
          "otherExerciseFalseNames":0,"jointNameF1":24/209,
          "exactCounts":0,"withinOneCounts":0,"wrongCounts":0}
V342_CAL={"truthSets":152,"correctNames":19,"wrongOrUnmatchedNames":28,
          "scoredPredictions":47,"unscoredPredictions":1,"backgroundFalseNames":0,
          "otherExerciseFalseNames":0,"jointNameF1":38/199,
          "exactCounts":0,"withinOneCounts":0,"wrongCounts":0}
V336_DEV={"truthSets":130,"correctNames":11,"wrongOrUnmatchedNames":37,
          "scoredPredictions":48,"jointNameF1":22/178,"exactCounts":0,"withinOneCounts":0}
V342_DEV={"truthSets":130,"correctNames":12,"wrongOrUnmatchedNames":40,
          "scoredPredictions":52,"jointNameF1":24/182,"exactCounts":0,"withinOneCounts":0}


def center_labels(starts,times,ann,targets):
    """Only the observed one-second decision cell supplies a label.

    Surrounding measured samples may include a transition. Unlike the prior
    pure-window target, supervision is aligned to the cell actually decoded.
    Unannotated time and source markers remain unlabelled. Do not invent rest.
    """
    y=np.full(len(starts),None,dtype=object)
    if not len(starts):return y
    lo=times[starts+base.WINDOW//2-base.STRIDE//2]
    hi=times[starts+base.WINDOW//2+base.STRIDE//2-1]+.02
    for a in ann:
        label=base.label_of(a["label"],targets)
        if label is not None:
            y[(lo>=a["start"]-.001)&(hi<=a["end"]+.001)]=label
    return y


def center_training(sessions,targets):
    if any(s["split"]!="train" for s in sessions):raise ValueError("center fit split")
    # Do not modify base pure labels or calibration truth.
    ss=[{**s,"runs":[{**r,"y":center_labels(r["starts"],r["times"],s["annotations"],targets)}
                    for r in s["runs"]]} for s in sessions]
    x,y,w=base.training(ss,targets)
    return x,y,w


def acceptable(reference,candidate):
    return seeded.select(reference,candidate)


def no_fragment_count(ss,targets):
    """Separate near-correct geometry from actual incorrect exercise names.

    A fragment may overlap a true same-name interval without reaching .5 IoU.
    Count it as an unmatched prediction in primary metrics; never convert it
    to a correct name or a repetition-count qualification here.
    """
    z=Counter({"unmatchedSameLabelOverlap":0,"unmatchedOtherLabelOverlap":0,
               "unmatchedNoTargetOverlap":0,"wrongMatchedLabel":0})
    for s in ss:
        for p in s["pred"]:
            if not p["scored"]:continue
            t=p["truth"]
            if t:
                z["wrongMatchedLabel"]+=t["label"]!=p["label"]
                continue
            overlapping=[a for a in s["truth"] if base.intersect(p,a)>0]
            if any(a["label"]==p["label"] for a in overlapping):
                z["unmatchedSameLabelOverlap"]+=1
            elif overlapping:z["unmatchedOtherLabelOverlap"]+=1
            else:z["unmatchedNoTargetOverlap"]+=1
    return dict(z)


def score(ss,targets,gates):
    q=seeded.score(ss,targets,gates)
    q["fragmentAudit"]=no_fragment_count(ss,targets)
    return q


def decode_calibration(ss,targets,counters):
    gates=base.calibrate(ss,targets)
    choices=[]
    for minimum in (2,3,4):
        c=base.collected(ss,targets,gates,minimum)
        q=base.metrics(c,targets)
        choices.append((q["jointNameF1"],-q["backgroundFalseNames"],
                        -q["wrongOrUnmatchedNames"],minimum))
    minimum=max(choices)[3]
    pure=base.collected(ss,targets,gates,minimum)
    cg=base.calibrate_counts(pure,counters)
    choices=seeded.fit(ss,targets,gates,minimum)
    policies={k:v["policy"] for k,v in choices.items()}
    grown=seeded.collect(ss,targets,gates,minimum,policies)
    gg=base.calibrate_counts(grown,counters)
    a,b=score(pure,targets,cg),score(grown,targets,gg)
    selected="center-seeded" if acceptable(a,b) else "center"
    return {"gates":gates,"minimum":minimum,"policies":policies,"classEvidence":choices,
            "countGates":{"center":cg,"center-seeded":gg},
            "calibration":{"center":a,"center-seeded":b},"selected":selected}


def evaluate(file,metadata):
    visits=base.source_visits(file,metadata)
    targets=base.supported(visits)
    groups={k:[base.prepare(s,targets) for s in visits if s["split"]==k] for k in ("train","cal")}
    x,y,w=center_training(groups["train"],targets)
    prior_pure=sum(int((r["y"]!=None).sum()) for s in groups["train"] for r in s["runs"])
    if (len(targets),prior_pure)!=(29,60263):
        raise ValueError("V336 cohort/feature census mismatch")
    model=RandomForestClassifier(n_estimators=96,max_depth=18,min_samples_leaf=4,
                max_features="sqrt",n_jobs=2,random_state=331)
    model.fit(x,y,sample_weight=w)
    counters=base.fit_counts(groups["train"],targets)
    base.infer(groups["cal"],model,"combined")
    spec=decode_calibration(groups["cal"],targets,counters)
    if any(v["truthSets"]!=152 for v in spec["calibration"].values()):
        raise ValueError("calibration truth census mismatch")
    # Compare against verified V342 calibration numbers before test.
    eligible=acceptable(V342_CAL,spec["calibration"][spec["selected"]])
    selected=spec["selected"] if eligible else "retain-v342-research-reference"
    # V336/V342 evaluation subjects are reused development, not fresh.
    groups["test"]=[base.prepare(s,targets) for s in visits if s["split"]=="test"]
    base.infer(groups["test"],model,"combined")
    g,minimum=spec["gates"],spec["minimum"]
    dev={"center":score(base.collected(groups["test"],targets,g,minimum),targets,spec["countGates"]["center"]),
         "center-seeded":score(seeded.collect(groups["test"],targets,g,minimum,spec["policies"]),targets,spec["countGates"]["center-seeded"])}
    if any(v["truthSets"]!=130 for v in dev.values()):
        raise ValueError("development truth census mismatch")
    return {"scope":"Original RecoFit, same V336/V342 development subjects; no native MG or production claim",
            "productionEligible":False,"sourceSha256":base.SOURCE_SHA,"excludedPreviousPeople":43,
            "pureTrainingWindows":prior_pure,"centerTrainingWindows":len(y),"centerTrainingLabels":dict(Counter(y.tolist())),
            "targetClasses":targets,"cohorts":{k:{"people":len({s["person"] for s in ss}),
             "visits":len(ss),"pairedSamples":sum(s["samples"]["paired"] for s in ss)} for k,ss in groups.items()},
            "referenceRuns":{"V336":49556301055,"V342":49557230623},
            "referenceCalibration":{"V336":V336_CAL,"V342":V342_CAL},
            "referenceDevelopment":{"V336":V336_DEV,"V342":V342_DEV},
            "selectionFrozenBeforeDevelopment":selected,
            "centerDecoder":spec,"development":dev}


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("source",type=Path);p.add_argument("metadata",type=Path)
    a=p.parse_args()
    print(json.dumps(evaluate(a.source,a.metadata),indent=2,allow_nan=False))

"""Whole-set failure attribution, research only; no policy fitting on evaluation labels."""
import argparse
import json
from collections import Counter, defaultdict
from pathlib import Path
import numpy as np

STAGES = ("no_geometry", "wrong_top_label", "quality_gate", "name_gate",
          "margin_gate", "background_gate", "suppression_or_matching", "correct")


def failure_stage(truth, evidence, correct, guard):
    """One exclusive failure stage per true set; gates evaluated in fixed order."""
    if correct:
        return "correct"
    a, b, label = truth["start"], truth["end"], truth["label"]
    if not np.isfinite([a,b]).all() or b <= a:
        raise ValueError("invalid truth")
    geometry = []
    for row in evidence:
        lo, hi = row["begin"], row["end"]
        overlap = np.maximum(0., np.minimum(hi,b)-np.maximum(lo,a))
        mask = overlap/(hi-lo+b-a-overlap) >= .5
        geometry.append((row,mask))
    if not any(mask.any() for _,mask in geometry):
        return "no_geometry"
    checks = (("wrong_top_label", lambda r:r["label"]==label),
              ("quality_gate",lambda r:r["quality"]>=guard[0]),
              ("name_gate",lambda r:r["conditional"]>=guard[1]),
              ("margin_gate",lambda r:r["margin"]>=guard[2]),
              ("background_gate",lambda r:r["background"]<=guard[3]))
    for stage, check in checks:
        geometry = [(r,m&check(r)) for r,m in geometry]
        if not any(m.any() for _,m in geometry):
            return stage
    return "suppression_or_matching"


def audit_session(truth, evidence, predictions, guard):
    matched = {id(p["truth"]) for p in predictions if p.get("truth") is not None
               and p["label"]==p["truth"]["label"]}
    result = defaultdict(Counter)
    for t in truth:
        result[t["label"]][failure_stage(t,evidence,id(t) in matched,guard)] += 1
    return result


def audit(sessions, models, bank, targets):
    from tools import research_activity_recofit_two_stage as two
    from tools import research_activity_recofit_whole_sets as whole
    from tools import research_activity_recofit_seeded_v342 as seeded
    from tools import research_activity_recofit_window_v336 as base
    from tools import research_activity_recofit_boundary_rescue as rescue
    quality,naming=models
    qi={k:i for i,k in enumerate(quality.classes_)}
    counts=defaultdict(Counter)
    for s in sessions:
        evidence=[]; candidates=[]
        for run in s["runs"]:
            p=whole.proposals(run,bank)
            if not len(p["begin"]):continue
            q=quality.predict_proba(p["features"])
            n=naming.predict_proba(p["features"])
            order=np.argsort(-n,axis=1)
            top=n[np.arange(len(n)),order[:,0]]
            margin=top-n[np.arange(len(n)),order[:,1]]
            v,bg=q[:,qi[two.VALID]],q[:,qi[base.BG]]
            labels=naming.classes_[order[:,0]]
            evidence.append(dict(begin=p["begin"],end=p["end"],label=labels,
                                 quality=v,conditional=top,margin=margin,background=bg))
            a,b,c,d=rescue.GUARD
            for i in np.flatnonzero((v>=a)&(top>=b)&(margin>=c)&(bg<=d)):
                candidates.append(dict(start=float(p["begin"][i]),end=float(p["end"][i]),
                    label=str(labels[i]),confidence=float(v[i]*top[i]),margin=float(margin[i]),
                    raw=run["rows"][p["lo"][i]:p["hi"][i]],
                    runStart=float(run["times"][0]),runEnd=float(run["times"][-1]+.02)))
        # Use the identical guarded nonoverlap selection and truth matcher.
        scored=seeded.annotate(s,whole.nms(candidates,0.,0.),targets)
        per=audit_session(scored["truth"],evidence,scored["pred"],rescue.GUARD)
        for label,c in per.items():counts[label].update(c)
    total=Counter()
    for c in counts.values():total.update(c)
    return {"truthSets":sum(total.values()),"stages":{k:total[k] for k in STAGES},
            "byExercise":{l:{k:c[k] for k in STAGES} for l,c in sorted(counts.items())}}


def evaluate(source, metadata):
    from tools import research_activity_recofit_window_v336 as base
    from tools import research_activity_recofit_whole_sets as whole
    from tools import research_activity_recofit_two_stage as two
    visits=base.source_visits(source,metadata);targets=base.supported(visits)
    train=[base.prepare(s,targets) for s in visits if s["split"]=="train"]
    bank=whole.durations(train,targets)
    quality,naming,training=two.fit(train,targets,bank)
    if (len(targets),bank,training["trainingProposals"])!=(29,[28,38,48,64,80],21662):
        raise ValueError("baseline training mismatch")
    result={}
    for split,expected in (("cal",(152,56)),("test",(130,50))):
        result[split]=audit([base.prepare(s,targets) for s in visits if s["split"]==split],
                            (quality,naming),bank,targets)
        r=result[split]
        if (r["truthSets"],r["stages"]["correct"])!=expected:
            raise ValueError("guarded baseline mismatch: "+split)
    return {"scope":"Repeated RecoFit development cohort; attribution only, not new accuracy",
            "productionEligible":False,"gateOrderDependent":True,"results":result}


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source",type=Path);parser.add_argument("metadata",type=Path)
    args=parser.parse_args()
    print(json.dumps(evaluate(args.source,args.metadata),indent=2,allow_nan=False))

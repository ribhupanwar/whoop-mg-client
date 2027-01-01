"""Research-only factorial comparison of balanced set quality and exact naming."""
from collections import Counter
import numpy as np
from sklearn.ensemble import RandomForestClassifier


def balanced_weights(people, quality, exact):
    """Equal mass per person/quality group, equal subgroup mass within it."""
    if not len(people) or not len(people) == len(quality) == len(exact):
        raise ValueError("invalid weights inputs")
    triples = Counter(zip(people, quality, exact))
    kinds = Counter((p, q) for p, q, _ in triples)
    w = np.array([1 / (kinds[p, q] * triples[p, q, l])
                  for p, q, l in zip(people, quality, exact)], dtype=float)
    return w * len(w) / w.sum()


def qualifies(a, b):
    return (a["truthSets"] == b["truthSets"] and b["correctNames"] > a["correctNames"]
            and b["jointNameF1"] > a["jointNameF1"] and all(b[k] <= a[k] for k in
                ("wrongOrUnmatchedNames", "backgroundFalseNames", "otherExerciseFalseNames",
                 "unscoredPredictions")))


def evaluate(source, metadata):
    from tools import research_activity_recofit_window_v336 as base
    from tools import research_activity_recofit_whole_sets as whole
    from tools import research_activity_recofit_two_stage as two
    from tools import research_activity_recofit_boundary_rescue as boundary
    from tools.research_activity_hierarchical_names import HierarchicalNames
    visits = base.source_visits(source, metadata)
    targets = base.supported(visits)
    train = [base.prepare(s, targets) for s in visits if s["split"] == "train"]
    cal = [base.prepare(s, targets) for s in visits if s["split"] == "cal"]
    bank = whole.durations(train, targets)
    quality, flat, census = two.fit(train, targets, bank)
    x, y, p = two.samples(train, targets, bank)
    if (len(targets), len(y), bank) != (29, 21662, [28,38,48,64,80]):
        raise ValueError("baseline training mismatch")
    q = np.asarray([two.quality_label(l, targets) for l in y])
    valid = q == two.VALID
    cfg = dict(n_estimators=96, max_depth=17, min_samples_leaf=4,
               max_features="sqrt", n_jobs=2, random_state=362)
    balanced = RandomForestClassifier(**cfg).fit(x, q, sample_weight=balanced_weights(p, q, y))
    nested = HierarchicalNames().fit(x[valid], y[valid], p[valid])
    models = {"guarded": (quality, flat), "balanced-quality": (balanced, flat),
              "hierarchical": (quality, nested), "both": (balanced, nested)}

    def report(sessions):
        return {k: base.metrics(boundary.add_rescues(two.infer(sessions, m, bank), targets, {}), targets)
                for k, m in models.items()}

    calibration = report(cal)
    a = calibration["guarded"]
    if (a["truthSets"], a["correctNames"], a["wrongOrUnmatchedNames"]) != (152,56,15):
        raise ValueError("guarded calibration mismatch")
    candidates = [k for k,v in calibration.items() if k != "guarded" and qualifies(a,v)]
    selected = max(candidates, key=lambda k: (calibration[k]["jointNameF1"],
                  -calibration[k]["wrongOrUnmatchedNames"], k)) if candidates else "guarded"
    dev = [base.prepare(s, targets) for s in visits if s["split"] == "test"]
    development = report(dev)
    b = development["guarded"]
    if (b["truthSets"], b["correctNames"], b["wrongOrUnmatchedNames"]) != (130,50,9):
        raise ValueError("guarded development mismatch")
    return {"scope":"reused RecoFit development; naming only, fixed guard, no new independent test",
            "productionEligible":False,"trainingProposals":census["trainingProposals"],
            "selectedFromCalibration":selected,"calibration":calibration,"development":development}


def self_test():
    p = np.array([1]*9 + [2]*2)
    q = np.array(["valid"]*8 + ["bg"] + ["valid"]*2)
    y = np.array(["curl"]*6 + ["row"]*2 + ["bg"] + ["curl","row"])
    w = balanced_weights(p,q,y)
    assert np.isclose(w.sum(),len(p))
    assert np.isclose(w[:6].sum(),w[6:8].sum())
    assert np.isclose(w[:8].sum(),w[8]) and np.isclose(w[8],w[9:].sum())
    assert np.isclose(w[9],w[10])
    assert np.all(w>0)
    x = np.arange(len(p),dtype=float).reshape(-1,1)
    model = RandomForestClassifier(n_estimators=8,random_state=1).fit(x,q,sample_weight=w)
    assert np.allclose(model.predict_proba(x).sum(axis=1),1)
    a = dict(truthSets=10,correctNames=4,jointNameF1=.5,wrongOrUnmatchedNames=2,
             backgroundFalseNames=0,otherExerciseFalseNames=0,unscoredPredictions=0)
    b = dict(a,correctNames=5,jointNameF1=.6)
    assert qualifies(a,b) and not qualifies(a,dict(b,wrongOrUnmatchedNames=3))
    assert not qualifies(a,dict(b,truthSets=9))
    print("8 synthetic contract assertions passed")


if __name__ == "__main__":
    import argparse, json
    from pathlib import Path
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source",nargs="?",type=Path)
    parser.add_argument("metadata",nargs="?",type=Path)
    parser.add_argument("--self-test",action="store_true")
    args=parser.parse_args()
    if args.self_test:self_test()
    elif args.source and args.metadata:print(json.dumps(evaluate(args.source,args.metadata),indent=2,allow_nan=False))
    else:parser.error("provide source and metadata or --self-test")

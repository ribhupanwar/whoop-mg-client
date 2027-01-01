"""Research-only edge-aware quality features on existing whole-set proposals."""
import numpy as np
from sklearn.ensemble import RandomForestClassifier


def edge_features(x, starts, lo, hi):
    """Three consecutive temporal regions; every feature comes from measured cells."""
    x = np.asarray(x, dtype=float)
    starts, lo, hi = map(np.asarray, (starts, lo, hi))
    if x.ndim != 2 or x.shape != (len(starts), 96) or not np.isfinite(x).all():
        raise ValueError("invalid feature rows")
    if any(v.ndim != 1 or not np.issubdtype(v.dtype, np.integer) for v in (starts, lo, hi)):
        raise ValueError("integer cell indices required")
    if lo.shape != hi.shape or np.any(np.diff(starts) != 50):
        raise ValueError("invalid proposal geometry")
    i = np.searchsorted(starts, lo - 75)
    j = np.searchsorted(starts, hi - 125)
    if np.any(i >= len(starts)) or np.any(j >= len(starts)):
        raise ValueError("proposal outside cells")
    if np.any(starts[i] != lo - 75) or np.any(starts[j] != hi - 125) or np.any(j - i + 1 < 6):
        raise ValueError("proposal must align to at least six cells")
    j = j + 1
    n = j - i
    a, b = i + n // 3, i + 2 * n // 3
    prefix = np.vstack((np.zeros((1, 96)), np.cumsum(x, axis=0)))
    first = (prefix[a] - prefix[i]) / (a-i)[:, None]
    mid = (prefix[b] - prefix[a]) / (b-a)[:, None]
    last = (prefix[j] - prefix[b]) / (j-b)[:, None]
    return np.column_stack((first-mid, last-mid)).astype(np.float32)


def augmented(run, proposals):
    p = proposals(run)
    return {**p, "features": np.column_stack((p["features"], edge_features(run["x"], run["starts"], p["lo"], p["hi"]))) }


def qualifies(a, b):
    return (a["truthSets"] == b["truthSets"] and b["correctNames"] > a["correctNames"]
            and b["jointNameF1"] > a["jointNameF1"] and all(b[k] <= a[k] for k in
                ("wrongOrUnmatchedNames", "backgroundFalseNames", "otherExerciseFalseNames", "unscoredPredictions")))


def evaluate(source, metadata):
    from tools import research_activity_recofit_window_v336 as base
    from tools import research_activity_recofit_whole_sets as whole
    from tools import research_activity_recofit_two_stage as two
    from tools import research_activity_recofit_boundary_rescue as boundary
    visits = base.source_visits(source, metadata); targets = base.supported(visits)
    train = [base.prepare(s, targets) for s in visits if s["split"] == "train"]
    cal = [base.prepare(s, targets) for s in visits if s["split"] == "cal"]
    bank = whole.durations(train, targets)
    quality, naming, census = two.fit(train, targets, bank)
    if (len(targets), bank, census["trainingProposals"]) != (29,[28,38,48,64,80],21662):
        raise ValueError("baseline training mismatch")
    # Scope feature replacement to the existing proposal generator and restore it.
    original = whole.proposals
    def richer(run, durations):
        return augmented(run, lambda r: original(r, durations))
    class OriginalNaming:
        classes_ = naming.classes_
        def predict_proba(self, x):
            return naming.predict_proba(x[:, :193])
    def report(sessions, models):
        return base.metrics(boundary.add_rescues(two.infer(sessions, models, bank), targets, {}), targets)
    cal_base = report(cal, (quality,naming))
    if (cal_base["truthSets"],cal_base["correctNames"],cal_base["wrongOrUnmatchedNames"]) != (152,56,15):
        raise ValueError("guarded calibration mismatch")
    try:
        whole.proposals = richer
        x,y,p = two.samples(train,targets,bank)
        q = np.asarray([two.quality_label(l,targets) for l in y])
        if len(y) != 21662 or x.shape[1] != 385:
            raise ValueError("augmented training census mismatch")
        model = RandomForestClassifier(n_estimators=96,max_depth=17,min_samples_leaf=4,
            max_features="sqrt",n_jobs=2,random_state=362).fit(x,q,sample_weight=two.weights(p,q))
        cal_new = report(cal,(model,OriginalNaming()))
    finally:
        whole.proposals = original
    selected = "edges" if qualifies(cal_base,cal_new) else "guarded"
    dev = [base.prepare(s, targets) for s in visits if s["split"] == "test"]
    dev_base = report(dev,(quality,naming))
    if (dev_base["truthSets"],dev_base["correctNames"],dev_base["wrongOrUnmatchedNames"]) != (130,50,9):
        raise ValueError("guarded development mismatch")
    try:
        whole.proposals = richer
        dev_new = report(dev,(model,OriginalNaming()))
    finally:
        whole.proposals = original
    return {"scope":"reused RecoFit development; quality-only, no new independent test",
        "productionEligible":False,"selectedFromCalibration":selected,
        "calibration":{"guarded":cal_base,"edges":cal_new},
        "development":{"guarded":dev_base,"edges":dev_new}}


def self_test():
    import unittest
    class Tests(unittest.TestCase):
        def test_order(self):
            x=np.repeat(np.array([0,0,2,2,5,5])[:,None],96,axis=1)
            f=edge_features(x,np.arange(6)*50,[75],[375])
            self.assertEqual(f.shape,(1,192))
            np.testing.assert_allclose(f[0,:96],-2)
            np.testing.assert_allclose(f[0,96:],3)
        def test_constant(self):
            np.testing.assert_allclose(edge_features(np.ones((9,96)),np.arange(9)*50,[75],[525]),0)
        def test_gap(self):
            with self.assertRaises(ValueError):edge_features(np.ones((6,96)),np.array([0,50,100,200,250,300]),[75],[425])
        def test_misaligned(self):
            with self.assertRaises(ValueError):edge_features(np.ones((6,96)),np.arange(6)*50,[76],[375])
        def test_empty(self):
            self.assertEqual(edge_features(np.empty((0,96)),np.array([],dtype=int),np.array([],dtype=int),np.array([],dtype=int)).shape,(0,192))
        def test_short(self):
            with self.assertRaises(ValueError):edge_features(np.ones((5,96)),np.arange(5)*50,[75],[325])
    result=unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(Tests))
    if not result.wasSuccessful():raise SystemExit(1)


if __name__=="__main__":
    import argparse,json
    from pathlib import Path
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source",nargs="?",type=Path);parser.add_argument("metadata",nargs="?",type=Path)
    parser.add_argument("--self-test",action="store_true")
    args=parser.parse_args()
    if args.self_test:self_test()
    elif args.source and args.metadata:print(json.dumps(evaluate(args.source,args.metadata),indent=2,allow_nan=False))
    else:parser.error("provide source and metadata or --self-test")

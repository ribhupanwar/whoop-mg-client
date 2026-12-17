"""Research only: isolate proposal quality supervision at different IoU cutoffs.
Keep the exact naming model, proposal bank and inference guard fixed.
"""
from collections import defaultdict
import numpy as np
from sklearn.ensemble import RandomForestClassifier

BG, OTHER, FRAGMENT = "@background", "@other", "@fragment"


def label_proposals(lo, hi, annotations, threshold):
    if threshold not in (.50, .55, .60):
        raise ValueError("unregistered threshold")
    lo, hi = np.asarray(lo, dtype=float), np.asarray(hi, dtype=float)
    if lo.shape != hi.shape or lo.ndim != 1 or not np.isfinite(lo).all() or not np.isfinite(hi).all() or np.any(hi <= lo):
        raise ValueError("invalid measured proposals")
    d = hi - lo
    best = np.zeros(len(lo)); best_overlap = np.zeros(len(lo)); label = np.full(len(lo), None, dtype=object)
    known = np.zeros(len(lo)); bg = np.zeros(len(lo)); other = np.zeros(len(lo))
    for a in annotations:
        k = a["label"]
        if k is None:
            continue
        overlap = np.maximum(0., np.minimum(hi, a["end"]) - np.maximum(lo, a["start"]))
        known += overlap
        if k == BG:
            bg += overlap; continue
        if k == OTHER:
            other += overlap; continue
        iou = overlap / (d + a["end"] - a["start"] - overlap)
        take = iou > best
        best[take] = iou[take]; best_overlap[take] = overlap[take]; label[take] = k
    pos = (best >= threshold) & (known >= .8*d)
    # Lower-IoU arms cannot accept half-and-half mixed exercise windows.
    if threshold < .60:
        pos &= best_overlap >= .60*d
    out = np.full(len(lo), None, dtype=object); out[pos] = label[pos]
    neg = (~pos) & (known >= .8*d)
    out[neg & (bg >= .8*d)] = BG
    out[neg & (other >= .8*d)] = OTHER
    out[neg & (out == None)] = FRAGMENT
    return out


def samples(train, targets, bank, threshold):
    from tools import research_activity_recofit_window_v336 as base
    from tools import research_activity_recofit_whole_sets as whole
    if any(s["split"] != "train" for s in train):
        raise ValueError("training split required")
    buckets = defaultdict(list)
    for s in train:
        ann = [{**a, "label":base.label_of(a["label"], targets)} for a in s["annotations"]]
        for run in s["runs"]:
            p = whole.proposals(run, bank)
            y = label_proposals(p["begin"], p["end"], ann, threshold)
            if threshold == .60 and not np.array_equal(y, whole.supervised_labels(p, s["annotations"], targets)):
                raise ValueError("original proposal labels not reproduced")
            for label in sorted(set(y)-{None}):
                buckets[(s["person"], label)].append(p["features"][y == label])
    x=[]; y=[]; people=[]; rng=np.random.default_rng(361)
    for (person,label), blocks in sorted(buckets.items()):
        a = np.concatenate(blocks)
        if len(a)>whole.CAP_PER_PERSON_CLASS:
            a=a[np.sort(rng.choice(len(a),whole.CAP_PER_PERSON_CLASS,replace=False))]
        x.append(a); y.extend([label]*len(a)); people.extend([person]*len(a))
    return np.concatenate(x), np.asarray(y), np.asarray(people)


def qualifies(a,b):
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
    original = two.samples(train, targets, bank)
    replicated = samples(train, targets, bank, .60)
    if (len(targets), bank, len(original[1])) != (29, [28,38,48,64,80], 21662) or not all(np.array_equal(a,b) for a,b in zip(original, replicated)):
        raise ValueError("original training not reproduced")
    models = {"guarded": quality}; training = {"guarded":census["trainingProposals"]}
    for threshold in (.50, .55):
        x,y,p = samples(train, targets, bank, threshold)
        q = np.asarray([two.quality_label(l,targets) for l in y])
        if set(q) != set(quality.classes_):
            raise ValueError("quality class mismatch")
        key = f"iou-{threshold:.2f}"
        models[key] = RandomForestClassifier(n_estimators=96,max_depth=17,min_samples_leaf=4,
            max_features="sqrt",n_jobs=2,random_state=362).fit(x,q,sample_weight=two.weights(p,q))
        training[key] = len(y)

    def report(sessions):
        return {k:base.metrics(boundary.add_rescues(two.infer(sessions,(m,naming),bank),targets,{}),targets)
                for k,m in models.items()}
    calibration = report(cal)
    a = calibration["guarded"]
    if (a["truthSets"],a["correctNames"],a["wrongOrUnmatchedNames"]) != (152,56,15):
        raise ValueError("guarded calibration mismatch")
    accepted=[k for k,v in calibration.items() if k!="guarded" and qualifies(a,v)]
    chosen=max(accepted,key=lambda k:(calibration[k]["jointNameF1"],-calibration[k]["wrongOrUnmatchedNames"],k)) if accepted else "guarded"
    dev=[base.prepare(s,targets) for s in visits if s["split"]=="test"]
    development=report(dev); a=development["guarded"]
    if (a["truthSets"],a["correctNames"],a["wrongOrUnmatchedNames"]) != (130,50,9):
        raise ValueError("guarded development mismatch")
    return {"scope":"reused RecoFit development; name-only, fixed guard and proposal bank",
            "productionEligible":False,"trainingProposals":training,"selectedFromCalibration":chosen,
            "calibration":calibration,"development":development}


def self_test():
    import unittest
    class Tests(unittest.TestCase):
        def test_overlap_cutoff(self):
            ann=[dict(start=0.,end=10.,label="press"),dict(start=10.,end=20.,label=BG)]
            self.assertEqual(label_proposals([4.],[14.],ann,.60).tolist(),[FRAGMENT])
            self.assertEqual(label_proposals([3.],[13.],ann,.50).tolist(),["press"])
            self.assertEqual(label_proposals([3.],[13.],ann,.55).tolist(),[FRAGMENT])
        def test_background_and_other(self):
            ann=[dict(start=0.,end=10.,label=BG),dict(start=10.,end=20.,label=OTHER)]
            self.assertEqual(label_proposals([0.,10.],[10.,20.],ann,.50).tolist(),[BG,OTHER])
        def test_unobserved_labels(self):
            self.assertEqual(label_proposals([0.],[10.],[dict(start=0.,end=5.,label="press")],.50).tolist(),[None])
        def test_no_mixing(self):
            ann=[dict(start=0.,end=5.,label="press"),dict(start=5.,end=10.,label="row")]
            self.assertEqual(label_proposals([0.],[10.],ann,.55).tolist(),[FRAGMENT])
            self.assertEqual(label_proposals([0.],[10.],ann,.50).tolist(),[FRAGMENT])
        def test_invalid_proposals(self):
            with self.assertRaises(ValueError):label_proposals([1.],[0.],[],.50)
            with self.assertRaises(ValueError):label_proposals([0.],[1.],[],.45)
        def test_veto(self):
            a=dict(truthSets=10,correctNames=4,jointNameF1=.5,wrongOrUnmatchedNames=2,backgroundFalseNames=0,otherExerciseFalseNames=0,unscoredPredictions=0)
            b=dict(a,correctNames=5,jointNameF1=.6)
            self.assertTrue(qualifies(a,b));self.assertFalse(qualifies(a,dict(b,wrongOrUnmatchedNames=3)))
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

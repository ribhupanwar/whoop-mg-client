"""Research-only hierarchical exact exercise naming on existing set proposals.
No relabelling of ground truth, no production weights or inference.
"""
import numpy as np
from sklearn.ensemble import RandomForestClassifier

FAMILIES = {
    "Pushups": "pushup", "Pushup (knee or foot variation)": "pushup",
    "Squat": "squat", "Squat (arms in front of body, parallel to ground)": "squat",
    "Bicep Curl": "curl", "Two-arm Dumbbell Curl (both arms, not alternating)": "curl",
    "Sit-ups": "situp", "Sit-up (hands positioned behind head)": "situp",
    "Side Plank Left side": "side-plank", "Side Plank Right side": "side-plank",
    **{f"Dumbbell Row (knee on bench) ({v})": "bench-row" for v in
       ("left arm", "right arm", "label spans both arms")},
    **{f"Triceps Kickback (knee on bench) ({v})": "kickback" for v in
       ("left arm", "right arm", "label spans both arms")},
}


def family(label):
    return "group:" + FAMILIES[label] if label in FAMILIES else "exact:" + label


def weights(people, labels):
    from collections import Counter
    counts = Counter(zip(people, labels))
    w = np.asarray([1 / counts[(p, l)] for p, l in zip(people, labels)])
    return w * len(w) / w.sum()


class HierarchicalNames:
    def fit(self, x, labels, people):
        x, y, people = np.asarray(x), np.asarray(labels, dtype=str), np.asarray(people)
        if len(x) != len(y) or len(y) != len(people) or not len(y):
            raise ValueError("misaligned training rows")
        self.classes_ = np.unique(y)
        f = np.asarray([family(l) for l in y])
        cfg = dict(n_estimators=96, max_depth=17, min_samples_leaf=4,
                   max_features="sqrt", n_jobs=2, random_state=362)
        self.parent = RandomForestClassifier(**cfg).fit(x, f, sample_weight=weights(people, f))
        self.children = {}
        for key in self.parent.classes_:
            take = f == key
            labels = np.unique(y[take])
            self.children[key] = (labels, None if len(labels) == 1 else
                RandomForestClassifier(**cfg).fit(x[take], y[take], sample_weight=weights(people[take], y[take])))
        return self

    def predict_proba(self, x):
        p = self.parent.predict_proba(x)
        out = np.zeros((len(x), len(self.classes_)))
        ix = {l: i for i, l in enumerate(self.classes_)}
        for j, key in enumerate(self.parent.classes_):
            labels, model = self.children[key]
            cond = np.ones((len(x), 1)) if model is None else model.predict_proba(x)
            if model is not None and not np.array_equal(labels, model.classes_):
                raise ValueError("variant order mismatch")
            out[:, [ix[l] for l in labels]] = p[:, j:j+1] * cond
        if not np.allclose(out.sum(axis=1), 1):
            raise ValueError("probability mass mismatch")
        return out


def evaluate(source, metadata):
    from tools import research_activity_recofit_window_v336 as base
    from tools import research_activity_recofit_whole_sets as whole
    from tools import research_activity_recofit_two_stage as two
    from tools import research_activity_recofit_boundary_rescue as boundary
    visits = base.source_visits(source, metadata)
    targets = base.supported(visits)
    train = [base.prepare(s, targets) for s in visits if s["split"] == "train"]
    cal = [base.prepare(s, targets) for s in visits if s["split"] == "cal"]
    bank = whole.durations(train, targets)
    quality, flat, census = two.fit(train, targets, bank)
    x, y, people = two.samples(train, targets, bank)
    valid = np.isin(y, targets)
    if (len(targets), len(y), bank) != (29, 21662, [28,38,48,64,80]):
        raise ValueError("baseline training mismatch")
    nested = HierarchicalNames().fit(x[valid], y[valid], people[valid])

    def report(sessions):
        return {k: base.metrics(boundary.add_rescues(two.infer(sessions, (quality, model), bank), targets, {}), targets)
                for k, model in (("flat", flat), ("hierarchical", nested))}

    calibration = report(cal)
    a, b = calibration["flat"], calibration["hierarchical"]
    if (a["truthSets"], a["correctNames"], a["wrongOrUnmatchedNames"]) != (152,56,15):
        raise ValueError("guarded calibration mismatch")
    eligible = (b["correctNames"] > a["correctNames"] and b["jointNameF1"] > a["jointNameF1"]
                and all(b[k] <= a[k] for k in ("wrongOrUnmatchedNames", "backgroundFalseNames",
                                               "otherExerciseFalseNames", "unscoredPredictions")))
    # Name-only experiment; do not authorize count output or production.
    dev = [base.prepare(s, targets) for s in visits if s["split"] == "test"]
    development = report(dev)
    a = development["flat"]
    if (a["truthSets"], a["correctNames"], a["wrongOrUnmatchedNames"]) != (130,50,9):
        raise ValueError("guarded development mismatch")
    return {"scope":"reused RecoFit development, exact labels unchanged, naming only",
            "productionEligible":False,"trainingProposals":census["trainingProposals"],
            "selectedFromCalibration":"hierarchical" if eligible else "flat",
            "calibration":calibration,"development":development}


def self_test():
    # Actual small RF fit, with two variants and a singleton exercise.
    rng = np.random.default_rng(44)
    labels = np.repeat(["Pushups", "Pushup (knee or foot variation)", "Squat Jump"], 48)
    people = np.tile(np.repeat(np.arange(4), 12), 3)
    x = rng.normal(0, .12, (len(labels), 4))
    x[:, 0] += np.repeat([0, 0, 4], 48)
    x[:, 1] += np.repeat([-2, 2, 0], 48)
    model = HierarchicalNames().fit(x, labels, people)
    p = model.predict_proba(x)
    assert p.shape == (144, 3) and np.allclose(p.sum(axis=1), 1)
    assert set(model.classes_) == set(labels)
    assert np.mean(model.classes_[p.argmax(axis=1)] == labels) > .95
    assert family("Squat Jump") != family("Squat")
    assert family("Dumbbell Deadlift Row") != family("Dumbbell Row (knee on bench) (left arm)")
    parent = model.parent.predict_proba(x)
    group = family("Pushups")
    mask = np.array([family(l) == group for l in model.classes_])
    assert np.allclose(p[:, mask].sum(axis=1), parent[:, list(model.parent.classes_).index(group)])
    print("6 synthetic contract assertions passed; no real-data accuracy claim")


if __name__ == "__main__":
    import argparse, json
    from pathlib import Path
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", nargs="?", type=Path)
    parser.add_argument("metadata", nargs="?", type=Path)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
    elif args.source and args.metadata:
        print(json.dumps(evaluate(args.source, args.metadata), indent=2, allow_nan=False))
    else:
        parser.error("provide source and metadata or --self-test")

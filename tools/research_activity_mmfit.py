"""Offline MM-Fit right-watch experiment. Only the V140 development split.

Strömbäck, Huang and Radu (2020), https://doi.org/10.1145/3432701.
A label describes a set and its total rep count. Time outside labels is
unannotated, not confirmed rest. No export of records or fitted models.
"""
import argparse
import csv
import io
import json
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from scipy.ndimage import gaussian_filter1d, uniform_filter1d
from scipy.signal import find_peaks
from sklearn.ensemble import ExtraTreesClassifier

from tools.mmfit_intake import CAL, TRAIN, development, manifest, verified

CLASSES = {
    "squats", "lunges", "bicep_curls", "situps", "pushups", "tricep_extensions",
    "dumbbell_rows", "jumping_jacks", "dumbbell_shoulder_press", "lateral_shoulder_raises",
}
OUTSIDE = "@outside"
BIN_MS, WIDTH, STRIDE = 100, 50, 5  # 10 Hz summaries, 5 s windows every 0.5 s


@dataclass(frozen=True)
class Set:
    start: int  # half-open coordinates on the 100 ms grid
    end: int
    name: str
    reps: int | None = None
    complete: bool = True


@dataclass
class Session:
    person: int
    grid: np.ndarray
    valid: np.ndarray
    sets: list[Set]
    audit: dict


def check_stream(x, columns):
    if (x.ndim != 2 or x.shape[1] != columns or len(x) < 2
            or x.dtype.kind not in "iuf" or not np.isfinite(x).all()):
        raise ValueError("invalid numeric sensor array")
    clock = x[:, :2].astype(np.float64)
    if (np.any(clock != np.floor(clock)) or np.any(np.diff(clock, axis=0) < 0)
            or not 0 < clock[-1, 1] - clock[0, 1] < 7_200_000):
        raise ValueError("invalid frame or millisecond clock")
    dt = np.diff(clock[:, 1])
    if columns == 5 and not 7 <= np.median(dt) <= 13:
        raise ValueError("unexpected IMU clock unit or cadence")
    limit = BIN_MS if columns == 5 else 2000
    return {"rows": len(x), "same_ms": int(np.count_nonzero(dt == 0)),
            "max_gap_ms": int(dt.max()), "gaps_over_limit": int(np.count_nonzero(dt > limit))}


def summarize(x, origin, size):
    ix = ((x[:, 1] - origin) // BIN_MS).astype(int)
    n = np.bincount(ix, minlength=size)
    columns = [np.bincount(ix, weights=v, minlength=size) for v in x[:, 2:].T]
    grid = np.stack(columns, axis=1) / np.maximum(n[:, None], 1)
    good = n >= 4
    for i in np.flatnonzero(np.diff(x[:, 1]) > BIN_MS):
        good[ix[i]:ix[i + 1] + 1] = False
    grid[~good] = np.nan
    return grid, good


def annotations(csv_text, acc, origin):
    """Include both camera endpoints as in the authors' utils.get_subset."""
    result = []
    last = -1
    for left, right, count, name in csv.reader(io.StringIO(csv_text)):
        a, b, reps = int(left), int(right), int(count)
        if a <= last or b <= a or reps <= 0 or name not in CLASSES:
            raise ValueError("invalid or overlapping MM-Fit label")
        last = b
        lo = int(np.searchsorted(acc[:, 0], a))
        hi = int(np.searchsorted(acc[:, 0], b, side="right"))
        if lo >= hi:
            raise ValueError("annotation outside measured clock")
        start = int((acc[lo, 1] - origin) // BIN_MS)
        end = int((acc[hi - 1, 1] - origin) // BIN_MS) + 1
        if result and start < result[-1].end:
            raise ValueError("ambiguous camera mapping")
        covered = acc[lo, 0] == a and acc[hi - 1, 0] == b
        result.append(Set(start, end, name, reps, bool(covered)))
    if not result:
        raise ValueError("missing labels")
    return result


def session(root, pins, w):
    person = development()[w]  # reject reserved sessions before reading any file

    def read(suffix):
        key = f"{w}/{w}_{suffix}"
        return verified((root / key).read_bytes(), pins[key])

    def array(channel):
        return np.load(io.BytesIO(read(f"sw_r_{channel}.npy")), allow_pickle=False)

    a, g = array("acc"), array("gyr")
    audit = {"acc": check_stream(a, 5), "gyr": check_stream(g, 5), "hr": None}
    origin = int(min(a[0, 1], g[0, 1]))
    span = int(max(a[-1, 1], g[-1, 1])) - origin
    if span >= 7_200_000:
        raise ValueError("disjoint clocks")
    size = span // BIN_MS + 1
    a_grid, av = summarize(a, origin, size)
    g_grid, gv = summarize(g, origin, size)
    valid = av & gv
    if not valid.any():
        raise ValueError("no common sensor coverage")
    if f"{w}/{w}_sw_r_hr.npy" in pins:
        hr = array("hr")
        audit["hr"] = check_stream(hr, 3)
        ix = ((hr[:, 1] - origin) // BIN_MS).astype(int)
        in_range = (ix >= 0) & (ix < size)
        audit["hr"]["in_valid_imu_bins"] = int(valid[ix[in_range]].sum())
    audit.update(span_ms=span, invalid_bins=int((~valid).sum()))
    labels = annotations(read("labels.csv").decode("utf-8"), a, origin)
    audit.update(sets=len(labels), annotated_reps=sum(s.reps for s in labels))
    return Session(person, np.column_stack([a_grid, g_grid]), valid, labels, audit)


def starts_for(valid):
    starts = np.arange(0, len(valid) - WIDTH + 1, STRIDE)
    bad = np.r_[0, np.cumsum(~valid)]
    return starts[bad[starts + WIDTH] == bad[starts]]


def pure_labels(starts, sets):
    """Mixed windows do not participate in training."""
    labels = np.full(len(starts), OUTSIDE, dtype=object)
    for s in sets:
        labels[(starts < s.end) & (starts + WIDTH > s.start)] = None
        labels[(starts >= s.start) & (starts + WIDTH <= s.end)] = s.name
    return labels


def channels(grid):
    a, g = grid[..., :3], grid[..., 3:]
    return np.concatenate([a, np.linalg.norm(a, axis=-1, keepdims=True),
                           g, np.linalg.norm(g, axis=-1, keepdims=True)], axis=-1)


def descriptors(grid, starts):
    """No session, time, person, frame, HR, exercise order or boundary features."""
    parts = []
    for i in range(0, len(starts), 512):
        x = channels(grid[starts[i:i + 512, None] + np.arange(WIDTH)])
        d = x - x.mean(axis=1, keepdims=True)
        power = np.abs(np.fft.rfft(d, axis=1)[:, 1:]) ** 2
        energy = np.maximum((d*d).sum(axis=1), 1e-12)
        stats = [x.mean(axis=1), x.std(axis=1), np.ptp(x, axis=1),
                 np.abs(np.diff(x, axis=1)).mean(axis=1),
                 power.argmax(axis=1), power.max(axis=1) / np.maximum(power.sum(axis=1), 1e-12)]
        for lag in (3, 5, 8, 10, 15, 20, 25, 30):
            stats.append((d[:, :-lag] * d[:, lag:]).sum(axis=1) / energy)
        parts.append(np.stack(stats, axis=2))
    if not parts:
        raise ValueError("no valid windows")
    return np.concatenate(parts)


def weights(y, people):
    """Equal total weight per class, then per contributing person in each class."""
    counts = Counter(zip(y, people))
    support = Counter(label for label, person in counts)
    return np.array([1 / (counts[k, p] * support[k]) for k, p in zip(y, people)])


def segments(starts, decisions):
    """Adjacent centre cells only. Gaps, outside and rejected votes all cut sets."""
    result = []
    for t, label in zip(starts, decisions, strict=True):
        if label is None or label == OUTSIDE:
            continue
        left = int(t) + (WIDTH - STRIDE) // 2
        start = left
        if result and result[-1].name == label and result[-1].end == left:
            start = result.pop().start
        result.append(Set(start, left + STRIDE, label))
    return [s for s in result if s.end - s.start >= 60]


def overlap(a, b):
    return max(0, min(a.end, b.end) - max(a.start, b.start))


def matches(truth, predicted):
    """One-to-one set matching at IoU >= .5, independent of names or counts."""
    pairs = []
    for i, a in enumerate(truth):
        for j, b in enumerate(predicted):
            inter = overlap(a, b)
            score = inter / (a.end - a.start + b.end - b.start - inter)
            if score >= 0.5:
                pairs.append((-score, i, j))
    assigned, used = {}, set()
    for _, i, j in sorted(pairs):
        if i not in assigned and j not in used:
            assigned[i] = j
            used.add(j)
    return assigned


def count_options(grid):
    """Peak counts from measured axes and norms. One option per channel and sign."""
    # Hold each measured endpoint while smoothing. Reflection can flatten a first peak.
    x = gaussian_filter1d(channels(grid), sigma=1.5, axis=0, mode="nearest")
    width = np.ptp(np.quantile(x, [.05, .95], axis=0), axis=0)
    return np.array([len(find_peaks(sign * x[:, i], distance=6,
                                    prominence=max(.4 * width[i], 1e-8))[0])
                     for i in range(x.shape[1]) for sign in (1, -1)])


def centre_labels(starts, sets):
    labels = np.full(len(starts), OUTSIDE, dtype=object)
    centre = starts + WIDTH // 2
    for s in sets:
        labels[(centre >= s.start) & (centre < s.end)] = s.name
    return labels


def balanced_models(x, y, people):
    """Limit the dominance of outside intervals and people with six visits."""
    rng = np.random.default_rng(140)
    pools = {(k, p): np.flatnonzero((y == k) & (people == p))
             for k in sorted(set(y)) for p in sorted(set(people))}
    for fold in range(6):
        indices = np.concatenate([rng.choice(pool, 900 if k == OUTSIDE else 300)
                                  for (k, _), pool in pools.items() if len(pool)])
        model = ExtraTreesClassifier(n_estimators=32, min_samples_leaf=3,
                                     random_state=140 + fold, n_jobs=4)
        yield model.fit(x[indices], y[indices])


def dense_segments(starts, prob, classes):
    """Smooth inside a contiguous run. Require sustained strong evidence."""
    result = []
    cuts = np.flatnonzero(np.diff(starts) != STRIDE) + 1
    for ix in np.split(np.arange(len(starts)), cuts):
        if len(ix) < 12:
            continue
        sm = uniform_filter1d(prob[ix], size=5, axis=0, mode="nearest")
        top = np.sort(sm, axis=1)[:, -2:]
        ids = classes[sm.argmax(axis=1)].astype(object)
        margin = top[:, 1] - top[:, 0]
        seed = (top[:, 1] >= .45) & (margin >= .15)
        ids[(top[:, 1] < .25) | (margin < .05)] = None
        cells = starts[ix] + (WIDTH - STRIDE) // 2
        for s in segments(starts[ix], ids):
            if seed[(cells >= s.start) & (cells < s.end)].sum() >= 4:
                result.append(s)
    return result


def extend(predicted, valid, pad):
    """Never share a bin between predictions or expand across a sensor gap."""
    result = []
    for i, s in enumerate(predicted):
        lo = (predicted[i - 1].end + s.start) // 2 if i else 0
        hi = (predicted[i + 1].start + s.end) // 2 if i + 1 < len(predicted) else len(valid)
        left, right = max(lo, s.start - pad), min(hi, s.end + pad)
        result.append(Set(left, right, s.name) if valid[left:right].all() else s)
    return result


def train(people_sessions, held_out=None):
    if held_out is not None and held_out not in TRAIN:
        raise ValueError("cross-validation is restricted to training participants")
    allowed = TRAIN - {held_out}
    people, xs, ys, centres = [], [], [], []
    errors = defaultdict(lambda: defaultdict(list))
    reps = defaultdict(list)
    for r in people_sessions:
        if r.person not in allowed:
            raise ValueError("non-training participant")
        starts = starts_for(r.valid)
        xs.append(descriptors(r.grid, starts))
        ys.extend(pure_labels(starts, r.sets))
        centres.extend(centre_labels(starts, r.sets))
        people.extend([r.person] * len(starts))
        for s in r.sets:
            if s.complete and r.valid[s.start:s.end].all():
                options = count_options(r.grid[s.start:s.end])
                errors[s.name][r.person].append(abs(options - s.reps))
                reps[s.name].append(s.reps)
    keep = np.array([k is not None for k in ys])
    pure = np.array(ys, dtype=object)[keep].astype(str)
    if set(pure) != CLASSES | {OUTSIDE} or set(people) != allowed or set(errors) != CLASSES:
        raise ValueError("training support incomplete")
    costs = {k: np.mean([np.mean(e, axis=0) for e in by_person.values()], axis=0)
             for k, by_person in errors.items()}
    return {"x": np.concatenate(xs), "people": np.array(people),
            "evaluation": CAL if held_out is None else {held_out},
            "pure": pure, "keep": keep, "centres": np.array(centres), "costs": costs,
            "median": {k: round(float(np.median(v))) for k, v in reps.items()}}


def score(r, predicted, policy, median):
    pairs = matches(r.sets, predicted)
    totals = Counter(sets=len(r.sets), predictions=len(predicted), matched=len(pairs),
                     unmatched=len(predicted) - len(pairs),
                     wholly_outside=sum(not any(overlap(a, b) for a in r.sets) for b in predicted))
    classes = defaultdict(Counter)
    for i, a in enumerate(r.sets):
        line = classes[a.name]
        line["sets"] += 1
        if a.reps != median[a.name]:
            line["nonmedian_sets"] += 1
        if a.complete and r.valid[a.start:a.end].all():
            # A separate diagnostic with BOTH the true exercise and interval supplied.
            n = int(count_options(r.grid[a.start:a.end])[policy[a.name]])
            line["given_sets"] += 1
            line["given_exact"] += int(n == a.reps)
            line["given_within_one"] += int(abs(n - a.reps) <= 1)
            line["given_median_exact"] += int(median[a.name] == a.reps)
            line["given_median_within_one"] += int(abs(median[a.name] - a.reps) <= 1)
        if i not in pairs:
            continue
        b = predicted[pairs[i]]
        if b.name != a.name:
            line["wrong_name"] += 1
            continue
        line["named"] += 1
        if not a.complete or not r.valid[min(a.start, b.start):max(a.end, b.end)].all():
            continue
        n = int(count_options(r.grid[b.start:b.end])[policy[b.name]])
        line["countable"] += 1
        line["joint_exact"] += int(n == a.reps)
        if a.reps != median[a.name]:
            line["nonmedian_named"] += 1
            line["nonmedian_exact"] += int(n == a.reps)
        line["joint_within_one"] += int(abs(n - a.reps) <= 1)
        line["joint_median_exact"] += int(median[b.name] == a.reps)
        line["joint_median_within_one"] += int(abs(median[b.name] - a.reps) <= 1)
    for line in classes.values():
        totals.update({k: v for k, v in line.items() if k != "sets"})
    return totals, classes


def evaluate(training, sessions, width):
    if ({r.person for r in sessions} != training["evaluation"]
            or set(training["people"]) & training["evaluation"]):
        raise ValueError("evaluation participant mismatch or leakage")
    policy = {k: int(np.argmin(v[:2 * width])) for k, v in training["costs"].items()}
    keep, y, people = training["keep"], training["pure"], training["people"]
    x = training["x"][:, :width].reshape(len(keep), -1)
    model = ExtraTreesClassifier(n_estimators=160, min_samples_leaf=4,
                                 random_state=140, n_jobs=4)
    model.fit(x[keep], y, sample_weight=weights(y, people[keep]))
    dense = list(balanced_models(x, training["centres"], people))
    if any(not np.array_equal(m.classes_, model.classes_) for m in dense):
        raise ValueError("class mapping changed")
    report = {}
    for r in sessions:
        starts = starts_for(r.valid)
        xx = descriptors(r.grid, starts)[:, :width].reshape(len(starts), -1)
        prob = model.predict_proba(xx)
        top = np.sort(prob, axis=1)[:, -2:]
        decisions = model.classes_[prob.argmax(axis=1)].astype(object)
        decisions[(top[:, 1] < .45) | (top[:, 1] - top[:, 0] < .15)] = None
        arms = {"pure": segments(starts, decisions)}
        mean = np.mean([m.predict_proba(xx) for m in dense], axis=0)
        proposals = dense_segments(starts, mean, model.classes_)
        for seconds in (0, 1, 2):
            arms[f"centre_{seconds}s"] = extend(proposals, r.valid, seconds * 10)
        for key, predicted in arms.items():
            out = report.setdefault(key, {"total": Counter(), "by_exercise": defaultdict(Counter),
                                          "by_person": defaultdict(Counter)})
            result, classes = score(r, predicted, policy, training["median"])
            out["total"].update(result)
            out["by_person"][r.person].update(result)
            for k, v in classes.items():
                out["by_exercise"][k].update(v)
    return report


def cross_validate(sessions):
    """Leave out all visits of one training person, refit models and count policies."""
    if {r.person for r in sessions} != TRAIN:
        raise ValueError("expected only training people")
    report = {}
    for held in sorted(TRAIN):
        training = train([r for r in sessions if r.person != held], held_out=held)
        validation = [r for r in sessions if r.person == held]
        for name, width in (("acc", 4), ("imu", 8)):
            results = evaluate(training, validation, width)
            for arm, result in results.items():
                group = report.setdefault(name, {}).setdefault(
                    arm, {"total": Counter(), "by_person": {}, "by_exercise": defaultdict(Counter)})
                group["total"].update(result["total"])
                group["by_person"][held] = result["total"]
                for k, row in result["by_exercise"].items():
                    group["by_exercise"][k].update(row)
    return report


def run(root, include_cv=False):
    pins = manifest()
    sessions = {w: session(root, pins, w) for w in development()}
    tr = [r for r in sessions.values() if r.person in TRAIN]
    cal = [r for r in sessions.values() if r.person in CAL]
    if len(tr) != 14 or len(cal) != 2 or {r.person for r in cal} != CAL:
        raise ValueError("incomplete development cohort")
    training = train(tr)
    census = Counter()
    for r in sessions.values():
        info = r.audit
        census.update(sets=info["sets"], annotated_reps=info["annotated_reps"],
                      span_ms=info["span_ms"], invalid_bins=info["invalid_bins"],
                      acc=info["acc"]["rows"], gyr=info["gyr"]["rows"])
        if info["hr"] is not None:
            census.update(hr=info["hr"]["rows"])
    summary = {"files": len(pins), "census": census, "train_sets": sum(len(r.sets) for r in tr),
               "pure_windows": len(training["pure"]), "centre_windows": len(training["centres"]),
               "train_median_reps": training["median"],
               "available_hr_sessions": sum(r.audit["hr"] is not None for r in sessions.values()),
               "sensor_audit": {w: r.audit for w, r in sessions.items()}}
    for name, width in (("acc", 4), ("imu", 8)):
        summary[name] = evaluate(training, cal, width)
    if include_cv:
        summary["training_cross_validation"] = cross_validate(tr)
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path, help="directory containing w01/, w02/, ...")
    parser.add_argument("--cross-validate", action="store_true", help="also refit four person folds")
    args = parser.parse_args()
    print(json.dumps(run(args.root, args.cross_validate), indent=2, sort_keys=True, allow_nan=False))

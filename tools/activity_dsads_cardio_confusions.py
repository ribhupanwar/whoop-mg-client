"""Compare offline DSADS cardio classifiers using subject-disjoint folds."""

import argparse
from collections import Counter, defaultdict
from dataclasses import dataclass
from hashlib import sha256
import json
import math
from pathlib import Path
from zipfile import ZipFile

from tools.activity_dsads_cardio_pilot import DOMAIN, KNOWN, LABELS, describe, mean, path_for

SUBJECTS = tuple(range(1, 9))
ACTIVITIES = tuple(range(1, 20))
SEGMENTS = tuple(range(2, 60, 5))
STEPPER = 13
UNKNOWN = "unknown"
VARIANTS = {
    "v2_refit": (False, False),
    "stepper": (True, False),
    "bike_subtypes": (False, True),
    "stepper_and_bike_subtypes": (True, True),
}


@dataclass(frozen=True)
class Window:
    subject: int
    activity: int
    features: tuple
    external_label: str | None = None
    segment: int | None = None

    @property
    def label(self):
        return self.external_label or KNOWN.get(self.activity, UNKNOWN)


@dataclass(frozen=True)
class Score:
    activity: int
    truth: str
    top: str
    distance: float
    margin: float

    def passes(self, gate):
        return gate is not None and self.margin > 0 and (
            self.distance <= gate[0] and self.margin >= gate[1]
        )


def load_archive(archive, *, segments=SEGMENTS):
    """Read each fixed window once, with its archive path and bytes contributing to provenance."""
    windows = []
    seen = set()
    with ZipFile(archive) as source:
        entries = Counter(source.namelist())
        for subject in SUBJECTS:
            for activity in ACTIVITIES:
                for segment in segments:
                    path = path_for(activity, subject, segment)
                    if entries[path] != 1:
                        raise ValueError(f"expected exactly one archive entry for {path}")
                    raw = source.read(path)
                    digest = sha256(raw).digest()
                    if digest in seen:
                        raise ValueError(f"duplicate source recording: {path}")
                    seen.add(digest)
                    windows.append(Window(subject, activity, tuple(describe(raw.decode("utf-8"))), segment=segment))
    return windows


def split(windows, test_subject):
    index = SUBJECTS.index(test_subject)
    calibration_ids = {SUBJECTS[(index + offset) % len(SUBJECTS)] for offset in (1, 2)}
    training = [row for row in windows if row.subject != test_subject and row.subject not in calibration_ids]
    calibration = [row for row in windows if row.subject in calibration_ids]
    test = [row for row in windows if row.subject == test_subject]
    return training, calibration, test


def build_ranker(training, k, include_stepper, split_bikes, *, labels=LABELS):
    targets = [row for row in training if row.label in labels]
    center = [mean(list(column)) for column in zip(*(row.features for row in targets))]
    scale = [
        max(1e-6, math.sqrt(mean([(row.features[i] - avg)**2 for row in targets])))
        for i, avg in enumerate(center)
    ]

    def normalize(row):
        return tuple((x - avg) / sd for x, avg, sd in zip(row.features, center, scale))

    pools = defaultdict(list)
    for row in targets:
        subtype = row.activity if split_bikes and row.label == "cycling" else 0
        pools[row.label, subtype].append(normalize(row))
    if include_stepper:
        pools["stepper", 0] = [normalize(row) for row in training if row.activity == STEPPER]
    if {label for label, _ in pools} != (set(labels) | ({"stepper"} if include_stepper else set())):
        raise ValueError("missing training label")
    if any(len(examples) < k for examples in pools.values()):
        raise ValueError("insufficient training examples for k")

    def rank(row):
        z = normalize(row)
        scores = {}
        for (label, _), examples in pools.items():
            distances = sorted(sum((a - b)**2 for a, b in zip(z, vector)) / len(z) for vector in examples)
            distance = mean(distances[:k])
            scores[label] = min(distance, scores.get(label, math.inf))
        if not all(map(math.isfinite, scores.values())):
            raise ValueError("nonfinite distance")
        (top, first), (_, second) = sorted(scores.items(), key=lambda pair: (pair[1], pair[0]))[:2]
        return Score(row.activity, row.label, top, first, (second - first) / max(second, 1e-12))

    return rank


def fit_limits(scores):
    limits = {}
    for label in LABELS:
        eligible = [row for row in scores if row.top == label and row.margin > 0]
        correct = [row for row in eligible if row.truth == label]
        if len(correct) < 3:
            continue
        errors = [row for row in eligible if row.truth != label]
        best = (0, -math.inf, -math.inf)
        for distance in sorted({row.distance for row in correct}):
            # All errors within range must fall strictly below the accepted margin.
            error_margin = max((row.margin for row in errors if row.distance <= distance), default=0)
            margins = [row.margin for row in correct if row.distance <= distance and row.margin > error_margin]
            if margins:
                best = max(best, (len(margins), -distance, min(margins)))
        if best[0]:
            limits[label] = (-best[1], best[2])
    return limits


def predict(score, limits):
    return score.top if score.passes(limits.get(score.top)) else UNKNOWN


def summarize(scored, *, cycling_activities=(15, 16), stepper_activity=STEPPER):
    counts = Counter(target=0, top_correct=0, accepted=0, correct=0, wrong_accepted=0,
                     non_target=0, non_target_rejected=0)
    confusion = defaultdict(Counter)
    for row, label in scored:
        confusion[f"a{row.activity:02d}"][label] += 1
        if row.truth in LABELS:
            counts["target"] += 1
            counts["top_correct"] += row.top == row.truth
            counts["accepted"] += label != UNKNOWN
            counts["correct"] += label == row.truth
            counts["wrong_accepted"] += label not in (row.truth, UNKNOWN)
        else:
            counts["non_target"] += 1
            counts["non_target_rejected"] += label == UNKNOWN
    if stepper_activity is not None:
        counts["stepper_as_elliptical"] = confusion.get(f"a{stepper_activity:02d}", {}).get("elliptical", 0)
    counts["cycling_as_rowing"] = sum(
        confusion.get(f"a{activity:02d}", {}).get("rowing", 0) for activity in cycling_activities
    )
    return {**counts, "confusion": dict(confusion)}


def calibrate(training, calibration, variant):
    totals = Counter(row.label for row in calibration)
    best = None
    for k in (1, 3, 5):
        rank = build_ranker(training, k, *variant)
        scores = list(map(rank, calibration))
        limits = fit_limits(scores)
        accepted = [(row, predict(row, limits)) for row in scores]
        if any(label != UNKNOWN and label != row.truth for row, label in accepted):
            raise ValueError("calibration accepted an incorrect label")
        correct = Counter(label for row, label in accepted if label in LABELS)
        objective = mean([correct[label] / totals[label] for label in LABELS])
        if best is None or objective > best[0]:
            best = (objective, k, rank, limits)
    return best


def evaluate(windows):
    if Counter((row.subject, row.activity) for row in windows) != {
        (subject, activity): len(SEGMENTS) for subject in SUBJECTS for activity in ACTIVITIES
    }:
        raise ValueError("incomplete participant/activity window selection")
    predictions = defaultdict(list)
    folds = []
    for subject in SUBJECTS:
        training, calibration, test = split(windows, subject)
        fold = {
            "test_subject": subject,
            "training_subjects": sorted({row.subject for row in training}),
            "calibration_subjects": sorted({row.subject for row in calibration}),
            "variants": {},
        }
        for name, variant in VARIANTS.items():
            objective, k, rank, limits = calibrate(training, calibration, variant)
            scored = [(row, predict(row, limits)) for row in map(rank, test)]
            predictions[name].extend(scored)
            fold["variants"][name] = {
                "k": k,
                "limits": limits,
                "calibration_macro_correct_recall": objective,
                "test": summarize(scored),
            }
        folds.append(fold)
    pooled = {name: summarize(scored) for name, scored in predictions.items()}
    baseline = pooled["v2_refit"]
    for result in pooled.values():
        result["passes_advancement_criteria"] = (
            result["correct"] > baseline["correct"]
            and result["non_target_rejected"] >= baseline["non_target_rejected"]
            and all(result[metric] <= baseline[metric] for metric in (
                "wrong_accepted", "stepper_as_elliptical", "cycling_as_rowing"
            ))
        )
    return {"domain": DOMAIN, "source_windows": len(windows), "folds": folds, "pooled": pooled}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", required=True, type=Path, help="official UCI DSADS ZIP")
    args = parser.parse_args()
    print(json.dumps(evaluate(load_archive(args.archive)), indent=2, sort_keys=True))


if __name__ == "__main__":
    main()

"""Offline, independent multi-night sleep staging experiment.

No production scoring, no proprietary weights, no private inputs in git.
Night-level baselines use observed features only. Profiles fold each eligible
training night once, after it is complete. Held-out nights never update them.
"""
from __future__ import annotations

import argparse
import csv
import json
import math
from statistics import median
from .sleep_ai_max import FEATURES, PROFILE_FEATURES, parse_rows, fit, evaluate

AXES = (0, 1, 2, 7)
MIN_PRIOR = 3


def load_rows(rows):
    raw = list(rows)
    nights = parse_rows(raw)
    by_ts = {int(r["epoch_unix"]): r for r in raw}
    eligible = set()
    enriched = []
    for night in nights:
        augmented = []
        for ts, label, baseline, values in night:
            r = by_ts[ts]
            temp = None
            if r.get("skin_temp_valid") == "1" and r.get("skin_temp_c") not in (None, ""):
                candidate = float(r["skin_temp_c"])
                if not math.isfinite(candidate) or not 15 <= candidate <= 45:
                    raise ValueError("invalid qualified skin temperature")
                temp = candidate
            augmented.append((ts, label, baseline, list(values) + [temp]))
        if all(by_ts[r[0]].get("profile_eligible") == "1" for r in night):
            eligible.add(night[0][0])
        enriched.append(augmented)
    return enriched, eligible


def summarize(night):
    expected = (night[-1][0] - night[0][0]) // 30 + 1
    observed = [r for r in night if r[3][0] is not None]
    if len(observed) < 24 or len(observed) < .8 * expected:
        return None
    result = []
    for j in AXES:
        values = [r[3][j] for r in observed if r[3][j] is not None]
        result.append(median(values) if len(values) >= max(12, len(observed) * .5) else None)
    return result


def transform(night, profile):
    local = summarize(night) or [None] * len(AXES)
    # Seven preceding elapsed days; all prior eligible nights for long baseline.
    recent = [v for end, v in profile if 0 < night[0][0] - end <= 7 * 86400]
    past = [v for end, v in profile if end < night[0][0]]
    def center(items, j):
        vals = [x[j] for x in items if x[j] is not None]
        return median(vals) if len(vals) >= MIN_PRIOR else None
    r = [center(recent, j) for j in range(len(AXES))]
    p = [center(past, j) for j in range(len(AXES))]
    typical = None
    if p[0] is not None and local[0] is not None:
        values = [x[0] for x in past if x[0] is not None]
        scale = max(3.0, 1.4826 * median(abs(v-p[0]) for v in values))
        typical = float(abs(local[0]-p[0]) / scale > 2)
    output = []
    for ts, label, baseline, values in night:
        extra = []
        for j, axis in enumerate(AXES):
            value = values[axis]
            for reference in (local[j], r[j], p[j]):
                extra.append(value-reference if value is not None and reference is not None else None)
        output.append((ts, label, baseline, values + extra + [typical]))
    return output


def compare(nights, eligible, test_nights=1, *, iterations=160):
    if test_nights < 1 or len(nights) - test_nights < 3:
        raise ValueError("need three earlier training nights and at least one holdout")
    train, test = nights[:-test_nights], nights[-test_nights:]
    profile, personalized = [], []
    for night in train:
        personalized.append(transform(night, profile))
        summary = summarize(night)
        if night[0][0] in eligible and summary is not None:
            profile.append((night[-1][0], summary))
    candidate_test = [transform(n, profile) for n in test]
    def base(nights):
        return [[(t, a, b, v[:len(FEATURES)]) for t,a,b,v in n] for n in nights]
    original = fit(base(train), iterations=iterations)
    model = fit(personalized, iterations=iterations, feature_names=PROFILE_FEATURES)
    return {"training_nights": len(train), "eligible_profile_nights": len(profile),
            "holdout_nights": len(test),
            "original_ai": evaluate(base(test), original),
            "personalized_ai": evaluate(candidate_test, model)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv_path")
    parser.add_argument("--test-nights", type=int, required=True)
    args = parser.parse_args()
    with open(args.csv_path, newline="", encoding="utf-8") as f:
        nights, eligible = load_rows(csv.DictReader(f))
    print(json.dumps(compare(nights, eligible, args.test_nights), indent=2, allow_nan=False))


if __name__ == "__main__":
    main()

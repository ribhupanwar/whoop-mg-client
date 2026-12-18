"""Diagnostic analysis of DSADS rejected elliptical and rowing samples."""
from __future__ import annotations

import json
import math
from pathlib import Path
from collections import defaultdict


MANIFEST_PATH = Path("tools/activity_dsads_cardio_pilot_manifest.json")

TRAIN = (1, 2, 3, 4)
CALIBRATION = (5, 6)
TEST = (7, 8)
SEGMENTS = (11, 41)
LABELS = ("cycling", "elliptical", "rowing")
KNOWN = {14: "elliptical", 15: "cycling", 16: "cycling", 17: "rowing"}
UNKNOWN = {1: "unknown_sitting", 9: "unknown_walking", 12: "unknown_running",
           13: "unknown_stepper", 18: "unknown_jumping", 19: "unknown_basketball"}


def mean(values):
    return sum(values) / len(values)


def load_manifest():
    doc = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    if doc["domain"] != "dsads-right-arm-25hz-five-second-hybrid-v1":
        raise ValueError("wrong feature domain")
    return doc["rows"]


def expected_paths():
    return {f"data/a{a:02d}/p{p}/s{s:02d}.txt": (a, p, s, KNOWN[a])
            for p in TRAIN + CALIBRATION + TEST for a in KNOWN for s in SEGMENTS} | {
        f"data/a{a:02d}/p{p}/s11.txt": (a, p, 11, UNKNOWN[a]) for p in TEST for a in UNKNOWN}


def validate_rows(rows):
    expected = expected_paths()
    seen = set()
    result = []
    for r in rows:
        path = r["path"]
        if path not in expected or path in seen:
            raise ValueError("unexpected or duplicate segment")
        v = r["features"]
        if len(v) != 32 or any(type(x) not in (int, float) or not math.isfinite(x) for x in v):
            raise ValueError("invalid features")
        seen.add(path)
        a, p, s, label = expected[path]
        result.append((a, p, s, label, v))
    return sorted(result, key=lambda r: (r[1], r[0], r[2]))


def evaluate_with_details(rows):
    """Same logic as pilot but with detailed per-sample output."""
    rows = validate_rows(rows)
    train = [r for r in rows if r[1] in TRAIN]
    cal = [r for r in rows if r[1] in CALIBRATION]
    test = [r for r in rows if r[1] in TEST]

    center = [mean([r[4][i] for r in train]) for i in range(32)]
    scale = [max(1e-6, math.sqrt(mean([(r[4][i] - m) ** 2 for r in train])))
             for i, m in enumerate(center)]

    def norm(r):
        return [(x - m) / s for x, m, s in zip(r[4], center, scale)]

    groups = {label: [norm(r) for r in train if r[3] == label] for label in LABELS}

    def rank(r):
        z = norm(r)
        scores = [(y, min(mean([(a - b) ** 2 for a, b in zip(z, x)]) for x in vectors))
                  for y, vectors in groups.items()]
        if not all(math.isfinite(d) for _, d in scores):
            raise ValueError("nonfinite distance")
        return sorted(scores, key=lambda v: (v[1], v[0]))

    def margin(ranks):
        return (ranks[1][1] - ranks[0][1]) / max(ranks[1][1], 1e-12)

    def quantile(values, q):
        return sorted(values)[math.ceil(len(values) * q) - 1]

    correct = defaultdict(list)
    for r in cal:
        p = rank(r)
        if p[0][0] == r[3] and p[0][1] < p[1][1]:
            correct[r[3]].append((p[0][1], margin(p)))

    limits = {y: (quantile([v[0] for v in a], .9), quantile([v[1] for v in a], .1))
              for y, a in correct.items() if len(a) >= 3}

    print("=== CALIBRATION LIMITS ===")
    for y, (d90, m10) in limits.items():
        print(f"  {y}: distance_90={d90:.6f}, margin_10={m10:.6f}")

    print("\n=== REJECTED TARGET SAMPLES ===")
    for r in test:
        p = rank(r)
        y = r[3]
        gate = limits.get(p[0][0])
        pred = p[0][0] if gate and p[0][1] < p[1][1] and p[0][1] <= gate[0] and margin(p) >= gate[1] else "unknown"
        is_known = y in LABELS

        if is_known and pred == "unknown":
            print(f"\n  REJECTED: {r[0]} {r[3]} p{r[1]} s{r[2]}")
            print(f"    true label: {y}, predicted: {p[0][0]} (dist={p[0][1]:.6f})")
            print(f"    2nd best: {p[1][0]} (dist={p[1][1]:.6f})")
            print(f"    margin: {margin(p):.6f}")
            if gate:
                print(f"    gate for {p[0][0]}: dist_90={gate[0]:.6f}, margin_10={gate[1]:.6f}")
                print(f"    dist_check: {p[0][1]:.6f} <= {gate[0]:.6f} = {p[0][1] <= gate[0]}")
                print(f"    margin_check: {margin(p):.6f} >= {gate[1]:.6f} = {margin(p) >= gate[1]}")
                print(f"    separation_check: {p[0][1]:.6f} < {p[1][1]:.6f} = {p[0][1] < p[1][1]}")

    print("\n=== ALL TEST SAMPLES ===")
    for r in test:
        p = rank(r)
        y = r[3]
        gate = limits.get(p[0][0])
        pred = p[0][0] if gate and p[0][1] < p[1][1] and p[0][1] <= gate[0] and margin(p) >= gate[1] else "unknown"
        is_known = y in LABELS
        status = "OK" if (not is_known and pred == "unknown") or (is_known and pred == y) else "MISCLASSIFIED" if is_known else "FP"
        if is_known and pred != y:
            status = "MISCLASSIFIED"
        elif not is_known and pred != "unknown":
            status = "FP"
        print(f"  {r[0]} {r[3]} p{r[1]} s{r[2]}: true={y}, pred={pred}, margin={margin(p):.6f} [{status}]")


if __name__ == "__main__":
    rows = load_manifest()
    evaluate_with_details(rows)
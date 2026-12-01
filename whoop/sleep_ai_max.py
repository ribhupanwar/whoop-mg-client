"""Research-only trainable four-stage classifier; no production metric changes.

Input rows are aligned 30-second epochs, with independent reference labels.
No WHOOP endpoint or private credential is used. Keep paired data outside Git.
"""
from __future__ import annotations

import argparse
import csv
import json
import math
from collections import Counter, defaultdict
from statistics import mean, pstdev

STAGES = ("awake", "light", "deep", "rem")
FEATURES = ("hr", "rmssd", "motion", "band_asleep_fraction",
            "resp_rate", "breath_rmssd", "pulse_amplitude_cv")
VERSION = 1
PROFILE_FEATURES = FEATURES + ("skin_temp_c",) + tuple(
    f"{name}_{suffix}" for name in ("hr", "rmssd", "motion", "skin_temp_c")
    for suffix in ("night_delta", "recent_delta", "long_delta")
) + ("atypical_hr",)
PROFILE_VERSION = 2


def _number(value):
    if value is None or value == "":
        return None
    n = float(value)
    if not math.isfinite(n):
        raise ValueError("nonfinite feature")
    return n


def parse_rows(rows):
    """Strictly validate alignment; duplicates and overlapping nights are errors."""
    grouped = defaultdict(list)
    seen = set()
    for raw in rows:
        night = raw["night"]
        if not night:
            raise ValueError("missing night identity")
        ts = int(raw["epoch_unix"])
        if ts < 0 or ts in seen:
            raise ValueError("duplicate or invalid epoch timestamp")
        seen.add(ts)
        stage = raw.get("reference_stage", "").strip().lower()
        baseline = raw.get("baseline_stage", "").strip().lower()
        if stage not in STAGES or baseline not in STAGES:
            raise ValueError("reference and baseline must be four-stage labels")
        values = [_number(raw.get(k)) for k in FEATURES]
        if values[0] is not None and not 30 <= values[0] <= 220:
            raise ValueError("invalid HR")
        if any(v is not None and v < 0 for v in values[1:]):
            raise ValueError("negative feature")
        if values[3] is not None and values[3] > 1:
            raise ValueError("invalid asleep fraction")
        grouped[night].append((ts, stage, baseline, values))
    nights = sorted((sorted(v) for v in grouped.values()), key=lambda v: v[0][0])
    last = -30
    for night in nights:
        if night[0][0] - last < 30:
            raise ValueError("overlapping nights")
        for a, b in zip(night, night[1:]):
            if (b[0] - a[0]) % 30:
                raise ValueError("epoch grid must be 30 seconds")
        last = night[-1][0]
    return nights


def _features(row):
    # Missingness is represented separately, never imputed as physical zero.
    return row[3]


def fit(nights, *, iterations=160, learning_rate=0.08, feature_names=FEATURES):
    """Fit regularized softmax and empirical transition probabilities.
    
    Only training nights may enter this function. The trained artifact is small,
    JSON-serializable, and independent of third-party ML frameworks.
    """
    if len(nights) < 3:
        raise ValueError("at least three training nights required")
    rows = [r for night in nights for r in night if _features(r)[0] is not None]
    if set(r[1] for r in rows) != set(STAGES):
        raise ValueError("training must contain all four stages with valid HR")
    feature_names = tuple(feature_names)
    if feature_names not in (FEATURES, PROFILE_FEATURES):
        raise ValueError("unsupported feature schema")
    if any(len(_features(r)) != len(feature_names) for night in nights for r in night):
        raise ValueError("feature width mismatch")
    columns = [[_features(r)[j] for r in rows if _features(r)[j] is not None]
               for j in range(len(feature_names))]
    centers = [mean(c) if c else 0.0 for c in columns]
    scales = [max(pstdev(c), 1e-6) if c else 1.0 for c in columns]
    available = [bool(c) for c in columns]
    model = {"version": VERSION if feature_names == FEATURES else PROFILE_VERSION,
             "features": list(feature_names),
             "stages": list(STAGES), "centers": centers, "scales": scales,
             "available": available}
    xs = [_vector(r, model) for r in rows]
    ys = [STAGES.index(r[1]) for r in rows]
    d = len(xs[0])
    weights = [[0.0] * d for _ in STAGES]
    counts = Counter(ys)
    # Temper class imbalance without forcing uniform stage totals.
    balance = [math.sqrt(len(ys) / (len(STAGES) * counts[i]))
               for i in range(len(STAGES))]
    for _ in range(iterations):
        grad = [[0.0] * d for _ in STAGES]
        for x, y in zip(xs, ys):
            p = _softmax([sum(a*b for a, b in zip(w, x)) for w in weights])
            for k in range(len(STAGES)):
                error = (p[k] - (k == y)) * balance[y]
                for j, v in enumerate(x):
                    grad[k][j] += error * v
        for k in range(len(STAGES)):
            for j in range(d):
                weights[k][j] -= learning_rate * (
                    grad[k][j] / len(xs) + 0.01 * weights[k][j])
    transitions = [[1.0] * len(STAGES) for _ in STAGES]
    initial = [1.0] * len(STAGES)
    for night in nights:
        previous = None
        for row in night:
            if _features(row)[0] is None:
                previous = None
                continue
            k = STAGES.index(row[1])
            if previous is None or row[0] - previous[0] != 30:
                initial[k] += 1
            else:
                transitions[STAGES.index(previous[1])][k] += 1
            previous = row
    model.update(weights=weights, initial=_normalize(initial),
                 transitions=[_normalize(x) for x in transitions])
    return model


def _normalize(v):
    total = sum(v)
    return [x / total for x in v]


def _softmax(v):
    high = max(v)
    return _normalize([math.exp(x - high) for x in v])


def _vector(row, model):
    out = [1.0]
    for v, c, s, trained in zip(_features(row), model["centers"],
                                  model["scales"], model["available"]):
        present = v is not None and trained
        out.extend((max(-6.0, min(6.0, (v-c)/s)) if present else 0.0,
                    float(present)))
    return out


def predict(night, model):
    """Viterbi decoding within contiguous observed spans; gaps stay unknown."""
    schemas = {VERSION: list(FEATURES), PROFILE_VERSION: list(PROFILE_FEATURES)}
    if schemas.get(model["version"]) != model["features"]:
        raise ValueError("incompatible model")
    if any(len(_features(r)) != len(model["features"]) for r in night):
        raise ValueError("feature width mismatch")
    result = [None] * len(night)
    span = []
    for i, row in enumerate(night):
        if _features(row)[0] is None or (span and row[0] - night[span[-1]][0] != 30):
            _decode(night, span, model, result)
            span = []
        if _features(row)[0] is not None:
            span.append(i)
    _decode(night, span, model, result)
    return result


def _decode(night, span, model, result):
    if not span:
        return
    scores = None
    back = []
    for i in span:
        x = _vector(night[i], model)
        p = _softmax([sum(a*b for a,b in zip(w,x)) for w in model["weights"]])
        emission = [math.log(max(v, 1e-12)) for v in p]
        if scores is None:
            scores = [math.log(v)+e for v,e in zip(model["initial"], emission)]
            continue
        choices = [[scores[j]+math.log(model["transitions"][j][k])
                    for j in range(4)] for k in range(4)]
        prev = [max(range(4), key=lambda j: c[j]) for c in choices]
        scores = [choices[k][prev[k]]+emission[k] for k in range(4)]
        back.append(prev)
    k = max(range(4), key=lambda j: scores[j])
    result[span[-1]] = STAGES[k]
    for i, pointers in zip(reversed(span[:-1]), reversed(back)):
        k = pointers[k]
        result[i] = STAGES[k]


def _metrics(pairs):
    matrix = [[0]*4 for _ in STAGES]
    for actual, pred in pairs:
        matrix[STAGES.index(actual)][STAGES.index(pred)] += 1
    n = sum(map(sum, matrix))
    if not n:
        return {"epochs": 0, "accuracy": None, "kappa": None, "macro_f1": None,
                "confusion": matrix}
    accuracy = sum(matrix[i][i] for i in range(4))/n
    expected = sum(sum(matrix[i])*sum(row[i] for row in matrix)
                   for i in range(4))/(n*n)
    f1 = []
    for i in range(4):
        denominator = sum(matrix[i])+sum(row[i] for row in matrix)
        if denominator:
            f1.append(2*matrix[i][i]/denominator)
    return {"epochs": n, "accuracy": accuracy,
            "kappa": (accuracy-expected)/(1-expected) if expected < 1 else None,
            "macro_f1": mean(f1), "confusion": matrix}


def evaluate(nights, model):
    """Compare AI and existing STRAP on identical eligible epochs."""
    candidate, baseline = [], []
    errors = {k: [] for k in STAGES}
    old_errors = {k: [] for k in STAGES}
    total = 0
    for night in nights:
        predicted = predict(night, model)
        total += len(night)
        matched = [(r[1], r[2], p) for r,p in zip(night,predicted) if p is not None]
        if not matched:
            continue
        candidate.extend((a,p) for a,b,p in matched)
        baseline.extend((a,b) for a,b,p in matched)
        for stage in STAGES:
            truth = sum(a == stage for a,b,p in matched)
            errors[stage].append(abs(sum(p == stage for a,b,p in matched)-truth)/2)
            old_errors[stage].append(abs(sum(b == stage for a,b,p in matched)-truth)/2)
    return {"test_nights": len(nights), "coverage": len(candidate)/total if total else 0,
            "stage_order": list(STAGES), "candidate": _metrics(candidate),
            "baseline": _metrics(baseline),
            "candidate_stage_mae_minutes": {k: mean(v) if v else None for k,v in errors.items()},
            "baseline_stage_mae_minutes": {k: mean(v) if v else None for k,v in old_errors.items()}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv_path")
    parser.add_argument("--test-nights", type=int, required=True)
    parser.add_argument("--model-out", required=True)
    args = parser.parse_args()
    with open(args.csv_path, newline="", encoding="utf-8") as f:
        nights = parse_rows(csv.DictReader(f))
    if args.test_nights < 1 or len(nights)-args.test_nights < 3:
        parser.error("require at least three earlier training nights and one held-out night")
    train, test = nights[:-args.test_nights], nights[-args.test_nights:]
    model = fit(train)
    print(json.dumps(evaluate(test, model), indent=2, allow_nan=False))
    with open(args.model_out, "x", encoding="utf-8") as f:
        json.dump(model, f, allow_nan=False)


if __name__ == "__main__":
    main()

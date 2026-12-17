"""Retrospective segment consolidation on the already evaluated RecGym split.

A gap can be filled only when bounded on both sides by the same accepted
activity, no accepted Null is crossed, and every gap window independently
supports that label. The right anchor deliberately adds retrospective delay.
Never use true labels inside inference. The repeated 9/10 evaluation is
development evidence, not a second independent holdout.
"""
import numpy as np

from tools import research_activity_recgym as base
from tools import research_activity_recgym_robust as robust

GAPS = (0, 1, 2, 3, 5)
SUPPORT = (.50, .65, .75)


def fill(row, gate, max_gap, support):
    if max_gap not in GAPS or support not in SUPPORT:
        raise ValueError("unregistered consolidation policy")
    pred = base.decoded(row, tuple(gate))
    if not max_gap or len(pred) < 3:
        return pred, 0
    raw_rank = np.argmax(row["posterior"], axis=1)
    out = pred.copy()
    edges = np.r_[0, np.flatnonzero(pred[1:] != pred[:-1]) + 1, len(pred)]
    filled = 0
    for a, b in zip(edges, edges[1:]):
        if pred[a] != -1 or b-a > max_gap or a == 0 or b == len(pred):
            continue
        label = pred[a-1]
        if label <= 0 or pred[b] != label:
            continue
        # An explicit competing raw winner (including Null) vetoes a bridge.
        if (np.all(row["rank"][a:b] == label)
                and np.all(raw_rank[a:b] == label)
                and np.all(row["confidence"][a:b] >= support)):
            out[a:b] = label
            filled += int(b-a)
    return out, filled


def decode(rows, seed, max_gap, support):
    if not seed["qualified"] and max_gap:
        raise ValueError("unqualified seed cannot be expanded")
    decoded = []
    filled = 0
    for row in robust.smooth(rows, seed["horizon"]):
        pred, count = fill(row, seed["gate"], max_gap, support)
        decoded.append({**row, "rank": pred})
        filled += count
    return decoded, filled


def report(rows, seed, policy):
    decoded, filled = decode(rows, seed, policy["maxGap"], policy["support"])
    return {"pooled": base.window_metrics(decoded, None),
            "byPerson": robust.by_person(decoded, None),
            "spans": base.segment_metrics(decoded, None),
            "filledWindows": filled}


def calibrate(rows, seed):
    if ({r["person"] for r in rows} != {7, 8}
            or any(r["split"] != "cal" for r in rows)):
        raise ValueError("exact calibration participants required")
    baseline_policy = {"maxGap": 0, "support": SUPPORT[-1]}
    start = report(rows, seed, baseline_policy)
    if not seed["qualified"]:
        return {**baseline_policy, "qualified": False, "qualifiedCandidates": 0}
    candidates = [(start["spans"]["jointNameF1"], start["pooled"]["correctWorkout"],
                   0, SUPPORT[-1], baseline_policy)]
    for max_gap in GAPS[1:]:
        for support in SUPPORT:
            policy = {"maxGap": max_gap, "support": support}
            result = report(rows, seed, policy)
            if not result["filledWindows"]:
                continue
            if not all(robust.eligible(m) and
                       m["workoutPrecision"] >= start["byPerson"][p]["workoutPrecision"]-.005
                       for p, m in result["byPerson"].items()):
                continue
            if result["spans"]["falseOnNull"] > start["spans"]["falseOnNull"]:
                continue
            if result["spans"]["jointNameF1"] <= start["spans"]["jointNameF1"]:
                continue
            candidates.append((result["spans"]["jointNameF1"], result["pooled"]["correctWorkout"],
                               -max_gap, support, policy))
    best = max(candidates,key=lambda c:c[:4])[-1]
    return {**best,"qualified": True, "qualifiedCandidates": len(candidates)}


def evaluate_model(cal, development, seed, policy):
    if ({r["person"] for r in development} != {9, 10}
            or any(r["split"] != "test" for r in development)):
        raise ValueError("exact reused development participants required")
    return {"policy": policy, "calibration": report(cal, seed, policy),
            "reusedDevelopment": report(development, seed, policy),
            "independentHoldout": False, "productionEligible": False}

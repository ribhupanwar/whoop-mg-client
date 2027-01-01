"""RecGym retrospective, participant-robust temporal recognition experiment.

The trailing posterior average never reaches across session boundaries or
uses subsequent windows. The input window itself is centered/offline; this
is not a claim of causal native-MG start/end detection. Choose all settings
on participants 7 and 8 only, then report participants 9 and 10 separately.
"""
import numpy as np

from tools import research_activity_recgym as base

HORIZONS = (1, 3, 5)
REJECT = (1.01, 1.01)
MIN_PERSON_ACCEPTED = 10


def trailing_posterior(p, horizon):
    p = np.asarray(p, dtype=float)
    if (p.ndim != 2 or p.shape[1] != len(base.LABELS)
            or not np.isfinite(p).all() or np.any(p < 0)
            or not np.allclose(p.sum(axis=1), 1, atol=1e-6)):
        raise ValueError("invalid posterior")
    if horizon not in HORIZONS:
        raise ValueError("unregistered horizon")
    end = np.arange(1, len(p) + 1)
    start = np.maximum(0, end - horizon)
    prefix = np.vstack((np.zeros((1, p.shape[1])), np.cumsum(p, axis=0)))
    return (prefix[end] - prefix[start]) / (end - start)[:, None]


def smooth(rows, horizon):
    out = []
    for row in rows:
        p = trailing_posterior(row["posterior"], horizon)
        order = np.argsort(-p, axis=1)
        ix = np.arange(len(p))
        out.append({**row, "rank": order[:, 0], "confidence": p[ix, order[:, 0]],
                    "margin": p[ix, order[:, 0]] - p[ix, order[:, 1]]})
    return out


def by_person(rows, gate):
    return {str(person): base.window_metrics([r for r in rows if r["person"] == person], gate)
            for person in sorted({r["person"] for r in rows})}


def eligible(metrics):
    return (metrics["acceptedWorkout"] >= MIN_PERSON_ACCEPTED
            and metrics["workoutTruth"] > 0 and metrics["nullTruth"] > 0
            and metrics["workoutPrecision"] >= .90 and metrics["nullFalseRate"] <= .02)


def calibrate(rows):
    if ({r["person"] for r in rows} != {7, 8}
            or any(r["split"] != "cal" for r in rows)):
        raise ValueError("exact calibration participants required")
    if len({(r["person"],r["day"]) for r in rows}) != len(rows):
        raise ValueError("duplicate calibration sessions")
    candidates = []
    for horizon in HORIZONS:
        temporal = smooth(rows, horizon)
        for gate in base.POLICIES:
            persons = by_person(temporal, gate)
            if not all(eligible(m) for m in persons.values()):
                continue
            total = sum(m["correctWorkout"] for m in persons.values())
            worst_precision = min(m["workoutPrecision"] for m in persons.values())
            worst_null = max(m["nullFalseRate"] for m in persons.values())
            candidates.append((total, worst_precision, -worst_null, -horizon, gate))
    if candidates:
        best = max(candidates)
        return {"horizon": -best[3], "gate": best[4], "qualified": True,
                "qualifiedCandidates": len(candidates)}
    return {"horizon": 1, "gate": REJECT, "qualified": False, "qualifiedCandidates": 0}


def report(rows, policy):
    temporal = smooth(rows, policy["horizon"])
    gate = tuple(policy["gate"])
    return {"pooled": base.window_metrics(temporal, gate),
            "byPerson": by_person(temporal, gate),
            "spans": base.segment_metrics(temporal, gate)}


def evaluate_model(cal, test, policy):
    if ({r["person"] for r in test} != {9, 10}
            or any(r["split"] != "test" for r in test)):
        raise ValueError("exact held-out participants required")
    return {"policy": policy, "calibration": report(cal, policy),
            "test": report(test, policy), "productionEligible": False}

"""Conservative anchor-bound recovery after global RecGym class gates.

Work on frozen segment baseline, never on global class gate output. Only
extend a sustained same-label anchor into adjacent rejected windows whose
raw and smoothed winners agree. No accepted Null, label, session or
competing proposed label is overwritten. Retrospective research only.
"""
import numpy as np
from tools import research_activity_recgym as base
from tools import research_activity_recgym_robust as robust
from tools import research_activity_recgym_class_gates as class_gates

EXTENTS = (1, 2, 3)
FLOORS = (.50, .65, .75)
MIN_ANCHOR = 3
MIN_GAIN_PER_PERSON = 3


def _extend(b, t, extent, floor):
    if extent not in (0, *EXTENTS) or floor not in FLOORS:
        raise ValueError("unregistered anchor policy")
    pred = b["rank"]
    proposals = np.zeros(len(pred), dtype=np.uint16)
    if not extent:
        return pred.copy()
    raw = t["posterior"]
    raw_winner = np.argmax(raw, axis=1)
    edges = np.r_[0, np.flatnonzero(pred[1:] != pred[:-1]) + 1, len(pred)]
    for a, z in zip(edges, edges[1:]):
        if z-a < MIN_ANCHOR:
            continue
        label = int(pred[a])
        if label <= 0:
            continue
        for start, direction in ((a-1, -1), (z, 1)):
            for j in range(extent):
                i = start + j*direction
                if (not 0 <= i < len(pred) or pred[i] != -1
                        or t["rank"][i] != label or raw_winner[i] != label
                        or t["confidence"][i] < floor or raw[i, label] < floor
                        or t["margin"][i] <= 0):
                    break
                proposals[i] |= 1 << label
    out = pred.copy()
    for label in range(1, len(base.LABELS)):
        out[proposals == (1 << label)] = label
    return out


def decode(rows, seed, segment_policy, policy):
    if policy["extent"] and not (seed["qualified"] and segment_policy["qualified"]
                                 and policy["qualified"]):
        raise ValueError("unqualified anchor extension")
    return [{**b, "rank": _extend(b, t, policy["extent"], policy["floor"])}
            for b, t in class_gates._baseline(rows, seed, segment_policy)]


def _veto(before, after):
    if after["spans"]["jointNameF1"] <= before["spans"]["jointNameF1"]:
        return True
    for p, new in after["byPerson"].items():
        old = before["byPerson"][p]
        spans, prior = after["spansByPerson"][p], before["spansByPerson"][p]
        if (not robust.eligible(new)
                or new["correctWorkout"] - old["correctWorkout"] < MIN_GAIN_PER_PERSON
                or new["falseWorkoutOnNull"] > old["falseWorkoutOnNull"]
                or new["workoutPrecision"] < old["workoutPrecision"]
                or spans["jointNameF1"] < prior["jointNameF1"]
                or spans["wrongOrUnmatched"] > prior["wrongOrUnmatched"]
                or spans["falseOnNull"] > prior["falseOnNull"]):
            return True
    return False


def calibrate(rows, seed, segment_policy):
    class_gates._validate(rows, (7, 8), "cal")
    default = {"extent": 0, "floor": FLOORS[-1], "qualified": False,
               "qualifiedCandidates": 0}
    if not seed["qualified"] or not segment_policy["qualified"]:
        return default
    pairs = class_gates._baseline(rows, seed, segment_policy)
    old = class_gates._summary([b for b, _ in pairs])
    candidates = []
    for extent in EXTENTS:
        for floor in FLOORS:
            revised = [{**b, "rank": _extend(b, t, extent, floor)} for b, t in pairs]
            new = class_gates._summary(revised)
            if _veto(old, new):
                continue
            candidates.append((new["spans"]["jointNameF1"],
                               new["pooled"]["correctWorkout"], -extent, floor))
    if not candidates:
        return default
    best = max(candidates)
    return {"extent": -best[2], "floor": best[3], "qualified": True,
            "qualifiedCandidates": len(candidates)}


def report(rows, seed, segment_policy, policy):
    prior = [b for b, _ in class_gates._baseline(rows, seed, segment_policy)]
    candidate = decode(rows, seed, segment_policy, policy)
    return {"baseline": class_gates._summary(prior),
            "candidate": class_gates._summary(candidate),
            "recoveredWindows": sum(int(np.count_nonzero((a["rank"] == -1) &
                                  (b["rank"] > 0))) for a, b in zip(prior, candidate))}


def evaluate_model(cal, development, seed, segment_policy, policy):
    class_gates._validate(cal, (7, 8), "cal")
    class_gates._validate(development, (9, 10), "test")
    return {"policy": policy, "calibration": report(cal, seed, segment_policy, policy),
            "reusedDevelopment": report(development, seed, segment_policy, policy),
            "independentHoldout": False, "productionEligible": False}

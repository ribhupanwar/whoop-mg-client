"""Research-only class-specific recovery over frozen RecGym segment predictions.

The original guarded prediction always wins. Recover only abstained windows,
using agreement of raw and temporally smoothed winners and calibrated
class-specific confidence/margin. Each addition must be supported by both
calibration people. No native-MG, rep-count or independent-holdout claim.
"""
import numpy as np

from tools import research_activity_recgym as base
from tools import research_activity_recgym_robust as robust
from tools import research_activity_recgym_segments as segments

MIN_ADDED_PER_PERSON = 3


def _validate(rows, people, split):
    if ({r["person"] for r in rows} != set(people)
            or any(r["split"] != split for r in rows)):
        raise ValueError("exact " + split + " participants required")
    if len({(r["person"], r["day"]) for r in rows}) != len(rows):
        raise ValueError("duplicate sessions")


def _baseline(rows, seed, segment_policy):
    baseline, _ = segments.decode(rows, seed, segment_policy["maxGap"],
                                  segment_policy["support"])
    temporal = robust.smooth(rows, seed["horizon"])
    return [(b, t) for b, t in zip(baseline, temporal)]


def _mask(b, t, label, gate):
    if label not in range(1, len(base.LABELS)) or tuple(gate) not in base.POLICIES:
        raise ValueError("unregistered class gate")
    p, m = gate
    raw = t["posterior"]
    return ((b["rank"] == -1) & (t["rank"] == label)
            & (np.argmax(raw, axis=1) == label)
            & (raw[:, label] >= p)
            & (t["confidence"] >= p) & (t["margin"] >= m))


def decode(rows, seed, segment_policy, policy):
    gates = policy["gates"]
    if gates and not (seed["qualified"] and segment_policy["qualified"]
                      and policy["qualified"]):
        raise ValueError("unqualified expansion")
    output = []
    for b, t in _baseline(rows, seed, segment_policy):
        prediction = b["rank"].copy()
        for key, gate in gates.items():
            label = int(key)
            if str(label) != key:
                raise ValueError("noncanonical class key")
            prediction[_mask(b, t, label, gate)] = label
        output.append({**b, "rank": prediction})
    return output


def _added_counts(pairs, label, gate, person):
    correct = wrong = 0
    for b, t in pairs:
        if b["person"] != person:
            continue
        mask = _mask(b, t, label, gate)
        correct += int(np.count_nonzero(mask & (b["truth"] == label)))
        wrong += int(np.count_nonzero(mask & (b["truth"] != label)))
    return correct, wrong


def _summary(rows):
    pooled = base.window_metrics(rows, None)
    confusion = np.asarray(pooled["confusionRows"], dtype=np.int64)
    per_class = {}
    for label, name in enumerate(base.LABELS):
        truth = int(confusion[label].sum())
        accepted = int(confusion[:, label].sum())
        correct = int(confusion[label, label])
        per_class[name] = {"truthWindows": truth, "predictedWindows": accepted,
                           "correctWindows": correct,
                           "precision": correct / accepted if accepted else None,
                           "recall": correct / truth if truth else None,
                           "rejectedTruthWindows": int(confusion[label, -1])}
    people = sorted({r["person"] for r in rows})
    return {"pooled": pooled, "spans": base.segment_metrics(rows, None),
            "byPerson": robust.by_person(rows, None),
            "spansByPerson": {str(p): base.segment_metrics(
                [r for r in rows if r["person"] == p], None) for p in people},
            "byClass": per_class}


def calibrate(rows, seed, segment_policy):
    _validate(rows, (7, 8), "cal")
    fallback = {"gates": {}, "qualified": False,
                "reason": "unqualified seed", "candidateClasses": 0}
    if not seed["qualified"] or not segment_policy["qualified"]:
        return fallback
    pairs = _baseline(rows, seed, segment_policy)
    gates = {}
    for label in range(1, len(base.LABELS)):
        candidates = []
        for gate in base.POLICIES:
            counts = [_added_counts(pairs, label, gate, p) for p in (7, 8)]
            if all(c >= MIN_ADDED_PER_PERSON and w == 0 for c, w in counts):
                candidates.append((min(c for c, _ in counts),
                                   sum(c for c, _ in counts), *gate))
        if candidates:
            best = max(candidates)
            gates[str(label)] = tuple(best[-2:])
    if not gates:
        return {**fallback, "reason": "no class passed both participants"}
    candidate = {"gates": gates, "qualified": True, "reason": "calibration passed",
                 "candidateClasses": len(gates)}
    before = _summary([b for b, _ in pairs])
    after = _summary(decode(rows, seed, segment_policy, candidate))
    # The class gates cannot be promoted even in research if their combined
    # effect fragments or merges otherwise valid activity spans.
    for person, m in after["byPerson"].items():
        old = before["byPerson"][person]
        s, prior = after["spansByPerson"][person], before["spansByPerson"][person]
        if (not robust.eligible(m)
                or m["workoutPrecision"] < old["workoutPrecision"]
                or m["falseWorkoutOnNull"] > old["falseWorkoutOnNull"]
                or s["jointNameF1"] < prior["jointNameF1"]
                or s["wrongOrUnmatched"] > prior["wrongOrUnmatched"]
                or s["falseOnNull"] > prior["falseOnNull"]):
            return {**fallback, "reason": "participant span or safety veto",
                    "candidateClasses": len(gates)}
    if (after["spans"]["jointNameF1"] <= before["spans"]["jointNameF1"]
            or after["pooled"]["correctWorkout"] <= before["pooled"]["correctWorkout"]):
        return {**fallback, "reason": "no combined segment improvement",
                "candidateClasses": len(gates)}
    return candidate


def report(rows, seed, segment_policy, policy):
    prior = [b for b, _ in _baseline(rows, seed, segment_policy)]
    revised = decode(rows, seed, segment_policy, policy)
    return {"baseline": _summary(prior), "candidate": _summary(revised),
            "recoveredWindows": sum(int(np.count_nonzero(
                (a["rank"] == -1) & (b["rank"] > 0)))
                for a, b in zip(prior, revised))}


def evaluate_model(cal, development, seed, segment_policy, policy):
    _validate(cal, (7, 8), "cal")
    _validate(development, (9, 10), "test")
    return {"policy": policy, "calibration": report(cal, seed, segment_policy, policy),
            "reusedDevelopment": report(development, seed, segment_policy, policy),
            "independentHoldout": False, "productionEligible": False}

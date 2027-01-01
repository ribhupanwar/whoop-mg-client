"""Research-only adaptation of repetition counting to inferred set intervals.

Original RecoFit previously reused development cohort. Train count policies on
participant-disjoint, out-of-fold predictions rather than annotation crops.
No production model, no native MG validation, no independent final cohort.
"""
import argparse
import json
from pathlib import Path
import numpy as np
from tools import research_activity_recofit_window_v336 as base
from tools import research_activity_recofit_whole_sets as whole
from tools import research_activity_recofit_two_stage as two
from tools import research_activity_recofit_boundary_rescue as boundary
from tools import research_activity_recofit_fragment_cycles as fragment
from tools import research_activity_recofit_count_evidence as count

STRENGTHS = (0., .5, 1.)
MODES = ("oracle", "crossfit", "crossfit-agreement")


def folds(sessions, n=3):
    """Every training person is held out exactly once, including all visits."""
    if any(s["split"] != "train" for s in sessions):
        raise ValueError("cross-fit requires training split")
    people = sorted({s["person"] for s in sessions})
    if n < 2 or len(people) < 2*n:
        raise ValueError("insufficient people for cross-fit")
    for i in range(n):
        held = set(people[i::n])
        fit = [s for s in sessions if s["person"] not in held]
        unseen = [s for s in sessions if s["person"] in held]
        if {s["person"] for s in fit} & {s["person"] for s in unseen}:
            raise ValueError("person leaked across fold")
        yield fit, unseen


def intervals(evidence, reg, targets, bank):
    guarded = boundary.add_rescues(evidence, targets, {})
    return {k: boundary.refine(evidence, guarded, reg, targets, bank, k)
            for k in STRENGTHS}


def describe(rows, split):
    return count.describe(fragment.cycle_rows(rows, {}, split))


def filtered(rows, agreement_only=False):
    """Preserve all intervals for evaluation. Restrict only available evidence."""
    return [{**r, "estimates": {k:v for k,v in r["estimates"].items()
             if not agreement_only or k.startswith("agree:")}} for r in rows]


def fit_policies(rows, medians, agreement_only=False):
    if any(r["split"] != "train" for r in rows):
        raise ValueError("count policy fit requires training split")
    # Never fit the exercise-specific count against a misclassified exercise.
    valid = filtered([r for r in rows if count.valid_route(r)], agreement_only)
    policies, _, support = count.fit(valid)
    return ({k:v for k,v in policies.items() if k in medians},
            {k:v for k,v in support.items() if k in medians})


def paired_diagnostic(sessions, decoded, policies, medians):
    """Retrospective only: same matched set, same algorithm, different bounds."""
    measured, annotated = [], []
    geometry = []
    if len(sessions) != len(decoded):
        raise ValueError("session count mismatch")
    for s, ds in zip(sessions, decoded):
        if s["person"] != ds["person"]:
            raise ValueError("session mismatch")
        for p in ds["pred"]:
            t = p["truth"]
            if (not p["scored"] or not p["completeTruth"] or not t
                or t["label"] != p["label"] or not isinstance(t["reps"],int)
                or t["reps"] < 3 or p["label"] not in policies):
                continue
            runs = [r for r in s["runs"] if len(r["times"])
                    and abs(r["times"][0]-p["runStart"]) < 1e-6
                    and abs(r["times"][-1]+.02-p["runEnd"]) < 1e-6]
            if len(runs) != 1:
                raise ValueError("missing exact measured run")
            r = runs[0]
            i,j = np.searchsorted(r["times"],[t["start"],t["end"]])
            common = {"person":s["person"],"split":s["split"],"label":p["label"],
                      "truthLabel":t["label"],"reps":t["reps"],
                      "scored":True,"completeTruth":True}
            x = {**common, "estimates":count.bank(p["raw"])}
            z = {**common, "estimates":count.bank(r["rows"][i:j])}
            measured.append(x); annotated.append(z)
            geometry.append((abs(p["start"]-t["start"]), abs(p["end"]-t["end"])))
    # One-to-one pairing is already guaranteed by seeded.annotate().
    # Count support on both arms, as well as missing estimates in either.
    both = [i for i,(a,b) in enumerate(zip(measured,annotated))
            if policies[a["label"]] in a["estimates"] and policies[b["label"]] in b["estimates"]]
    return {"matchedSets":len(measured),"bothHaveEstimate":len(both),
            "meanAbsStartSeconds":float(np.mean([g[0] for g in geometry])) if geometry else None,
            "meanAbsEndSeconds":float(np.mean([g[1] for g in geometry])) if geometry else None,
            "inferredAll":count.score(measured,policies,medians),
            "oracleAll":count.score(annotated,policies,medians),
            "inferredPaired":count.score([measured[i] for i in both],policies,medians),
            "oraclePaired":count.score([annotated[i] for i in both],policies,medians)}


def crossfit(train, targets):
    rows = {k: [] for k in STRENGTHS}; audit = []
    observed = set()
    for fit, hold in folds(train):
        held = {s["person"] for s in hold}
        if observed & held:
            raise ValueError("repeat held-out person")
        observed |= held
        bank = whole.durations(fit, targets)
        quality, naming, census = two.fit(fit, targets, bank)
        reg, boundary_info = boundary.fit_boundary(fit, targets, bank)
        evidence = two.infer(hold, (quality, naming), bank)
        for strength, ss in intervals(evidence, reg, targets, bank).items():
            rows[strength].extend(describe(ss, "train"))
        audit.append({"fitPeople":len({s["person"] for s in fit}),
                      "unseenPeople":len(held), "heldVisits":len(hold),
                      "durationBank":bank, "proposals":census["trainingProposals"],
                      "namingClasses":len(naming.classes_),
                      "boundaryExamples":boundary_info["examples"]})
    if observed != {s["person"] for s in train}:
        raise ValueError("cross-fit person census mismatch")
    return rows, audit


def arm_key(strength, mode):
    return f"{strength:.1f}/{mode}"


def name_safe(a, b):
    return (a["truthSets"] == b["truthSets"]
            and b["correctNames"] >= a["correctNames"]
            and b["jointNameF1"] >= a["jointNameF1"]
            and all(b[k] <= a[k] for k in ("wrongOrUnmatchedNames",
                "backgroundFalseNames", "otherExerciseFalseNames", "unscoredPredictions")))


def select(calibration, names):
    """Choose only from calibration; never select an unqualified count."""
    ref = "0.0/oracle"
    a = calibration[ref]["qualified"]
    eligible = []
    for key, row in calibration.items():
        q = row["qualified"]
        strength = float(key.split("/")[0])
        if not name_safe(names[0.], names[strength]):
            continue
        if any(q[k] for k in ("wrongRoute", "outsideOne", "unscored")):
            continue
        if q["withinOne"] <= a["withinOne"] or q["exact"] < a["exact"]:
            continue
        eligible.append(key)
    return max(eligible, key=lambda k:(calibration[k]["qualified"]["withinOne"],
               calibration[k]["qualified"]["exact"],
               -calibration[k]["qualified"]["absoluteError"], k)) if eligible else ref


def evaluate(source, metadata):
    visits = base.source_visits(source, metadata)
    targets = base.supported(visits)
    train = [base.prepare(s, targets) for s in visits if s["split"] == "train"]
    cal = [base.prepare(s, targets) for s in visits if s["split"] == "cal"]
    bank = whole.durations(train, targets)
    quality, naming, census = two.fit(train, targets, bank)
    if (len(targets), bank, census["trainingProposals"]) != (29,[28,38,48,64,80],21662):
        raise ValueError("full training census mismatch")
    reg, _ = boundary.fit_boundary(train, targets, bank)
    oracle_rows = count.describe(count.oracle(train, targets, "train"))
    oracle, medians, oracle_support = count.fit(oracle_rows)
    training, fold_audit = crossfit(train, targets)
    policies, support = {}, {}
    for strength in STRENGTHS:
        policies[arm_key(strength, "oracle")] = oracle
        support[arm_key(strength, "oracle")] = oracle_support
        for mode in MODES[1:]:
            key = arm_key(strength, mode)
            policies[key], support[key] = fit_policies(training[strength], medians,
                                                       mode == "crossfit-agreement")

    def prepare(sessions, split):
        ss = intervals(two.infer(sessions, (quality,naming), bank), reg, targets, bank)
        names = {k:base.metrics(v, targets) for k,v in ss.items()}
        rows = {k:describe(v, split) for k,v in ss.items()}
        return names, rows, ss

    cal_names, cal_rows, cal_sets = prepare(cal, "cal")
    b = cal_names[0.]
    if (b["truthSets"], b["correctNames"], b["wrongOrUnmatchedNames"]) != (152,56,15):
        raise ValueError("guarded calibration mismatch")
    gates, audits = {}, {}
    for key, policy in policies.items():
        strength, mode = key.split("/")
        rr = filtered(cal_rows[float(strength)], mode == "crossfit-agreement")
        gates[key], audits[key] = count.calibrate(rr, policy, medians)

    def report(rows):
        out = {}
        for key, policy in policies.items():
            strength, mode = key.split("/")
            rr = filtered(rows[float(strength)], mode == "crossfit-agreement")
            out[key] = {"allTrainingPolicies":count.score(rr, policy, medians),
                       "qualified":count.score(rr, gates[key], medians)}
        return out

    calibration = report(cal_rows)
    ref = calibration["0.0/oracle"]["allTrainingPolicies"]
    if (ref["predictions"],ref["exact"],ref["withinOne"],ref["wrongRoute"],ref["outsideOne"]) != (44,3,9,9,26):
        raise ValueError("oracle-trained calibration reference mismatch")
    selected = select(calibration, cal_names)
    # Freeze policy/mode/geometry before development features are prepared.
    dev = [base.prepare(s, targets) for s in visits if s["split"] == "test"]
    dev_names, dev_rows, dev_sets = prepare(dev, "test")
    development = report(dev_rows)
    b = dev_names[0.]
    if (b["truthSets"], b["correctNames"], b["wrongOrUnmatchedNames"]) != (130,50,9):
        raise ValueError("guarded development mismatch")
    ref = development["0.0/oracle"]["allTrainingPolicies"]
    if (ref["predictions"],ref["exact"],ref["withinOne"],ref["wrongRoute"],ref["outsideOne"]) != (42,4,9,7,26):
        raise ValueError("oracle-trained development reference mismatch")
    return {"scope":"Prior RecoFit development, cross-fit training only, no independent MG test",
            "productionEligible":False,"sourceSha256":base.SOURCE_SHA,
            "folds":fold_audit,"trainingPolicySupport":support,
            "trainingPolicies":policies,"qualifiedPolicies":gates,
            "calibrationAudit":audits,"selectedFromCalibration":selected,
            "calibrationNames":{str(k):v for k,v in cal_names.items()},
            "developmentNames":{str(k):v for k,v in dev_names.items()},
            "calibration":calibration,"development":development,
            "pairedDiagnostics":{"calibration":{str(k):paired_diagnostic(cal,ss,oracle,medians) for k,ss in cal_sets.items()},
                                 "development":{str(k):paired_diagnostic(dev,ss,oracle,medians) for k,ss in dev_sets.items()}}}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source",type=Path)
    parser.add_argument("metadata",type=Path)
    a = parser.parse_args()
    print(json.dumps(evaluate(a.source,a.metadata),indent=2,allow_nan=False))

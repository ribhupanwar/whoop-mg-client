"""Replay an offline elliptical-only gate on fresh DSADS and REALDISP sessions."""

import argparse
from collections.abc import Callable
from dataclasses import dataclass
import json
from pathlib import Path

from tools.activity_dsads_cardio_confusions import (
    SUBJECTS, UNKNOWN, Score, Window, build_ranker, calibrate, fit_limits, load_archive,
    predict, split, summarize,
)
from tools.activity_realdisp_cardio_transfer import load_realdisp

ELLIPTICAL = "elliptical"
SEGMENTS = tuple(range(4, 60, 5))
POLICIES = {
    "rescue": (UNKNOWN,),
    "replacement": (UNKNOWN, ELLIPTICAL),
}


@dataclass(frozen=True)
class Gate:
    k: int
    rank: Callable[[Window], Score]
    limit: tuple | None
    calibration_correct: int


def apply_gate(label, score, limit, eligible):
    if label not in eligible:
        return label
    if score.top == ELLIPTICAL and score.passes(limit):
        return ELLIPTICAL
    return UNKNOWN


def fit_gates(training, calibration, baseline_rank, baseline_limits):
    baseline_labels = [predict(baseline_rank(row), baseline_limits) for row in calibration]
    selected = {}
    for k in (1, 3, 5):
        rank = build_ranker(training, k, include_stepper=True, split_bikes=False)
        scores = list(map(rank, calibration))
        for name, eligible in POLICIES.items():
            subset = [score for label, score in zip(baseline_labels, scores) if label in eligible]
            limit = fit_limits(subset).get(ELLIPTICAL)
            accepted = [score for score in subset
                        if apply_gate(UNKNOWN, score, limit, eligible) == ELLIPTICAL]
            if any(score.truth != ELLIPTICAL for score in accepted):
                raise ValueError("elliptical gate accepted a calibration error")
            preserved = sum(label == ELLIPTICAL and score.truth == ELLIPTICAL and label not in eligible
                            for label, score in zip(baseline_labels, scores))
            correct = len(accepted) + preserved
            if name not in selected or correct > selected[name].calibration_correct:
                selected[name] = Gate(k, rank, limit, correct)
    return selected


def run_fold(training, calibration, test_by_subject, *, replacement_review=None):
    _, baseline_k, baseline_rank, baseline_limits = calibrate(training, calibration, (False, False))
    gates = fit_gates(training, calibration, baseline_rank, baseline_limits)
    decisions = {}
    for subject, windows in test_by_subject.items():
        subject_decisions = {"v2_refit": []}
        subject_decisions.update((name, []) for name in gates)
        if replacement_review is not None:
            subject_decisions["cycling_veto"] = []
        for window in windows:
            base = baseline_rank(window)
            label = predict(base, baseline_limits)
            subject_decisions["v2_refit"].append((base, label))
            for name, gate in gates.items():
                eligible = POLICIES[name]
                candidate = label
                if label in eligible:
                    candidate = apply_gate(label, gate.rank(window), gate.limit, eligible)
                subject_decisions[name].append((base, candidate))
            if replacement_review is not None:
                _, candidate = subject_decisions["replacement"][-1]
                subject_decisions["cycling_veto"].append((base, replacement_review(window, label, candidate)))
        decisions[subject] = subject_decisions
    calibration_report = {
        "v2_refit": {"k": baseline_k, "limits": baseline_limits},
        **{name: {"k": gate.k, "limit": gate.limit, "correct_elliptical": gate.calibration_correct}
           for name, gate in gates.items()},
    }
    return decisions, calibration_report


def summarize_decisions(decisions, *, elliptical_activity, policies=POLICIES, **options):
    pooled = {
        name: summarize((pair for subject in decisions.values() for pair in subject[name]), **options)
        for name in ("v2_refit", *policies)
    }
    baseline = pooled["v2_refit"]
    result_key = f"a{elliptical_activity:02d}"
    for name in policies:
        result = pooled[name]
        gains = result["confusion"].get(result_key, {}).get(ELLIPTICAL, 0)
        baseline_correct = baseline["confusion"].get(result_key, {}).get(ELLIPTICAL, 0)
        result["passes_dataset_criteria"] = (
            gains > baseline_correct
            and result["wrong_accepted"] <= baseline["wrong_accepted"]
            and result["non_target_rejected"] >= baseline["non_target_rejected"]
            and result.get("stepper_as_elliptical", 0) <= baseline.get("stepper_as_elliptical", 0)
        )
    return {
        "pooled": pooled,
        "per_subject": {
            subject: {name: summarize(variants[name], **options) for name in ("v2_refit", *policies)}
            for subject, variants in decisions.items()
        },
    }


def evaluate(dsads, realdisp):
    decisions = {}
    calibration_by_fold = {}
    for subject in SUBJECTS:
        training, calibration, test = split(dsads, subject)
        predictions, limits = run_fold(training, calibration, {subject: test})
        decisions.update(predictions)
        calibration_by_fold[subject] = limits
    within_dsads = summarize_decisions(decisions, elliptical_activity=14)
    within_dsads["calibration"] = calibration_by_fold

    training = [row for row in dsads if row.subject in range(1, 7)]
    calibration = [row for row in dsads if row.subject in (7, 8)]
    predictions, limits = run_fold(training, calibration, realdisp)
    transfer = summarize_decisions(predictions, elliptical_activity=32,
                                   cycling_activities=(33,), stepper_activity=None)
    transfer["calibration"] = limits
    transfer["subjects_without_eligible_windows"] = [subject for subject, rows in realdisp.items() if not rows]
    return {
        "dsads_segments": SEGMENTS,
        "dsads": within_dsads,
        "realdisp_self": transfer,
        "passes_both_datasets": {
            name: all(result["pooled"][name]["passes_dataset_criteria"] for result in (within_dsads, transfer))
            for name in POLICIES
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dsads", required=True, type=Path)
    parser.add_argument("--realdisp", required=True, type=Path)
    args = parser.parse_args()
    dsads = load_archive(args.dsads, segments=SEGMENTS)
    realdisp = load_realdisp(args.realdisp, placement="self")
    print(json.dumps(evaluate(dsads, realdisp), indent=2, sort_keys=True))


if __name__ == "__main__":
    main()

"""Replay the offline cycling veto on DSADS and induced-displacement REALDISP."""

import argparse
from collections import Counter, defaultdict
from dataclasses import replace
import json
from pathlib import Path
from zipfile import ZipFile

from tools.activity_dsads_cardio_confusions import SUBJECTS, UNKNOWN, build_ranker, load_archive, split
from tools.activity_elliptical_gate import ELLIPTICAL, SEGMENTS as SELF_AUDIT_SEGMENTS, run_fold, summarize_decisions
from tools.activity_realdisp_cardio_transfer import load_realdisp, read_windows

SEGMENTS = tuple(range(3, 60, 5))
MUTUAL_SUBJECTS = (2, 5, 15)
MUTUAL_PLACEMENTS = (4, 5, 6, 7)
COMPARISONS = ("replacement", "cycling_veto")


def fit_cycling_veto(training):
    labels = (ELLIPTICAL, "cycling")
    pairwise_training = [replace(row, features=row.features[16:]) for row in training if row.label in labels]
    rank = build_ranker(pairwise_training, 5, include_stepper=False, split_bikes=True, labels=labels)

    def review(window, baseline, candidate):
        if baseline != UNKNOWN or candidate != ELLIPTICAL:
            return candidate
        pairwise = rank(replace(window, features=window.features[16:]))
        return ELLIPTICAL if pairwise.top == ELLIPTICAL and pairwise.margin > 0 else UNKNOWN

    return review


def load_mutual_sessions(archive):
    windows = {}
    with ZipFile(archive) as source:
        entries = Counter(source.namelist())
        for subject in MUTUAL_SUBJECTS:
            for placement in MUTUAL_PLACEMENTS:
                path = f"subject{subject}_mutual{placement}.log"
                if entries[path] != 1:
                    raise ValueError(f"expected exactly one archive entry for {path}")
                with source.open(path) as log:
                    windows[path] = (subject, list(read_windows(log, subject)))
    if not any(rows for _, rows in windows.values()):
        raise ValueError("no eligible REALDISP induced-displacement windows")
    return windows


def report(decisions, *, elliptical_activity, cycling_activities, **options):
    result = summarize_decisions(decisions, elliptical_activity=elliptical_activity,
                                 policies=COMPARISONS, cycling_activities=cycling_activities, **options)
    for row in result["pooled"].values():
        row["cycling_as_elliptical"] = sum(
            row["confusion"].get(f"a{activity:02d}", {}).get(ELLIPTICAL, 0) for activity in cycling_activities
        )
    counts = Counter(eligible=0, vetoed=0)
    for variants in decisions.values():
        for base, replacement, guarded in zip(variants["v2_refit"], variants["replacement"],
                                               variants["cycling_veto"], strict=True):
            counts["eligible"] += base[1] == UNKNOWN and replacement[1] == ELLIPTICAL
            counts["vetoed"] += replacement[1] == ELLIPTICAL and guarded[1] == UNKNOWN
    result["reviewed_additions"] = dict(counts)
    baseline = result["pooled"]["v2_refit"]
    for name in COMPARISONS:
        row = result["pooled"][name]
        row["passes_dataset_criteria"] &= row["cycling_as_elliptical"] <= baseline["cycling_as_elliptical"]
    return result


def evaluate(dsads, sessions):
    decisions = {}
    limits = {}
    for subject in SUBJECTS:
        training, calibration, test = split(dsads, subject)
        scored, thresholds = run_fold(training, calibration, {subject: test},
                                      replacement_review=fit_cycling_veto(training))
        decisions.update(scored)
        limits[subject] = thresholds
    dsads_report = report(decisions, elliptical_activity=14, cycling_activities=(15, 16))
    dsads_report["calibration"] = limits

    training = [row for row in dsads if row.subject in range(1, 7)]
    calibration = [row for row in dsads if row.subject in (7, 8)]
    scored, limits = run_fold(training, calibration, {name: rows for name, (_, rows) in sessions.items()},
                              replacement_review=fit_cycling_veto(training))
    options = {"elliptical_activity": 32, "cycling_activities": (33,), "stepper_activity": None}
    transfer = report(scored, **options)
    transfer["per_session"] = transfer.pop("per_subject")
    by_subject = {subject: defaultdict(list) for subject in MUTUAL_SUBJECTS}
    for session, (subject, _) in sessions.items():
        for name, rows in scored[session].items():
            by_subject[subject][name].extend(rows)
    transfer["per_subject"] = report(by_subject, **options)["per_subject"]
    transfer["calibration"] = limits
    transfer["sessions_without_eligible_windows"] = [name for name, (_, rows) in sessions.items() if not rows]
    return {
        "dsads_segments": SEGMENTS,
        "dsads": dsads_report,
        "realdisp_mutual": transfer,
        "passes_both_datasets": {
            name: all(summary["pooled"][name]["passes_dataset_criteria"] for summary in (dsads_report, transfer))
            for name in COMPARISONS
        },
    }


def audit_self_placement(dsads, realdisp):
    training = [row for row in dsads if row.subject in range(1, 7)]
    calibration = [row for row in dsads if row.subject in (7, 8)]
    scored, limits = run_fold(training, calibration, realdisp, replacement_review=fit_cycling_veto(training))
    result = report(scored, elliptical_activity=32, cycling_activities=(33,), stepper_activity=None)
    result["calibration"] = limits
    result["dsads_segments"] = SELF_AUDIT_SEGMENTS
    result["subjects_without_eligible_windows"] = [subject for subject, rows in realdisp.items() if not rows]
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dsads", required=True, type=Path)
    parser.add_argument("--realdisp", required=True, type=Path)
    parser.add_argument("--audit-self", action="store_true",
                        help="audit the previous, already inspected REALDISP self-placement test")
    args = parser.parse_args()
    if args.audit_self:
        dsads = load_archive(args.dsads, segments=SELF_AUDIT_SEGMENTS)
        result = audit_self_placement(dsads, load_realdisp(args.realdisp, placement="self"))
    else:
        dsads = load_archive(args.dsads, segments=SEGMENTS)
        result = evaluate(dsads, load_mutual_sessions(args.realdisp))
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()

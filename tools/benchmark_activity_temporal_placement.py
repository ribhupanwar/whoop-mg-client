"""Replay the frozen elliptical confirmer across REALDISP sensor placements."""

import argparse
from collections import defaultdict
import json
from pathlib import Path

from tools.activity_cycling_elliptical_guard import MUTUAL_PLACEMENTS, MUTUAL_SUBJECTS
from tools.activity_dsads_cardio_confusions import load_archive
from tools.activity_temporal_elliptical import (
    POLICIES, REALDISP_SUBJECTS, SEGMENTS, load_named_timelines, report, score_timelines,
)


def placement_sessions(placement):
    if placement == "ideal":
        paths = [(subject, f"subject{subject}_ideal.log") for subject in REALDISP_SUBJECTS]
    elif placement == "mutual":
        paths = [(subject, f"subject{subject}_mutual{index}.log")
                 for subject in MUTUAL_SUBJECTS for index in MUTUAL_PLACEMENTS]
    else:
        raise ValueError("expected ideal or mutual placement")
    return {path: (subject, path) for subject, path in paths}


def parity_cases(timelines, decisions):
    return {
        session: {
            "input": [
                {"joinsPrevious": window.joins_previous, "baseline": baseline[1], "rescue": rescue[1]}
                for window, baseline, rescue in zip(
                    timeline, decisions[session]["v2_refit"], decisions[session]["rescue"], strict=True
                )
            ],
            "expected": [label for _, label in decisions[session]["confirmed_rescue"]],
        }
        for session, timeline in timelines.items()
    }


def placement_report(placement, sessions, timelines, decisions):
    options = {"elliptical_activity": 32, "cycling_activities": (33,), "stepper_activity": None}
    result = report(timelines, decisions, **options)
    result["placement"] = placement
    result["sessions_without_timing_coverage"] = result.pop("subjects_without_timing_coverage")
    result["per_session"] = result.pop("per_subject")
    by_subject = defaultdict(list)
    subject_decisions = defaultdict(lambda: {name: [] for name in POLICIES})
    for session, (subject, _) in sessions.items():
        by_subject[subject].extend(timelines[session])
        for name in POLICIES:
            subject_decisions[subject][name].extend(decisions[session][name])
    result["per_subject"] = report(by_subject, subject_decisions, **options)["per_subject"]
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dsads", required=True, type=Path)
    parser.add_argument("--realdisp", required=True, type=Path)
    parser.add_argument("--placement", required=True, choices=("ideal", "mutual"))
    parser.add_argument("--parity-cases", type=Path, help="write offline label-only decision streams for Swift parity")
    args = parser.parse_args()
    sessions = placement_sessions(args.placement)
    dsads = load_archive(args.dsads, segments=SEGMENTS)
    timelines = load_named_timelines(args.realdisp, sessions)
    training = [row for row in dsads if row.subject in range(1, 7)]
    calibration = [row for row in dsads if row.subject in (7, 8)]
    decisions, limits = score_timelines(training, calibration, timelines)
    result = placement_report(args.placement, sessions, timelines, decisions)
    result["calibration"] = limits
    if args.parity_cases:
        args.parity_cases.write_text(json.dumps(parity_cases(timelines, decisions)), encoding="utf-8")
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()

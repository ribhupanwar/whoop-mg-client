"""Replay a causal two-window elliptical confirmation rule on public IMU recordings."""

import argparse
from collections import Counter, defaultdict
from dataclasses import dataclass
import json
from pathlib import Path
from statistics import median
from zipfile import ZipFile

from tools.activity_dsads_cardio_confusions import SUBJECTS, UNKNOWN, Window, load_archive, split, summarize
from tools.activity_elliptical_gate import ELLIPTICAL, run_fold
from tools.activity_episode_metrics import score_episode_streams
from tools.activity_realdisp_cardio_transfer import (
    SAMPLE_INTERVAL_US, SUBJECTS as REALDISP_SUBJECTS, TARGETS, WINDOW_SAMPLES,
    describe_frames, read_sample_rows, sensor_values,
)

PAIR_STARTS = (5, 15, 25, 30, 35, 45, 55)
SEGMENTS = tuple(segment for start in PAIR_STARTS for segment in (start, start + 1))
POLICIES = ("v2_refit", "rescue", "confirmed_rescue")


@dataclass(frozen=True)
class TimedWindow:
    motion: Window
    joins_previous: bool


def read_timeline(lines, subject):
    previous_time = None
    previous_full = False
    labels = set()
    frames = []
    for timestamp, activity, fields in read_sample_rows(lines):
        if previous_time is None or timestamp != previous_time + SAMPLE_INTERVAL_US:
            labels.clear()
            frames.clear()
            previous_full = False
        previous_time = timestamp
        frames.append(sensor_values(fields))
        labels.add(activity)
        if len(frames) == WINDOW_SAMPLES:
            label = next(iter(labels)) if len(labels) == 1 else 0
            motion = Window(subject, label, describe_frames(frames), TARGETS.get(label, UNKNOWN))
            yield TimedWindow(motion, previous_full)
            labels.clear()
            frames.clear()
            previous_full = True


def load_timelines(archive):
    return load_named_timelines(archive, {subject: (subject, f"subject{subject}_self.log")
                                         for subject in REALDISP_SUBJECTS})


def load_named_timelines(archive, sessions):
    out = {}
    with ZipFile(archive) as source:
        entries = Counter(source.namelist())
        for key, (subject, path) in sessions.items():
            if entries[path] != 1:
                raise ValueError(f"expected exactly one archive entry for {path}")
            with source.open(path) as log:
                out[key] = list(read_timeline(log, subject))
    if not any(out.values()):
        raise ValueError("no complete REALDISP timelines")
    return out


def dsads_timeline(windows):
    by_activity = defaultdict(list)
    for window in windows:
        by_activity[window.activity].append(window)
    out = []
    for activity in sorted(by_activity):
        ordered = sorted(by_activity[activity], key=lambda row: row.segment)
        previous = None
        for row in ordered:
            adjacent = previous is not None and row.segment == previous + 1
            out.append(TimedWindow(row, adjacent))
            previous = row.segment
    return out


def confirm_elliptical(continuity, baseline, rescue):
    previous_elliptical = False
    for joins_previous, base, added in zip(continuity, baseline, rescue, strict=True):
        confirmed = joins_previous and previous_elliptical and added == ELLIPTICAL
        yield ELLIPTICAL if base == UNKNOWN and confirmed else base
        previous_elliptical = added == ELLIPTICAL


def score_timelines(training, calibration, timelines):
    scored, limits = run_fold(training, calibration, {
        key: [window.motion for window in rows] for key, rows in timelines.items()
    })
    for key, variants in scored.items():
        confirmed = confirm_elliptical(
            (row.joins_previous for row in timelines[key]),
            (label for _, label in variants["v2_refit"]),
            (label for _, label in variants["rescue"]),
        )
        variants["confirmed_rescue"] = [(score, label) for (score, _), label in
                                        zip(variants["v2_refit"], confirmed, strict=True)]
    return scored, limits


def elliptical_run_delays(timelines, decisions, *, window_seconds=5):
    delays = {name: [] for name in POLICIES}
    for key, timeline in timelines.items():
        elapsed = 0
        detected = set()
        for index, row in enumerate(timeline):
            if row.motion.label != ELLIPTICAL:
                elapsed = 0
                continue
            if elapsed == 0 or not row.joins_previous:
                elapsed = 0
                detected.clear()
                for values in delays.values():
                    values.append(None)
            elapsed += window_seconds
            for name, values in delays.items():
                if name not in detected and decisions[key][name][index][1] == ELLIPTICAL:
                    values[-1] = elapsed
                    detected.add(name)
    return delays


def report(timelines, decisions, *, elliptical_activity, cycling_activities, window_seconds=5, **options):
    total_windows = sum(map(len, timelines.values()))
    omitted = sum(row.motion.activity == 0 for timeline in timelines.values() for row in timeline)
    pooled = {}
    per_subject = defaultdict(dict)
    run_delays = elliptical_run_delays(timelines, decisions, window_seconds=window_seconds)
    for name in POLICIES:
        all_scored = []
        for subject, variants in decisions.items():
            scored = [pair for pair in variants[name] if pair[0].activity != 0]
            all_scored.extend(scored)
            per_subject[subject][name] = summarize(scored, cycling_activities=cycling_activities, **options)
        result = summarize(all_scored, cycling_activities=cycling_activities, **options)
        result["cycling_as_elliptical"] = sum(
            result["confusion"].get(f"a{activity:02d}", {}).get(ELLIPTICAL, 0) for activity in cycling_activities
        )
        detected = [delay for delay in run_delays[name] if delay is not None]
        result["elliptical_runs"] = len(run_delays[name])
        result["elliptical_runs_detected"] = len(detected)
        result["median_first_detection_seconds"] = median(detected) if detected else None
        result["episodes"] = score_episode_streams(
            ([
                (window.joins_previous,
                 (window.motion.label if window.motion.activity != 0 else None),
                 label)
                for window, (_, label) in zip(timeline, decisions[key][name], strict=True)
            ]
            for key, timeline in timelines.items()),
            window_seconds=window_seconds,
        )
        pooled[name] = result
    baseline = pooled["v2_refit"]
    elliptical_key = f"a{elliptical_activity:02d}"
    for name in POLICIES[1:]:
        row = pooled[name]
        row["passes_dataset_criteria"] = (
            row["confusion"].get(elliptical_key, {}).get(ELLIPTICAL, 0)
            > baseline["confusion"].get(elliptical_key, {}).get(ELLIPTICAL, 0)
            and row["non_target_rejected"] >= baseline["non_target_rejected"]
            and all(row.get(metric, 0) <= baseline.get(metric, 0) for metric in
                    ("cycling_as_elliptical", "wrong_accepted", "stepper_as_elliptical"))
        )
    matched_delays = [confirmed - single for single, confirmed in
                      zip(run_delays["rescue"], run_delays["confirmed_rescue"], strict=True)
                      if single is not None and confirmed is not None]
    return {
        "rescue_vs_confirmed": {
            "matched_elliptical_runs": len(matched_delays),
            "median_additional_seconds": median(matched_delays) if matched_delays else None,
            "elliptical_runs_lost": pooled["rescue"]["elliptical_runs_detected"] - len(matched_delays),
        },
        "complete_windows": total_windows,
        "mixed_or_unlabelled_windows": omitted,
        "pooled": pooled,
        "per_subject": dict(per_subject),
        "subjects_without_timing_coverage": [subject for subject, rows in timelines.items() if not rows],
    }


def evaluate(dsads, realdisp):
    timelines = {}
    decisions = {}
    folds = {}
    for subject in SUBJECTS:
        training, calibration, test = split(dsads, subject)
        timelines[subject] = dsads_timeline(test)
        scored, folds[subject] = score_timelines(training, calibration, {subject: timelines[subject]})
        decisions.update(scored)
    within = report(timelines, decisions, elliptical_activity=14, cycling_activities=(15, 16))
    within["calibration"] = folds

    training = [row for row in dsads if row.subject in range(1, 7)]
    calibration = [row for row in dsads if row.subject in (7, 8)]
    scored, limits = score_timelines(training, calibration, realdisp)
    transfer = report(realdisp, scored, elliptical_activity=32, cycling_activities=(33,), stepper_activity=None)
    transfer["calibration"] = limits
    return {
        "dsads_segments": SEGMENTS,
        "dsads": within,
        "realdisp_self": transfer,
        "passes_both_datasets": {
            name: all(result["pooled"][name]["passes_dataset_criteria"] for result in (within, transfer))
            for name in POLICIES[1:]
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dsads", required=True, type=Path)
    parser.add_argument("--realdisp", required=True, type=Path)
    args = parser.parse_args()
    print(json.dumps(evaluate(load_archive(args.dsads, segments=SEGMENTS), load_timelines(args.realdisp)),
                     indent=2, sort_keys=True))


if __name__ == "__main__":
    main()

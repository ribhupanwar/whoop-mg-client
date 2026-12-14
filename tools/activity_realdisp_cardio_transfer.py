"""Evaluate DSADS-only fits on the independent UCI REALDISP ideal-placement logs."""

import argparse
from collections import Counter
import json
import math
from pathlib import Path
from zipfile import ZipFile

from tools.activity_dsads_cardio_confusions import (
    UNKNOWN, VARIANTS, Window, calibrate, load_archive, predict, summarize,
)
from tools.activity_dsads_cardio_pilot import describe_axes

SUBJECTS = tuple(range(1, 18))
TARGETS = {31: "rowing", 32: "elliptical", 33: "cycling"}
SAMPLE_INTERVAL_US = 20_000
WINDOW_SAMPLES = 250


def read_sample_rows(lines):
    for line in lines:
        # The middle holds unused sensor channels. Validate the full row width.
        columns = line.split()
        if len(columns) != 120:
            raise ValueError("expected 120 columns in REALDISP row")
        seconds, micros = map(float, columns[:2])
        if not seconds.is_integer() or not micros.is_integer() or not 0 <= micros < 1_000_000:
            raise ValueError("invalid REALDISP timestamp")
        timestamp = int(seconds) * 1_000_000 + int(micros)
        activity = int(columns[-1])
        if not 0 <= activity <= 33:
            raise ValueError("unexpected REALDISP activity")
        yield timestamp, activity, columns[2:8]


def sensor_values(fields):
    values = tuple(map(float, fields))
    if not all(map(math.isfinite, values)):
        raise ValueError("nonfinite right-lower-arm sample")
    return values


def describe_frames(frames):
    resampled = [tuple((a + b) / 2 for a, b in zip(left, right))
                 for left, right in zip(frames[::2], frames[1::2])]
    return tuple(describe_axes(list(zip(*resampled))))


def read_windows(lines, subject):
    previous_time = previous_activity = None
    frames = []
    for timestamp, activity, fields in read_sample_rows(lines):
        if activity != previous_activity or timestamp != previous_time + SAMPLE_INTERVAL_US:
            frames.clear()
        previous_time, previous_activity = timestamp, activity
        if activity == 0:
            continue
        frames.append(sensor_values(fields))
        if len(frames) == WINDOW_SAMPLES:
            yield Window(subject, activity, describe_frames(frames), TARGETS.get(activity, UNKNOWN))
            frames.clear()


def load_realdisp(archive, *, placement="ideal"):
    if placement not in ("ideal", "self"):
        raise ValueError("expected ideal or self placement")
    by_subject = {}
    with ZipFile(archive) as source:
        entries = Counter(source.namelist())
        for subject in SUBJECTS:
            path = f"subject{subject}_{placement}.log"
            if entries[path] != 1:
                raise ValueError(f"expected exactly one archive entry for {path}")
            with source.open(path) as log:
                by_subject[subject] = list(read_windows(log, subject))
            if placement == "ideal" and not by_subject[subject]:
                raise ValueError(f"no eligible REALDISP windows in {path}")
    if not any(by_subject.values()):
        raise ValueError(f"no eligible REALDISP windows for {placement} placement")
    return by_subject


def evaluate_transfer(dsads, realdisp):
    training = [row for row in dsads if row.subject in range(1, 7)]
    calibration = [row for row in dsads if row.subject in (7, 8)]
    out = {"source_subjects": {"training": list(range(1, 7)), "calibration": [7, 8]},
           "test_dataset": "UCI REALDISP ideal placement", "test_subjects": list(realdisp), "variants": {}}
    for name, variant in VARIANTS.items():
        objective, k, rank, limits = calibrate(training, calibration, variant)
        scored = {subject: [(row, predict(row, limits)) for row in map(rank, windows)]
                  for subject, windows in realdisp.items()}
        options = {"cycling_activities": (33,), "stepper_activity": None}
        out["variants"][name] = {
            "k": k,
            "limits": limits,
            "calibration_macro_correct_recall": objective,
            "pooled": summarize((row for rows in scored.values() for row in rows), **options),
            "per_subject": {subject: summarize(rows, **options) for subject, rows in scored.items()},
        }
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dsads", required=True, type=Path, help="official UCI DSADS ZIP")
    parser.add_argument("--realdisp", required=True, type=Path, help="official UCI REALDISP ZIP")
    args = parser.parse_args()
    print(json.dumps(evaluate_transfer(load_archive(args.dsads), load_realdisp(args.realdisp)),
                     indent=2, sort_keys=True))


if __name__ == "__main__":
    main()

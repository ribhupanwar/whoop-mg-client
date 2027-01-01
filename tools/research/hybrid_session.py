"""Offline HYROX/gym review. Interval labels and reps are owner evidence only."""

from __future__ import annotations

import argparse
from bisect import bisect_right
from collections import Counter
import json
import math
from pathlib import Path

from whoop.titan_activity_intelligence import (
    TitanMultisportStateMachine, TitanSportSublabel, count_reps_physics_v2,
)


STATIONS = ("ski_erg", "sled_push", "sled_pull", "burpee_broad_jump", "rowing",
            "farmers_carry", "sandbag_lunge", "wall_ball")
LABELS = frozenset((*STATIONS, "run", "gym_set", "rest", "transition", "unknown"))
# Compare broad sports only. A rowing vote is not proof of a race station.
SPORTS = {"run": {"running", "treadmill_running"}, "rowing": {"rowing"},
          "gym_set": {"strength_training"}}


def _time(value):
    if type(value) is not int or value < 0:
        raise ValueError("expected nonnegative integer Unix seconds")
    return value


def _span(row):
    start, end = _time(row["start"]), _time(row["end"])
    if start >= end:
        raise ValueError("empty or reversed interval")
    return start, end


def _number(value):
    return type(value) in (int, float) and math.isfinite(value)


def _bounds(anchors):
    if anchors is None:
        return None
    low, high = anchors["resting"], anchors["maximum"]
    if not (_number(low) and _number(high) and 0 < low < high):
        raise ValueError("invalid personal HR anchors")
    # Same BPM boundaries and maximum inclusion as ios/Strap/Karvonen.swift.
    return [low + pct * (high - low) for pct in (.4, .6, .7, .8, .9, 1)]


def _heart(rows, start, end):
    seconds = {}
    for row in rows:
        t, bpm = _time(row["unix"]), row["bpm"]
        if start <= t < end and row.get("qualified") is True and _number(bpm) and 35 <= bpm <= 220:
            seconds[t] = bpm if seconds.get(t, bpm) == bpm else None
    return seconds


def _replay(windows, start, end):
    machine = TitanMultisportStateMachine()
    previous = start
    for w in windows:
        a, b = _span(w)
        if not previous <= a < b <= end:
            raise ValueError("supply ordered disjoint TITAN windows inside the session")
        confidence = w["confidence"]
        if not (_number(confidence) and 0 <= confidence <= 1 and type(w["active"]) is bool):
            raise ValueError("invalid TITAN vote")
        previous = b
        machine.step(window_start_unix=a, window_end_unix=b - 1, active=w["active"],
                     sport=TitanSportSublabel(w["sport"]), confidence=confidence)
    return machine.finalize()


def _shadow_reps(motion, start, end):
    """Only complete regular grids. Never interpolate a missing tick or use truth as a hint."""
    hz, rows = motion["hz"], motion["samples"]
    if hz not in (25, 50, 100) or len(rows) != (end - start) * hz:
        return None
    for i, row in enumerate(rows):
        if (len(row) != 4 or row[0] != start * 1000 + i * (1000 // hz)
                or not all(_number(x) for x in row[1:])):
            return None
    axes = [[row[i] for row in rows] for i in (1, 2, 3)]
    count, diagnostics = count_reps_physics_v2(*axes, hz=hz)
    return count if diagnostics.get("is_periodic_set") else None


def review(session):
    start, end = _span(session)
    bounds = _bounds(session.get("anchors"))
    hr = _heart(session.get("hr", []), start, end)
    predictions = _replay(session.get("windows", []), start, end)
    times = sorted(hr)
    phases = []
    totals = Counter()
    previous = start
    for phase in session["phases"]:
        a, b = _span(phase)
        label = phase["label"]
        if label not in LABELS or not previous <= a < b <= end:
            raise ValueError("invalid label or unordered, overlapping or outside phase")
        previous = b
        totals[label] += b - a
        stamps = times[bisect_right(times, a - 1):bisect_right(times, b - 1)]
        values = [hr[t] for t in stamps if hr[t] is not None]
        zones = None
        if bounds:
            zones = [0] * 6
            for bpm in values:
                if bpm <= bounds[-1]:
                    zones[bisect_right(bounds[:-1], bpm)] += 1
        reps = phase.get("reps")
        if reps is not None and (type(reps) is not int or reps < 0 or label in
                                 ("rest", "transition", "unknown", "run")):
            raise ValueError("invalid owner rep count")
        distance = phase.get("meters")
        if distance is not None and (not _number(distance) or distance <= 0 or label != "run"):
            raise ValueError("positive distance is supported on run markers only")
        predicted = Counter()
        for segment in predictions:
            overlap = min(segment.end_unix + 1, b) - max(segment.start_unix, a)
            if overlap > 0:
                predicted[segment.sport.value] += overlap
        shadow = None
        if "motion" in phase and label in (*STATIONS, "gym_set"):
            shadow = _shadow_reps(phase["motion"], a, b)
        phases.append(dict(
            start=a, end=b, owner_label=label, seconds=b - a, owner_reps=reps,
            shadow_reps=shadow, rep_error=None if shadow is None or reps is None else shadow - reps,
            run_seconds_per_km=(b - a) * 1000 / distance if distance else None,
            hr_seconds=len(values), disputed_seconds=len(stamps) - len(values),
            missing_hr_seconds=b - a - len(values), mean_bpm=sum(values) / len(values) if values else None,
            zone_seconds_0_to_5=zones, above_max_seconds=len(values) - sum(zones) if zones else None,
            titan_seconds=dict(predicted), unclassified_seconds=b - a - sum(predicted.values()),
            matching_sport_seconds=(sum(predicted[s] for s in SPORTS[label])
                                    if label in SPORTS and session.get("windows") else None),
        ))
    return dict(elapsed_seconds=end - start, unmarked_seconds=end - start - sum(totals.values()),
                owner_seconds=dict(totals), phases=phases,
                titan_segments=[dict(start=s.start_unix, end=s.end_unix + 1, sport=s.sport.value,
                                     confirmation_seconds=(s.confirmed_unix - s.start_unix + 1
                                                           if s.confirmed_unix is not None else None))
                                for s in predictions])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    args = parser.parse_args()
    print(json.dumps(review(json.loads(args.session.read_text(encoding="utf-8"))),
                     indent=2, allow_nan=False))


if __name__ == "__main__":
    main()

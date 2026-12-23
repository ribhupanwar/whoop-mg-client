#!/usr/bin/env python3
"""Generate a synthetic-only native XCTest fixture using real Python sleep code.

No capture argument, archive intake, network access, or production changes.
The macOS job stages a generated XCTest only in its disposable checkout.
"""
import argparse
from datetime import datetime, timedelta, timezone
from hashlib import sha256
import json
from pathlib import Path
import struct
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from whoop.health import _canonical_sleep_rows, detect_sleep
from whoop.records import RecordHeader, V18Sample
from whoop.sleep_stage import stage_sleep


def segment(seconds, hr, motion_mg, state, rr=(), padding=True):
    return dict(seconds=seconds, hr=hr, motion_mg=motion_mg, state=state,
                rr=list(rr), padding=padding)


ACTIVE = segment(900, 86, 90, 3, [698])
QUIET = segment(5400, 56, 4, 2, [1062])
WAKE = segment(1800, 83, 110, 3, [723])
SNAPSHOT = {
    "schema": 1,
    "start_unix": int(datetime(2020, 1, 1, 22, tzinfo=timezone.utc).timestamp()),
    "timezone_offset_seconds": 0,
    "version": 18,
    "flags": 128,
    "subsec_q15": 8192,
    # Each pair differs in exactly one auxiliary field; each case has two
    # records at a single second, so it cannot grow into a real sleep window.
    "selector_probes": [
        dict(name="off_skin_control", hr=0, second_skin_deci_c=None, second_oxygen=None, swift=1),
        dict(name="off_skin_temperature", hr=0, second_skin_deci_c=320, second_oxygen=None, swift=2),
        dict(name="worn_control", hr=56, second_skin_deci_c=None, second_oxygen=None, swift=1),
        dict(name="worn_eligible_oxygen", hr=56, second_skin_deci_c=None, second_oxygen=97, swift=2),
    ],
    "cases": [
        dict(name="still_active", arm="exact", expected_count=0,
             segments=[ACTIVE, ACTIVE, WAKE]),
        dict(name="plain_cross_midnight", arm="exact", expected_count=1,
             segments=[ACTIVE, QUIET, QUIET, WAKE]),
        dict(name="brief_wake_then_resumption", arm="observe", expected_count=1,
             segments=[ACTIVE, QUIET, segment(240, 68, 82, 3), QUIET, WAKE]),
        dict(name="gap_and_missing_motion", arm="observe", expected_count=1,
             segments=[ACTIVE, QUIET, segment(120, None, None, None),
                       segment(300, 56, None, 2, [1062], padding=False), QUIET, WAKE]),
        dict(name="quiet_awake_lead_then_still", arm="observe", expected_count=1,
             segments=[ACTIVE, segment(150, 72, 30, 0), segment(750, 72, 8, 0),
                       segment(600, 59, 6, 1), QUIET, QUIET, WAKE]),
        dict(name="sparse_duplicate_clocks", arm="observe", expected_count=1,
             duplicate_offsets=[901, 6042],
             segments=[ACTIVE, QUIET, QUIET, WAKE]),
    ],
}


def records(snapshot, case):
    start = snapshot["start_unix"]
    index = 0
    duplicates = set(case.get("duplicate_offsets", []))
    for s in case["segments"]:
        for _ in range(s["seconds"]):
            index += 1
            if s["hr"] is None:
                continue
            clock = int(start + index - 1)
            args = dict(heart_rate=s["hr"], rr_intervals_ms=s["rr"], rr_padding_valid=s["padding"],
                        dynamic_accel_g=s["motion_mg"] / 1000 if s["motion_mg"] is not None else None,
                        gravity_g=(0, 0, 1), skin_temp_c=32.0, sleep_state=s["state"])
            yield V18Sample(RecordHeader(snapshot["version"], snapshot["flags"], index, clock,
                                         snapshot["subsec_q15"]), **args)
            if index - 1 in duplicates:
                yield V18Sample(RecordHeader(snapshot["version"], snapshot["flags"], index + 100000,
                                             clock, snapshot["subsec_q15"]), heart_rate=0)


FIELDS = ("rows", "versions", "flags", "recordIndices", "seconds", "q15",
          "hr", "presentMotion", "motionMilliG", "gravityZ", "skinDeciC",
          "state", "rrCount", "rrMilliseconds", "invalidPadding", "worn")


def observations(rows):
    output = dict.fromkeys(FIELDS, 0)
    ordered_hash = sha256()
    for r in rows:
        h = r.header
        values = (1, h.version, h.flags, h.record_index, h.unix, h.subsec_q15, r.heart_rate,
                  int(r.dynamic_accel_g is not None), round((r.dynamic_accel_g or 0) * 1000),
                  round(r.gravity_g[2]) if r.gravity_g is not None else 0,
                  round((r.skin_temp_c or 0) * 10), r.sleep_state or 0,
                  len(r.rr_intervals_ms), sum(r.rr_intervals_ms),
                  int(not r.rr_padding_valid), int(r.wearing))
        for k, value in zip(FIELDS, values, strict=True):
            output[k] += value
        # A fixed signed 64-bit little-endian encoding makes this an ordered,
        # per-input receipt, not merely a total that can conceal row swaps.
        detailed = values + (r.gravity_g is not None, r.skin_temp_c is not None,
                             r.sleep_state is not None, *r.rr_intervals_ms)
        ordered_hash.update(struct.pack("<" + "q" * len(detailed), *detailed))
    return dict(totals=output, ordered_sha256=ordered_hash.hexdigest())


def selector_reference(snapshot):
    reference = {}
    for probe in snapshot["selector_probes"]:
        rows = [
            V18Sample(RecordHeader(snapshot["version"], snapshot["flags"], index,
                                  snapshot["start_unix"], snapshot["subsec_q15"]),
                      heart_rate=probe["hr"],
                      skin_temp_c=probe["second_skin_deci_c"] / 10
                      if index == 2 and probe["second_skin_deci_c"] is not None else None,
                      spo2_candidate_pct=probe["second_oxygen"] if index == 2 else None,
                      spo2_candidate_status="pct" if index == 2 and probe["second_oxygen"] else None)
            for index in (1, 2)
        ]
        selected = _canonical_sleep_rows(rows)
        if len(selected) != 1 or selected[0].header.record_index != 1:
            raise ValueError(f"Python selector changed: {probe['name']}")
        # Canonical selector is the first differing checkpoint on the two
        # positive cases. Still run real Python detector (must never invent a window).
        if detect_sleep(rows):
            raise ValueError(f"One-second fixture incorrectly detected sleep: {probe['name']}")
        reference[probe["name"]] = selected[0].header.record_index
    return reference


def oracle(snapshot):
    reference = {}
    for case in snapshot["cases"]:
        rows = list(records(snapshot, case))
        canonical = _canonical_sleep_rows(rows)
        trace = []
        windows = detect_sleep(rows, trace_sink=trace.append,
                               tz_offset=timedelta(seconds=snapshot["timezone_offset_seconds"]))
        if case["arm"] == "exact" and len(windows) != case["expected_count"]:
            raise ValueError(f"Python {case['name']} changed expected session count")
        if case["arm"] == "observe" and not windows:
            raise ValueError(f"Python {case['name']} produced no observable session")
        fixed_stage = None
        if case["name"] == "plain_cross_midnight":
            fixed = windows[0]  # Swift will stage these exact Python boundaries, independently of its detector.
            staged = stage_sleep(rows, fixed)
            if not staged.segments:
                raise ValueError("Python stage comparison is missing all segments")
            fixed_stage = dict(start=fixed.start_unix, end=fixed.end_unix + 1,
                               wake=staged.wake_min, light=staged.light_min,
                               deep=staged.deep_min, rem=staged.rem_min,
                               epochs=staged.epochs)
        reference[case["name"]] = {
            "fixedStage": fixed_stage,
            "trace": [f"{event.get('gate', '?')}:{event.get('verdict', '?')}" for event in trace[:100]],
            "input": observations(rows),
            "canonical": observations(canonical),
            "windows": [
                dict(start=w.start_unix, end=w.end_unix + 1, duration=w.duration_s,
                     wakeEvents=w.wake_events)
                for w in windows
            ],
        }
    return reference


def compact(data):
    return json.dumps(data, sort_keys=True, separators=(",", ":"), allow_nan=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xctest", type=Path, help="Create a new Swift XCTest source")
    args = parser.parse_args()
    snapshot = compact(SNAPSHOT)
    reference = compact(dict(windows=oracle(SNAPSHOT), selectors=selector_reference(SNAPSHOT)))
    identity = sha256(snapshot.encode("ascii")).hexdigest()
    if args.xctest:
        template = Path(__file__).with_suffix(".swift").read_text(encoding="utf-8")
        for token, value in {"__SLEEP_PHASE3_SNAPSHOT__": snapshot,
                             "__SLEEP_PHASE3_REFERENCE__": reference,
                             "__SLEEP_PHASE3_SHA256__": identity}.items():
            if template.count(token) != 1:
                raise ValueError(f"Expected exactly one template token: {token}")
            template = template.replace(token, value)
        with args.xctest.open("x", encoding="utf-8", newline="\n") as output:
            output.write(template)
    print(compact(dict(scope="synthetic fixture; detector and one fixed-window staging observation", snapshot_sha256=identity,
                       reference=json.loads(reference))))


if __name__ == "__main__":
    main()

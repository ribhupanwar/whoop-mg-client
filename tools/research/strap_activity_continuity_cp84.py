#!/usr/bin/env python3
"""Synthetic STRAP activity continuity/ambiguity diagnostics, CP84–87.
Run with PYTHONPATH pointing to a checkout of the pinned source.
No device data; research-only scorer seam and segmentation ablation.
"""
import json
import sys
from whoop import continuous_activity_intelligence as a
from whoop.records import RecordHeader, V18Sample


def row(t):
    u = 100000 + t
    return V18Sample(header=RecordHeader(version=18, flags=0x80, record_index=u,
                                        unix=u, subsec_q15=0),
                     heart_rate=110, rr_intervals_ms=[], gravity_g=(0, 0, 1),
                     dynamic_accel_g=.10, skin_temp_c=34.0,
                     step_motion_counter=0, activity_class=0,
                     auxiliary_diagnostic_bytes=(0, 0, 0, 0, 0, 210, 0, 0, 0, 123, 64, 64))


def detect(rows):
    assert all(r.wearing for r in rows)
    imu = [a.R21SecondSummary(r.unix, .1, 20.0) for r in rows]
    return a.detect_continuous_workouts(rows, imu)


def describe(sessions):
    return [{"sport": s.sport.value, "start": s.start_unix - 100000,
             "end": s.end_unix - 100000, "span": s.end_unix-s.start_unix+1,
             "paused": s.paused_seconds, "confidence": s.confidence,
             "internal_latency": s.detection_latency_s} for s in sessions]


def split_on_gap(rows, max_pause):
    chunks = []
    for r in rows:
        if not chunks or r.unix-chunks[-1][-1].unix-1 > max_pause:
            chunks.append([])
        chunks[-1].append(r)
    return [s for chunk in chunks for s in detect(chunk)]


def seam(pattern, n):
    original = a._score_window
    def score(w, *args):
        k = pattern((w[0].unix-100000)//15)
        return (k, .95, a.MotionSourceProvenance.R21_PRIMARY, 110, .10, 0, None)
    try:
        a._score_window = score
        return describe(detect([row(t) for t in range(n)]))
    finally:
        a._score_window = original


def main():
    A, B, C = a.SportKind.INDOOR_CYCLING, a.SportKind.ELLIPTICAL, a.SportKind.ROWING
    if "--tie" in sys.argv:
        # 30 windows, exactly 15 of each label, final label A to drain pending buffer.
        print(json.dumps(seam(lambda i: B if (i%2==1 and i!=29) or i==2 else A, 465)))
        return
    for block in (30, 60, 120):
        for gap in (0, 30, 90, 300, 3600):
            rows = [row(t) for i in range(4) for t in range(i*(block+gap), i*(block+gap)+block)]
            print(json.dumps({"block":block,"gap":gap,"observed":len(rows),
                              "original":describe(detect(rows)),
                              "split_ablation":describe(split_on_gap(rows,90))}))
    print(json.dumps({"alternating_shift":seam(lambda i: A if i<12 else B if i%2==0 else C,480),
                      "stable_shift":seam(lambda i: A if i<12 else B,480)}))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""CP83: sensitivity of independent STRAP detector to relative HR timing.
Run with PYTHONPATH pointing at the pinned STRAP checkout. Synthetic inputs
only; this is not physical validation or evidence of vendor implementation.
"""
import json
import whoop.continuous_activity_intelligence as activity
from whoop.records import RecordHeader, V18Sample


def row(t, hr, moving):
    u = 100000 + t
    return V18Sample(
        header=RecordHeader(version=18, flags=0x80, record_index=u, unix=u, subsec_q15=0),
        heart_rate=hr, rr_intervals_ms=[], gravity_g=(0, 0, 1),
        dynamic_accel_g=.10 if moving else .001, skin_temp_c=34.0,
        step_motion_counter=0, activity_class=0,
        auxiliary_diagnostic_bytes=(0, 0, 0, 0, 0, 210, 0, 0, 0, 123 if moving else 0, 64, 64),
    )


def main():
    results = []
    for duration in (240, 300, 600):
        for delay in (0, 30, 60, 120, 180):
            rows = [row(t, 62, False) for t in range(900)]
            rows += [row(900+t, 62 if t < delay else 110, True) for t in range(duration)]
            rows += [row(900+duration+t, 62, False) for t in range(120)]
            assert all(r.wearing for r in rows)
            imu = [activity.R21SecondSummary(r.unix, .10, 20.0) for r in rows[900:900+duration]]
            sessions = activity.detect_continuous_workouts(rows, imu)
            results.append({
                "motion_duration_s": duration,
                "synthetic_hr_step_delay_s": delay,
                "sessions": [
                    {"sport": s.sport.value, "confidence": s.confidence,
                     "start_offset_s": s.start_unix-100900,
                     "end_offset_s": s.end_unix-100900,
                     "detection_latency_s": s.detection_latency_s}
                    for s in sessions
                ]
            })
    print(json.dumps(results, indent=2))


if __name__ == "__main__":
    main()

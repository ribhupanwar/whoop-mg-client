#!/usr/bin/env python3
"""CP68–70 synthetic regression probes for STRAP's own continuous classifier.

Run with PYTHONPATH pointing to the source checkout, e.g.
PYTHONPATH=. python tools/research/firmware_motion_source_cp68.py
Original baseline main: 4cafd3efb455804cfe9f943829f90ad7b895f167.
No vendor binary, personal data, network, or production changes.
The candidate is an in-process ablation, not a proposed validated patch.
"""
from dataclasses import asdict
import json
import whoop.continuous_activity_intelligence as activity
from whoop.records import RecordHeader, V18Sample


def sample(t, steps=0, dyn=.27, gait=1, spectral_bin=0):
    u = 100000 + t
    return V18Sample(
        header=RecordHeader(version=18, flags=0x80, record_index=u, unix=u, subsec_q15=0),
        heart_rate=108, rr_intervals_ms=[550], gravity_g=(0, 0, 1),
        dynamic_accel_g=dyn, step_motion_counter=steps, activity_class=gait,
        auxiliary_diagnostic_bytes=(0, 0, 0, 0, 0, 210, 0, 0, 0, spectral_bin, 64, 64),
    )


def rate_candidate(rows):
    """Elapsed-time ablation only; resets, unknown and long gaps need separate validation."""
    total = elapsed = 0
    prev = None
    for s in rows:
        cur = s.step_motion_counter
        if cur is None or cur < 0:
            prev = None
            continue
        if prev is not None and prev.step_source_provenance == s.step_source_provenance:
            dt = s.unix - prev.unix
            delta = cur - prev.step_motion_counter
            if dt > 0 and 0 <= delta <= 6 * dt:
                total += delta
                elapsed += dt
        prev = s
    return total * 60.0 / elapsed if elapsed else 0.0


def main():
    rate_rows = {}
    for name, times, jump in [
        ("contiguous", range(60), 0),
        ("every_2s", range(0, 60, 2), 0),
        ("every_10s", range(0, 60, 10), 0),
        ("jump_500", range(60), 500),
    ]:
        rows = [sample(t, 100 + 2*t + (jump if t >= 30 else 0)) for t in times]
        rate_rows[name] = {
            "observed_spm": activity._provenance_step_rate_spm(rows),
            "candidate_spm": rate_candidate(rows),
            "count": activity._provenance_step_delta(rows),
            "window_sport": activity._score_window(rows, {}, {}, 62)[0].value,
        }
    full = [sample(t, 100+2*t) for t in range(600)]
    sparse = [row for i, row in enumerate(full) if i % 4 != 3]
    single_r21 = [activity.R21SecondSummary(100150, .27, 0.0)]
    sessions = {
        "full": [asdict(x) for x in activity.detect_continuous_workouts(full)],
        "drop_every_fourth": [asdict(x) for x in activity.detect_continuous_workouts(sparse)],
        "single_r21": [asdict(x) for x in activity.detect_continuous_workouts(full, single_r21)],
    }
    cycling = [sample(t, dyn=.1, gait=0, spectral_bin=123) for t in range(60)]
    motion = {}
    for n in (0, 1, 30, 60):
        r21 = {row.unix: activity.R21SecondSummary(row.unix, .001, 0.0)
               for row in cycling[:n]}
        result = activity._score_window(cycling, r21, {}, 62)
        motion[str(n)] = {"sport": result[0].value, "confidence": result[1],
                          "provenance": result[2].value, "mean_accel": result[4]}
    original = activity._provenance_step_rate_spm
    try:
        activity._provenance_step_rate_spm = rate_candidate
        candidate_sessions = {
            "full": [asdict(x) for x in activity.detect_continuous_workouts(full)],
            "drop_every_fourth": [asdict(x) for x in activity.detect_continuous_workouts(sparse)],
        }
    finally:
        activity._provenance_step_rate_spm = original
    print(json.dumps({"rates": rate_rows, "sessions": sessions, "source_coverage": motion,
                      "candidate_sessions": candidate_sessions}, indent=2))


if __name__ == "__main__":
    main()

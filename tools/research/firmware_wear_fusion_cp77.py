#!/usr/bin/env python3
"""CP77–79: independent STRAP wear-qualified cardio/motion fusion audit.

Run with PYTHONPATH pointing to the source checkout. Executed against main
continuous_activity_intelligence.py blob c4907ebaee2eac5fbdadcf2119abca75a29581b7.
All input is synthetic; no device, user data, network or vendor software.
Ablations are isolated, in-memory research comparisons, never production edits.
"""
import inspect
import json
import sys
import types

import whoop.continuous_activity_intelligence as activity
from whoop.records import RecordHeader, V18Sample


def sample(t, hr=110, dyn=.01, temp=34.0, spectral=123):
    u = 100000 + t
    return V18Sample(
        header=RecordHeader(version=18, flags=0x80, record_index=u, unix=u, subsec_q15=0),
        heart_rate=hr, rr_intervals_ms=[], gravity_g=(0, 0, 1), dynamic_accel_g=dyn,
        skin_temp_c=temp, step_motion_counter=0, activity_class=0,
        auxiliary_diagnostic_bytes=(0, 0, 0, 0, 0, 210, 0, 0, 0, spectral, 64, 64),
    )


def describe(sessions):
    return [{"sport": r.sport.value, "provenance": r.provenance.value,
             "mean_hr_bpm": r.mean_hr_bpm, "confidence": r.confidence,
             "start": r.start_unix, "end": r.end_unix}
            for r in sessions]


def score(rows, imu):
    r = activity._score_window(rows, {x.unix: x for x in imu}, {}, 62)
    return {"sport": r[0].value, "confidence": r[1], "provenance": r[2].value,
            "mean_hr_bpm": r[3], "mean_motion_g": r[4]}


def baseline_ablation(rows, imu):
    # Exact one-line source replacement; fail on changed source rather than
    # silently suggesting a patch still applies. Code is our own STRAP module.
    source = inspect.getsource(activity)
    old = "hrs_b = [float(x.heart_rate) for x in ordered[lo_b:hi_b] if 35 <= x.heart_rate <= 220]"
    new = "hrs_b = [float(x.heart_rate) for x in ordered[lo_b:hi_b] if x.wearing and 35 <= x.heart_rate <= 220]"
    assert source.count(old) == 1, "Baseline implementation changed"
    name = "strap_cp79_baseline_ablation"
    module = types.ModuleType(name)
    module.__file__ = activity.__file__
    sys.modules[name] = module
    try:
        exec(compile(source.replace(old, new), module.__file__, "exec"), module.__dict__)
        return describe(module.detect_continuous_workouts(rows, imu))
    finally:
        sys.modules.pop(name, None)


def main():
    # CP77: 15/30 worn; off-body rows explicitly fail current wearing property
    # even though their HR value is in the numeric range.
    mixed_hr = [sample(t, hr=70, dyn=.10) if t < 15 else
                sample(t, hr=180, dyn=.001, temp=20.0) for t in range(30)]
    worn = [x for x in mixed_hr if x.wearing]
    assert len(worn) == 15
    hr_result = {"wear_count": len(worn), "all": score(mixed_hr, []),
                 "worn_only_window_ablation": score(worn, [])}

    # CP78: 75% worn; only R21 summaries are exactly at non-wear seconds.
    # Same 600-second V18 timeline for both execution paths.
    mixed = [sample(t) if t % 4 < 3 else sample(t, hr=0, dyn=.20, temp=20.0)
             for t in range(600)]
    imu = [activity.R21SecondSummary(x.unix, .10, 20.0) for x in mixed if not x.wearing]
    assert len(imu) == 150 and sum(x.wearing for x in mixed) == 450
    original = activity._score_window
    raw = describe(activity.detect_continuous_workouts(mixed, imu))
    stripped = describe(activity.detect_continuous_workouts(mixed, []))
    try:
        def qualified_window(rows, r21, tag6, resting_hr):
            # Illustrative only: sparse step-rate and baseline qualification
            # are separate issues; preserve outer detection timeline.
            return original([r for r in rows if r.wearing], r21, tag6, resting_hr)
        activity._score_window = qualified_window
        wear_qualified = describe(activity.detect_continuous_workouts(mixed, imu))
    finally:
        activity._score_window = original
    motion_result = {"worn_seconds": 450, "non_wear_r21_seconds": 150,
                     "existing_detector": raw, "without_nonwear_imu": stripped,
                     "wear_qualified_window_ablation": wear_qualified}

    # CP79: only prior context changes. Identical workout telemetry and R21.
    history_worn = [sample(t, hr=62, dyn=.001, spectral=0) for t in range(900)]
    history_off = [sample(t, hr=200, dyn=.001, temp=20.0, spectral=0) for t in range(900)]
    assert all(x.wearing for x in history_worn) and not any(x.wearing for x in history_off)
    baseline = {}
    for n in (240, 300):
        workout = [sample(t, hr=100, dyn=.10) for t in range(900, 900+n)]
        r21 = [activity.R21SecondSummary(x.unix, .10, 20.0) for x in workout]
        baseline[str(n)] = {
            "with_wear_history": describe(activity.detect_continuous_workouts(history_worn+workout, r21)),
            "with_nonwear_history": describe(activity.detect_continuous_workouts(history_off+workout, r21)),
            "with_nonwear_history_qualified_baseline": baseline_ablation(history_off+workout, r21),
        }
    print(json.dumps({"hr_fusion": hr_result, "motion_fusion": motion_result,
                      "baseline_context": baseline}, indent=2))


if __name__ == "__main__":
    main()

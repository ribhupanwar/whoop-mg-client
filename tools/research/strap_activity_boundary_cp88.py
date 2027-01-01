#!/usr/bin/env python3
"""CP88-90: original independent STRAP detector boundary/pause probes.
Synthetic, not real exercise observations. Run with the pinned checkout and
the CP84 reproducer available as a sibling research module.
"""
import dataclasses
import inspect
import json
import sys
import types
from whoop import continuous_activity_intelligence as a
try:
    from strap_activity_continuity_cp84 import row, describe
except ImportError:
    from cp84_activity_continuity import row, describe


def synthetic_transition(n, missing=()):
    rows = [
        dataclasses.replace(row(t), dynamic_accel_g=.17, step_motion_counter=2*(t-180))
        if t >= 180 else row(t)
        for t in range(180+n) if t not in missing
    ]
    imu = [a.R21SecondSummary(r.unix,.17,50.0) if r.unix>=100180
           else a.R21SecondSummary(r.unix,.10,20.0) for r in rows]
    assert all(r.wearing for r in rows)
    return rows, imu


def overlap(s):
    return sum(max(0, x.end_unix-y.start_unix+1) for x,y in zip(s,s[1:]))


def boundary_ablation(rows, imu):
    source = inspect.getsource(a)
    old = 'min_i = pos_map.get(last_emitted_end + 1, 0) if last_emitted_end > 0 else 0'
    assert source.count(old) == 1, 'Pinned source changed'
    # Research-only ordered lower bound. No change to checked-in source.
    new = 'min_i = __import__("bisect").bisect_right([s.unix for s in ordered], last_emitted_end) if last_emitted_end > 0 else 0'
    name = 'strap_cp88_boundary_ablation'
    module = types.ModuleType(name)
    module.__file__ = a.__file__
    sys.modules[name] = module
    try:
        exec(compile(source.replace(old, new), module.__file__, 'exec'), module.__dict__)
        return module.detect_continuous_workouts(rows, imu)
    finally:
        sys.modules.pop(name, None)


def pause_probe(inactive, indices):
    original = a._score_window
    def score(w,*args):
        i = (w[0].unix-100000)//15
        k = inactive if i in indices else a.SportKind.INDOOR_CYCLING
        return (k,.95,a.MotionSourceProvenance.R21_PRIMARY,110,.10,0,None)
    rows = [row(t) for t in range(300)]
    imu = [a.R21SecondSummary(r.unix,.1,20) for r in rows]
    try:
        a._score_window = score
        return describe(a.detect_continuous_workouts(rows, imu))
    finally:
        a._score_window = original


def main():
    for missing in ([], [194], [195], [196], list(range(195,200)), list(range(195,210))):
        rows, imu = synthetic_transition(300, missing)
        initial = a.detect_continuous_workouts(rows, imu)
        revised = boundary_ablation(rows, imu)
        print(json.dumps({'missing_offsets':missing, 'original':describe(initial),
                          'original_overlap_s':overlap(initial),
                          'ablation':describe(revised), 'ablation_overlap_s':overlap(revised)}))
    for n in (15,30,45,60,75,90,105,120,150):
        rows, imu = synthetic_transition(n)
        ss = a.detect_continuous_workouts(rows,imu)
        print(json.dumps({'terminal_motion_s':n,'result':describe(ss),
                          'unrepresented_tail_s':rows[-1].unix-max(s.end_unix for s in ss)}))
    for k in (a.SportKind.UNKNOWN,a.SportKind.STATIONARY_REST):
        for indices in ([1],[5],[1,3],[5,7],[1,3,5,7]):
            print(json.dumps({'inactive_label':k.value,'inactive_window_indices':indices,
                              'result':pause_probe(k,indices)}))


if __name__ == '__main__':
    main()

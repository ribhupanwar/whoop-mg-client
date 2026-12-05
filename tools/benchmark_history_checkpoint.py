#!/usr/bin/env python3
"""Synthetic benchmark: full-window reload per checkpoint vs bounded incremental window.

Models the iOS pattern (mergeReportingProgress -> recentSamples decodes the whole
window every checkpoint) against the bounded delta model in whoop/history_window.py.
Measures wall time and peak Python allocations (tracemalloc). This is a relative
algorithmic benchmark, NOT iOS CPU or RSS, and must not be quoted as device data.
"""

import json
import time
import tracemalloc

from whoop.history_window import BoundedHistoryWindow

T0 = 1_780_000_000


def make_rows(total):
    return [(T0 + i, json.dumps({"heart_rate": 60 + i % 40, "rr_intervals_ms": [800 + i % 50],
                                 "record_index": i, "dynamic_accel_g": None,
                                 "step_cadence": None, "skin_temp_c": None}))
            for i in range(total)]


def full_reload(rows, checkpoints, per_checkpoint, window_s):
    retained = []
    for c in range(1, checkpoints + 1):
        seen = rows[: c * per_checkpoint]
        newest = seen[-1][0]
        floor = newest - window_s
        # Mirrors recentSamples(): decode every row in the window, rebuild the array.
        retained = [(u, json.loads(p)) for u, p in seen if u >= floor]
    return retained


def incremental(rows, checkpoints, per_checkpoint, window_s):
    win = BoundedHistoryWindow(window_s=window_s)  # default historical_record_prefers
    for c in range(checkpoints):
        chunk = rows[c * per_checkpoint:(c + 1) * per_checkpoint]
        win.apply([(u, json.loads(p)) for u, p in chunk])
    return win.snapshot()


def measure(fn, *args):
    tracemalloc.start()
    t = time.perf_counter()
    out = fn(*args)
    elapsed = time.perf_counter() - t
    _, peak = tracemalloc.get_traced_memory()
    tracemalloc.stop()
    return out, elapsed, peak


def main():
    window_s = 10_000
    checkpoints, per_checkpoint = 150, 100
    rows = make_rows(checkpoints * per_checkpoint)

    full_out, full_t, full_peak = measure(full_reload, rows, checkpoints, per_checkpoint, window_s)
    inc_out, inc_t, inc_peak = measure(incremental, rows, checkpoints, per_checkpoint, window_s)

    decoded_full = [(u, p) for u, p in full_out]
    integrity_ok = decoded_full == inc_out
    print(f"rows={len(rows)} window_s={window_s} checkpoints={checkpoints} per_checkpoint={per_checkpoint}")
    print(f"full_reload  time={full_t:.3f}s peak_alloc={full_peak/1e6:.2f}MB window_rows={len(full_out)}")
    print(f"incremental  time={inc_t:.3f}s peak_alloc={inc_peak/1e6:.2f}MB window_rows={len(inc_out)}")
    print(f"speedup={full_t/inc_t:.1f}x peak_ratio={full_peak/max(inc_peak,1):.1f}x integrity_equal={integrity_ok}")
    return 0 if integrity_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())

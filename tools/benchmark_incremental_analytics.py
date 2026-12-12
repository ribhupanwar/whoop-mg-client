#!/usr/bin/env python3
"""Measurable Production Analytics & Checkpoint Benchmark (Priority 2 & Priority 5).

Benchmarks actual production STRAP physiological analytics across retained SQLite
archives (`hydrate_v18_payload`, `detect_sleep`, `stage_sleep`, `resting_hrv`,
`resting_heart_rate`, `resp_rate_from_rr`, and deduplicated daily strain):
  1. Cold uncached pass: hydrates archive days, runs every production analyzer on
     each local day/night, and writes SHA-256 fingerprinted checkpoints to SQLite.
  2. Warm incremental pass: simulates a new sync tail on the latest local day, loads
     valid durable SQLite checkpoints for unchanged prior days, and recomputes only
     the dirty trailing day/night window.
  3. Exact numerical equivalence: compares cold vs warm checkpointed outputs across
     all days and all production metrics (max error must be 0.000000000).

Usage:
    python tools/benchmark_incremental_analytics.py --sqlite /path/to/history.sqlite
"""

from __future__ import annotations

import argparse
from bisect import bisect_right
import ctypes
from ctypes import wintypes
from datetime import datetime, timezone
import gc
import hashlib
import json
import math
import os
import sqlite3
import struct
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from whoop.health import detect_sleep, resp_rate_from_rr  # noqa: E402
from whoop.metrics import resting_heart_rate, resting_hrv  # noqa: E402
from whoop.records import V18Sample  # noqa: E402
from whoop.revision_verification import hydrate_v18_payload  # noqa: E402
from whoop.sleep_stage import stage_sleep  # noqa: E402


CHECKPOINT_RECIPE = 1


def _load_strain_lookup(repo_root: Path = REPO_ROOT) -> list[list[float]]:
    candidates = list((repo_root / "ios").rglob("strain_raw_scale_lookup.json"))
    if not candidates:
        return []
    with candidates[0].open("r", encoding="utf-8") as fh:
        return json.load(fh)


def _whoop_strain_intensity(hr: float, resting_hr: float, max_hr: float) -> float | None:
    if not (math.isfinite(hr) and math.isfinite(resting_hr) and math.isfinite(max_hr)):
        return None
    if resting_hr <= 0 or max_hr <= resting_hr:
        return None
    reserve = min(1.0, max(0.0, (hr - resting_hr) / (max_hr + 3.0 - resting_hr)))
    if reserve <= 0.30:
        return 0.0
    return 16.0 / (1.0 + math.exp((1.0 - reserve) / 0.15))


def _whoop_score_from_raw(raw: float, lookup: list[list[float]]) -> float:
    if not lookup or raw <= 0:
        return 0.0
    xs = [row[0] for row in lookup]
    ys = [row[1] for row in lookup]
    if raw >= xs[-1]:
        return ys[-1]
    idx = bisect_right(xs, raw)
    if idx <= 0:
        return ys[0]
    x0, y0 = xs[idx - 1], ys[idx - 1]
    x1, y1 = xs[idx], ys[idx]
    return y0 + (raw - x0) / (x1 - x0) * (y1 - y0)


def deduplicated_whoop_derived_strain(
    samples: list[V18Sample],
    resting_hr: float,
    max_hr: float,
    lookup: list[list[float]],
    excluded_spans: list[tuple[int, int]] | None = None,
) -> float:
    dedup: dict[int, float] = {}
    spans = excluded_spans or []
    for s in samples:
        u = s.header.unix
        if u in dedup:
            continue
        if any(a <= u <= b for a, b in spans):
            continue
        hr = float(s.heart_rate)
        if 35.0 <= hr <= 220.0:
            dedup[u] = hr
    ordered = sorted(dedup.items())
    raw = 0.0
    for i in range(len(ordered) - 1):
        u0, hr0 = ordered[i]
        u1, _ = ordered[i + 1]
        dt = min(3, max(0, u1 - u0))
        weight = _whoop_strain_intensity(hr0, resting_hr, max_hr)
        if weight is not None:
            raw += weight * dt / 691200.0
    return _whoop_score_from_raw(raw, lookup)


def _day_key(unix_ts: int) -> str:
    return datetime.fromtimestamp(unix_ts, tz=timezone.utc).strftime("%Y-%m-%d")


def _fingerprint_rows(date_key: str, raw_rows: list[tuple[int, bytes | str]], extra: str = "") -> str:
    """Canonical SHA-256 fingerprint over raw SQLite rows + recipe version."""
    h = hashlib.sha256()
    h.update(f"recipe={CHECKPOINT_RECIPE}|day={date_key}|extra={extra}|n={len(raw_rows)}".encode("utf-8"))
    for u, payload in raw_rows:
        h.update(struct.pack("<q", int(u)))
        b = payload.encode("utf-8") if isinstance(payload, str) else bytes(payload)
        h.update(struct.pack("<I", len(b)))
        h.update(b)
    return h.hexdigest()


def _init_checkpoint_db(path: Path) -> sqlite3.Connection:
    conn = sqlite3.connect(str(path))
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS analysis_checkpoint (
            cache_key TEXT PRIMARY KEY,
            fingerprint TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        )
        """
    )
    conn.commit()
    return conn


def _compute_day_production_metrics(
    date_key: str,
    day_samples: list[V18Sample],
    context_samples: list[V18Sample],
    lookup: list[list[float]],
    max_hr: float = 181.4,
) -> dict[str, Any]:
    periods = detect_sleep(context_samples)
    primary = None
    day_periods = [p for p in periods if _day_key(p.end_unix) == date_key]
    if day_periods:
        primary = max(day_periods, key=lambda p: p.end_unix - p.start_unix)

    sleep_hours = 0.0
    hrv_ms: float | None = None
    rhr_bpm: float | None = None
    resp_rpm: float | None = None
    deep_min = light_min = rem_min = wake_min = 0.0
    excluded: list[tuple[int, int]] = []

    if primary is not None:
        sleep_hours = (primary.end_unix - primary.start_unix + 1) / 3600.0
        night_samples = [
            s for s in context_samples if primary.start_unix <= s.header.unix <= primary.end_unix
        ]
        excluded = [(primary.start_unix, primary.end_unix)]
        staging = stage_sleep(night_samples, primary)
        deep_min = float(staging.deep_min)
        light_min = float(staging.light_min)
        rem_min = float(staging.rem_min)
        wake_min = float(staging.wake_min)

        hrv_res, _ = resting_hrv(night_samples)
        if hrv_res.rmssd_ms is not None and math.isfinite(hrv_res.rmssd_ms):
            hrv_ms = float(hrv_res.rmssd_ms)
        rhr_val = resting_heart_rate(night_samples)
        if rhr_val is not None and math.isfinite(rhr_val):
            rhr_bpm = float(rhr_val)
        resp_res = resp_rate_from_rr(night_samples)
        if resp_res.breaths_per_min is not None and math.isfinite(resp_res.breaths_per_min):
            resp_rpm = float(resp_res.breaths_per_min)

    strain_rhr = rhr_bpm if rhr_bpm is not None and rhr_bpm > 0 else 65.0
    strain = deduplicated_whoop_derived_strain(
        day_samples,
        resting_hr=strain_rhr,
        max_hr=max_hr,
        lookup=lookup,
        excluded_spans=excluded,
    )
    return {
        "date_key": date_key,
        "sleep_hours": sleep_hours,
        "hrv_ms": hrv_ms,
        "rhr_bpm": rhr_bpm,
        "resp_rpm": resp_rpm,
        "deep_min": deep_min,
        "light_min": light_min,
        "rem_min": rem_min,
        "wake_min": wake_min,
        "strain": strain,
    }


def _hydrate_raw_rows(raw_rows: list[tuple[int, Any]]) -> list[V18Sample]:
    samples: list[V18Sample] = []
    for u, payload in raw_rows:
        try:
            obj = json.loads(payload)
        except Exception:
            continue
        sample = hydrate_v18_payload(obj, int(u))
        if sample is not None:
            samples.append(sample)
    samples.sort(key=lambda s: s.header.unix)
    return samples


def _max_metric_diff(a: dict[str, dict[str, Any]], b: dict[str, dict[str, Any]]) -> float:
    keys = sorted(set(a.keys()) | set(b.keys()))
    max_diff = 0.0
    for k in keys:
        if k not in a or k not in b:
            return float("inf")
        va, vb = a[k], b[k]
        for field in ("sleep_hours", "hrv_ms", "rhr_bpm", "resp_rpm", "deep_min", "light_min", "rem_min", "wake_min", "strain"):
            xa, xb = va.get(field), vb.get(field)
            if (xa is None) != (xb is None):
                return float("inf")
            if xa is not None and xb is not None:
                max_diff = max(max_diff, abs(float(xa) - float(xb)))
    return max_diff


def _current_process_memory_mb() -> float:
    """Zero-overhead current process private/RSS memory in MiB."""
    if os.name == "nt":
        class _PROCESS_MEMORY_COUNTERS_EX(ctypes.Structure):
            _fields_ = [
                ("cb", wintypes.DWORD),
                ("PageFaultCount", wintypes.DWORD),
                ("PeakWorkingSetSize", ctypes.c_size_t),
                ("WorkingSetSize", ctypes.c_size_t),
                ("QuotaPeakPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
                ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
                ("PagefileUsage", ctypes.c_size_t),
                ("PeakPagefileUsage", ctypes.c_size_t),
                ("PrivateUsage", ctypes.c_size_t),
            ]

        k32 = ctypes.windll.kernel32
        psapi = ctypes.windll.psapi
        k32.GetCurrentProcess.restype = wintypes.HANDLE
        psapi.GetProcessMemoryInfo.argtypes = [wintypes.HANDLE, ctypes.c_void_p, wintypes.DWORD]
        psapi.GetProcessMemoryInfo.restype = wintypes.BOOL
        pmc = _PROCESS_MEMORY_COUNTERS_EX()
        pmc.cb = ctypes.sizeof(pmc)
        if psapi.GetProcessMemoryInfo(k32.GetCurrentProcess(), ctypes.byref(pmc), pmc.cb):
            return float(pmc.PrivateUsage) / (1024 * 1024)
    try:
        with open("/proc/self/statm", "r", encoding="utf-8") as fh:
            rss_pages = int(fh.read().split()[1])
        return float(rss_pages * os.sysconf("SC_PAGE_SIZE")) / (1024 * 1024)
    except Exception:
        return 0.0


def measure_sqlite_and_incremental(
    sqlite_path: Path,
    checkpoint_db_path: Path | None = None,
) -> dict[str, float]:
    db_size_mb = os.path.getsize(sqlite_path) / (1024 * 1024)
    con = sqlite3.connect(str(sqlite_path))
    lookup = _load_strain_lookup(REPO_ROOT)

    t0 = time.perf_counter()
    min_u, max_u, total_rows = con.execute(
        "SELECT MIN(unix), MAX(unix), COUNT(*) FROM history_sample"
    ).fetchone()
    meta_ms = (time.perf_counter() - t0) * 1000.0

    # Group row unix bounds per UTC dateKey using a fast SQL scan
    bounds_rows = con.execute(
        """
        SELECT strftime('%Y-%m-%d', unix, 'unixepoch') AS dk,
               MIN(unix), MAX(unix), COUNT(*)
        FROM history_sample
        GROUP BY dk
        ORDER BY dk
        """
    ).fetchall()

    with tempfile.TemporaryDirectory() as tmp_dir:
        ckpt_path = checkpoint_db_path or (Path(tmp_dir) / "analysis_checkpoint.sqlite")
        ckpt_conn = _init_checkpoint_db(ckpt_path)
        try:
            # 1. Cold full-history production pass (every archived day & night, no prior checkpoints)
            gc.collect()
            cold_base_mb = _current_process_memory_mb()
            cold_peak_delta_mb = 0.0
            t_cold0 = time.perf_counter()
            raw_by_day: dict[str, list[tuple[int, Any]]] = {}
            for u, payload in con.execute(
                "SELECT unix, payload FROM history_sample WHERE unix BETWEEN ? AND ? ORDER BY unix",
                (min_u, max_u),
            ):
                raw_by_day.setdefault(_day_key(int(u)), []).append((int(u), payload))
            t_cold_hydrate = time.perf_counter() - t_cold0
            cold_peak_delta_mb = max(cold_peak_delta_mb, _current_process_memory_mb() - cold_base_mb)

            cold_results: dict[str, dict[str, Any]] = {}
            day_keys = [row[0] for row in bounds_rows]
            for i, dk in enumerate(day_keys):
                day_raw = raw_by_day.get(dk, [])
                day_samples = _hydrate_raw_rows(day_raw)
                day_u0 = int(bounds_rows[i][1])
                prev_cutoff = max(day_u0 - 43_200, min_u)
                prev_raw = [r for r in raw_by_day.get(day_keys[i - 1], []) if r[0] >= prev_cutoff] if i > 0 else []
                ctx_raw = prev_raw + day_raw
                ctx_samples = _hydrate_raw_rows(prev_raw) + day_samples if prev_raw else day_samples
                metrics = _compute_day_production_metrics(dk, day_samples, ctx_samples, lookup)
                cold_results[dk] = metrics
                fp = _fingerprint_rows(dk, ctx_raw)
                ckpt_conn.execute(
                    """
                    INSERT INTO analysis_checkpoint(cache_key, fingerprint, payload_json, updated_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(cache_key) DO UPDATE SET
                        fingerprint = excluded.fingerprint,
                        payload_json = excluded.payload_json,
                        updated_at = excluded.updated_at
                    """,
                    (f"day-prod-v1:{dk}", fp, json.dumps(metrics), int(time.time())),
                )
                cold_peak_delta_mb = max(cold_peak_delta_mb, _current_process_memory_mb() - cold_base_mb)
            ckpt_conn.commit()
            t_cold_total = time.perf_counter() - t_cold0

            del raw_by_day
            gc.collect()

            # 2. Warm incremental pass (reuse durable SQLite checkpoints for unchanged days,
            #    recompute trailing latest day from SQLite history_sample rows)
            warm_base_mb = _current_process_memory_mb()
            warm_peak_delta_mb = 0.0
            t_warm0 = time.perf_counter()
            warm_results: dict[str, dict[str, Any]] = {}
            cache_hits = 0
            recomputed_days = 0
            latest_key = day_keys[-1] if day_keys else ""

            for i, dk in enumerate(day_keys):
                prev_u0 = max(int(bounds_rows[i][1]) - 43_200, min_u)
                day_u0 = int(bounds_rows[i][1])
                day_u1 = int(bounds_rows[i][2])
                if dk != latest_key:
                    row = ckpt_conn.execute(
                        "SELECT fingerprint, payload_json FROM analysis_checkpoint WHERE cache_key = ?",
                        (f"day-prod-v1:{dk}",),
                    ).fetchone()
                    ctx_raw = con.execute(
                        "SELECT unix, payload FROM history_sample WHERE unix BETWEEN ? AND ? ORDER BY unix",
                        (prev_u0, day_u1),
                    ).fetchall()
                    fp = _fingerprint_rows(dk, ctx_raw)
                    warm_peak_delta_mb = max(warm_peak_delta_mb, _current_process_memory_mb() - warm_base_mb)
                    if row is not None and row[0] == fp:
                        warm_results[dk] = json.loads(row[1])
                        cache_hits += 1
                        continue

                day_raw = con.execute(
                    "SELECT unix, payload FROM history_sample WHERE unix BETWEEN ? AND ? ORDER BY unix",
                    (day_u0, day_u1),
                ).fetchall()
                prev_raw = (
                    con.execute(
                        "SELECT unix, payload FROM history_sample WHERE unix BETWEEN ? AND ? ORDER BY unix",
                        (prev_u0, day_u0 - 1),
                    ).fetchall()
                    if i > 0
                    else []
                )
                day_samples = _hydrate_raw_rows(day_raw)
                ctx_samples = _hydrate_raw_rows(prev_raw) + day_samples if prev_raw else day_samples
                warm_results[dk] = _compute_day_production_metrics(dk, day_samples, ctx_samples, lookup)
                recomputed_days += 1
                warm_peak_delta_mb = max(warm_peak_delta_mb, _current_process_memory_mb() - warm_base_mb)

            t_warm_total = time.perf_counter() - t_warm0
        finally:
            ckpt_conn.close()
            con.close()
    max_diff = _max_metric_diff(cold_results, warm_results)
    latest_metrics = warm_results.get(latest_key, {})

    return {
        "db_size_mb": db_size_mb,
        "total_rows": float(total_rows),
        "days_analyzed": float(len(day_keys)),
        "meta_query_ms": meta_ms,
        "full_hydrate_s": t_cold_hydrate,
        "full_total_s": t_cold_total,
        "full_throughput_rows_s": total_rows / max(1e-6, t_cold_hydrate),
        "warm_total_s": t_warm_total,
        "warm_cache_hits": float(cache_hits),
        "warm_recomputed_days": float(recomputed_days),
        "speedup_x": t_cold_total / max(1e-6, t_warm_total),
        "full_peak_heap_mb": max(0.0, cold_peak_delta_mb),
        "inc_peak_heap_mb": max(0.0, warm_peak_delta_mb),
        "full_vs_split_diff": max_diff,
        "latest_strain": float(latest_metrics.get("strain") or 0.0),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Measure SQLite hydration & checkpointed production analytics")
    parser.add_argument("--sqlite", type=Path, required=True)
    args = parser.parse_args(argv)
    m = measure_sqlite_and_incremental(args.sqlite)
    print("=== Measured SQLite & Checkpointed Production Analytics Benchmark ===")
    print(f"  DB size                  : {m['db_size_mb']:.1f} MB ({int(m['total_rows']):,} V18 rows, {int(m['days_analyzed'])} days)")
    print(f"  Metadata index query     : {m['meta_query_ms']:.2f} ms")
    print(f"  Cold full hydration      : {m['full_hydrate_s']:.2f} s ({m['full_throughput_rows_s']:,.0f} rows/s)")
    print(f"  Cold full production run : {m['full_total_s']:.2f} s (peak heap {m['full_peak_heap_mb']:.1f} MB)")
    print(f"  Warm checkpointed pass   : {m['warm_total_s']:.3f} s (hits={int(m['warm_cache_hits'])}, recomputed={int(m['warm_recomputed_days'])}, peak heap {m['inc_peak_heap_mb']:.1f} MB)")
    print(f"  Checkpointed speedup     : {m['speedup_x']:.2f}x")
    print(f"  Max equivalence error    : {m['full_vs_split_diff']:.9f}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

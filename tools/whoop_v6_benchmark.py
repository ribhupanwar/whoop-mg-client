#!/usr/bin/env python3
"""Reusable WHOOP-vs-STRAP Reference Accuracy Benchmark & Replay Tool (V6).

Aligns a user-supplied WHOOP export ZIP (`physiological_cycles.csv`,
`sleeps.csv`, `workouts.csv`) against a STRAP diagnostic ZIP and/or SQLite
`history.sqlite` archive without committing or hardcoding any private data.

Usage:
    python tools/whoop_v6_benchmark.py \
        --whoop-zip /path/to/my_whoop_data.zip \
        --diag-zip /path/to/STRAP-diagnostics.zip \
        --sqlite /path/to/readonly_history.sqlite \
        --held-out-days 6
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import math
import plistlib
import sqlite3
import statistics
import sys
import zipfile
from bisect import bisect_right
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from whoop.health import SleepPeriod, strain_score
from whoop.metrics import whoop_strain_intensity
from whoop.records import RecordHeader, V18Sample


@dataclass(frozen=True)
class ErrorSummary:
    n: int
    mae: float | None
    med_ae: float | None
    bias: float | None

    def format(self) -> str:
        if self.n == 0 or self.mae is None or self.med_ae is None or self.bias is None:
            return "n=0"
        return f"n={self.n:2d} MAE={self.mae:5.2f} MedAE={self.med_ae:5.2f} Bias={self.bias:+6.2f}"


def summarize_errors(diffs: list[float]) -> ErrorSummary:
    if not diffs:
        return ErrorSummary(n=0, mae=None, med_ae=None, bias=None)
    abs_err = [abs(x) for x in diffs]
    return ErrorSummary(
        n=len(diffs),
        mae=statistics.mean(abs_err),
        med_ae=statistics.median(abs_err),
        bias=statistics.mean(diffs),
    )


def parse_whoop_timezone(tz_str: str) -> timezone:
    cleaned = (tz_str or "UTC").strip().upper().replace("UTC", "")
    if not cleaned or cleaned == "Z":
        return timezone.utc
    sign = -1 if cleaned.startswith("-") else 1
    parts = cleaned.lstrip("+-").split(":")
    hours = int(parts[0])
    minutes = int(parts[1]) if len(parts) > 1 else 0
    return timezone(timedelta(minutes=sign * (hours * 60 + minutes)))


def parse_whoop_timestamp(ts_str: str, tz_str: str) -> int | None:
    if not ts_str or not ts_str.strip():
        return None
    dt = datetime.strptime(ts_str.strip(), "%Y-%m-%d %H:%M:%S").replace(
        tzinfo=parse_whoop_timezone(tz_str)
    )
    return int(dt.timestamp())


def parse_float(value: object) -> float | None:
    if value is None or str(value).strip() == "":
        return None
    try:
        num = float(value)
        return num if math.isfinite(num) else None
    except (TypeError, ValueError):
        return None


def reserve_chronological_held_out(date_keys: list[str], held_out_days: int) -> set[str]:
    ordered = sorted(set(date_keys))
    if held_out_days <= 0 or not ordered:
        return set()
    return set(ordered[-min(held_out_days, len(ordered)):])


def load_strain_lookup(repo_root: Path = REPO_ROOT) -> list[list[float]]:
    candidates = list((repo_root / "ios").rglob("strain_raw_scale_lookup.json"))
    if not candidates:
        return []
    with candidates[0].open("r", encoding="utf-8") as fh:
        return json.load(fh)


def whoop_score_from_raw(raw: float, lookup: list[list[float]]) -> float:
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


def banister_trimp_points(
    pts: list[tuple[int, float]],
    resting_hr: float,
    max_hr: float,
    sex: str = "male",
) -> float:
    a, b = (0.64, 1.92) if sex.lower() != "female" else (0.86, 1.67)
    denom = max_hr - resting_hr
    if denom <= 0 or len(pts) < 2:
        return 0.0
    total = 0.0
    for i in range(len(pts) - 1):
        u0, hr0 = pts[i]
        u1, _ = pts[i + 1]
        dt = u1 - u0
        if dt <= 0 or dt > 30:
            continue
        hrr = max(0.0, min(1.0, (hr0 - resting_hr) / denom))
        total += (dt / 60.0) * hrr * a * math.exp(b * hrr)
    return total


def deduplicated_whoop_derived_strain(
    pts: list[tuple[int, float]],
    resting_hr: float,
    max_hr: float,
    lookup: list[list[float]],
) -> float:
    dedup: dict[int, float] = {}
    for unix, hr in pts:
        if unix not in dedup and 35.0 <= hr <= 220.0:
            dedup[unix] = hr
    ordered = sorted(dedup.items())
    raw = 0.0
    for i in range(len(ordered) - 1):
        u0, hr0 = ordered[i]
        u1, _ = ordered[i + 1]
        dt = min(3, max(0, u1 - u0))
        weight = whoop_strain_intensity(hr0, resting_hr, max_hr)
        if weight is not None:
            raw += weight * dt / 691200.0
    return whoop_score_from_raw(raw, lookup)


def run_benchmark(
    whoop_zip: Path,
    diag_zip: Path,
    sqlite_path: Path,
    held_out_days: int = 6,
    min_awake_hours: float = 10.0,
) -> dict[str, ErrorSummary]:
    lookup = load_strain_lookup()
    with zipfile.ZipFile(whoop_zip) as zf:
        cycles = list(csv.DictReader(io.StringIO(zf.read("physiological_cycles.csv").decode("utf-8-sig"))))
    with zipfile.ZipFile(diag_zip) as zf:
        plist = plistlib.loads(zf.read("persisted-records.plist"))
    settings = json.loads(plist["strap.settings.v1"].decode("utf-8"))
    strap_days = {d["dateKey"]: d for d in json.loads(plist["strap.days.v1"].decode("utf-8"))}

    age = settings.get("age") or 30
    max_hr = float(settings.get("maxHROverride") or (208.0 - 0.7 * age))
    sex = str(settings.get("sex") or "male").lower()

    con = sqlite3.connect(str(sqlite_path))
    min_u, max_u = con.execute("SELECT MIN(unix), MAX(unix) FROM history_sample").fetchone()

    matched_keys: list[str] = []
    cycle_rows = []
    for row in reversed(cycles):
        tz = row.get("Cycle timezone", "UTC")
        cs = parse_whoop_timestamp(row.get("Cycle start time", ""), tz)
        ce = parse_whoop_timestamp(row.get("Cycle end time", ""), tz)
        w_onset = parse_whoop_timestamp(row.get("Sleep onset", ""), tz)
        w_wake = parse_whoop_timestamp(row.get("Wake onset", ""), tz)
        if cs is None or w_wake is None or w_wake < min_u or cs > max_u:
            continue
        if ce is None:
            ce = min(max_u, cs + 86400)
        dk = datetime.fromtimestamp(w_wake, tz=parse_whoop_timezone(tz)).strftime("%Y-%m-%d")
        matched_keys.append(dk)
        cycle_rows.append((dk, cs, ce, w_onset, w_wake, row))

    held_out = reserve_chronological_held_out(matched_keys, held_out_days)
    buckets: dict[str, list[float]] = {
        "rhr": [],
        "hrv": [],
        "spo2_v2": [],
        "spo2_v2_ho": [],
        "skin_temp": [],
        "skin_temp_ho": [],
        "strain_persisted": [],
        "strain_wds": [],
        "strain_wds_ho": [],
        "strain_trimp": [],
        "strain_trimp_ho": [],
    }

    for dk, cs, ce, w_onset, w_wake, row in cycle_rows:
        is_ho = dk in held_out
        sd = strap_days.get(dk)
        w_rhr = parse_float(row.get("Resting heart rate (bpm)"))
        w_hrv = parse_float(row.get("Heart rate variability (ms)"))
        w_strain = parse_float(row.get("Day Strain"))
        w_temp = parse_float(row.get("Skin temp (celsius)"))
        w_spo2 = parse_float(row.get("Blood oxygen %"))

        if sd:
            if w_rhr is not None and sd.get("restingHR") is not None:
                buckets["rhr"].append(float(sd["restingHR"]) - w_rhr)
            if w_hrv is not None and sd.get("lnRMSSD") is not None:
                buckets["hrv"].append(math.exp(float(sd["lnRMSSD"])) - w_hrv)

        s_rhr = float(sd["restingHR"]) if (sd and sd.get("restingHR") is not None) else (w_rhr or 66.0)
        rows = con.execute(
            "SELECT unix, payload FROM history_sample WHERE unix BETWEEN ? AND ? ORDER BY unix",
            (cs, ce),
        ).fetchall()
        pts: list[tuple[int, float]] = []
        temps: list[float] = []
        spo2s: list[float] = []
        seen: set[int] = set()
        for unix, payload in rows:
            u = int(unix)
            if u in seen:
                continue
            seen.add(u)
            obj = json.loads(payload)
            hr = int(obj.get("heartRate") or 0)
            if 35 <= hr <= 220:
                pts.append((u, float(hr)))
            if w_onset and w_onset <= u <= w_wake:
                tc = obj.get("skinTempC")
                if tc is not None and 25.0 <= float(tc) <= 42.0:
                    temps.append(float(tc))
                if obj.get("spo2CandidateKind") == "pct":
                    vp = obj.get("spo2CandidatePct")
                    if vp is not None and 70.0 <= float(vp) <= 100.0:
                        spo2s.append(float(vp))

        if w_temp is not None and temps:
            d = statistics.median(temps) - w_temp
            buckets["skin_temp"].append(d)
            if is_ho:
                buckets["skin_temp_ho"].append(d)
        if w_spo2 is not None and len(spo2s) >= 10:
            d = statistics.median(spo2s) - w_spo2
            buckets["spo2_v2"].append(d)
            if is_ho:
                buckets["spo2_v2_ho"].append(d)

        awake_pts = [(u, h) for u, h in pts if u >= w_wake]
        if w_strain is not None and len(awake_pts) >= int(min_awake_hours * 3600):
            st_wds = deduplicated_whoop_derived_strain(awake_pts, s_rhr, max_hr, lookup)
            st_trimp = strain_score(banister_trimp_points(awake_pts, s_rhr, max_hr, sex))
            buckets["strain_wds"].append(st_wds - w_strain)
            buckets["strain_trimp"].append(st_trimp - w_strain)
            if sd and sd.get("strain") is not None:
                buckets["strain_persisted"].append(float(sd["strain"]) - w_strain)
            if is_ho:
                buckets["strain_wds_ho"].append(st_wds - w_strain)
                buckets["strain_trimp_ho"].append(st_trimp - w_strain)

    con.close()
    return {k: summarize_errors(v) for k, v in buckets.items()}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="STRAP vs WHOOP V6 Reference Benchmark")
    parser.add_argument("--whoop-zip", type=Path, required=True)
    parser.add_argument("--diag-zip", type=Path, required=True)
    parser.add_argument("--sqlite", type=Path, required=True)
    parser.add_argument("--held-out-days", type=int, default=6)
    parser.add_argument("--min-awake-hours", type=float, default=10.0)
    args = parser.parse_args(argv)

    results = run_benchmark(
        whoop_zip=args.whoop_zip,
        diag_zip=args.diag_zip,
        sqlite_path=args.sqlite,
        held_out_days=args.held_out_days,
        min_awake_hours=args.min_awake_hours,
    )
    print("=== STRAP vs WHOOP V6 Benchmark Summary (STRAP - WHOOP) ===")
    for name, summary in results.items():
        print(f"  {name:20s}: {summary.format()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

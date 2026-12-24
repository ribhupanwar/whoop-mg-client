#!/usr/bin/env python3
"""STRAP Lab V2 — Offline Paired Benchmark CLI (Requirements 1, 2, 3, 4, 6, 7).

Evaluates ONLY read-only archives outside git; never commits or prints raw
sensor rows, device IDs, personal values, or exact personal timestamps.

Outputs an anonymized aggregate report JSON (MAE, RMSE, bias, median AE, P90 AE,
Pearson r, Spearman rho, deterministic bootstrap 95% CI, worst-case error,
coverage, missing-data counts, runtime ms, and data requirements).
"""

from __future__ import annotations

import argparse
import csv
import dataclasses
import hashlib
import io
import json
import math
import plistlib
import sqlite3
import statistics
import sys
import time
import zipfile
from collections import Counter
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.replay_sleep_wake_shadow import inputs as load_frozen_pairs, observation as db_obs
from whoop.health import (
    Baseline,
    SleepPeriod,
    night_skin_temperature,
    recovery_score,
    resp_rate_from_rr,
    sleep_coach,
    spo2_candidate_summary,
)
from whoop.hrv_research import SamplePoint, run_all_candidates
from whoop.metrics import resting_heart_rate, resting_hrv
from whoop.research_accuracy_v5 import nightly_irregular_rsa, reconstruct_v18_beats
from whoop.research_paired_lab import (
    binary_epoch_agreement,
    decompose_boundary_vs_formula,
    healthspan_dependence_audit,
    noop_charge_recovery,
    noop_effort_strain_from_seconds,
    noop_ewma_baseline,
    noop_sleep_debt_min,
    paired_delta_ci,
    paired_stats,
    repeatability_summary,
    strap_banister_strain_from_seconds,
    strap_derived_strain_from_seconds,
    uth_passive_vo2,
    vo2_anchor_uncertainty,
    w5_day_strain_from_seconds,
    w5_debt_next_min,
    w5_recovery_whoop_formulas,
    w5_sleep_need_min,
    w5_sp_c2,
)
from whoop.research_sleep_performance import leonardseo_sp_c2
from whoop.records import SPO2_CANDIDATE_MAX, SPO2_CANDIDATE_MIN
from whoop.sleep_analysis import analyze_sleep
from whoop.sleep_stage import SleepStageShadowOptions, stage_sleep, stage_sleep_shadow
from whoop.spo2_windows import nightly_spo2_candidate

EXPECTED_FROZEN_SHA = "7f1b6d589ee2709130188d7646a0f760616f04b46bc817871629e1baf40390d0"


def _f(val) -> float | None:
    if val is None:
        return None
    s = str(val).strip()
    if not s:
        return None
    try:
        x = float(s)
    except ValueError:
        return None
    return x if math.isfinite(x) else None


def _parse_whoop_ts(ts_str: str | None, tz_str: str | None) -> int | None:
    if not ts_str or not str(ts_str).strip():
        return None
    s = str(ts_str).strip()
    try:
        dt = datetime.strptime(s, "%Y-%m-%d %H:%M:%S")
    except ValueError:
        try:
            dt = datetime.fromisoformat(s.replace("Z", "+00:00"))
        except ValueError:
            return None
    if dt.tzinfo is None:
        off = _parse_tz_offset(tz_str)
        dt = dt.replace(tzinfo=off)
    return int(round(dt.timestamp()))


def _parse_tz_offset(tz_str: str | None) -> timezone:
    if not tz_str:
        return timezone.utc
    s = str(tz_str).strip()
    # Formats like "UTC+05:30" or "+05:30" or "-07:00"
    if s.upper().startswith("UTC"):
        s = s[3:].strip()
    if not s or s == "Z":
        return timezone.utc
    sign = 1
    if s[0] == "+":
        s = s[1:]
    elif s[0] == "-":
        sign = -1
        s = s[1:]
    parts = s.split(":")
    try:
        hrs = int(parts[0])
        mins = int(parts[1]) if len(parts) > 1 else 0
        return timezone(timedelta(seconds=sign * (hrs * 3600 + mins * 60)))
    except ValueError:
        return timezone.utc


def _load_whoop_csv_rows(zip_path: Path, filename: str) -> list[dict]:
    with zipfile.ZipFile(zip_path) as z:
        text = z.read(filename).decode("utf-8-sig")
    return list(csv.DictReader(io.StringIO(text)))


def _load_plist_records(plist_path: Path) -> dict:
    with plist_path.open("rb") as f:
        return plistlib.load(f)


def _query_samples(con: sqlite3.Connection, start_s: int, end_s: int):
    rows = con.execute(
        "SELECT unix, payload FROM history_sample WHERE unix >= ? AND unix < ? ORDER BY unix",
        (start_s, end_s),
    ).fetchall()
    out = []
    for t, p in rows:
        s0 = db_obs(t, p)[0]
        d = json.loads(p)
        kind = d.get("spo2CandidateKind") or "absent"
        raw_sp = d.get("spo2CandidateRaw")
        pct = (
            int(raw_sp)
            if (kind in ("pct", "percentage", "percent") and isinstance(raw_sp, (int, float)) and SPO2_CANDIDATE_MIN <= raw_sp <= SPO2_CANDIDATE_MAX)
            else None
        )
        status = (
            "pct" if pct is not None
            else ("saturated" if kind == "saturated" else ("diagnostic" if kind == "diagnostic" else "absent"))
        )
        out.append(dataclasses.replace(s0, skin_temp_c=d.get("skinTempC"), spo2_candidate_pct=pct, spo2_candidate_status=status))
    return out


def _query_hr_tuples(con: sqlite3.Connection, start_s: int, end_s: int) -> list[tuple[int, int, bool]]:
    rows = con.execute(
        "SELECT unix, payload FROM history_sample WHERE unix >= ? AND unix < ? ORDER BY unix",
        (start_s, end_s),
    ).fetchall()
    out = []
    for t, p in rows:
        d = json.loads(p)
        hr = d.get("heartRate")
        worn = d.get("wearing")
        # Fallback: check sleepState/cardiacFlags if wearing absent
        if worn is None:
            s = db_obs(t, p)[0]
            worn = s.wearing
            hr = s.heart_rate
        if isinstance(hr, (int, float)) and math.isfinite(hr):
            out.append((int(t), int(round(hr)), bool(worn)))
    return out


# ---------------------------------------------------------------------------
# A. Longitudinal WHOOP-import oracle formula benchmark (332 cycles)
# ---------------------------------------------------------------------------


def benchmark_oracle_formulas(pl: dict) -> dict:
    """Chronological 50/50 split on imported WHOOP cycles comparing STRAP,
    wearable5.0, and NOOP scoring formulas on IDENTICAL reference inputs."""
    t0 = time.perf_counter()
    raw_cycles = json.loads(pl["strap.whoop.import.physiological_cycles.v1"].decode("utf-8"))
    raw_sleeps = json.loads(pl["strap.whoop.import.sleeps.v1"].decode("utf-8"))

    # Sort chronologically by Cycle start time
    cycles = []
    for r in raw_cycles:
        f = r.get("fields") or {}
        ts = _parse_whoop_ts(f.get("Cycle start time"), f.get("Cycle timezone"))
        if ts is None:
            continue
        cycles.append((ts, f))
    cycles.sort(key=lambda x: x[0])

    # Build nap credit lookup by cycle start time
    nap_by_cycle: dict[str, float] = {}
    for r in raw_sleeps:
        f = r.get("fields") or {}
        if str(f.get("Nap", "")).strip().lower() == "true":
            ck = str(f.get("Cycle start time", "")).strip()
            asl = _f(f.get("Asleep duration (min)")) or 0.0
            nap_by_cycle[ck] = nap_by_cycle.get(ck, 0.0) + asl

    # Collect chronological records
    recs = []
    for ts, f in cycles:
        ck = str(f.get("Cycle start time", "")).strip()
        recs.append({
            "ts": ts,
            "rec_pct": _f(f.get("Recovery score %")),
            "rhr": _f(f.get("Resting heart rate (bpm)")),
            "hrv": _f(f.get("Heart rate variability (ms)")),
            "resp": _f(f.get("Respiratory rate (rpm)")),
            "skin_temp": _f(f.get("Skin temp (celsius)")),
            "spo2": _f(f.get("Blood oxygen %")),
            "day_strain": _f(f.get("Day Strain")),
            "sleep_perf": _f(f.get("Sleep performance %")),
            "asleep_min": _f(f.get("Asleep duration (min)")),
            "need_min": _f(f.get("Sleep need (min)")),
            "debt_min": _f(f.get("Sleep debt (min)")),
            "cons_pct": _f(f.get("Sleep consistency %")),
            "nap_min": nap_by_cycle.get(ck, 0.0),
        })

    n = len(recs)
    split_idx = n // 2  # First half = prior/dev (no tuning here, just chronological split), second = unseen future

    # --- Sleep Performance on identical oracle (asleep, need, consistency) ---
    sp_strap_legacy_approx = []  # min(100, asleep/need*100) proxy w/o stress
    sp_strap_spc2 = []
    sp_w5_spc2 = []
    sp_ref = []
    sp_splits = []

    # --- Sleep Need (chained from own debt, vs prior day strain) ---
    need_strap = []
    need_w5 = []
    need_noop = []
    need_ref = []
    need_splits = []

    # --- Recovery ---
    rec_strap = []
    rec_w5 = []
    rec_noop = []
    rec_ref = []
    rec_splits = []

    # Estimate personal base need strictly from FIRST HALF median of (need_min - debt_min - strain_need_est)
    # Wait: use fixed neutral 450 min (7.5h) vs first-half median (reported explicitly!) so no leakage into second half.
    train_base_candidates = []
    for i in range(1, split_idx):
        r, prev = recs[i], recs[i - 1]
        if r["need_min"] is not None and r["debt_min"] is not None and prev["day_strain"] is not None:
            sn = 102.0 / (1.0 + math.exp((17.0 - prev["day_strain"]) / 3.5))
            train_base_candidates.append(r["need_min"] - r["debt_min"] - sn + r["nap_min"])
    w5_base_need = statistics.median(train_base_candidates) if train_base_candidates else 460.0

    hrv_hist: list[float] = []
    rhr_hist: list[float] = []
    resp_hist: list[float] = []
    temp_hist: list[float] = []
    asleep_hist_min: list[float] = []
    prev_w5_need: float | None = None
    prev_w5_debt = 0.0
    main_sleeps = 0

    for i, r in enumerate(recs):
        part = "chron_first_half" if i < split_idx else "chron_second_half"
        sp_splits.append(part)
        need_splits.append(part)
        rec_splits.append(part)

        # Sleep performance
        sp_ref.append(r["sleep_perf"])
        if r["asleep_min"] is not None and r["need_min"] is not None and r["need_min"] > 0:
            sp_strap_legacy_approx.append(min(100.0, 100.0 * r["asleep_min"] / r["need_min"]))
            c_res = leonardseo_sp_c2(r["asleep_min"] / 60.0, r["need_min"] / 60.0, r["cons_pct"])
            sp_strap_spc2.append(c_res.score if c_res else None)
            sp_w5_spc2.append(w5_sp_c2(r["asleep_min"], r["need_min"], r["cons_pct"]))
        else:
            sp_strap_legacy_approx.append(None)
            sp_strap_spc2.append(None)
            sp_w5_spc2.append(None)

        # Sleep need (chained strictly causally from prior nights)
        need_ref.append(r["need_min"])
        if i >= 1 and recs[i - 1]["day_strain"] is not None and r["asleep_min"] is not None:
            sc_strap = sleep_coach([m / 60.0 for m in asleep_hist_min[-14:]], None, base_need_h=w5_base_need / 60.0, tomorrow="easy")
            need_strap.append(sc_strap.need_h * 60.0)
            debt_noop = noop_sleep_debt_min(asleep_hist_min[-14:], base_need_min=w5_base_need)
            need_noop.append(w5_base_need + debt_noop)
            if prev_w5_need is not None and recs[i - 1]["asleep_min"] is not None:
                prev_w5_debt = w5_debt_next_min(prev_w5_need, recs[i - 1]["asleep_min"], recs[i - 1]["sleep_perf"], main_sleeps)
            cur_w5_need = w5_sleep_need_min(w5_base_need, prev_w5_debt, recs[i - 1]["day_strain"], r["nap_min"])
            need_w5.append(cur_w5_need)
            prev_w5_need = cur_w5_need
        else:
            need_strap.append(None)
            need_w5.append(None)
            need_noop.append(None)

        # Recovery (strictly causal: only prior nights enter baselines!)
        rec_ref.append(r["rec_pct"])
        if r["hrv"] is not None and r["rhr"] is not None and len(hrv_hist) >= 7 and len(rhr_hist) >= 7:
            b_strap = Baseline.from_daily([math.log(h) for h in hrv_hist[-28:]], rhr_hist[-28:])
            rr_base = statistics.mean(resp_hist[-28:]) if len(resp_hist) >= 7 else None
            r_strap = recovery_score(
                math.log(r["hrv"]),
                r["rhr"],
                r["asleep_min"] / 60.0 if r["asleep_min"] else None,
                r["need_min"] / 60.0 if r["need_min"] else None,
                b_strap,
                respiratory_rate=r["resp"],
                respiratory_rate_baseline=rr_base,
                sleep_performance=r["sleep_perf"],
            )
            rec_strap.append(r_strap.score)
            rec_w5.append(w5_recovery_whoop_formulas(hrv_hist[-30:], r["hrv"], r["sleep_perf"], r["cons_pct"]))
            b_noop_hrv = noop_ewma_baseline(hrv_hist[-28:], min_nights=7)
            b_noop_rhr = noop_ewma_baseline(rhr_hist[-28:], min_nights=7)
            b_noop_resp = noop_ewma_baseline(resp_hist[-28:], min_nights=7) if len(resp_hist) >= 7 else None
            temp_dev = (r["skin_temp"] - statistics.median(temp_hist[-28:])) if (r["skin_temp"] is not None and len(temp_hist) >= 7) else None
            rec_noop.append(noop_charge_recovery(
                r["hrv"], r["rhr"], b_noop_hrv, b_noop_rhr,
                resp_rpm=r["resp"], resp_baseline=b_noop_resp,
                sleep_perf_pct=r["sleep_perf"], skin_temp_dev_c=temp_dev,
            ))
        else:
            rec_strap.append(None)
            rec_w5.append(None)
            rec_noop.append(None)

        # Update causal history AFTER scoring
        if r["asleep_min"] is not None and r["asleep_min"] > 0:
            asleep_hist_min.append(r["asleep_min"])
            main_sleeps += 1
        if r["hrv"] is not None and r["hrv"] > 0:
            hrv_hist.append(r["hrv"])
        if r["rhr"] is not None and r["rhr"] > 0:
            rhr_hist.append(r["rhr"])
        if r["resp"] is not None and r["resp"] > 0:
            resp_hist.append(r["resp"])
        if r["skin_temp"] is not None:
            temp_hist.append(r["skin_temp"])

    def _by_split(preds, refs, splits, name, tols, req=""):
        idx2 = [i for i, sp in enumerate(splits) if sp == "chron_second_half"]
        idx1 = [i for i, sp in enumerate(splits) if sp == "chron_first_half"]
        return {
            "all": paired_stats(name, preds, refs, tolerances=tols, data_requirements=req).to_dict(),
            "chron_first_half": paired_stats(name, [preds[i] for i in idx1], [refs[i] for i in idx1], tolerances=tols).to_dict(),
            "chron_second_half_holdout": paired_stats(name, [preds[i] for i in idx2], [refs[i] for i in idx2], tolerances=tols).to_dict(),
        }

    # Paired bootstrap delta CI on second-half holdout Recovery (common valid nights)
    def _pair_errs(pa, pb, refs, splits):
        ea, eb = [], []
        for a, b, rf, sp in zip(pa, pb, refs, splits):
            if sp == "chron_second_half" and a is not None and b is not None and rf is not None:
                ea.append(a - rf)
                eb.append(b - rf)
        return ea, eb

    ea, eb = _pair_errs(rec_w5, rec_strap, rec_ref, rec_splits)
    rec_delta_w5_vs_strap = paired_delta_ci(ea, eb)
    ea2, eb2 = _pair_errs(rec_noop, rec_strap, rec_ref, rec_splits)
    rec_delta_noop_vs_strap = paired_delta_ci(ea2, eb2)

    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    return {
        "provenance": "strap.whoop.import.physiological_cycles.v1 (oracle reference inputs; zero sensor error)",
        "total_cycles": n,
        "split_index": split_idx,
        "w5_base_need_min_from_first_half": round(w5_base_need, 2),
        "runtime_ms": round(elapsed_ms, 2),
        "sleep_performance": {
            "strap_hours_vs_need": _by_split(sp_strap_legacy_approx, sp_ref, sp_splits, "strap_hours_vs_need", (2, 5), "asleep, need"),
            "strap_guarded_spc2": _by_split(sp_strap_spc2, sp_ref, sp_splits, "strap_guarded_spc2", (2, 5), "asleep, need, consistency"),
            "wearable5_spc2": _by_split(sp_w5_spc2, sp_ref, sp_splits, "wearable5_spc2", (2, 5), "asleep, need, consistency"),
        },
        "sleep_need_min": {
            "strap_kitamura_coach": _by_split(need_strap, need_ref, need_splits, "strap_kitamura_coach", (15, 30), "14-night asleep + base need"),
            "wearable5_need_chain": _by_split(need_w5, need_ref, need_splits, "wearable5_need_chain", (15, 30), "base need, debt, prior day strain, nap"),
            "noop_sleep_debt_plus_base": _by_split(need_noop, need_ref, need_splits, "noop_sleep_debt_plus_base", (15, 30), "14-night asleep + base need"),
        },
        "recovery_pct": {
            "strap_health_recovery": _by_split(rec_strap, rec_ref, rec_splits, "strap_health_recovery", (3, 10), "28d HRV/RHR/resp baseline + sleep"),
            "wearable5_whoop_formulas": _by_split(rec_w5, rec_ref, rec_splits, "wearable5_whoop_formulas", (3, 10), "30d log-HRV + sleep perf + consistency"),
            "noop_charge_ewma": _by_split(rec_noop, rec_ref, rec_splits, "noop_charge_ewma", (3, 10), "EWMA HRV/RHR/resp/skinTemp + sleep"),
            "holdout_delta_w5_minus_strap": rec_delta_w5_vs_strap,
            "holdout_delta_noop_minus_strap": rec_delta_noop_vs_strap,
        },
    }


# ---------------------------------------------------------------------------
# B. Matched-night sleep boundaries, stages, vitals & decomposition (1-4)
# ---------------------------------------------------------------------------


def benchmark_matched_nights(db_path: Path, frozen_path: Path, whoop_zip: Path, pl: dict) -> dict:
    """Evaluate existing frozen 19 paired nights (12 dev / 7 held-out untouched!)."""
    t0 = time.perf_counter()
    raw_frozen = frozen_path.read_bytes()
    digest = hashlib.sha256(raw_frozen).hexdigest()
    if digest != EXPECTED_FROZEN_SHA:
        raise ValueError(f"Frozen cohort SHA mismatch: {digest} != {EXPECTED_FROZEN_SHA}")
    cohort = load_frozen_pairs(raw_frozen)

    # Load WHOOP Dec 12 sleeps.csv & physiological_cycles.csv to match ref bounds [a, z)
    sleeps_csv = _load_whoop_csv_rows(whoop_zip, "sleeps.csv")
    cycles_csv = _load_whoop_csv_rows(whoop_zip, "physiological_cycles.csv")

    sleep_by_bounds: dict[tuple[int, int], dict] = {}
    for row in sleeps_csv:
        if str(row.get("Nap", "")).strip().lower() == "true":
            continue
        a = _parse_whoop_ts(row.get("Sleep onset"), row.get("Cycle timezone"))
        z = _parse_whoop_ts(row.get("Wake onset"), row.get("Cycle timezone"))
        if a is not None and z is not None:
            sleep_by_bounds[(a, z)] = row

    cycle_by_bounds: dict[tuple[int, int], dict] = {}
    for row in cycles_csv:
        a = _parse_whoop_ts(row.get("Sleep onset"), row.get("Cycle timezone"))
        z = _parse_whoop_ts(row.get("Wake onset"), row.get("Cycle timezone"))
        if a is not None and z is not None:
            cycle_by_bounds[(a, z)] = row

    # Also build Apple Health binary SleepAnalysis intervals from com.whoop.iphone
    ah_samples = json.loads(pl["strap.appleHealth.import.samples.v1"].decode("utf-8"))
    ah_binary: list[tuple[int, int, str]] = []
    for x in ah_samples:
        if x.get("type") == "HKCategoryTypeIdentifierSleepAnalysis" and x.get("sourceBundle") == "com.whoop.iphone":
            cv = (x.get("values") or {}).get("categoryValue")
            su = int(round(float(x["startUnix"])))
            eu = int(round(float(x["endUnix"])))
            if cv == 1:
                ah_binary.append((su, eu, "asleep"))
            elif cv == 2:
                ah_binary.append((su, eu, "awake"))

    con = sqlite3.connect(f"file:{db_path}?mode=ro&immutable=1", uri=True)
    v4_opts = SleepStageShadowOptions.candidate_v4_quality_gated()

    records = []
    try:
        for row in cohort:
            a, z, s, e = row["a"], row["z"], row["s"], row["e"]
            part = row["partition"]
            ref_d = row["ref"]
            s_csv = sleep_by_bounds.get((a, z))
            c_csv = cycle_by_bounds.get((a, z))

            # Samples on detected window [s, e) and oracle window [a, z)
            det_samples = _query_samples(con, s, e)
            ora_samples = _query_samples(con, a, z)
            win_det = SleepPeriod(s, e - 1, 0.0, None)
            win_ora = SleepPeriod(a, z - 1, 0.0, None)

            stg_det = stage_sleep(det_samples, win_det)
            stg_det_v4 = stage_sleep_shadow(det_samples, win_det, v4_opts)
            stg_ora = stage_sleep(ora_samples, win_ora)

            # Vitals on oracle window [a, z) (removes boundary error!)
            rhr_ora = resting_heart_rate(ora_samples, window_s=60, quiet_accel_g=0.10)
            valid_hrs_ora = [x.heart_rate for x in ora_samples if x.wearing and 35 <= x.heart_rate <= 220]
            min_hr_ora = float(min(valid_hrs_ora)) if valid_hrs_ora else None
            hrv_prod_ora, _ = resting_hrv(ora_samples, quiet_accel_g=0.10, min_window_s=300)
            # Shadow HRV candidates (use SamplePoint with legacy stage labels inside [a, z))
            stage_map = {}
            for seg in stg_ora.segments:
                for u in range(seg.start_unix, seg.end_unix):
                    stage_map[u] = seg.stage
            sp_pts = [
                SamplePoint(x.unix, x.heart_rate, tuple(float(v) for v in x.rr_intervals_ms), x.dynamic_accel_g, x.wearing, stage_map.get(x.unix))
                for x in ora_samples
            ]
            hrv_cands = run_all_candidates(sp_pts, a, z)

            resp_prod = resp_rate_from_rr(ora_samples)
            beats_v18 = reconstruct_v18_beats(ora_samples)
            resp_v5 = nightly_irregular_rsa(beats_v18, a, z, time_source="reconstructed_v18")

            temp_med, temp_n = night_skin_temperature(ora_samples, a, z)
            spo2_mean = spo2_candidate_summary(ora_samples)
            spo2_win = nightly_spo2_candidate(ora_samples, min_valid_seconds=5, burst_gap_s=60)

            # Also vitals on detected window [s, e) to quantify boundary sensitivity
            rhr_det = resting_heart_rate(det_samples, window_s=60, quiet_accel_g=0.10)
            hrv_prod_det, _ = resting_hrv(det_samples, quiet_accel_g=0.10, min_window_s=300)
            resp_det = resp_rate_from_rr(det_samples)

            # Binary epoch agreement ONLY where com.whoop.iphone AH intervals overlap [a, z)
            ref_ep = [(max(a, x[0]), min(z, x[1]), x[2]) for x in ah_binary if min(z, x[1]) > max(a, x[0])]
            pred_ep = [
                (seg.start_unix, seg.end_unix, "awake" if seg.stage == "wake" else "asleep")
                for seg in stg_det.segments
            ]
            ep_agree = binary_epoch_agreement(pred_ep, ref_ep, epoch_s=30) if ref_ep else None

            # Reference vitals (from matched cycle/sleep CSV)
            ref_perf = _f(s_csv.get("Sleep performance %")) if s_csv else None
            ref_need = _f(s_csv.get("Sleep need (min)")) if s_csv else None
            ref_cons = _f(s_csv.get("Sleep consistency %")) if s_csv else None
            ref_resp = _f(s_csv.get("Respiratory rate (rpm)")) if s_csv else None
            ref_hrv = _f(c_csv.get("Heart rate variability (ms)")) if c_csv else None
            ref_rhr = _f(c_csv.get("Resting heart rate (bpm)")) if c_csv else None
            ref_temp = _f(c_csv.get("Skin temp (celsius)")) if c_csv else None
            ref_spo2 = _f(c_csv.get("Blood oxygen %")) if c_csv else None

            records.append({
                "partition": part,
                "onset_err_min": (s - a) / 60.0,
                "end_err_min": (e - z) / 60.0,
                "tib_det": (e - s) / 60.0,
                "tib_ref": ref_d["tib"],
                "asleep_det": stg_det.asleep_min if stg_det.segments else None,
                "asleep_det_v4": stg_det_v4.asleep_min if stg_det_v4.segments else None,
                "asleep_ora": stg_ora.asleep_min if stg_ora.segments else None,
                "asleep_ref": ref_d["total_sleep"],
                "wake_det": stg_det.wake_min if stg_det.segments else None,
                "wake_det_v4": stg_det_v4.wake_min if stg_det_v4.segments else None,
                "wake_ora": stg_ora.wake_min if stg_ora.segments else None,
                "wake_ref": ref_d["awake"],
                "light_det": stg_det.light_min if stg_det.segments else None,
                "light_ora": stg_ora.light_min if stg_ora.segments else None,
                "light_ref": ref_d["light"],
                "deep_det": stg_det.deep_min if stg_det.segments else None,
                "deep_ora": stg_ora.deep_min if stg_ora.segments else None,
                "deep_ref": ref_d["deep"],
                "rem_det": stg_det.rem_min if stg_det.segments else None,
                "rem_ora": stg_ora.rem_min if stg_ora.segments else None,
                "rem_ref": ref_d["rem"],
                "restor_det": (stg_det.deep_min + stg_det.rem_min) if stg_det.segments else None,
                "restor_ora": (stg_ora.deep_min + stg_ora.rem_min) if stg_ora.segments else None,
                "restor_ref": ref_d["deep"] + ref_d["rem"],
                "ref_perf": ref_perf,
                "ref_need": ref_need,
                "ref_cons": ref_cons,
                "rhr_ora": rhr_ora,
                "rhr_det": rhr_det,
                "min_hr_ora": min_hr_ora,
                "ref_rhr": ref_rhr,
                "hrv_prod_ora": hrv_prod_ora.rmssd_ms,
                "hrv_prod_det": hrv_prod_det.rmssd_ms,
                "hrv_sws_pool": hrv_cands["5_pooled_sws_rmssd"].rmssd_ms,
                "hrv_quiet_pool": hrv_cands["9_stage_independent_quiet_pooled"].rmssd_ms,
                "hrv_noop_5m_mean": hrv_cands["2_noop_whole_night_5m_mean"].rmssd_ms,
                "hrv_openstrap_med": hrv_cands["3_openstrap_5m_median"].rmssd_ms,
                "ref_hrv": ref_hrv,
                "resp_prod_ora": resp_prod.breaths_per_min,
                "resp_prod_det": resp_det.breaths_per_min,
                "resp_v5_ora": resp_v5.rpm,
                "resp_rr_cov": round(sum(1 for x in ora_samples if x.rr_intervals_ms) / max(1, len(ora_samples)), 4),
                "ref_resp": ref_resp,
                "temp_ora": temp_med,
                "temp_n": temp_n,
                "ref_temp": ref_temp,
                "spo2_mean": spo2_mean.pct,
                "spo2_win": spo2_win.median_pct,
                "spo2_win_count": spo2_win.windows,
                "spo2_valid_s": spo2_win.valid_seconds,
                "ref_spo2": ref_spo2,
                "ep_agree": ep_agree,
            })
    finally:
        con.close()

    def _subset_stats(rows, pred_key, ref_key, name, tols=(), zero_ref=False):
        preds = [r[pred_key] for r in rows]
        refs = ([0.0] * len(rows)) if zero_ref else [r[ref_key] for r in rows]
        return paired_stats(name, preds, refs, tolerances=tols).to_dict()

    def _summarize_partition(rows, tag):
        # Sleep boundary & stage aggregates
        sleep_tbl = {
            "onset_min": _subset_stats(rows, "onset_err_min", "", "onset_err_min", (5, 15), zero_ref=True),
            "end_min": _subset_stats(rows, "end_err_min", "", "end_err_min", (5, 15), zero_ref=True),
            "tib_min": _subset_stats(rows, "tib_det", "tib_ref", "tib_min", (15, 30)),
            "asleep_detected_legacy": _subset_stats(rows, "asleep_det", "asleep_ref", "asleep_det_legacy", (15, 30)),
            "asleep_detected_v4": _subset_stats(rows, "asleep_det_v4", "asleep_ref", "asleep_det_v4", (15, 30)),
            "asleep_oracle_bounds": _subset_stats(rows, "asleep_ora", "asleep_ref", "asleep_ora_legacy", (15, 30)),
            "awake_detected": _subset_stats(rows, "wake_det", "wake_ref", "awake_det", (10, 20)),
            "awake_oracle_bounds": _subset_stats(rows, "wake_ora", "wake_ref", "awake_ora", (10, 20)),
            "light_detected": _subset_stats(rows, "light_det", "light_ref", "light_det", (20, 40)),
            "light_oracle_bounds": _subset_stats(rows, "light_ora", "light_ref", "light_ora", (20, 40)),
            "deep_detected": _subset_stats(rows, "deep_det", "deep_ref", "deep_det", (15, 30)),
            "deep_oracle_bounds": _subset_stats(rows, "deep_ora", "deep_ref", "deep_ora", (15, 30)),
            "rem_detected": _subset_stats(rows, "rem_det", "rem_ref", "rem_det", (20, 40)),
            "rem_oracle_bounds": _subset_stats(rows, "rem_ora", "rem_ref", "rem_ora", (20, 40)),
            "restorative_detected": _subset_stats(rows, "restor_det", "restor_ref", "restor_det", (20, 40)),
            "restorative_oracle_bounds": _subset_stats(rows, "restor_ora", "restor_ref", "restor_ora", (20, 40)),
        }
        # Boundary vs formula decomposition for Sleep Performance (SP-C2)
        decomp_sp = decompose_boundary_vs_formula(
            detected_asleep_min=[r["asleep_det"] for r in rows],
            oracle_asleep_min=[r["asleep_ref"] for r in rows],
            need_min=[r["ref_need"] for r in rows],
            consistency_pct=[r["ref_cons"] for r in rows],
            ref_perf=[r["ref_perf"] for r in rows],
            perf_fn=w5_sp_c2,
        )
        # Vitals on oracle bounds [a, z) + boundary sensitivity check on [s, e)
        spo2_win_3g = [r["spo2_win"] if (r["spo2_win_count"] >= 3) else None for r in rows]
        resp_80cov = [r["resp_prod_ora"] if r["resp_rr_cov"] >= 0.80 else None for r in rows]
        vitals = {
            "rhr_strap_median60s_ora": _subset_stats(rows, "rhr_ora", "ref_rhr", "rhr_median60s_ora", (2, 5)),
            "rhr_strap_median60s_det": _subset_stats(rows, "rhr_det", "ref_rhr", "rhr_median60s_det", (2, 5)),
            "rhr_min_hr_baseline_ora": _subset_stats(rows, "min_hr_ora", "ref_rhr", "rhr_min_hr_ora", (2, 5)),
            "hrv_strap_prod_300s_ora": _subset_stats(rows, "hrv_prod_ora", "ref_hrv", "hrv_prod_ora", (3, 10)),
            "hrv_strap_prod_300s_det": _subset_stats(rows, "hrv_prod_det", "ref_hrv", "hrv_prod_det", (3, 10)),
            "hrv_pooled_sws_ora": _subset_stats(rows, "hrv_sws_pool", "ref_hrv", "hrv_sws_pool", (3, 10)),
            "hrv_quiet_pooled_ora": _subset_stats(rows, "hrv_quiet_pool", "ref_hrv", "hrv_quiet_pool", (3, 10)),
            "hrv_noop_5m_mean_ora": _subset_stats(rows, "hrv_noop_5m_mean", "ref_hrv", "hrv_noop_5m_mean", (3, 10)),
            "hrv_openstrap_5m_med_ora": _subset_stats(rows, "hrv_openstrap_med", "ref_hrv", "hrv_openstrap_med", (3, 10)),
            "resp_strap_prod_ora": _subset_stats(rows, "resp_prod_ora", "ref_resp", "resp_prod_ora", (0.5, 1.0)),
            "resp_strap_prod_det": _subset_stats(rows, "resp_prod_det", "ref_resp", "resp_prod_det", (0.5, 1.0)),
            "resp_strap_prod_cov80": paired_stats("resp_prod_cov80", resp_80cov, [r["ref_resp"] for r in rows], tolerances=(0.5, 1.0)).to_dict(),
            "resp_v5_irregular_rsa_ora": _subset_stats(rows, "resp_v5_ora", "ref_resp", "resp_v5_rsa_ora", (0.5, 1.0)),
            "skin_temp_strap_ora": _subset_stats(rows, "temp_ora", "ref_temp", "skin_temp_ora", (0.5, 1.0)),
            "spo2_strap_mean_ora": _subset_stats(rows, "spo2_mean", "ref_spo2", "spo2_mean_ora", (1.0, 2.0)),
            "spo2_burst_median_ora": _subset_stats(rows, "spo2_win", "ref_spo2", "spo2_burst_median_ora", (1.0, 2.0)),
            "spo2_burst_median_ge3win": paired_stats("spo2_burst_median_ge3win", spo2_win_3g, [r["ref_spo2"] for r in rows], tolerances=(1.0, 2.0)).to_dict(),
        }
        # Aggregate binary epoch agreement where timestamped labels exist
        eps = [r["ep_agree"] for r in rows if r["ep_agree"] and r["ep_agree"]["epochs"] > 0]
        if eps:
            tp = sum(x["tp_asleep"] for x in eps)
            tn = sum(x["tn_awake"] for x in eps)
            fp = sum(x["fp_asleep"] for x in eps)
            fn = sum(x["fn_awake"] for x in eps)
            tot = tp + tn + fp + fn
            acc = (tp + tn) / tot if tot else None
            pe = ((tp + fp) * (tp + fn) + (fn + tn) * (fp + tn)) / (tot * tot) if tot else None
            kappa = (acc - pe) / (1.0 - pe) if (acc is not None and pe is not None and pe < 1.0) else None
            epoch_bin = {
                "nights_with_timestamped_binary_labels": len(eps),
                "total_30s_epochs": tot,
                "common_seconds": sum(x["common_seconds"] for x in eps),
                "ref_conflict_seconds": sum(x["ref_conflict_seconds"] for x in eps),
                "accuracy": round(acc, 4) if acc is not None else None,
                "sensitivity_sleep": round(tp / (tp + fn), 4) if (tp + fn) else None,
                "specificity_wake": round(tn / (tn + fp), 4) if (tn + fp) else None,
                "cohens_kappa": round(kappa, 4) if kappa is not None else None,
                "four_class_epoch_status": "BLOCKED_no_timestamped_stage_labels",
            }
        else:
            epoch_bin = {"nights_with_timestamped_binary_labels": 0, "four_class_epoch_status": "BLOCKED_no_timestamped_stage_labels"}
        return {"partition": tag, "nights": len(rows), "sleep": sleep_tbl, "sleep_perf_decomposition": decomp_sp, "vitals": vitals, "binary_epoch_agreement": epoch_bin}

    dev = [r for r in records if r["partition"] == "development"]
    ho = [r for r in records if r["partition"] == "heldout"]
    return {
        "frozen_sha256": digest,
        "provenance": "history.sqlite V18Sample + Dec 12 WHOOP CSV + AppleHealth com.whoop.iphone SleepAnalysis",
        "runtime_ms": round((time.perf_counter() - t0) * 1000.0, 2),
        "development": _summarize_partition(dev, "development"),
        "heldout_preserved": _summarize_partition(ho, "heldout"),
        "all_19_descriptive": _summarize_partition(records, "all_19_descriptive"),
    }


# ---------------------------------------------------------------------------
# C. Paired Day Strain benchmark on identical 1-Hz waking worn windows (Req 1)
# ---------------------------------------------------------------------------


def benchmark_day_strain(db_path: Path, pl: dict, *, whoop_zip: Path | None = None, age_years: float | None = None) -> dict:
    """Compare STRAP WhoopDerivedStrain, STRAP Banister, wearable5.0 DS-M,
    NOOP Edwards-style, and NOOP Banister on identical qualified waking HR."""
    t0 = time.perf_counter()
    if whoop_zip is not None:
        raw_cycles = [{"fields": r} for r in _load_whoop_csv_rows(whoop_zip, "physiological_cycles.csv")]
        raw_wk = [{"fields": r} for r in _load_whoop_csv_rows(whoop_zip, "workouts.csv")]
    else:
        raw_cycles = json.loads(pl["strap.whoop.import.physiological_cycles.v1"].decode("utf-8"))
        raw_wk = json.loads(pl["strap.whoop.import.workouts.v1"].decode("utf-8"))

    # Infer observed HRmax strictly from imported workout Max HR (no guessed 190!)
    wk_maxes = [_f((r.get("fields") or {}).get("Max HR (bpm)")) for r in raw_wk]
    wk_maxes = [x for x in wk_maxes if x is not None and 140 <= x <= 220]
    observed_max_hr = max(wk_maxes) if wk_maxes else None

    # Pre-index cycle rows with valid start/end timestamps
    con = sqlite3.connect(f"file:{db_path}?mode=ro&immutable=1", uri=True)
    min_u, max_u = con.execute("SELECT MIN(unix), MAX(unix) FROM history_sample").fetchone()

    ref_strain = []
    s_strap_lookup = []
    s_strap_ban = []
    s_w5_dsm = []
    s_noop_ed = []
    s_noop_ban = []
    s_w5_no_muscle_flag = []
    coverages = []
    excluded = Counter()

    try:
        # Sort cycles chronologically and build trailing 28-day RHR median
        cy_parsed = []
        for r in raw_cycles:
            f = r.get("fields") or {}
            cs = _parse_whoop_ts(f.get("Cycle start time"), f.get("Cycle timezone"))
            ce = _parse_whoop_ts(f.get("Cycle end time"), f.get("Cycle timezone"))
            if cs is None or ce is None or ce <= cs:
                continue
            cy_parsed.append((cs, ce, f))
        cy_parsed.sort(key=lambda x: x[0])
        rhr_hist: list[float] = []

        for cs, ce, f in cy_parsed:
            rhr_val = _f(f.get("Resting heart rate (bpm)"))
            rhr_28 = statistics.mean(rhr_hist[-28:]) if len(rhr_hist) >= 3 else rhr_val
            if rhr_val is not None:
                rhr_hist.append(rhr_val)
            if ce < min_u or cs > max_u:
                continue
            dur_s = ce - cs
            if not (12 * 3600 <= dur_s <= 36 * 3600):
                excluded["abnormal_cycle_duration"] += 1
                continue
            hr_rows = _query_hr_tuples(con, cs, ce)
            distinct_worn = len({t for t, h, w in hr_rows if w and 35 <= h <= 220})
            cov = distinct_worn / dur_s
            if cov < 0.80:
                excluded["coverage_lt_80pct"] += 1
                continue
            ds_ref = _f(f.get("Day Strain"))
            if ds_ref is None or rhr_28 is None or observed_max_hr is None:
                excluded["missing_ref_or_anchor"] += 1
                continue
            coverages.append(cov)
            ref_strain.append(ds_ref)
            s_strap_lookup.append(strap_derived_strain_from_seconds(hr_rows, rhr_28, observed_max_hr))
            s_strap_ban.append(strap_banister_strain_from_seconds(hr_rows, rhr_28, observed_max_hr))
            s_w5_dsm.append(w5_day_strain_from_seconds(hr_rows, rhr_28, observed_max_hr))
            s_noop_ed.append(noop_effort_strain_from_seconds(hr_rows, rhr_28, observed_max_hr, method="edwards"))
            s_noop_ban.append(noop_effort_strain_from_seconds(hr_rows, rhr_28, observed_max_hr, method="banister"))
            # Check if any muscular workout overlaps this cycle (transparency)
            has_muscle = any(
                (wk_s := _parse_whoop_ts((w.get("fields") or {}).get("Workout start time"), (w.get("fields") or {}).get("Cycle timezone"))) is not None
                and cs <= wk_s < ce
                and (w.get("fields") or {}).get("Activity name") in ("Weightlifting", "Powerlifting", "Skiing", "Snowboarding")
                for w in raw_wk
            )
            s_w5_no_muscle_flag.append(has_muscle)
    finally:
        con.close()

    non_m = [i for i, m in enumerate(s_w5_no_muscle_flag) if not m]
    def _pair_all(preds, name, req):
        out = {"all_qualified_cycles": paired_stats(name, preds, ref_strain, tolerances=(0.3, 1.0, 2.0), data_requirements=req).to_dict()}
        if len(non_m) >= 2:
            out["cardio_only_no_lifting"] = paired_stats(name, [preds[i] for i in non_m], [ref_strain[i] for i in non_m], tolerances=(0.3, 1.0, 2.0)).to_dict()
        return out

    return {
        "provenance": "history.sqlite 1-Hz worn HR vs WHOOP imported Day Strain (observed workout HRmax anchor; zero guessed 190)",
        "qualified_cycles": len(ref_strain),
        "cardio_only_cycles": len(non_m),
        "mean_coverage": round(statistics.mean(coverages), 4) if coverages else None,
        "excluded": dict(excluded),
        "observed_max_hr_bpm": observed_max_hr,
        "runtime_ms": round((time.perf_counter() - t0) * 1000.0, 2),
        "models": {
            "strap_whoop_derived_lookup": _pair_all(s_strap_lookup, "strap_whoop_derived_lookup", "1-Hz HR, 28d RHR, observed HRmax, lookup table"),
            "strap_banister_trimp": _pair_all(s_strap_ban, "strap_banister_trimp", "1-Hz HR, 28d RHR, observed HRmax"),
            "wearable5_dsm_cardio_only": _pair_all(s_w5_dsm, "wearable5_dsm_cardio_only", "1-min mean HR, 28d RHR, observed HRmax (no lifting term)"),
            "noop_effort_edwards_rescaled": _pair_all(s_noop_ed, "noop_effort_edwards_rescaled", "1-Hz HR, 28d RHR, observed HRmax, x21/100"),
            "noop_effort_banister_rescaled": _pair_all(s_noop_ban, "noop_effort_banister_rescaled", "1-Hz HR, 28d RHR, observed HRmax, x21/100"),
        },
    }


# ---------------------------------------------------------------------------
# D. VO2 repeatability & uncertainty (Req 6) — ZERO invented lab values
# ---------------------------------------------------------------------------


def benchmark_vo2(pl: dict) -> dict:
    raw_cycles = json.loads(pl["strap.whoop.import.physiological_cycles.v1"].decode("utf-8"))
    raw_wk = json.loads(pl["strap.whoop.import.workouts.v1"].decode("utf-8"))
    gps_enabled = sum(1 for r in raw_wk if str((r.get("fields") or {}).get("GPS enabled", "")).strip().lower() == "true")
    runs = [r["fields"] for r in raw_wk if (r.get("fields") or {}).get("Activity name") in ("Running", "Track & Field")]
    runs_15m = sum(1 for r in runs if (_f(r.get("Duration (min)")) or 0.0) >= 15.0)
    wk_maxes = [_f((r.get("fields") or {}).get("Max HR (bpm)")) for r in raw_wk]
    wk_maxes = [x for x in wk_maxes if x is not None and 140 <= x <= 220]
    obs_max_hr = max(wk_maxes) if wk_maxes else None
    p95_max_hr = sorted(wk_maxes)[int(0.95 * (len(wk_maxes) - 1))] if wk_maxes else None

    rhrs = [_f((r.get("fields") or {}).get("Resting heart rate (bpm)")) for r in raw_cycles]
    rhrs = [x for x in rhrs if x is not None and 35 <= x <= 110]
    uth_obs = [uth_passive_vo2(obs_max_hr, r) for r in rhrs] if obs_max_hr else []
    uth_p95 = [uth_passive_vo2(p95_max_hr, r) for r in rhrs] if p95_max_hr else []
    rhr_med = statistics.median(rhrs) if rhrs else None
    rhr_sd = statistics.stdev(rhrs) if len(rhrs) >= 2 else 0.0

    # Chronological 30-day rolling blocks repeatability (how much Uth fluctuates month-to-month!)
    monthly_means = []
    for i in range(0, len(uth_obs), 30):
        blk = [x for x in uth_obs[i : i + 30] if x is not None]
        if len(blk) >= 10:
            monthly_means.append(sum(blk) / len(blk))

    # Sensitivity propagation for Uth (observed RHR SD + illustrative +/-3 bpm HRmax uncertainty)
    # and analytical ACSM-HRR sensitivity at a reference steady run point (clearly labeled analytical, NOT lab data!)
    sens = (
        vo2_anchor_uncertainty(
            resting_hr=rhr_med,
            max_hr=obs_max_hr,
            rhr_sd_bpm=rhr_sd,
            hrmax_sd_bpm=3.0,
            speed_mps=3.0,
            mean_hr=rhr_med + 0.75 * (obs_max_hr - rhr_med),
            hr_sd_bpm=2.0,
        )
        if (rhr_med and obs_max_hr and obs_max_hr > rhr_med + 40)
        else {}
    )
    return {
        "lab_cpet_reference_count": 0,
        "whoop_api_vo2_reference_count": 0,
        "workouts_total": len(raw_wk),
        "workouts_gps_enabled": gps_enabled,
        "running_workouts_total": len(runs),
        "running_workouts_ge_15min": runs_15m,
        "gps_candidate_status": "BLOCKED_zero_gps_enabled_routes_in_local_archives",
        "observed_workout_max_hr_bpm": obs_max_hr,
        "p95_workout_max_hr_bpm": p95_max_hr,
        "rhr_nights": len(rhrs),
        "rhr_sd_bpm": round(rhr_sd, 3),
        "uth_passive_using_obs_hrmax": repeatability_summary([x for x in uth_obs if x is not None]),
        "uth_passive_using_p95_hrmax": repeatability_summary([x for x in uth_p95 if x is not None]),
        "uth_30d_block_means_repeatability": repeatability_summary(monthly_means),
        "anchor_sensitivity_analytical_note": "ACSM sensitivity uses an analytical 3.0 m/s @ 75% HRR operating point — NOT a recorded run or lab measurement.",
        "anchor_uncertainty_propagation": sens,
    }


# ---------------------------------------------------------------------------
# E. Healthspan longitudinal evidence & dependence audit (Req 7)
# ---------------------------------------------------------------------------


def benchmark_healthspan(pl: dict) -> dict:
    raw_cycles = json.loads(pl["strap.whoop.import.physiological_cycles.v1"].decode("utf-8"))
    raw_wk = json.loads(pl["strap.whoop.import.workouts.v1"].decode("utf-8"))
    ah_samples = json.loads(pl["strap.appleHealth.import.samples.v1"].decode("utf-8"))

    # Aggregate workouts by cycle start key
    z13_by_ck: dict[str, float] = {}
    z45_by_ck: dict[str, float] = {}
    str_by_ck: dict[str, float] = {}
    for r in raw_wk:
        f = r.get("fields") or {}
        ck = str(f.get("Cycle start time", "")).strip()
        dur = _f(f.get("Duration (min)")) or 0.0
        z13 = ((_f(f.get("HR Zone 1 %")) or 0.0) + (_f(f.get("HR Zone 2 %")) or 0.0) + (_f(f.get("HR Zone 3 %")) or 0.0)) / 100.0 * dur
        z45 = ((_f(f.get("HR Zone 4 %")) or 0.0) + (_f(f.get("HR Zone 5 %")) or 0.0)) / 100.0 * dur
        z13_by_ck[ck] = z13_by_ck.get(ck, 0.0) + z13
        z45_by_ck[ck] = z45_by_ck.get(ck, 0.0) + z45
        if str(f.get("Activity name", "")).strip() in ("Weightlifting", "Powerlifting", "Strength Trainer", "Functional Fitness"):
            str_by_ck[ck] = str_by_ck.get(ck, 0.0) + dur

    # Steps from Apple Health aggregated by UTC day (where available)
    steps_by_day: dict[str, float] = {}
    for x in ah_samples:
        if x.get("type") == "HKQuantityTypeIdentifierStepCount":
            v = (x.get("values") or {}).get("value")
            if isinstance(v, (int, float)) and math.isfinite(v) and v >= 0:
                dkey = datetime.fromtimestamp(float(x["startUnix"]), tz=timezone.utc).strftime("%Y-%m-%d")
                steps_by_day[dkey] = steps_by_day.get(dkey, 0.0) + float(v)

    cycles = []
    for r in raw_cycles:
        f = r.get("fields") or {}
        ts = _parse_whoop_ts(f.get("Cycle start time"), f.get("Cycle timezone"))
        if ts is not None:
            cycles.append((ts, f))
    cycles.sort(key=lambda x: x[0])

    series: dict[str, list[float | None]] = {
        "sleep_duration": [],
        "sleep_consistency": [],
        "steps": [],
        "hr_zones_1_3": [],
        "hr_zones_4_5": [],
        "strength_activity": [],
        "vo2_max": [],
        "resting_heart_rate": [],
        "lean_body_mass": [],
    }
    for ts, f in cycles:
        ck = str(f.get("Cycle start time", "")).strip()
        dkey = datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%d")
        series["sleep_duration"].append(_f(f.get("Asleep duration (min)")))
        series["sleep_consistency"].append(_f(f.get("Sleep consistency %")))
        series["steps"].append(steps_by_day.get(dkey))
        # Observed workout minutes only on tracked cycles (0 only when cycle exists with no matching workout, NOT missing days)
        series["hr_zones_1_3"].append(z13_by_ck.get(ck, 0.0))
        series["hr_zones_4_5"].append(z45_by_ck.get(ck, 0.0))
        series["strength_activity"].append(str_by_ck.get(ck, 0.0))
        series["vo2_max"].append(None)
        series["resting_heart_rate"].append(_f(f.get("Resting heart rate (bpm)")))
        series["lean_body_mass"].append(None)

    audit = healthspan_dependence_audit(series, window_long_days=180, window_short_days=30)
    # Also compute 30-day rolling autocorrelation lag-1 & lag-30 of RHR & SleepDuration to illustrate overlap persistence
    rhr_vals = [x for x in series["resting_heart_rate"] if x is not None]
    rhr_roll30 = [statistics.mean(rhr_vals[i : i + 30]) for i in range(max(0, len(rhr_vals) - 29))]
    rhr_roll180 = [statistics.mean(rhr_vals[i : i + 180]) for i in range(max(0, len(rhr_vals) - 179))]
    audit["rhr_30d_rolling_sd_bpm"] = round(statistics.stdev(rhr_roll30), 3) if len(rhr_roll30) >= 2 else None
    audit["rhr_180d_rolling_sd_bpm"] = round(statistics.stdev(rhr_roll180), 3) if len(rhr_roll180) >= 2 else None
    return audit


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--sqlite", type=Path, required=True)
    p.add_argument("--plist", type=Path, required=True)
    p.add_argument("--frozen-pairs", type=Path, required=True)
    p.add_argument("--whoop-zip", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True)
    args = p.parse_args()

    if args.output.resolve().is_relative_to(ROOT):
        p.error("output JSON must remain outside the git repository")

    t0 = time.perf_counter()
    pl = _load_plist_records(args.plist)
    report = {
        "benchmark": "STRAP Physiological Intelligence Lab V2",
        "scope": "research_only_no_production_changes",
        "privacy": "aggregate_metrics_only_no_raw_rows_or_timestamps",
        "oracle_formulas": benchmark_oracle_formulas(pl),
        "matched_nights": benchmark_matched_nights(args.sqlite, args.frozen_pairs, args.whoop_zip, pl),
        "day_strain_paired": benchmark_day_strain(args.sqlite, pl, whoop_zip=args.whoop_zip),
        "vo2_repeatability": benchmark_vo2(pl),
        "healthspan_dependence": benchmark_healthspan(pl),
    }
    report["total_runtime_s"] = round(time.perf_counter() - t0, 2)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, allow_nan=False), encoding="utf-8")
    print(json.dumps({"written": str(args.output), "total_runtime_s": report["total_runtime_s"]}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

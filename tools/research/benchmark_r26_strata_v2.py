#!/usr/bin/env python3
"""STRAP Lab V2 — R26 Optical Pulse & Respiratory Stratified Benchmark (Req 5).

Reads a privately extracted R26+R18 pickle outside git, freezes a deterministic
chronological 50/50 split (seen dev / unseen holdout), stratifies by motion
(`still <= 0.015g`, `low 0.015-0.05g`, `moderate 0.05-0.10g`, `motion > 0.10g`)
and sleep state (coarse band state 2 vs awake/other), and evaluates:
  1. Existing `whoop.research_v26_pulse.V26PulseEvidence` baseline
  2. New shadow `whoop.research_r26_shadow.V26PulseShadowEstimator` (parabolic + subharmonic)
  3. Existing Swift-mirrored `V26RespiratoryEvidenceMirror` (40s non-overlapping, integer bin)
  4. New shadow `V26RespiratoryEvidenceMirror` (log-power parabolic interpolation + sliding 10s step)

Reports error (MAE, bias, r, CI95, worst case) AND acceptance coverage together!
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pickle
import statistics
import sys
import time
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from whoop.health import resp_rate_from_rr
from whoop.records import RecordHeader, V18Sample, V26Waveform
from whoop.research_paired_lab import paired_stats
from whoop.research_r26_shadow import V26PulseShadowEstimator, V26RespiratoryEvidenceMirror
from whoop.research_v26_pulse import V26PulseEvidence


def _to_v26(t: tuple) -> V26Waveform:
    unix, rec_idx, subsec, rate_hz, burst_seq, ch_state, pflags, morph, sat, accel, samples, hflags, tail = t
    hdr = RecordHeader(
        version=26,
        flags=hflags,
        record_index=rec_idx,
        unix=unix,
        subsec_q15=subsec,
    )
    return V26Waveform(
        header=hdr,
        samples=list(samples),
        saturated=sat,
        dynamic_accel_g=accel,
        channel_state=ch_state,
        morphology_pass=morph,
        burst_seq=burst_seq,
        primary_flags_byte=pflags,
        aligned_tail_byte=tail,
    )


def _motion_stratum(accel_g: float | None) -> str:
    if accel_g is None:
        return "missing_accel"
    if accel_g <= 0.015:
        return "still_le_0.015g"
    if accel_g <= 0.05:
        return "low_0.015_0.05g"
    if accel_g <= 0.10:
        return "mod_0.05_0.10g"
    return "active_gt_0.10g"


def _eval_pulse_arm(records: list[V26Waveform], r18_near: dict, *, arm: str) -> list[dict]:
    base_est = V26PulseEvidence() if arm == "baseline" else None
    sh_est = (
        V26PulseShadowEstimator(
            enable_parabolic=(arm in ("shadow_parabolic", "shadow_parabolic_subharm", "shadow_relaxed_060")),
            enable_subharmonic_guard=(arm in ("shadow_parabolic_subharm", "shadow_relaxed_060")),
            min_periodicity=0.60 if arm == "shadow_relaxed_060" else 0.70,
        )
        if arm != "baseline"
        else None
    )
    rows = []
    for rec in records:
        if base_est is not None:
            base_est.ingest(rec)
            cand = base_est.candidate
            bpm = cand.bpm if (cand is not None and cand.unix == rec.unix) else None
            corr = cand.correlation if (cand is not None and cand.unix == rec.unix) else None
            harm_fix = False
        else:
            cand = sh_est.ingest(rec)
            bpm = cand.bpm if (cand is not None and cand.unix == rec.unix) else None
            corr = cand.correlation if (cand is not None and cand.unix == rec.unix) else None
            harm_fix = bool(cand.harmonic_corrected) if (cand is not None and cand.unix == rec.unix) else False

        r18 = r18_near.get(rec.unix)
        if r18 is None:
            rows.append({"unix": rec.unix, "ref_hr": None, "pred": bpm, "corr": corr, "stratum": "no_r18", "state": "no_r18", "harm_fix": harm_fix})
            continue
        hr, wearing, _rr, r18_accel, sleep_state, _sq = r18
        if not wearing or not (35 <= hr <= 220):
            rows.append({"unix": rec.unix, "ref_hr": None, "pred": bpm, "corr": corr, "stratum": "off_wrist_or_invalid_hr", "state": "invalid", "harm_fix": harm_fix})
            continue
        accel = r18_accel if r18_accel is not None else rec.dynamic_accel_g
        st = "asleep_state2" if sleep_state == 2 else f"state_{sleep_state}"
        rows.append({
            "unix": rec.unix,
            "ref_hr": float(hr),
            "pred": bpm,
            "corr": corr,
            "stratum": _motion_stratum(accel),
            "state": st,
            "harm_fix": harm_fix,
        })
    return rows


def _summarize_pulse(rows: list[dict], name: str) -> dict:
    strata = sorted({r["stratum"] for r in rows if r["ref_hr"] is not None})
    states = sorted({r["state"] for r in rows if r["ref_hr"] is not None})
    by_stratum = {}
    for st in strata:
        sub = [r for r in rows if r["stratum"] == st and r["ref_hr"] is not None]
        by_stratum[st] = paired_stats(f"{name}:{st}", [r["pred"] for r in sub], [r["ref_hr"] for r in sub], tolerances=(1.0, 2.0, 5.0)).to_dict()
    by_state = {}
    for st in states:
        sub = [r for r in rows if r["state"] == st and r["ref_hr"] is not None]
        by_state[st] = paired_stats(f"{name}:{st}", [r["pred"] for r in sub], [r["ref_hr"] for r in sub], tolerances=(1.0, 2.0, 5.0)).to_dict()
    valid = [r for r in rows if r["ref_hr"] is not None]
    overall = paired_stats(name, [r["pred"] for r in valid], [r["ref_hr"] for r in valid], tolerances=(1.0, 2.0, 5.0)).to_dict()
    overall["harmonic_corrections"] = sum(1 for r in valid if r["harm_fix"] and r["pred"] is not None)
    overall["unmatched_r18_records"] = sum(1 for r in rows if r["ref_hr"] is None)
    return {"overall": overall, "by_motion_stratum": by_stratum, "by_sleep_state": by_state}


def _eval_resp(records: list[V26Waveform], r18_near: dict, *, interpolate: bool, step_s: int, max_accel: float | None, name: str) -> dict:
    est = V26RespiratoryEvidenceMirror(
        max_accel_g=max_accel,
        min_conc=0.65,
        interpolate_peak=interpolate,
        sliding_step_s=step_s,
    )
    accepted = []
    for rec in records:
        res = est.ingest(rec)
        if res is not None:
            accepted.append(res)
    # Match each 40s burst to R18 RR-derived resp on [end_unix - 120, end_unix] window (only when >=120s available)
    preds = []
    refs = []
    strata = []
    for b in accepted:
        samples = []
        for u in range(b.end_unix - 119, b.end_unix + 1):
            r18 = r18_near.get(u)
            if r18 is None:
                continue
            hr, wearing, rr, accel, sstate, sq = r18
            samples.append(V18Sample(
                header=RecordHeader(version=18, flags=0, record_index=0, unix=u, subsec_q15=0),
                heart_rate=hr,
                rr_intervals_ms=list(rr),
                wearing=wearing,
                dynamic_accel_g=accel,
                sleep_state=sstate,
            ))
        rr_est = resp_rate_from_rr(samples) if len(samples) >= 60 else None
        ref_rpm = rr_est.breaths_per_min if (rr_est and rr_est.breaths_per_min is not None) else None
        preds.append(b.breaths_per_min)
        refs.append(ref_rpm)
        strata.append(_motion_stratum(b.median_accel_g))
    return {
        "name": name,
        "attempted_bursts": est.attempted_bursts,
        "accepted_bursts": len(accepted),
        "acceptance_rate": round(len(accepted) / max(1, est.attempted_bursts), 4),
        "resets": dict(est.resets),
        "accepted_by_motion_stratum": dict(Counter(strata)),
        "paired_vs_r18_rr_120s": paired_stats(name, preds, refs, tolerances=(1.0, 2.0)).to_dict(),
    }


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--extracted-pkl", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True)
    args = p.parse_args()
    if args.output.resolve().is_relative_to(ROOT):
        p.error("output JSON must remain outside git repository")

    t0 = time.perf_counter()
    raw_bytes = args.extracted_pkl.read_bytes()
    digest = hashlib.sha256(raw_bytes).hexdigest()
    data = pickle.loads(raw_bytes)
    r26_tuples = data["r26"]
    r18_near = data["r18_near"]
    recs = [_to_v26(t) for t in r26_tuples]
    # Deduplicate by unix timestamp preserving highest quality (morph=1, non-sat)
    by_u = {}
    for rec in recs:
        prev = by_u.get(rec.unix)
        if prev is None or (rec.morphology_pass, not rec.saturated) > (prev.morphology_pass, not prev.saturated):
            by_u[rec.unix] = rec
    ordered = [by_u[u] for u in sorted(by_u)]

    # Chronological 50/50 split: seen_dev vs unseen_holdout (frozen before any evaluation)
    mid = len(ordered) // 2
    dev_recs = ordered[:mid]
    ho_recs = ordered[mid:]

    arms = ("baseline", "shadow_parabolic", "shadow_parabolic_subharm", "shadow_relaxed_060")
    pulse_results = {"dev": {}, "unseen_holdout": {}}
    for arm in arms:
        t_arm = time.perf_counter()
        dev_rows = _eval_pulse_arm(dev_recs, r18_near, arm=arm)
        ho_rows = _eval_pulse_arm(ho_recs, r18_near, arm=arm)
        arm_ms = (time.perf_counter() - t_arm) * 1000.0
        pulse_results["dev"][arm] = {**_summarize_pulse(dev_rows, arm), "runtime_ms": round(arm_ms, 1)}
        pulse_results["unseen_holdout"][arm] = {**_summarize_pulse(ho_rows, arm), "runtime_ms": round(arm_ms, 1)}

    resp_results = {
        "dev": {
            "baseline_40s_quiet": _eval_resp(dev_recs, r18_near, interpolate=False, step_s=40, max_accel=0.10, name="resp_baseline_40s"),
            "shadow_40s_interp_quiet": _eval_resp(dev_recs, r18_near, interpolate=True, step_s=40, max_accel=0.10, name="resp_shadow_40s_interp"),
            "shadow_10s_slide_interp_quiet": _eval_resp(dev_recs, r18_near, interpolate=True, step_s=10, max_accel=0.10, name="resp_shadow_10s_interp"),
            "sensitivity_40s_unrestricted_motion": _eval_resp(dev_recs, r18_near, interpolate=False, step_s=40, max_accel=None, name="resp_40s_all_motion"),
        },
        "unseen_holdout": {
            "baseline_40s_quiet": _eval_resp(ho_recs, r18_near, interpolate=False, step_s=40, max_accel=0.10, name="resp_baseline_40s"),
            "shadow_40s_interp_quiet": _eval_resp(ho_recs, r18_near, interpolate=True, step_s=40, max_accel=0.10, name="resp_shadow_40s_interp"),
            "shadow_10s_slide_interp_quiet": _eval_resp(ho_recs, r18_near, interpolate=True, step_s=10, max_accel=0.10, name="resp_shadow_10s_interp"),
            "sensitivity_40s_unrestricted_motion": _eval_resp(ho_recs, r18_near, interpolate=False, step_s=40, max_accel=None, name="resp_40s_all_motion"),
        },
    }

    report = {
        "benchmark": "R26 Optical Pulse & Respiratory Stratified Evaluation",
        "extracted_sha256": digest,
        "total_unique_r26_seconds": len(ordered),
        "dev_seconds": len(dev_recs),
        "unseen_holdout_seconds": len(ho_recs),
        "r20_count": data.get("r20_count"),
        "r21_count": data.get("r21_count"),
        "r22_count": data.get("r22_count"),
        "note": "Reference HR is co-time R18 HR (same strap, NOT independent ECG); reference Resp is R18 RR-derived RSA (NOT capnography/chest band).",
        "pulse": pulse_results,
        "respiratory": resp_results,
        "total_runtime_s": round(time.perf_counter() - t0, 2),
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, allow_nan=False), encoding="utf-8")
    print(json.dumps({"written": str(args.output), "total_runtime_s": report["total_runtime_s"]}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

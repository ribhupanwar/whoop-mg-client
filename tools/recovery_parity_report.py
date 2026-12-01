"""Read-only Recovery Parity Lab report generator (deterministic).

Consumes a JSON night-spec and emits a per-night error report plus an aggregate
summary. It NEVER modifies production HRV, RHR, RR filtering, Recovery or step
logic and NEVER fabricates WHOOP reference values: a night without a reference
is reported as ``reference_available=false`` and excluded from accuracy stats.

Night-spec JSON schema (all fields optional except ``date_key``):

```json
{
  "nights": [
    {
      "date_key": "2026-11-24",
      "ln_rmssd": 4.10,
      "rhr": 56.0,
      "sleep_hours": 7.5,
      "sleep_need_hours": 8.0,
      "respiratory_rate": 14.2,
      "respiratory_rate_baseline": 14.0,
      "sleep_performance": 88.0,
      "reference_recovery": 61.0,
      "reference_hrv": 29.0,
      "reference_rhr": 77.0,
      "history_ln_rmssd": [4.0, 4.05, 4.02],
      "history_rhr": [58.0, 57.5, 57.0],
      "samples": [
        {"unix": 1000, "heart_rate": 60, "dynamic_accel_g": 0.01, "rr_intervals_ms": [1000]}
      ]
    }
  ]
}
```

Usage:
    python tools/recovery_parity_report.py --spec nights.json \
        --output-md report.md --output-json report.json
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Optional

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from whoop.accuracy.recovery_parity import (  # noqa: E402
    LAB_VERSION,
    NightRecoveryRow,
    analyze_night,
    attribute_recovery_error,
    build_report,
    investigate_baseline_window,
)
from whoop.records import RecordHeader, V18Sample  # noqa: E402


def _v18_from_dict(d: dict) -> V18Sample:
    unix = int(d["unix"])
    return V18Sample(
        header=RecordHeader(
            version=18, flags=0x80, record_index=unix, unix=unix, subsec_q15=0
        ),
        heart_rate=int(d.get("heart_rate", 0)),
        rr_intervals_ms=[int(v) for v in d.get("rr_intervals_ms", [])],
        dynamic_accel_g=d.get("dynamic_accel_g"),
    )


def _opt(d: dict, key: str) -> Optional[float]:
    v = d.get(key)
    return None if v is None else float(v)


def row_from_spec(d: dict) -> NightRecoveryRow:
    samples = d.get("samples")
    return analyze_night(
        date_key=str(d["date_key"]),
        ln_rmssd=_opt(d, "ln_rmssd"),
        rhr=_opt(d, "rhr"),
        sleep_hours=_opt(d, "sleep_hours"),
        sleep_need_hours=_opt(d, "sleep_need_hours"),
        respiratory_rate=_opt(d, "respiratory_rate"),
        respiratory_rate_baseline=_opt(d, "respiratory_rate_baseline"),
        sleep_performance=_opt(d, "sleep_performance"),
        reference_recovery=_opt(d, "reference_recovery"),
        reference_hrv=_opt(d, "reference_hrv"),
        reference_rhr=_opt(d, "reference_rhr"),
        history_ln_rmssd=d.get("history_ln_rmssd"),
        history_rhr=d.get("history_rhr"),
        samples=[_v18_from_dict(s) for s in samples] if samples else None,
    )


def _fmt(v: Optional[float], places: int = 2) -> str:
    return "n/a" if v is None else f"{v:.{places}f}"


def render_markdown(rows: list[NightRecoveryRow], spec: dict) -> str:
    report = build_report(rows)
    lines: list[str] = []
    lines.append("# Recovery Parity Lab — Per-Night Error Report")
    lines.append("")
    lines.append(f"- Lab version: `{LAB_VERSION}`")
    lines.append("- Mode: **read-only** (production HRV/RHR/RR/Recovery/steps unchanged)")
    lines.append(f"- Nights: {len(rows)}")
    lines.append(f"- Nights with genuine WHOOP reference: {report.reference_nights}")
    lines.append(f"- Aligned nights scored: {report.aligned_nights}")
    lines.append(f"- Coverage: {report.coverage_pct:.1f}%")
    lines.append(f"- Accuracy established: {report.accuracy_established}")
    if report.stats is not None:
        lines.append(
            f"- Error stats: MAE={report.stats.mae:.3f} "
            f"RMSE={report.stats.rmse:.3f} bias={report.stats.bias:+.3f}"
        )
    lines.append("")
    lines.append(f"> {report.note}")
    lines.append("")
    lines.append("## Baseline window in force")
    lines.append("")
    lines.append(
        "`Baseline.from_daily` consumes **all** supplied days; the 28-day "
        "(`ROLLING_BASELINE_DAYS`) and 7-day horizons are shown for sensitivity "
        "only and are not applied by production."
    )
    lines.append("")
    for sens in report.baseline_window_findings:
        lines.append(
            f"- horizon=`{sens.horizon}` days_used={sens.days_used} "
            f"ln_rmssd_mean={sens.ln_rmssd_mean:.4f} score={_fmt(sens.score, 1)}"
        )
    lines.append("")
    lines.append("## Per-night table")
    lines.append("")
    header = (
        "| date | prod | ref | err | hrv_c | rhr_c | sleep_c | "
        "rr_acc/raw | acf1 | 7d | 28d | all |"
    )
    lines.append(header)
    lines.append("|" + "---|" * 12)
    for r in rows:
        by_h = {s.horizon: s for s in r.baseline_sensitivity}
        rr = r.rr_quality
        lines.append(
            "| {date} | {prod} | {ref} | {err} | {hrv} | {rhr} | {slp} | "
            "{rracc}/{rrraw} | {acf1} | {h7} | {h28} | {hall} |".format(
                date=r.date_key,
                prod=_fmt(r.production.score, 1),
                ref=_fmt(r.reference_recovery, 1),
                err=_fmt(r.recovery_error, 2),
                hrv=_fmt(r.production.hrv_component, 1),
                rhr=_fmt(r.production.rhr_component, 1),
                slp=_fmt(r.production.sleep_component, 1),
                rracc=rr.accepted_nn_count if rr else "n/a",
                rrraw=rr.raw_rr_count if rr else "n/a",
                acf1=_fmt(rr.nn_diff_acf1, 3) if rr else "n/a",
                h7=_fmt(by_h.get("7").score if by_h.get("7") else None, 1),
                h28=_fmt(by_h.get("28").score if by_h.get("28") else None, 1),
                hall=_fmt(by_h.get("all").score if by_h.get("all") else None, 1),
            )
        )
    lines.append("")
    lines.append("## Overnight HRV window candidates (patent-inspired, shadow)")
    lines.append("")
    for r in rows:
        if all(w.rmssd_ms is None for w in r.hrv_windows):
            continue
        lines.append(f"### {r.date_key}")
        lines.append("")
        lines.append("| window | rmssd_ms | ln_rmssd | windows | coverage |")
        lines.append("|---|---|---|---|---|")
        for w in r.hrv_windows:
            lines.append(
                f"| {w.name} | {_fmt(w.rmssd_ms)} | {_fmt(w.ln_rmssd, 4)} | "
                f"{w.windows_used} | {_fmt(w.rr_coverage, 3)} |"
            )
        lines.append("")

    lines.append("## Recovery error attribution (genuine WHOOP reference only)")
    lines.append("")
    any_attr = False
    for r in rows:
        if not r.reference_available:
            continue
        any_attr = True
        attr = attribute_recovery_error(r)
        lines.append(f"### {r.date_key}")
        lines.append("")
        lines.append(f"- production={_fmt(attr.production_score, 1)} "
                     f"reference={_fmt(attr.reference_recovery, 1)} "
                     f"total_error={_fmt(attr.total_error, 2)}")
        lines.append(f"- hrv_component={_fmt(attr.hrv_component, 1)} "
                     f"reference_hrv_component={_fmt(attr.reference_hrv_component, 1)} "
                     f"contribution={_fmt(attr.hrv_error_contribution, 3)}")
        lines.append(f"- rhr_component={_fmt(attr.rhr_component, 1)} "
                     f"reference_rhr_component={_fmt(attr.reference_rhr_component, 1)} "
                     f"contribution={_fmt(attr.rhr_error_contribution, 3)}")
        lines.append(f"- dominant_driver={attr.dominant_driver}")
        lines.append("")
    if not any_attr:
        lines.append("_No night has a genuine WHOOP reference; attribution withheld._")
        lines.append("")

    lines.append("## Baseline-window investigation (unbounded vs 28d vs 7d)")
    lines.append("")
    # Use the first night that carries a multi-day history for the investigation.
    inv = None
    for d in spec.get("nights", []):
        hist = d.get("history_ln_rmssd")
        if hist and len(hist) >= 2:
            inv = investigate_baseline_window(
                [float(x) for x in hist],
                [float(x) for x in (d.get("history_rhr") or hist)],
            )
            break
    if inv is None:
        lines.append("_No multi-day history supplied; investigation withheld._")
        lines.append("")
    else:
        lines.append(
            f"- unbounded(production) matches `Baseline.from_daily`: "
            f"{inv.unbounded_matches_from_daily}"
        )
        lines.append(f"- max |all-28d| lnRMSSD drift: {_fmt(inv.max_abs_all_minus_d28, 4)}")
        lines.append(f"- max |all-7d|  lnRMSSD drift: {_fmt(inv.max_abs_all_minus_d7, 4)}")
        lines.append("")
        lines.append("| night_idx | days | all_mean | 28d_mean | 7d_mean | all-28d | all-7d |")
        lines.append("|---|---|---|---|---|---|---|")
        for p in inv.points:
            lines.append(
                f"| {p.index} | {p.days_available} | {p.all_mean:.4f} | "
                f"{_fmt(p.d28_mean, 4)} | {_fmt(p.d7_mean, 4)} | "
                f"{_fmt(p.all_minus_d28, 4)} | {_fmt(p.all_minus_d7, 4)} |"
            )
        lines.append("")
    return "\n".join(lines) + "\n"


def row_to_json(r: NightRecoveryRow) -> dict:
    by_h = {s.horizon: s for s in r.baseline_sensitivity}
    return {
        "date_key": r.date_key,
        "production_score": r.production.score,
        "production_level": r.production.level.name,
        "production_band": r.production.band,
        "hrv_component": r.production.hrv_component,
        "rhr_component": r.production.rhr_component,
        "sleep_component": r.production.sleep_component,
        "reference_recovery": r.reference_recovery,
        "reference_available": r.reference_available,
        "recovery_error": r.recovery_error,
        "recovery_abs_error": r.recovery_abs_error,
        "baseline_sensitivity": {
            s.horizon: {
                "days_used": s.days_used,
                "ln_rmssd_mean": s.ln_rmssd_mean,
                "score": s.score,
            }
            for s in r.baseline_sensitivity
        },
        "rr_quality": None
        if r.rr_quality is None
        else {
            "raw_rr_count": r.rr_quality.raw_rr_count,
            "accepted_nn_count": r.rr_quality.accepted_nn_count,
            "rejected_beats": r.rr_quality.rejected_beats,
            "coverage_pct": r.rr_quality.coverage_pct,
            "rr_coverage_ratio": r.rr_quality.rr_coverage_ratio,
            "nn_diff_acf1": r.rr_quality.nn_diff_acf1,
        },
        "hrv_windows": {
            w.name: {
                "rmssd_ms": w.rmssd_ms,
                "ln_rmssd": w.ln_rmssd,
                "windows_used": w.windows_used,
            }
            for w in r.hrv_windows
        },
        "provenance": {
            "source": r.provenance.source,
            "version": r.provenance.version,
            "validated": r.provenance.validated,
        },
        "_baseline_7": by_h.get("7").score if by_h.get("7") else None,
        "_baseline_28": by_h.get("28").score if by_h.get("28") else None,
        "_baseline_all": by_h.get("all").score if by_h.get("all") else None,
    }


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Read-only Recovery Parity Lab report")
    parser.add_argument("--spec", required=True, help="Path to night-spec JSON")
    parser.add_argument("--output-md", help="Write Markdown report here")
    parser.add_argument("--output-json", help="Write JSON report here")
    args = parser.parse_args(argv)

    spec = json.loads(Path(args.spec).read_text(encoding="utf-8"))
    rows = [row_from_spec(d) for d in spec.get("nights", [])]
    report = build_report(rows)

    md = render_markdown(rows, spec)

    # Baseline investigation from the first multi-day history, if any.
    inv_payload = None
    for d in spec.get("nights", []):
        hist = d.get("history_ln_rmssd")
        if hist and len(hist) >= 2:
            inv = investigate_baseline_window(
                [float(x) for x in hist],
                [float(x) for x in (d.get("history_rhr") or hist)],
            )
            inv_payload = {
                "unbounded_matches_from_daily": inv.unbounded_matches_from_daily,
                "max_abs_all_minus_d28": inv.max_abs_all_minus_d28,
                "max_abs_all_minus_d7": inv.max_abs_all_minus_d7,
                "points": [
                    {
                        "index": p.index,
                        "days_available": p.days_available,
                        "all_mean": p.all_mean,
                        "d28_mean": p.d28_mean,
                        "d7_mean": p.d7_mean,
                        "all_minus_d28": p.all_minus_d28,
                        "all_minus_d7": p.all_minus_d7,
                    }
                    for p in inv.points
                ],
            }
            break

    payload = {
        "lab_version": LAB_VERSION,
        "read_only": True,
        "nights": [row_to_json(r) for r in rows],
        "attribution": [
            {
                "date_key": a.date_key,
                "production_score": a.production_score,
                "reference_recovery": a.reference_recovery,
                "total_error": a.total_error,
                "hrv_error_contribution": a.hrv_error_contribution,
                "rhr_error_contribution": a.rhr_error_contribution,
                "sleep_error_contribution": a.sleep_error_contribution,
                "dominant_driver": a.dominant_driver,
            }
            for a in (attribute_recovery_error(r) for r in rows)
            if a.reference_recovery is not None
        ],
        "baseline_investigation": inv_payload,
        "summary": {
            "nights": len(rows),
            "reference_nights": report.reference_nights,
            "aligned_nights": report.aligned_nights,
            "coverage_pct": report.coverage_pct,
            "accuracy_established": report.accuracy_established,
            "note": report.note,
            "stats": None
            if report.stats is None
            else {
                "mae": report.stats.mae,
                "rmse": report.stats.rmse,
                "bias": report.stats.bias,
            },
        },
    }
    js = json.dumps(payload, indent=2, sort_keys=True) + "\n"

    if args.output_md:
        Path(args.output_md).write_text(md, encoding="utf-8")
    if args.output_json:
        Path(args.output_json).write_text(js, encoding="utf-8")
    if not args.output_md and not args.output_json:
        sys.stdout.write(md)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
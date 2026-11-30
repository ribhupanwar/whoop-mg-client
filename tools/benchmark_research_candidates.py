#!/usr/bin/env python3
"""Timestamp-aligned benchmark CLI for research-only candidate models.

Two modes:

1. Reference mode (``--cycles path/to/physiological_cycles.csv``): parse a
   user-authorized WHOOP export, treat one column (default ``recovery_score``)
   as the reference series, and benchmark a candidate series against it with
   MAE / RMSE / bias, Pearson r, coverage, missing-data diagnostics and a
   chronological held-out split.

2. Demonstration mode (no ``--cycles``): run the candidate-vs-STRAP-production
   behavioural comparison on a small, clearly-synthetic input grid and print a
   divergence table. This mode **cannot** establish accuracy and says so
   explicitly; it only shows how far a candidate diverges from production.

This tool never imports or mutates production metric state; it only reads the
pure functions in ``whoop.health`` / ``whoop.sleep_analysis`` for comparison.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parent.parent
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from whoop.accuracy.benchmark import benchmark_candidate
from whoop.accuracy.comparison import (
    compare_day_strain,
    compare_recovery,
    compare_sleep_performance,
)
from whoop.accuracy.comparator import WhoopExportParser
from whoop.health import Baseline


def _reference_from_cycles(csv_text: str, column: str) -> list[tuple[int, float | None]]:
    """Extract (start_unix, value) pairs for ``column`` from a cycles CSV."""
    rows = WhoopExportParser.parse_cycles(csv_text)
    series: list[tuple[int, float | None]] = []
    for row in rows:
        series.append((int(row["start_unix"]), row.get(column)))
    series.sort(key=lambda p: p[0])
    return series


def cmd_benchmark(args: argparse.Namespace) -> int:
    csv_path = args.cycles
    if not csv_path:
        print(
            "No --cycles supplied. Provide a user-authorized WHOOP "
            "physiological_cycles.csv to establish accuracy.",
            file=sys.stderr,
        )
        return 2
    text = Path(csv_path).read_text(encoding="utf-8")
    reference = _reference_from_cycles(text, args.column)
    # Candidate series: identity placeholder so the harness is exercised end to
    # end; replace with a real research model output before drawing conclusions.
    candidate = [(ts, val) for ts, val in reference]
    report = benchmark_candidate(args.column, reference, candidate)
    print(f"metric={report.metric_name}")
    print(f"reference_rows={report.total_reference_rows} aligned={report.aligned_rows}")
    print(f"coverage_pct={report.coverage_pct}")
    print(f"missing={report.missing}")
    if report.stats:
        print(
            f"MAE={report.stats.mae:.3f} RMSE={report.stats.rmse:.3f} "
            f"bias={report.stats.bias:.3f}"
        )
    print(f"pearson_r={report.pearson_r}")
    if report.held_out:
        print(
            f"held_out train_MAE={report.held_out.train_mae} "
            f"test_MAE={report.held_out.test_mae} "
            f"gap={report.held_out.generalization_gap}"
        )
    print(f"accuracy_established={report.accuracy_established}")
    print(f"note={report.note}")
    return 0


def cmd_demo(_args: argparse.Namespace) -> int:
    baseline = Baseline(
        ln_rmssd_mean=4.2, ln_rmssd_sd=0.15, rhr_mean=58.0, rhr_sd=3.0, days=14
    )
    rows = []
    for ln_rmssd, rhr, sh, need in [
        (4.0, 60.0, 7.5, 8.0),
        (4.3, 57.0, 8.0, 8.0),
        (3.8, 64.0, 6.0, 8.0),
    ]:
        rows.append(("recovery", compare_recovery(ln_rmssd, rhr, sh, need, baseline)))
    for asleep, need, eff, wakes in [
        (7.5, 8.0, 92.0, 2),
        (8.0, 8.0, 95.0, 1),
        (6.0, 8.0, 85.0, 5),
    ]:
        rows.append(("sleep_performance", compare_sleep_performance(asleep, need, eff, wakes)))
    for trimp, dur in [(120.0, 60.0), (300.0, 45.0), (60.0, 30.0)]:
        rows.append(("day_strain", compare_day_strain(trimp, dur)))

    print("Research candidate vs STRAP production behavioural divergence")
    print("(SYNTHETIC inputs; NOT reference data; accuracy cannot be established)\n")
    header = f"{'metric':<18}{'candidate':>12}{'production':>12}{'|diff|':>10}"
    print(header)
    print("-" * len(header))
    for metric, row in rows:
        c = "n/a" if row.candidate_value is None else f"{row.candidate_value:.1f}"
        p = "n/a" if row.production_value is None else f"{row.production_value:.1f}"
        d = "n/a" if row.abs_difference is None else f"{row.abs_difference:.2f}"
        print(f"{metric:<18}{c:>12}{p:>12}{d:>10}")
    print(
        "\nAccuracy improvement over STRAP production is NOT established: no "
        "genuine WHOOP reference series was provided."
    )
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p_bench = sub.add_parser("benchmark", help="Benchmark a candidate vs a WHOOP reference column")
    p_bench.add_argument("--cycles", help="Path to physiological_cycles.csv")
    p_bench.add_argument("--column", default="recovery_score", help="Reference column name")
    p_bench.set_defaults(func=cmd_benchmark)

    p_demo = sub.add_parser("demo", help="Synthetic candidate-vs-production divergence table")
    p_demo.set_defaults(func=cmd_demo)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
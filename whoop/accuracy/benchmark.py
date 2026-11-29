"""Timestamp-aligned benchmark harness for research-only candidate models.

This module is the *measurement* layer for the STRAP WHOOP reconstruction work.
It is model-agnostic: it never imports or changes production Recovery, HRV, RHR,
Sleep, Strain or Healthspan code. Instead it takes two time series —

* a **reference** series (e.g. a user-authorized WHOOP export value per cycle), and
* one or more **candidate** series (e.g. a research model's output per cycle),

aligns them on a shared timestamp axis, and reports:

* coverage (how many reference rows had a usable candidate value),
* missing-data diagnostics (which rows were dropped and why),
* error metrics MAE / RMSE / bias over the aligned pairs,
* Pearson correlation *r* over the aligned pairs,
* a **chronological held-out split** (train prefix / test suffix) so a fit on the
  early rows can be scored on later, unseen rows without leakage.

Design mirrors :mod:`whoop.accuracy.longitudinal` (which already provides
``compute_error_stats`` / ``evaluate_metric_ab``) but adds the timestamp
alignment, correlation and held-out split that the reconstruction task needs.
It reuses :func:`whoop.accuracy.longitudinal.compute_error_stats` for MAE/RMSE/
bias so there is a single source of truth for those numbers.

No reference data is bundled. If no genuine WHOOP reference series is supplied,
:func:`benchmark_candidate` returns a report whose ``accuracy_established`` is
``False`` and whose ``note`` states that accuracy improvement cannot be
established — callers must surface that rather than implying parity.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field
from typing import Callable, Iterable, Optional, Sequence

from .longitudinal import ErrorStats, compute_error_stats


@dataclass(frozen=True)
class AlignedPair:
    """A single (timestamp, reference, candidate) row after alignment."""

    timestamp: int
    reference: float
    candidate: float


@dataclass(frozen=True)
class MissingDataDiagnostics:
    """Why reference rows did not contribute a usable aligned pair."""

    total_reference_rows: int
    missing_reference_value: int
    missing_candidate_value: int
    non_finite_values: int
    aligned_rows: int

    @property
    def dropped_rows(self) -> int:
        return self.total_reference_rows - self.aligned_rows


@dataclass(frozen=True)
class HeldOutSplit:
    """Chronological train/test partition of aligned pairs.

    ``train`` is the earliest ``train_fraction`` of rows; ``test`` is the
    remainder. A candidate that only looks good on ``train`` but regresses on
    ``test`` is overfitting the prefix, which this split exposes.
    """

    train: tuple[AlignedPair, ...]
    test: tuple[AlignedPair, ...]

    @property
    def train_mae(self) -> Optional[float]:
        stats = compute_error_stats((p.reference, p.candidate) for p in self.train)
        return stats.mae if stats else None

    @property
    def test_mae(self) -> Optional[float]:
        stats = compute_error_stats((p.reference, p.candidate) for p in self.test)
        return stats.mae if stats else None

    @property
    def generalization_gap(self) -> Optional[float]:
        """test_mae - train_mae; large positive means the prefix was overfit."""
        if self.test_mae is None or self.train_mae is None:
            return None
        return self.test_mae - self.train_mae


@dataclass(frozen=True)
class BenchmarkReport:
    """Full benchmark result for one candidate series against a reference."""

    metric_name: str
    total_reference_rows: int
    aligned_rows: int
    coverage_pct: float
    missing: MissingDataDiagnostics
    stats: Optional[ErrorStats]
    pearson_r: Optional[float]
    held_out: Optional[HeldOutSplit]
    accuracy_established: bool
    note: str


def _pearson_r(pairs: Sequence[AlignedPair]) -> Optional[float]:
    """Pearson correlation between reference and candidate over aligned pairs.

    Returns ``None`` for fewer than 2 pairs or zero variance in either series
    (correlation undefined), never a fabricated 0.0.
    """
    n = len(pairs)
    if n < 2:
        return None
    xs = [p.reference for p in pairs]
    ys = [p.candidate for p in pairs]
    mean_x = sum(xs) / n
    mean_y = sum(ys) / n
    sxx = sum((x - mean_x) ** 2 for x in xs)
    syy = sum((y - mean_y) ** 2 for y in ys)
    if sxx <= 0.0 or syy <= 0.0:
        return None
    sxy = sum((x - mean_x) * (y - mean_y) for x, y in zip(xs, ys))
    return sxy / math.sqrt(sxx * syy)


def align_by_timestamp(
    reference: Iterable[tuple[int, Optional[float]]],
    candidate: Iterable[tuple[int, Optional[float]]],
) -> tuple[list[AlignedPair], MissingDataDiagnostics]:
    """Align reference and candidate series on whole-second timestamps.

    Both inputs are ``(timestamp, value)`` pairs; ``value`` may be ``None`` to
    represent a missing reading. Rows are matched by exact timestamp. A row
    contributes an :class:`AlignedPair` only when both values are present and
    finite. Every other reference row is counted in the returned diagnostics so
    coverage and missingness are explicit rather than silently dropped.
    """
    ref_map: dict[int, Optional[float]] = {}
    for ts, val in reference:
        ref_map[ts] = val
    cand_map: dict[int, Optional[float]] = {}
    for ts, val in candidate:
        cand_map[ts] = val

    total = len(ref_map)
    missing_ref = missing_cand = non_finite = 0
    aligned: list[AlignedPair] = []
    for ts in sorted(ref_map):
        ref_val = ref_map[ts]
        cand_val = cand_map.get(ts)
        if ref_val is None:
            missing_ref += 1
            continue
        if cand_val is None:
            missing_cand += 1
            continue
        if not (math.isfinite(ref_val) and math.isfinite(cand_val)):
            non_finite += 1
            continue
        aligned.append(AlignedPair(ts, ref_val, cand_val))

    diagnostics = MissingDataDiagnostics(
        total_reference_rows=total,
        missing_reference_value=missing_ref,
        missing_candidate_value=missing_cand,
        non_finite_values=non_finite,
        aligned_rows=len(aligned),
    )
    return aligned, diagnostics


def chronological_holdout(
    pairs: Sequence[AlignedPair], train_fraction: float = 0.7
) -> Optional[HeldOutSplit]:
    """Split aligned pairs into an earliest train prefix and a later test suffix.

    Pairs must already be time-ordered (as produced by :func:`align_by_timestamp`).
    Returns ``None`` when there are too few pairs to split meaningfully (< 4) or
    when the fraction would leave either side empty.
    """
    if not 0.0 < train_fraction < 1.0:
        raise ValueError("train_fraction must be strictly between 0 and 1")
    n = len(pairs)
    if n < 4:
        return None
    cut = int(round(n * train_fraction))
    if cut <= 0 or cut >= n:
        return None
    return HeldOutSplit(train=tuple(pairs[:cut]), test=tuple(pairs[cut:]))


def benchmark_candidate(
    metric_name: str,
    reference: Iterable[tuple[int, Optional[float]]],
    candidate: Iterable[tuple[int, Optional[float]]],
    *,
    train_fraction: float = 0.7,
    require_reference: bool = True,
) -> BenchmarkReport:
    """Benchmark one candidate series against a timestamped reference series.

    ``reference`` is the ground-truth series (e.g. WHOOP export). ``candidate``
    is the research model output. When ``require_reference`` is True and the
    reference series is empty, the report is returned with
    ``accuracy_established=False`` and a note that accuracy improvement cannot be
    established — this is the honest "no genuine reference data" path.
    """
    ref_list = list(reference)
    aligned, missing = align_by_timestamp(ref_list, candidate)

    if not ref_list and require_reference:
        return BenchmarkReport(
            metric_name=metric_name,
            total_reference_rows=0,
            aligned_rows=0,
            coverage_pct=0.0,
            missing=missing,
            stats=None,
            pearson_r=None,
            held_out=None,
            accuracy_established=False,
            note=(
                "No genuine WHOOP reference series supplied; accuracy "
                "improvement cannot be established."
            ),
        )

    coverage = (
        100.0 * len(aligned) / missing.total_reference_rows
        if missing.total_reference_rows > 0
        else 0.0
    )
    # Reuse the single source of truth for MAE/RMSE/bias.
    stats = compute_error_stats((p.reference, p.candidate) for p in aligned)
    r = _pearson_r(aligned)
    split = chronological_holdout(aligned, train_fraction=train_fraction)

    established = bool(aligned) and stats is not None
    note = (
        f"Benchmarked {len(aligned)} aligned rows"
        + (f" (held-out test MAE {split.test_mae:.3f})" if split and split.test_mae is not None else "")
        + "."
    )
    return BenchmarkReport(
        metric_name=metric_name,
        total_reference_rows=missing.total_reference_rows,
        aligned_rows=len(aligned),
        coverage_pct=round(coverage, 2),
        missing=missing,
        stats=stats,
        pearson_r=r,
        held_out=split,
        accuracy_established=established,
        note=note,
    )


def benchmark_series(
    metric_name: str,
    reference: Sequence[tuple[int, Optional[float]]],
    candidates: dict[str, Sequence[tuple[int, Optional[float]]]],
    *,
    train_fraction: float = 0.7,
) -> dict[str, BenchmarkReport]:
    """Benchmark several named candidate series against one reference series.

    Convenience wrapper used by the comparison harness so Recovery, Sleep
    Performance and Day Strain candidates can be scored side by side.
    """
    return {
        name: benchmark_candidate(
            metric_name, reference, series, train_fraction=train_fraction
        )
        for name, series in candidates.items()
    }
"""Research-only candidate models for Recovery, Sleep Performance and Day Strain.

Shadow-mode only: this module never modifies production metrics. It exists so
candidate scoring functions can be *benchmarked* against retained reference data
with :mod:`whoop.accuracy.benchmark` before any production consideration.

Honesty notes (read before reusing these functions):

* The numeric constants below are **illustrative sensitivity parameters**, not
  reverse-engineered WHOOP coefficients and not fitted to any dataset. They are
  deliberately simple, monotone, bounded shapes chosen so the functions are
  executable and testable. They are **not** validated and must not be presented
  as an accuracy improvement over STRAP production.
* The Sleep Performance candidate here is a *placeholder shape* only. The
  documented public SP-C2 reconstruction (LeonardSEO/wearable5.0
  ``SCORE_MODELS.md``) is implemented independently in
  ``whoop/research_sleep_performance.py`` on PR #379. Do not duplicate that
  formula here; reconcile in favour of #379's sourced version before any
  production use.
* Production STRAP implementations for the same quantities live in
  ``whoop.health.recovery_score``, ``whoop.sleep_analysis.analyze_sleep`` and
  ``whoop.health.strain_score``. Those are the comparison baselines; this module
  is never wired into them.

Every function returns a :class:`CandidateResult` that reports which inputs were
missing instead of fabricating a value (frozen guardrail: missing stays missing).
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field
from typing import Optional

RESEARCH_VERSION = "2026.11.30-r2"

# The three candidate families, exposed so callers/benchmarks can iterate.
CANDIDATE_NAMES = ("recovery", "sleep_performance", "day_strain")


@dataclass
class Provenance:
    """Where a candidate value came from, for rollback and audit."""

    source: str
    version: str = RESEARCH_VERSION
    inputs: list[str] = field(default_factory=list)
    validated: bool = False


@dataclass
class CandidateResult:
    """A candidate value plus explicit missing-data provenance.

    ``value`` is ``None`` whenever any required input is missing or invalid; the
    offending names are listed in ``missing_inputs`` so a benchmark can count
    coverage rather than silently dropping rows.
    """

    value: Optional[float]
    missing_inputs: list[str]
    provenance: Provenance


def sleep_performance_candidate(
    time_in_bed_min: float,
    sleep_needed_min: float,
    wake_events: int,
    deep_min: float,
    rem_min: float,
) -> CandidateResult:
    """Illustrative Sleep Performance shape (0-100). NOT the sourced SP-C2.

    ``base`` is capped time-in-bed / sleep-need; a small per-extra-wake penalty
    is applied. ``deep_min``/``rem_min`` are accepted for interface parity with
    staged-sleep inputs but do not affect this placeholder shape. See module
    docstring: use PR #379's ``leonardseo_sp_c2`` for the documented formula.
    """
    missing: list[str] = []
    if not math.isfinite(time_in_bed_min) or time_in_bed_min <= 0:
        missing.append("time_in_bed_min")
    if not math.isfinite(sleep_needed_min) or sleep_needed_min <= 0:
        missing.append("sleep_needed_min")
    if not math.isfinite(wake_events) or wake_events < 0:
        missing.append("wake_events")
    if missing:
        return CandidateResult(
            None,
            missing,
            Provenance("SP placeholder shape (heuristic, unvalidated)",
                       inputs=["time_in_bed_min", "sleep_needed_min", "wake_events"]),
        )
    base = min(1.0, time_in_bed_min / sleep_needed_min)
    penalty = 0.02 * max(0, wake_events - 1)
    value = max(0.0, min(100.0, (base - penalty) * 100.0))
    return CandidateResult(
        value,
        [],
        Provenance("SP placeholder shape (heuristic, unvalidated)",
                   inputs=["time_in_bed_min", "sleep_needed_min", "wake_events"]),
    )


def recovery_candidate(
    hrv_ms: float,
    rhr_bpm: float,
    sleep_performance: float,
) -> CandidateResult:
    """Illustrative Recovery shape (0-100). NOT WHOOP recovery, NOT fitted.

    A logistic of a simple linear combination of HRV, resting HR and sleep
    performance. The weights (0.5 / -0.8 / 0.2), centre points (40 / 60 / 70)
    and slope (15) are arbitrary monotone-shape constants, not estimated from
    data. Compare against ``whoop.health.recovery_score`` via the benchmark.
    """
    missing: list[str] = []
    if not math.isfinite(hrv_ms) or hrv_ms <= 0:
        missing.append("hrv_ms")
    if not math.isfinite(rhr_bpm) or rhr_bpm <= 0:
        missing.append("rhr_bpm")
    if not math.isfinite(sleep_performance) or sleep_performance < 0:
        missing.append("sleep_performance")
    if missing:
        return CandidateResult(
            None,
            missing,
            Provenance("REC heuristic logistic (unvalidated)",
                       inputs=["hrv_ms", "rhr_bpm", "sleep_performance"]),
        )
    score = (
        50.0
        + 0.5 * (hrv_ms - 40.0)
        - 0.8 * (rhr_bpm - 60.0)
        + 0.2 * (sleep_performance - 70.0)
    )
    value = 1.0 / (1.0 + math.exp(-(score - 50.0) / 15.0)) * 100.0
    return CandidateResult(
        value,
        [],
        Provenance("REC heuristic logistic (unvalidated)",
                   inputs=["hrv_ms", "rhr_bpm", "sleep_performance"]),
    )


def day_strain_candidate(hr_load: float, duration_min: float) -> CandidateResult:
    """Illustrative Day Strain shape (0-21). NOT WHOOP strain, NOT fitted.

    ``hr_load`` is an arbitrary caller-supplied cardiovascular load integral
    (e.g. a TRIMP-like sum); the divisor ``10.0`` and cap ``21.0`` are shape
    constants. Muscular/anaerobic work not captured by HR load is a documented
    limitation. Compare against ``whoop.health.strain_score`` via the benchmark.
    """
    missing: list[str] = []
    if not math.isfinite(hr_load) or hr_load < 0:
        missing.append("hr_load")
    if not math.isfinite(duration_min) or duration_min <= 0:
        missing.append("duration_min")
    if missing:
        return CandidateResult(
            None,
            missing,
            Provenance("DS heuristic linear (unvalidated)",
                       inputs=["hr_load", "duration_min"]),
        )
    value = min(21.0, (hr_load / max(1.0, duration_min)) * 10.0)
    return CandidateResult(
        value,
        [],
        Provenance("DS heuristic linear (unvalidated)",
                   inputs=["hr_load", "duration_min"]),
    )
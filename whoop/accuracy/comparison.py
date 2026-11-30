"""Behavioural comparison of research candidates vs STRAP production metrics.

This is **not** an accuracy comparison. With no genuine WHOOP reference series
available, accuracy improvement cannot be established (see
:func:`whoop.accuracy.benchmark.benchmark_candidate`). What this module *can*
measure is how far a research candidate diverges from the current STRAP
production implementation when both are fed equivalent inputs. That divergence
table is the evidence a reviewer needs before deciding whether a candidate is
worth promoting to a reference-data benchmark.

Bridges between candidate inputs and production inputs are explicit and simple;
they are documented per function and are themselves not validated. Production
functions are imported read-only and never modified.
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Optional

from ..health import Baseline, recovery_score, strain_score
from ..recovery_sleep_strain_research import (
    day_strain_candidate,
    recovery_candidate,
    sleep_performance_candidate,
)


@dataclass(frozen=True)
class DivergenceRow:
    """One paired candidate-vs-production comparison on equivalent inputs."""

    metric: str
    candidate_value: Optional[float]
    production_value: Optional[float]
    abs_difference: Optional[float]
    note: str


def _diff(a: Optional[float], b: Optional[float]) -> Optional[float]:
    if a is None or b is None:
        return None
    return round(abs(a - b), 3)


def compare_recovery(
    ln_rmssd: float,
    rhr: float,
    sleep_hours: float,
    sleep_need_hours: float,
    baseline: Baseline,
) -> DivergenceRow:
    """Compare candidate Recovery vs ``health.recovery_score`` on one day.

    Bridge: candidate HRV input is ``exp(ln_rmssd)`` ms; candidate sleep
    performance is the production sleep component ``100*min(hours/need, 1)`` so
    both models see the same sleep signal. Production uses the caller's
    ``baseline``; the candidate logistic has no baseline concept (documented
    limitation).
    """
    prod = recovery_score(
        ln_rmssd=ln_rmssd,
        rhr=rhr,
        sleep_hours=sleep_hours,
        sleep_need_hours=sleep_need_hours,
        baseline=baseline,
    )
    hrv_ms = math.exp(ln_rmssd) if ln_rmssd > 0 else 0.0
    sleep_perf = 100.0 * min(sleep_hours / sleep_need_hours, 1.0) if sleep_need_hours > 0 else 0.0
    cand = recovery_candidate(hrv_ms, rhr, sleep_perf)
    return DivergenceRow(
        metric="recovery",
        candidate_value=cand.value,
        production_value=prod.score,
        abs_difference=_diff(cand.value, prod.score),
        note="candidate has no personal-baseline concept; production is baseline-relative",
    )


def compare_sleep_performance(
    asleep_hours: float,
    need_hours: float,
    efficiency_pct: float,
    wake_events: int,
) -> DivergenceRow:
    """Compare candidate Sleep Performance vs the production composite.

    Bridge: the production composite (``sleep_analysis.analyze_sleep``) is the
    mean of its available components (duration-vs-need, efficiency, consistency,
    inverse-stress). With consistency and stress unavailable we approximate the
    production value as the mean of duration-vs-need and efficiency, matching the
    two components both models share. Candidate uses time-in-bed = asleep hours.
    """
    duration_component = min(100.0, 100.0 * asleep_hours / need_hours) if need_hours > 0 else 0.0
    prod_value = round((duration_component + efficiency_pct) / 2.0, 1)
    cand = sleep_performance_candidate(
        time_in_bed_min=asleep_hours * 60.0,
        sleep_needed_min=need_hours * 60.0,
        wake_events=wake_events,
        deep_min=0.0,
        rem_min=0.0,
    )
    return DivergenceRow(
        metric="sleep_performance",
        candidate_value=cand.value,
        production_value=prod_value,
        abs_difference=_diff(cand.value, prod_value),
        note="production approximated from shared duration+efficiency components; candidate SP is a placeholder shape (see PR #379 for sourced SP-C2)",
    )


def compare_day_strain(trimp: float, duration_min: float) -> DivergenceRow:
    """Compare candidate Day Strain vs ``health.strain_score`` on one day.

    Bridge: candidate ``hr_load`` is the Banister TRIMP value; ``duration_min``
    only scales the candidate's per-minute rate. Production maps TRIMP through a
    saturating 0-21 curve with no duration input (documented difference).
    """
    prod = strain_score(trimp)
    cand = day_strain_candidate(trimp, duration_min)
    return DivergenceRow(
        metric="day_strain",
        candidate_value=cand.value,
        production_value=prod,
        abs_difference=_diff(cand.value, prod),
        note="production is a saturating TRIMP curve; candidate is a duration-normalised linear rate",
    )
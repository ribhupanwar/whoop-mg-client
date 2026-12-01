"""Read-only Recovery Parity Lab.

This module is a *measurement* harness. It never imports-and-mutates, re-tunes,
re-routes or weakens production HRV, RHR, RR filtering, Recovery or historical
step logic (see ``docs/ALGORITHM_FREEZE.md``). Production functions are imported
read-only and called unchanged; every candidate is a pure shadow computation
whose result is reported beside the production value, never substituted for it.

What it measures
----------------
1. **Recovery score components** -- the production ``health.recovery_score``
   weighted composite (hrv / rhr / sleep, renormalised over available inputs,
   optional respiratory-rate illness damping) is decomposed per night so a
   reviewer can see *which* component moved the score.
2. **Baseline window** -- ``health.Baseline.from_daily`` consumes *every*
   supplied day; ``health.ROLLING_BASELINE_DAYS`` (28) and
   ``health.MIN_BASELINE_DAYS`` (7) are the only window constants and neither is
   applied by ``from_daily``. This harness recomputes the baseline under a
   trailing 7-day, 28-day, and all-history window so the sensitivity of the
   score to the baseline horizon is explicit and evidence-backed.
3. **RR quality** -- per night the raw / accepted-NN beat counts, rejection
   reasons, RR coverage ratio and the observation-only ACF1 / coverage
   diagnostics (``metrics.hrv_extended_diagnostics``) are surfaced so a low
   score can be attributed to signal quality rather than physiology.
4. **Overnight HRV windows** -- patent-inspired alternatives (whole-night,
   pooled slow-wave, late-night-weighted, temporally distributed) are computed
   with the existing shadow estimators in ``hrv_research`` /
   ``research_overnight_weighting`` / ``nightly_weighting_research`` and scored
   against whatever genuine WHOOP reference values the caller supplies.

Honesty contract
----------------
* No WHOOP reference data is bundled. When a night has no reference value the
  report marks ``reference_available=False`` and ``accuracy_established=False``
  rather than implying parity (frozen guardrail: missing stays missing).
* Every candidate carries a ``Provenance`` with ``validated=False``.
* The module is deterministic: identical inputs produce identical reports.
"""

from __future__ import annotations

import math
import statistics
from dataclasses import dataclass, field
from typing import Iterable, Optional, Sequence

from ..health import (
    MIN_BASELINE_DAYS,
    ROLLING_BASELINE_DAYS,
    Baseline,
    RecoveryResult,
    recovery_score,
)
from ..hrv_research import SamplePoint, run_all_candidates
from ..metrics import hrv_extended_diagnostics
from ..research_overnight_weighting import NightEpoch, estimate_weighted_night
from .longitudinal import ErrorStats, compute_error_stats

LAB_VERSION = "2026.12.01-recovery-parity-r1"

# Baseline horizons compared by the lab. ``"all"`` reproduces the current
# production behaviour of ``Baseline.from_daily`` (no cap). The integer windows
# are trailing-day caps applied to the most recent nights.
BASELINE_HORIZONS: tuple[str, ...] = ("all", str(ROLLING_BASELINE_DAYS), "7")

# Patent-inspired overnight HRV window candidates, resolved lazily from the
# existing shadow estimators so this lab never re-implements production HRV.
HRV_WINDOW_CANDIDATES: tuple[str, ...] = (
    "1_production_longest_deep",
    "5_pooled_sws_rmssd",
    "8_temporally_distributed_sws",
    "9_stage_independent_quiet_pooled",
)


@dataclass(frozen=True)
class Provenance:
    """Where a lab value came from, for rollback and audit."""

    source: str
    version: str = LAB_VERSION
    inputs: list[str] = field(default_factory=list)
    validated: bool = False


@dataclass(frozen=True)
class BaselineSensitivity:
    """One night's Recovery score recomputed under each baseline horizon."""

    horizon: str
    days_used: int
    ln_rmssd_mean: float
    ln_rmssd_sd: float
    rhr_mean: float
    rhr_sd: float
    score: Optional[float]
    hrv_component: Optional[float]
    rhr_component: Optional[float]
    sleep_component: Optional[float]


@dataclass(frozen=True)
class RrQuality:
    """Per-night RR signal-quality summary (observation only, never a gate)."""

    raw_rr_count: int
    accepted_nn_count: int
    rejected_beats: int
    coverage_pct: float
    rr_coverage_ratio: Optional[float]
    nn_diff_acf1: Optional[float]
    acf1_below_floor: Optional[bool]
    rr_over_coverage: Optional[bool]
    window_type: str


@dataclass(frozen=True)
class HrvWindowCandidate:
    """One overnight HRV window candidate's value for a single night."""

    name: str
    rmssd_ms: Optional[float]
    ln_rmssd: Optional[float]
    windows_used: int
    rr_coverage: Optional[float]


@dataclass(frozen=True)
class NightRecoveryRow:
    """Full read-only Recovery parity record for one night."""

    date_key: str
    # Production inputs (unchanged, supplied by the caller).
    ln_rmssd: Optional[float]
    rhr: Optional[float]
    sleep_hours: Optional[float]
    sleep_need_hours: Optional[float]
    respiratory_rate: Optional[float]
    respiratory_rate_baseline: Optional[float]
    sleep_performance: Optional[float]
    # Production result, called read-only.
    production: RecoveryResult
    # The production baseline in force for the headline result (read-only).
    baseline: Optional[Baseline]
    # Genuine WHOOP reference, when the caller has one for this night.
    reference_recovery: Optional[float]
    reference_hrv: Optional[float]
    reference_rhr: Optional[float]
    # Lab computations.
    baseline_sensitivity: tuple[BaselineSensitivity, ...]
    rr_quality: Optional[RrQuality]
    hrv_windows: tuple[HrvWindowCandidate, ...]
    provenance: Provenance

    @property
    def reference_available(self) -> bool:
        return self.reference_recovery is not None and math.isfinite(
            self.reference_recovery
        )

    @property
    def recovery_error(self) -> Optional[float]:
        """signed candidate(production) - reference; positive = overestimate."""
        if not self.reference_available or self.production.score is None:
            return None
        return self.production.score - self.reference_recovery

    @property
    def recovery_abs_error(self) -> Optional[float]:
        err = self.recovery_error
        return None if err is None else abs(err)


def _finite_or_none(value: object) -> Optional[float]:
    if value is None:
        return None
    try:
        f = float(value)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return None
    return f if math.isfinite(f) else None


def _windowed_baseline(
    ln_rmssd: Sequence[float], rhr: Sequence[float], horizon: str
) -> Optional[Baseline]:
    """Build a Baseline from the trailing ``horizon`` days.

    ``horizon == "all"`` reproduces ``Baseline.from_daily`` exactly (no cap),
    which is the current production behaviour. Integer horizons cap to the most
    recent N nights. Returns ``None`` when the window cannot form a baseline.
    """
    if horizon == "all":
        return Baseline.from_daily(list(ln_rmssd), list(rhr))
    try:
        n = int(horizon)
    except (TypeError, ValueError):
        return None
    if n <= 0:
        return None
    return Baseline.from_daily(list(ln_rmssd)[-n:], list(rhr)[-n:])


def _baseline_sensitivity(
    history_ln_rmssd: Sequence[float],
    history_rhr: Sequence[float],
    ln_rmssd: Optional[float],
    rhr: Optional[float],
    sleep_hours: Optional[float],
    sleep_need_hours: Optional[float],
    sleep_performance: Optional[float],
    respiratory_rate: Optional[float],
    respiratory_rate_baseline: Optional[float],
) -> tuple[BaselineSensitivity, ...]:
    rows: list[BaselineSensitivity] = []
    for horizon in BASELINE_HORIZONS:
        baseline = _windowed_baseline(history_ln_rmssd, history_rhr, horizon)
        days_used = baseline.days if baseline is not None else 0
        if baseline is None:
            rows.append(
                BaselineSensitivity(
                    horizon=horizon,
                    days_used=0,
                    ln_rmssd_mean=0.0,
                    ln_rmssd_sd=0.0,
                    rhr_mean=0.0,
                    rhr_sd=0.0,
                    score=None,
                    hrv_component=None,
                    rhr_component=None,
                    sleep_component=None,
                )
            )
            continue
        result = recovery_score(
            ln_rmssd=ln_rmssd,
            rhr=rhr,
            sleep_hours=sleep_hours,
            sleep_need_hours=sleep_need_hours,
            baseline=baseline,
            respiratory_rate=respiratory_rate,
            respiratory_rate_baseline=respiratory_rate_baseline,
            sleep_performance=sleep_performance,
        )
        rows.append(
            BaselineSensitivity(
                horizon=horizon,
                days_used=days_used,
                ln_rmssd_mean=round(baseline.ln_rmssd_mean, 6),
                ln_rmssd_sd=round(baseline.ln_rmssd_sd, 6),
                rhr_mean=round(baseline.rhr_mean, 6),
                rhr_sd=round(baseline.rhr_sd, 6),
                score=result.score,
                hrv_component=result.hrv_component,
                rhr_component=result.rhr_component,
                sleep_component=result.sleep_component,
            )
        )
    return tuple(rows)


def _rr_quality(samples: Optional[Sequence[object]]) -> Optional[RrQuality]:
    """Observation-only RR quality from raw V18 samples, or ``None``.

    Accepts anything ``metrics.hrv_extended_diagnostics`` accepts (V18Sample
    streams). Never gates or modifies production HRV.
    """
    if not samples:
        return None
    diag = hrv_extended_diagnostics(list(samples))  # type: ignore[arg-type]
    raw = int(diag.raw_rr_count)
    accepted = int(diag.accepted_nn_count)
    return RrQuality(
        raw_rr_count=raw,
        accepted_nn_count=accepted,
        rejected_beats=raw - accepted,
        coverage_pct=float(diag.coverage_percentage),
        rr_coverage_ratio=diag.rr_coverage_ratio,
        nn_diff_acf1=diag.nn_diff_acf1,
        acf1_below_floor=diag.acf1_below_floor,
        rr_over_coverage=diag.rr_over_coverage,
        window_type=str(diag.selected_calculation_window),
    )


def _hrv_windows(
    sample_points: Optional[Sequence[SamplePoint]],
    session_start: Optional[int],
    session_end: Optional[int],
) -> tuple[HrvWindowCandidate, ...]:
    """Patent-inspired overnight HRV window candidates for one night.

    Uses the existing shadow ``hrv_research.run_all_candidates`` unchanged. When
    no session window or samples are supplied, every candidate is reported as
    missing (``rmssd_ms=None``) rather than fabricated.
    """
    if not sample_points or session_start is None or session_end is None:
        return tuple(
            HrvWindowCandidate(name, None, None, 0, None)
            for name in HRV_WINDOW_CANDIDATES
        )
    all_candidates = run_all_candidates(
        list(sample_points), int(session_start), int(session_end)
    )
    out: list[HrvWindowCandidate] = []
    for name in HRV_WINDOW_CANDIDATES:
        c = all_candidates.get(name)
        if c is None:
            out.append(HrvWindowCandidate(name, None, None, 0, None))
        else:
            out.append(
                HrvWindowCandidate(
                    name=name,
                    rmssd_ms=c.rmssd_ms,
                    ln_rmssd=c.ln_rmssd,
                    windows_used=c.windows_used,
                    rr_coverage=c.rr_coverage,
                )
            )
    return tuple(out)


def analyze_night(
    *,
    date_key: str,
    ln_rmssd: Optional[float],
    rhr: Optional[float],
    sleep_hours: Optional[float] = None,
    sleep_need_hours: Optional[float] = None,
    baseline: Optional[Baseline] = None,
    history_ln_rmssd: Optional[Sequence[float]] = None,
    history_rhr: Optional[Sequence[float]] = None,
    respiratory_rate: Optional[float] = None,
    respiratory_rate_baseline: Optional[float] = None,
    sleep_performance: Optional[float] = None,
    reference_recovery: Optional[float] = None,
    reference_hrv: Optional[float] = None,
    reference_rhr: Optional[float] = None,
    samples: Optional[Sequence[object]] = None,
    sample_points: Optional[Sequence[SamplePoint]] = None,
    session_start: Optional[int] = None,
    session_end: Optional[int] = None,
) -> NightRecoveryRow:
    """Analyse one night read-only and return a full parity row.

    ``baseline`` (optional) is the production baseline used for the headline
    ``production`` result; when omitted, the all-history window is used so the
    headline matches ``Baseline.from_daily`` behaviour. ``history_*`` feed the
    baseline-horizon sensitivity table; when omitted they default to the single
    night's own values (so the lab still runs, but the sensitivity is trivial).
    """
    hist_ln = list(history_ln_rmssd) if history_ln_rmssd is not None else []
    hist_rhr = list(history_rhr) if history_rhr is not None else []
    if not hist_ln and ln_rmssd is not None:
        hist_ln = [ln_rmssd]
    if not hist_rhr and rhr is not None:
        hist_rhr = [rhr]

    prod_baseline = baseline
    if prod_baseline is None:
        prod_baseline = _windowed_baseline(hist_ln, hist_rhr, "all")

    production = recovery_score(
        ln_rmssd=ln_rmssd,
        rhr=rhr,
        sleep_hours=sleep_hours,
        sleep_need_hours=sleep_need_hours,
        baseline=prod_baseline,
        respiratory_rate=respiratory_rate,
        respiratory_rate_baseline=respiratory_rate_baseline,
        sleep_performance=sleep_performance,
    )

    sensitivity = _baseline_sensitivity(
        hist_ln,
        hist_rhr,
        ln_rmssd,
        rhr,
        sleep_hours,
        sleep_need_hours,
        sleep_performance,
        respiratory_rate,
        respiratory_rate_baseline,
    )

    return NightRecoveryRow(
        date_key=date_key,
        ln_rmssd=ln_rmssd,
        rhr=rhr,
        sleep_hours=sleep_hours,
        sleep_need_hours=sleep_need_hours,
        respiratory_rate=respiratory_rate,
        respiratory_rate_baseline=respiratory_rate_baseline,
        sleep_performance=sleep_performance,
        production=production,
        baseline=prod_baseline,
        reference_recovery=_finite_or_none(reference_recovery),
        reference_hrv=_finite_or_none(reference_hrv),
        reference_rhr=_finite_or_none(reference_rhr),
        baseline_sensitivity=sensitivity,
        rr_quality=_rr_quality(samples),
        hrv_windows=_hrv_windows(sample_points, session_start, session_end),
        provenance=Provenance(
            source="read-only recovery parity lab",
            inputs=[
                "ln_rmssd",
                "rhr",
                "sleep_hours",
                "sleep_need_hours",
                "respiratory_rate",
                "sleep_performance",
            ],
        ),
    )


@dataclass(frozen=True)
class RecoveryParityReport:
    """Aggregate read-only report across many nights."""

    metric_name: str
    nights: tuple[NightRecoveryRow, ...]
    reference_nights: int
    aligned_nights: int
    stats: Optional[ErrorStats]
    baseline_window_findings: tuple[BaselineSensitivity, ...]
    provenance: Provenance

    @property
    def coverage_pct(self) -> float:
        if not self.nights:
            return 0.0
        return round(100.0 * self.aligned_nights / len(self.nights), 2)

    @property
    def accuracy_established(self) -> bool:
        return self.aligned_nights > 0 and self.stats is not None

    @property
    def note(self) -> str:
        if not self.accuracy_established:
            return (
                "No genuine WHOOP reference recovery series supplied; accuracy "
                "improvement cannot be established."
            )
        return (
            f"Benchmarked {self.aligned_nights} aligned nights "
            f"(MAE {self.stats.mae:.3f}, bias {self.stats.bias:+.3f})."
        )


def build_report(
    rows: Iterable[NightRecoveryRow],
) -> RecoveryParityReport:
    """Aggregate per-night rows into a report with honest coverage stats."""
    night_list = list(rows)
    ref_pairs = [
        (r.reference_recovery, r.production.score)
        for r in night_list
        if r.reference_available and r.production.score is not None
    ]
    stats = compute_error_stats(
        (ref, cast) for ref, cast in ref_pairs  # type: ignore[misc]
    )
    # Baseline-window finding: the all-history horizon row of the first night
    # that has one, else an empty tuple. This documents the live production
    # window so a reviewer sees the horizon actually in force.
    window_findings: tuple[BaselineSensitivity, ...] = ()
    for r in night_list:
        for sens in r.baseline_sensitivity:
            if sens.horizon == "all":
                window_findings = (sens,)
                break
        if window_findings:
            break
    return RecoveryParityReport(
        metric_name="recovery",
        nights=tuple(night_list),
        reference_nights=sum(1 for r in night_list if r.reference_available),
        aligned_nights=len(ref_pairs),
        stats=stats,
        baseline_window_findings=window_findings,
        provenance=Provenance(source="read-only recovery parity lab aggregator"),
    )


def overnight_weighted_candidate(
    epochs: Sequence[NightEpoch],
    *,
    late_night_gain: float = 1.0,
    sws_gain: float = 1.0,
) -> tuple[Optional[float], Optional[float], int, int]:
    """Patent-inspired late-night/SWS-weighted overnight HRV & RHR candidate.

    Thin wrapper over the existing shadow ``estimate_weighted_night`` so the lab
    can score a weighted candidate beside production without re-implementing it.
    Returns ``(hrv_rmssd_ms, rhr_bpm, accepted_epochs, total_epochs)``.
    """
    result = estimate_weighted_night(
        list(epochs), late_night_gain=late_night_gain, sws_gain=sws_gain
    )
    return (
        result.hrv_rmssd_ms,
        result.rhr_bpm,
        result.accepted_epochs,
        result.total_epochs,
    )


@dataclass(frozen=True)
class BaselineDivergencePoint:
    """One night's baseline mean under each horizon, for divergence analysis."""

    index: int
    days_available: int
    all_mean: float
    d28_mean: Optional[float]
    d7_mean: Optional[float]
    all_minus_d28: Optional[float]
    all_minus_d7: Optional[float]


@dataclass(frozen=True)
class BaselineInvestigation:
    """Read-only finding on the unbounded vs rolling baseline behaviour.

    ``from_daily`` (production) consumes every supplied day. This quantifies how
    far that unbounded mean drifts from a trailing 28-day and 7-day mean as the
    history grows, so a reviewer sees the size of the effect without any
    production change.
    """

    points: tuple[BaselineDivergencePoint, ...]
    max_abs_all_minus_d28: Optional[float]
    max_abs_all_minus_d7: Optional[float]
    unbounded_matches_from_daily: bool
    provenance: Provenance


def investigate_baseline_window(
    history_ln_rmssd: Sequence[float],
    history_rhr: Sequence[float],
) -> BaselineInvestigation:
    """Quantify unbounded ``from_daily`` vs trailing 28/7-day baseline drift.

    For each night ``i`` the baseline is rebuilt from ``history[: i + 1]`` under
    the ``all`` (production), ``28`` and ``7`` horizons. ``unbounded_matches_
    from_daily`` asserts the ``all`` horizon equals ``Baseline.from_daily`` on
    the full history (the production behaviour), so the finding is evidence, not
    a claim.
    """
    ln = list(history_ln_rmssd)
    rhr = list(history_rhr)
    points: list[BaselineDivergencePoint] = []
    for i in range(len(ln)):
        sub_ln = ln[: i + 1]
        sub_rhr = rhr[: i + 1]
        all_b = Baseline.from_daily(sub_ln, sub_rhr)
        d28_b = _windowed_baseline(sub_ln, sub_rhr, str(ROLLING_BASELINE_DAYS))
        d7_b = _windowed_baseline(sub_ln, sub_rhr, "7")
        all_mean = all_b.ln_rmssd_mean if all_b else 0.0
        d28_mean = d28_b.ln_rmssd_mean if d28_b else None
        d7_mean = d7_b.ln_rmssd_mean if d7_b else None
        points.append(
            BaselineDivergencePoint(
                index=i,
                days_available=len(sub_ln),
                all_mean=round(all_mean, 6),
                d28_mean=None if d28_mean is None else round(d28_mean, 6),
                d7_mean=None if d7_mean is None else round(d7_mean, 6),
                all_minus_d28=None
                if d28_mean is None
                else round(all_mean - d28_mean, 6),
                all_minus_d7=None if d7_mean is None else round(all_mean - d7_mean, 6),
            )
        )
    diffs28 = [abs(p.all_minus_d28) for p in points if p.all_minus_d28 is not None]
    diffs7 = [abs(p.all_minus_d7) for p in points if p.all_minus_d7 is not None]
    full_all = Baseline.from_daily(ln, rhr)
    unbounded_matches = bool(
        points and points[-1].all_mean == round(full_all.ln_rmssd_mean, 6)
        if full_all
        else False
    )
    return BaselineInvestigation(
        points=tuple(points),
        max_abs_all_minus_d28=round(max(diffs28), 6) if diffs28 else None,
        max_abs_all_minus_d7=round(max(diffs7), 6) if diffs7 else None,
        unbounded_matches_from_daily=unbounded_matches,
        provenance=Provenance(
            source="read-only baseline-window investigation",
            inputs=["history_ln_rmssd", "history_rhr"],
        ),
    )


@dataclass(frozen=True)
class RecoveryErrorAttribution:
    """Explain a Recovery error using genuine WHOOP reference components.

    The production score is a weighted mean of component scores
    (``hrv``/``rhr``/``sleep``). When WHOOP reference HRV/RHR/sleep are
    available, each reference component is recomputed through the *same*
    production logistic so the gap can be attributed to a component rather
    than asserted. Any component without a genuine reference is reported
    ``None`` (never fabricated).
    """

    date_key: str
    production_score: Optional[float]
    reference_recovery: Optional[float]
    total_error: Optional[float]
    hrv_component: Optional[float]
    rhr_component: Optional[float]
    sleep_component: Optional[float]
    reference_hrv_component: Optional[float]
    reference_rhr_component: Optional[float]
    reference_sleep_component: Optional[float]
    hrv_error_contribution: Optional[float]
    rhr_error_contribution: Optional[float]
    sleep_error_contribution: Optional[float]
    dominant_driver: Optional[str]
    provenance: Provenance


def _logistic_component(z: float) -> float:
    return 100.0 / (1.0 + math.exp(-z))


def attribute_recovery_error(
    row: NightRecoveryRow,
    baseline: Optional[Baseline] = None,
) -> RecoveryErrorAttribution:
    """Attribute a night's Recovery error to HRV / RHR / sleep components.

    Uses only genuine WHOOP reference values already on ``row`` (never
    fabricates). Reference components are pushed through the same production
    logistic and weights as ``recovery_score`` so the contributions are
    comparable to the production score. ``dominant_driver`` names the largest
    absolute weighted contribution, or ``None`` when nothing is attributable.
    """
    base = baseline
    if base is None:
        base = row.baseline
    if base is None:
        base = _windowed_baseline(
            [row.ln_rmssd] if row.ln_rmssd is not None else [],
            [row.rhr] if row.rhr is not None else [],
            "all",
        )

    def _ref_hrv_component() -> Optional[float]:
        if row.reference_hrv is None or base is None or row.reference_hrv <= 0:
            return None
        ln_ref = math.log(row.reference_hrv)
        if base.ln_rmssd_sd > 0:
            return _logistic_component(
                (ln_ref - base.ln_rmssd_mean) / base.ln_rmssd_sd
            )
        return _logistic_component(0.0)

    def _ref_rhr_component() -> Optional[float]:
        if row.reference_rhr is None or base is None:
            return None
        if base.rhr_sd > 0:
            return _logistic_component(
                -(row.reference_rhr - base.rhr_mean) / base.rhr_sd
            )
        return _logistic_component(0.0)

    ref_hrv_c = _ref_hrv_component()
    ref_rhr_c = _ref_rhr_component()
    # Sleep reference component is only available if the caller supplied a
    # reference sleep performance; the row schema does not carry one, so it
    # stays None (missing stays missing).
    ref_sleep_c: Optional[float] = None

    total_error = row.recovery_error

    # Weighted contributions: weight * (production_component - reference_component)
    # renormalised over the components that have both values. This mirrors the
    # production weighted-mean so contributions sum toward the total error.
    contrib: dict[str, Optional[float]] = {
        "hrv": None,
        "rhr": None,
        "sleep": None,
    }
    weight_map = {"hrv": 0.5, "rhr": 0.2, "sleep": 0.3}
    pairs: list[tuple[str, float, float]] = []
    if row.production.hrv_component is not None and ref_hrv_c is not None:
        pairs.append(("hrv", row.production.hrv_component, ref_hrv_c))
    if row.production.rhr_component is not None and ref_rhr_c is not None:
        pairs.append(("rhr", row.production.rhr_component, ref_rhr_c))
    # Sleep reference component unavailable -> no sleep contribution.
    total_w = sum(weight_map[k] for k, _, _ in pairs)
    if pairs and total_w > 0:
        for k, prod_c, ref_c in pairs:
            contrib[k] = round(weight_map[k] * (prod_c - ref_c) / total_w, 4)

    dominant: Optional[str] = None
    finite_contrib = {k: v for k, v in contrib.items() if v is not None}
    if finite_contrib:
        dominant = max(finite_contrib, key=lambda k: abs(finite_contrib[k]))

    return RecoveryErrorAttribution(
        date_key=row.date_key,
        production_score=row.production.score,
        reference_recovery=row.reference_recovery,
        total_error=None if total_error is None else round(total_error, 4),
        hrv_component=row.production.hrv_component,
        rhr_component=row.production.rhr_component,
        sleep_component=row.production.sleep_component,
        reference_hrv_component=None
        if ref_hrv_c is None
        else round(ref_hrv_c, 4),
        reference_rhr_component=None
        if ref_rhr_c is None
        else round(ref_rhr_c, 4),
        reference_sleep_component=ref_sleep_c,
        hrv_error_contribution=contrib["hrv"],
        rhr_error_contribution=contrib["rhr"],
        sleep_error_contribution=contrib["sleep"],
        dominant_driver=dominant,
        provenance=Provenance(
            source="read-only recovery error attribution",
            inputs=["reference_hrv", "reference_rhr", "production_components"],
        ),
    )


__all__ = [
    "BASELINE_HORIZONS",
    "HRV_WINDOW_CANDIDATES",
    "LAB_VERSION",
    "BaselineDivergencePoint",
    "BaselineInvestigation",
    "BaselineSensitivity",
    "HrvWindowCandidate",
    "NightRecoveryRow",
    "Provenance",
    "RecoveryErrorAttribution",
    "RecoveryParityReport",
    "RrQuality",
    "analyze_night",
    "attribute_recovery_error",
    "build_report",
    "investigate_baseline_window",
    "overnight_weighted_candidate",
]
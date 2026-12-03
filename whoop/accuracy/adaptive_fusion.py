"""Offline, fail-closed sensor consensus and personal calibration research.

Inputs are *already decoded* observations, not raw ADC or ECG codes. No BLE,
production metric, or firmware writes. Agreement is not proof of accuracy.
"""
from __future__ import annotations

from dataclasses import dataclass
from datetime import date
from math import isfinite
from statistics import median
from typing import Iterable

from .longitudinal import compute_error_stats


@dataclass(frozen=True)
class Scope:
    device: str
    firmware: str
    metric: str
    unit: str
    method: str


@dataclass(frozen=True)
class MetricPolicy:
    unit: str
    minimum: float
    maximum: float
    agreement: float
    maximum_offset: float
    minimum_gain: float


# Proposed conservative engineering gates, NOT physiological calibration.
POLICIES = {
    "heart_rate": MetricPolicy("bpm", 25, 230, 3, 3, 0.2),
    "resting_hr": MetricPolicy("bpm", 25, 120, 2, 3, 0.2),
    "respiration": MetricPolicy("breaths/min", 8, 25, 2, 1, 0.1),
    "hrv": MetricPolicy("ms", 1, 300, 5, 5, 0.5),
    "recovery": MetricPolicy("percentage_points", 0, 100, 3, 8, 1),
}
# Separate physical modalities; alternate decoders of one stream do not vote twice.
FAMILIES = {
    "heart_rate": {"ecg", "ppg"},
    "resting_hr": {"ecg", "ppg"},
    "respiration": {"ecg_edr", "ppg_modulation", "rr_rsa"},
    "hrv": {"ecg_rr", "ppg_rr"},
}


def _policy(scope: Scope) -> MetricPolicy:
    p = POLICIES.get(scope.metric)
    if not all((scope.device, scope.firmware, scope.method)) or p is None or scope.unit != p.unit:
        raise ValueError("unknown scope, metric or unit")
    return p


def _valid(value: float | None, p: MetricPolicy) -> bool:
    return value is not None and isfinite(value) and p.minimum <= value <= p.maximum


@dataclass(frozen=True)
class Evidence:
    scope: Scope
    start: int
    end: int
    family: str
    source: str
    value: float | None
    coverage: float
    quality_passed: bool
    clock_verified: bool
    identity_verified: bool
    motion_passed: bool
    # Shared provenance prevents counting e.g. PPG-derived RR as independent PPG.
    lineage: str
    evidence_id: str


@dataclass(frozen=True)
class Consensus:
    value: float | None
    accepted_sources: tuple[str, ...]
    rejected: tuple[str, ...]
    reason: str


def fuse(scope: Scope, start: int, end: int, observations: Iterable[Evidence]) -> Consensus:
    p = _policy(scope)
    if start < 0 or not 0 < end - start <= 86400:
        raise ValueError("invalid window")
    eligible = []
    rejected = []
    for row in observations:
        reason = None
        if row.scope != scope or (row.start, row.end) != (start, end):
            reason = "scope/window mismatch"
        elif row.family not in FAMILIES.get(scope.metric, set()):
            reason = "unsupported modality"
        elif not all((row.source, row.lineage, row.evidence_id)):
            reason = "missing provenance"
        elif not (row.quality_passed and row.clock_verified and row.identity_verified and row.motion_passed):
            reason = "quality/clock/identity/motion gate"
        elif not isfinite(row.coverage) or not 0.8 <= row.coverage <= 1 or not _valid(row.value, p):
            reason = "coverage/value gate"
        if reason:
            rejected.append(f"{row.source}: {reason}")
        else:
            eligible.append(row)
    # Fail on duplicate modality or lineage instead of picking the most agreeable.
    if (len({r.family for r in eligible}) != len(eligible)
            or len({r.lineage for r in eligible}) != len(eligible)
            or len({r.evidence_id for r in eligible}) != len(eligible)):
        return Consensus(None, (), tuple(sorted(rejected)), "non-independent or duplicate evidence")
    if len(eligible) < 2:
        return Consensus(None, (), tuple(sorted(rejected)), "insufficient independent evidence")
    values = [r.value for r in eligible]
    if max(values) - min(values) > p.agreement:
        return Consensus(None, (), tuple(sorted(rejected)), "sensor disagreement")
    return Consensus(median(values), tuple(sorted(r.source for r in eligible)),
                     tuple(sorted(rejected)), "research consensus; not validated accuracy")


@dataclass(frozen=True)
class PairedNight:
    scope: Scope
    day: str
    reference: float | None
    baseline: float | None
    candidate: float | None
    reference_id: str
    reference_kind: str  # official_export or independent_reference


@dataclass(frozen=True)
class CalibrationReport:
    offset: float | None
    training_n: int
    holdout_reference_n: int
    common_holdout_n: int
    baseline_coverage: float
    candidate_coverage: float
    baseline_mae: float | None
    candidate_mae: float | None
    calibrated_mae: float | None
    calibrated_coverage: float
    gate: str


def evaluate_calibration(scope: Scope, rows: Iterable[PairedNight], cutoff: str) -> CalibrationReport:
    """Fit one bounded robust offset on prior nights; freeze it for future holdout.

    Reference-free, duplicate, cross-firmware and synthetic observations cannot
    authorize a candidate. No persistent model or production promotion occurs.
    """
    p = _policy(scope)
    cutoff_date = date.fromisoformat(cutoff)
    rows = list(rows)
    if any(r.scope != scope for r in rows):
        raise ValueError("mixed device/firmware/metric/method scope")
    days = [date.fromisoformat(r.day) for r in rows]
    if len(set(days)) != len(days):
        raise ValueError("duplicate night")
    eligible = [(d, r) for d, r in zip(days, rows)
                if r.reference_kind in {"official_export", "independent_reference"}
                and bool(r.reference_id) and _valid(r.reference, p)]
    # One immutable reference identifier must not be reused across nights.
    if len({r.reference_id for _, r in eligible}) != len(eligible):
        raise ValueError("duplicate reference observation")
    train = [r for d, r in eligible if d < cutoff_date and _valid(r.candidate, p)]
    holdout = [r for d, r in eligible if d >= cutoff_date]
    offset = median(r.reference - r.candidate for r in train) if len(train) >= 14 else None
    if offset is not None and abs(offset) > p.maximum_offset:
        offset = None  # a large discrepancy needs root cause investigation
    n = len(holdout)
    baseline = [r for r in holdout if _valid(r.baseline, p)]
    candidates = [r for r in holdout if _valid(r.candidate, p)]
    calibrated = [r for r in candidates if offset is not None and _valid(r.candidate + offset, p)]
    calibrated_days = {r.day for r in calibrated}
    common = [r for r in baseline if r.day in calibrated_days]
    def mae(pred):
        stats = compute_error_stats((r.reference, pred(r)) for r in common)
        return stats.mae if stats else None
    old, raw, adjusted = (mae(lambda r: r.baseline), mae(lambda r: r.candidate),
                          mae(lambda r: r.candidate + offset)) if common else (None, None, None)
    bc, cc, ac = ((len(baseline)/n, len(candidates)/n, len(calibrated)/n)
                  if n else (0., 0., 0.))
    gate = "insufficient evidence"
    if offset is not None and n >= 14 and len(common) >= 14:
        if ac < bc or ac < cc or ac < 0.8:
            gate = "coverage regression"
        elif old - adjusted < p.minimum_gain or adjusted > raw:
            gate = "no demonstrated improvement"
        else:
            gate = "holdout passed; independent review required"
    return CalibrationReport(offset, len(train), n, len(common), bc, cc, old, raw,
                             adjusted, ac, gate)

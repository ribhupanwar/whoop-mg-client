"""Read-only diagnostic classifier for legacy StressEngineV2 metadata provenance.

Background (verified on 13,633 persisted model_version == 1 rows):
- An earlier pre-fix writer set ``estimated = True`` whenever 3-minute EMA
  smoothing altered a score by > 0.001, even for measured historical HRV rows.
- Current ``StressEngineV2.swift`` already preserves ``estimated = False`` on
  EMA-smoothed historical rows, but persisted ``model_version == 1`` rows are
  never recomputed on read.

This module is strictly non-mutating and diagnostic-only: it never alters
scores, invents RR intervals, or changes Stress admission/recovery logic.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Mapping, Any

EMA_SUFFIX = "; 3-min EMA smoothed"
LEGACY_MODEL_VERSION = 1


@dataclass(frozen=True)
class StressProvenanceClassification:
    category: str
    likely_ema_conflated: bool
    rr_present: bool
    is_hr_only_fallback: bool
    needs_versioned_recompute: bool


def classify_persisted_stress_minute(
    row: Mapping[str, Any],
    *,
    model_version: int = LEGACY_MODEL_VERSION,
) -> StressProvenanceClassification:
    """Classify a persisted ``stress_minute`` payload without mutating it."""
    method = str(row.get("method") or "")
    source = str(row.get("source") or "")
    estimated = bool(row.get("estimated"))
    provenance = str(row.get("provenance") or "")
    rr_beats = int(row.get("rrBeats") or 0)
    has_ema_suffix = provenance.endswith(EMA_SUFFIX)
    is_unavailable = method == "unavailable" or method == ""
    is_hr_only = "HR-only" in method
    rr_present = rr_beats > 0

    if is_unavailable:
        conflated = model_version == LEGACY_MODEL_VERSION and estimated and has_ema_suffix
        return StressProvenanceClassification(
            category="unavailable_legacy_ema_flag" if conflated else "unavailable",
            likely_ema_conflated=conflated,
            rr_present=False,
            is_hr_only_fallback=False,
            needs_versioned_recompute=conflated,
        )

    # Pre-fix conflation only affects legacy model_version == 1 rows whose
    # provenance ends with the EMA smoothing tag and came from historical v18
    # (or legacy quiet/motion HR-only measured minutes with duration > 0).
    measured_dur = int(row.get("measuredDurationSeconds") or 0)
    historical_or_measured = source == "historical v18" or measured_dur > 0
    likely_conflated = (
        model_version == LEGACY_MODEL_VERSION
        and estimated
        and has_ema_suffix
        and historical_or_measured
    )

    if is_hr_only:
        cat = "hr_only_rr_present" if rr_present else "hr_only_no_rr"
        if likely_conflated:
            cat += "_legacy_ema_flag"
    elif estimated and not likely_conflated:
        cat = "provisional_or_estimated"
    elif likely_conflated:
        cat = "hrv_measured_legacy_ema_flag"
    else:
        cat = "hrv_measured"

    return StressProvenanceClassification(
        category=cat,
        likely_ema_conflated=likely_conflated,
        rr_present=rr_present,
        is_hr_only_fallback=is_hr_only,
        needs_versioned_recompute=likely_conflated,
    )

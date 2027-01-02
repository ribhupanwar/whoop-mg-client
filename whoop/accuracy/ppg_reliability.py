"""Non-gating diagnostic reliability tier combining R18 PDAF log-variance with inner[25] bit 5.

Validated on strict chronological 50/50 holdout (n = 207,330 holdout seconds)
against the separate Type-40 `live_rr_record` stream (NOT clinical ECG).
Never alters production HR, HRV, RR, Sleep, Recovery, or Stress scoring.
"""
from __future__ import annotations

import math
from dataclasses import dataclass

SQ_CALIBRATED_MAX = -5.2
SQ_EXPANDED_MAX = -3.5
BIT5_CH2_SPECTRAL_RATIO_LOW = 0x20
BIT6_MULTIMODAL_GT5_PEAKS = 0x40
BIT4_CH1_SPECTRAL_RATIO_LOW = 0x10


@dataclass(frozen=True)
class PPGReliabilityAssessment:
    tier: str
    ch2_spectral_ratio_low: bool | None
    multimodal_gt5_peaks: bool | None
    ch1_spectral_ratio_low: bool | None


def classify_ppg_reliability(
    signal_quality_log_variance: float | None,
    cardiac_flags: int | None,
) -> PPGReliabilityAssessment:
    """Classify a single R18 second into a non-gating diagnostic reliability tier.

    Tiers (chronological holdout vs separate Type-40 live_rr_record stream):
    - `ultra_clean`:     `sq <= -5.2` and `bit5 == 0` (0.56% >=10 bpm, MAE 2.09 bpm)
    - `clean_expanded`:  (`sq <= -5.2` and `bit5 == 1`) or (`-5.2 < sq <= -3.5` and `bit5 == 0`)
    - `degraded_b5`:     `-5.2 < sq <= -3.5` and `bit5 == 1` (31.87% >=10 bpm, MAE 11.94 bpm)
    - `poor_sq`:         `sq > -3.5` (55.56%–70.87% >=10 bpm)
    - `unavailable`:     missing/non-finite `sq` or missing `cardiac_flags`
    """
    if cardiac_flags is None:
        return PPGReliabilityAssessment("unavailable", None, None, None)

    cf = int(cardiac_flags) & 0xFF
    b4 = bool(cf & BIT4_CH1_SPECTRAL_RATIO_LOW)
    b5 = bool(cf & BIT5_CH2_SPECTRAL_RATIO_LOW)
    b6 = bool(cf & BIT6_MULTIMODAL_GT5_PEAKS)

    if signal_quality_log_variance is None or not math.isfinite(signal_quality_log_variance):
        return PPGReliabilityAssessment("unavailable", b5, b6, b4)

    sq = float(signal_quality_log_variance)
    if sq <= SQ_CALIBRATED_MAX:
        tier = "clean_expanded" if b5 else "ultra_clean"
    elif sq <= SQ_EXPANDED_MAX:
        tier = "degraded_b5" if b5 else "clean_expanded"
    else:
        tier = "poor_sq"

    return PPGReliabilityAssessment(tier, b5, b6, b4)

"""Python parity for `DataQuality.ppgReliabilityDiagnostics(_:)` (non-gating).

Uses the validated two-feature `signalQualityLogVariance x inner[25].bit5` model
and keeps correlated/secondary flags (`b0`, `inner[24].b7`, `strap_fit_state==2`)
strictly as separate explanatory counters so evidence is never double-counted.
Never modifies protected HR, HRV, RR, Sleep, Recovery, or Stress scoring.
"""
from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Iterable, Mapping, Any

SQ_CALIBRATED_MAX = -5.2
SQ_EXPANDED_MAX = -3.5


@dataclass
class PPGReliabilitySummary:
    assessed: int = 0
    ultra_clean: int = 0
    clean_expanded: int = 0
    degraded_b5: int = 0
    poor_sq: int = 0
    ibi_irregular_bit0: int = 0
    direct_ibi_fallback_b24_bit7: int = 0
    strap_fit_nonzero: int = 0
    strap_fit_state_2: int = 0
    hr_zero_total: int = 0
    hr_zero_poor_sq: int = 0
    hr_zero_b5: int = 0
    hr_zero_warmup_b24_bit2: int = 0
    hr_zero_cold_skin: int = 0
    has_aux12_hr_zero: int = 0


def summarize_ppg_reliability(rows: Iterable[Mapping[str, Any]]) -> PPGReliabilitySummary:
    """Summarize non-gating PPG reliability and HR==0 dropout explanations."""
    res = PPGReliabilitySummary()
    for row in rows:
        cf_raw = row.get("cardiac_flags")
        cf = (int(cf_raw) & 0xFF) if cf_raw is not None and not isinstance(cf_raw, bool) else None
        b5 = bool(cf & 0x20) if cf is not None else None
        b0 = bool(cf & 0x01) if cf is not None else False
        b24_raw = row.get("byte24_raw")
        b24 = (int(b24_raw) & 0xFF) if b24_raw is not None and not isinstance(b24_raw, bool) else None
        b24_b7 = bool(b24 & 0x80) if b24 is not None else False
        b24_b2 = bool(b24 & 0x04) if b24 is not None else False

        if b0:
            res.ibi_irregular_bit0 += 1
        if b24_b7:
            res.direct_ibi_fallback_b24_bit7 += 1
        fit_raw = row.get("strap_fit_state_raw")
        if fit_raw is not None and not isinstance(fit_raw, bool) and int(fit_raw) != 0:
            res.strap_fit_nonzero += 1
            if int(fit_raw) == 2:
                res.strap_fit_state_2 += 1

        sq_raw = row.get("signal_quality_log_variance")
        sq = float(sq_raw) if sq_raw is not None and not isinstance(sq_raw, bool) and math.isfinite(float(sq_raw)) else None
        if sq is not None and b5 is not None:
            res.assessed += 1
            if sq <= SQ_CALIBRATED_MAX:
                if b5:
                    res.clean_expanded += 1
                else:
                    res.ultra_clean += 1
            elif sq <= SQ_EXPANDED_MAX:
                if b5:
                    res.degraded_b5 += 1
                else:
                    res.clean_expanded += 1
            else:
                res.poor_sq += 1

        if row.get("heart_rate") == 0:
            res.hr_zero_total += 1
            if sq is not None and sq > SQ_EXPANDED_MAX:
                res.hr_zero_poor_sq += 1
            if b5 is True:
                res.hr_zero_b5 += 1
            if b24 is not None:
                res.has_aux12_hr_zero += 1
                if b24_b2:
                    res.hr_zero_warmup_b24_bit2 += 1
            temp_raw = row.get("skin_temp_c")
            if temp_raw is not None and not isinstance(temp_raw, bool) and math.isfinite(float(temp_raw)) and float(temp_raw) < 28.0:
                res.hr_zero_cold_skin += 1
    return res

"""Non-gating shadow provenance summary for resting RR/HRV windows.

Quantifies what fraction of consecutive RR beat pairs inside a resting window
fall in `inner[25].bit0 == 1` (PPG IBI clamp-or-spread flag, V16) and in each
`sq x inner[25].bit5` tier. Never filters, alters, or replaces STRAP's
protected HRV/RMSSD scoring algorithms.

Caveat: Without clinical ECG, `b0 == 1` flags PPG beat-interval irregularity
or clamping, NOT proof that an interval cannot be a true ectopic beat / PVC.
"""
from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Any, Iterable, Mapping

SQ_CALIBRATED_MAX = -5.2
SQ_EXPANDED_MAX = -3.5
JUMP_MS_THRESHOLD = 250.0


@dataclass
class HRVWindowQualityProvenance:
    total_pairs: int = 0
    b0_flagged_pairs: int = 0
    ultra_clean_b0_clear_pairs: int = 0
    jump_gt250ms_pairs: int = 0
    b0_jump_gt250ms_pairs: int = 0
    raw_rmssd_ms: float | None = None
    trimmed_le250_rmssd_ms: float | None = None

    @property
    def b0_pair_share(self) -> float | None:
        return None if self.total_pairs == 0 else self.b0_flagged_pairs / self.total_pairs

    @property
    def b0_jump_share(self) -> float | None:
        return None if self.jump_gt250ms_pairs == 0 else self.b0_jump_gt250ms_pairs / self.jump_gt250ms_pairs


def audit_resting_rr_provenance(samples: Iterable[Mapping[str, Any]]) -> HRVWindowQualityProvenance:
    """Compute non-gating beat-pair quality provenance over chronological 1 Hz samples."""
    ordered = sorted(samples, key=lambda r: int(r["unix"]))
    res = HRVWindowQualityProvenance()
    sq_sum_all = 0.0
    sq_sum_trim = 0.0
    n_trim = 0

    prev_u: int | None = None
    prev_rr: float | None = None
    prev_b0 = False
    prev_uc0 = False

    for row in ordered:
        u = int(row["unix"])
        rrs = [float(x) for x in (row.get("rr_intervals_ms") or []) if 300 <= float(x) <= 2000]
        if not rrs:
            prev_u = None
            prev_rr = None
            continue
        cf_raw = row.get("cardiac_flags")
        cf_known = cf_raw is not None and not isinstance(cf_raw, bool)
        cf = (int(cf_raw) & 0xFF) if cf_known else 0
        b0 = bool(cf & 0x01)
        b5 = bool(cf & 0x20)
        sq_raw = row.get("signal_quality_log_variance")
        sq = float(sq_raw) if sq_raw is not None and not isinstance(sq_raw, bool) and math.isfinite(float(sq_raw)) else None
        uc0 = cf_known and (sq is not None and sq <= SQ_CALIBRATED_MAX and not b5 and not b0)

        def record_pair(delta: float, flagged_b0: bool, clean_uc0: bool) -> None:
            nonlocal sq_sum_all, sq_sum_trim, n_trim
            res.total_pairs += 1
            sq_sum_all += delta * delta
            if flagged_b0:
                res.b0_flagged_pairs += 1
            if clean_uc0:
                res.ultra_clean_b0_clear_pairs += 1
            if delta > JUMP_MS_THRESHOLD:
                res.jump_gt250ms_pairs += 1
                if flagged_b0:
                    res.b0_jump_gt250ms_pairs += 1
            else:
                sq_sum_trim += delta * delta
                n_trim += 1

        if prev_u == u - 1 and prev_rr is not None:
            record_pair(abs(rrs[0] - prev_rr), b0 or prev_b0, uc0 and prev_uc0)
        for k in range(1, len(rrs)):
            record_pair(abs(rrs[k] - rrs[k - 1]), b0, uc0)

        prev_u = u
        prev_rr = rrs[-1]
        prev_b0 = b0
        prev_uc0 = uc0

    if res.total_pairs > 0:
        res.raw_rmssd_ms = math.sqrt(sq_sum_all / res.total_pairs)
    if n_trim > 0:
        res.trimmed_le250_rmssd_ms = math.sqrt(sq_sum_trim / n_trim)
    return res

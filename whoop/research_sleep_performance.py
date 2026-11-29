"""Research-only WHOOP Sleep Performance candidate; never used for production scores.

Source: LeonardSEO/wearable5.0 re/SCORE_MODELS.md, SP-C2.
Coefficients were estimated on one wearer; not WHOOP proprietary source code.
All inputs must be independently computed by STRAP for end-to-end parity.
"""
from __future__ import annotations
import math
from dataclasses import dataclass
from typing import Optional


@dataclass(frozen=True)
class SleepPerformanceCandidate:
    score: float
    source: str = "LeonardSEO SP-C2 (experimental)"


def leonardseo_sp_c2(
    asleep_hours: float,
    needed_hours: float,
    consistency_pct: Optional[float],
) -> Optional[SleepPerformanceCandidate]:
    """Return a candidate only for finite, physically plausible inputs.

    Consistency=0 is treated as missing in the upstream model and mapped to 80.
    No extrapolation beyond a realistic ratio range; this is a research guard,
    not a claim about WHOOP's own input validation.
    """
    values = (asleep_hours, needed_hours)
    if not all(math.isfinite(x) for x in values):
        return None
    if not (0 <= asleep_hours <= 24 and 3 <= needed_hours <= 16):
        return None
    ratio = asleep_hours / needed_hours
    if not (0.25 <= ratio <= 1.5):
        return None
    if consistency_pct is None or consistency_pct == 0:
        consistency = 80.0
    elif math.isfinite(consistency_pct) and 0 <= consistency_pct <= 100:
        consistency = consistency_pct
    else:
        return None
    estimate = 94.81929 - 4.67893 * ratio ** (-2.88390) + 0.23588 * (consistency - 80)
    if not math.isfinite(estimate):
        return None
    return SleepPerformanceCandidate(score=max(0.0, min(100.0, estimate)))


def paired_mae(pairs: list[tuple[float, float]]) -> Optional[float]:
    """Mean absolute error of (official WHOOP score, candidate score)."""
    if not pairs or not all(math.isfinite(a) and math.isfinite(b) for a, b in pairs):
        return None
    return sum(abs(a - b) for a, b in pairs) / len(pairs)

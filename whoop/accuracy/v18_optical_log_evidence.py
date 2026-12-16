"""Pinned optical writer log codes; no physiological calibration or gate."""
from dataclasses import dataclass


@dataclass(frozen=True)
class LogInterval:
    lower: int
    upper: int
    includes_lower: bool
    includes_upper: bool


def optical_log_kind(raw: int | None) -> str | None:
    """Signed wire code; the low clamp literal has not been recovered."""
    if type(raw) is not int or not -128 <= raw <= 127:
        return None
    return {-128: "explicit80", -127: "lowerEdge", 127: "upperEdge"}.get(raw, "interior")


def optical_log_interval(raw: int | None) -> LogInterval | None:
    """Pre-truncation log-code bounds, not a physical magnitude interval."""
    if optical_log_kind(raw) != "interior" or raw is None:
        return None
    if raw < 0:
        return LogInterval(raw - 1, raw, False, True)
    if raw > 0:
        return LogInterval(raw, raw + 1, True, False)
    return LogInterval(-1, 1, False, False)

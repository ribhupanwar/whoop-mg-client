"""Pinned optical writer log codes; no physiological calibration or gate."""
from dataclasses import dataclass


@dataclass(frozen=True)
class LogInterval:
    lower: int
    upper: int
    includes_lower: bool
    includes_upper: bool


def optical_log_kind(raw: int | None) -> str | None:
    """Reference writer clamp [-128, 127]; 0x80 is a raw pattern, not a cause."""
    if type(raw) is not int or not -128 <= raw <= 127:
        return None
    return {-128: "explicit80", 127: "upperEdge"}.get(raw, "interior")


def optical_log_interval(raw: int | None) -> LogInterval | None:
    """Pre-truncation log-code bounds, not a physical magnitude interval.

    The normal lower clamp and explicit unavailable branch can both emit 0x80.
    Withhold both endpoint codes. -127 is an interior bin (-128, -127].
    """
    if optical_log_kind(raw) != "interior" or raw is None:
        return None
    if raw < 0:
        return LogInterval(raw - 1, raw, False, True)
    if raw > 0:
        return LogInterval(raw, raw + 1, True, False)
    return LogInterval(-1, 1, False, False)

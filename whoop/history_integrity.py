"""Read-only history integrity assessment (HyperSync V4 diagnostics).

Classifies a GET_DATA_RANGE result against the host's durable frontier. This is a
diagnostic: it never mutates samples, never changes ACK behaviour and never
issues a command. A PROBABLE_OVERWRITE verdict means the strap's oldest banked
record is newer than the newest record the host has durably committed, so the
interval between them may have been overwritten or trimmed before it was
acknowledged. It is not proof of loss; firmware behaviour is unverified.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from typing import Optional

from .data_range import DataRangeResponse, MAX_PLAUSIBLE_UNIX, MIN_PLAUSIBLE_UNIX

DEFAULT_GAP_TOLERANCE_S = 300


class RangeVerdict(str, Enum):
    NO_RANGE = "no_range"
    CLOCK_IMPLAUSIBLE = "clock_implausible"
    INCONSISTENT = "inconsistent"
    NO_HOST_FRONTIER = "no_host_frontier"
    CONTIGUOUS = "contiguous"
    PROBABLE_OVERWRITE = "probable_overwrite"


@dataclass(frozen=True)
class OverwriteAssessment:
    verdict: RangeVerdict
    missing_start_unix: Optional[int]
    missing_end_unix: Optional[int]
    wrap_advanced: bool
    detail: str


def _plausible(value: Optional[int]) -> bool:
    return value is not None and MIN_PLAUSIBLE_UNIX <= value <= MAX_PLAUSIBLE_UNIX


def assess_overwrite(
    data_range: Optional[DataRangeResponse],
    host_durable_newest_unix: Optional[int],
    previous_wrap_count: Optional[int] = None,
    tolerance_s: int = DEFAULT_GAP_TOLERANCE_S,
) -> OverwriteAssessment:
    """Assess whether banked history starts after the host's durable frontier."""
    if data_range is None or data_range.oldest_unix is None or data_range.newest_unix is None:
        return OverwriteAssessment(RangeVerdict.NO_RANGE, None, None, False, "range missing or empty")

    oldest, newest = data_range.oldest_unix, data_range.newest_unix
    wrap_advanced = previous_wrap_count is not None and data_range.wrap_count > previous_wrap_count

    if not (_plausible(oldest) and _plausible(newest)):
        return OverwriteAssessment(RangeVerdict.CLOCK_IMPLAUSIBLE, None, None, wrap_advanced,
                                   "band clock outside plausible bounds; no verdict")
    if newest < oldest:
        return OverwriteAssessment(RangeVerdict.INCONSISTENT, None, None, wrap_advanced,
                                   "newest precedes oldest; range not trusted")
    if host_durable_newest_unix is None:
        return OverwriteAssessment(RangeVerdict.NO_HOST_FRONTIER, None, None, wrap_advanced,
                                   "host has no durable frontier to compare")
    if oldest > host_durable_newest_unix + tolerance_s:
        return OverwriteAssessment(
            RangeVerdict.PROBABLE_OVERWRITE,
            host_durable_newest_unix,
            oldest,
            wrap_advanced,
            f"strap oldest {oldest} is {oldest - host_durable_newest_unix}s after host frontier",
        )
    return OverwriteAssessment(RangeVerdict.CONTIGUOUS, None, None, wrap_advanced,
                               "banked range overlaps or abuts host frontier")

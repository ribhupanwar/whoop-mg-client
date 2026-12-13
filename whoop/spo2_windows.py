"""Nightly SpO2 candidate aggregation from the v18 byte-82 tri-mode candidate.

This module does NOT decode the band. It consumes already-decoded ``V18Sample``
objects (``spo2_candidate_pct`` / ``spo2_candidate_status`` produced by
``whoop.records.decode_spo2_candidate``) and aggregates them into per-window and
nightly CANDIDATE values.

Why this exists (evidence): the strap banks one SpO2 candidate byte per second
only while it records sleep, in short bursts (observed as 30 s bursts starting
every 1,200 s on multiple 5.0/MG straps). LeonardSEO/wearable5.0 (MIT,
commit fd3e087970cbff236fee5dae7371b4bda0e6e3d7, FINDINGS.md sections 13 and 18)
validated that the **median of the valid in-band seconds, requiring at least 5
valid seconds**, tracks WHOOP's own SpO2 to 0.53% mean difference at r = 0.80
over 12 paired nights, and that byte 82 tracks WHOOP better than any other R18
byte. STRAP's existing ``health.spo2_candidate_summary`` reports a **mean**, and
has no burst/window structure; a mean is sensitive to a single out-of-band
second inside a burst. This module adds the validated median-of-valid-seconds
window aggregation as a CANDIDATE, leaving the existing summary untouched.

The value is a CANDIDATE, never a clinical measurement and never a scored input.
Two capture nights in the public record moved opposite to the vendor app, so the
cross-device evidence is split; callers must keep candidate/confidence status.

Pure standard library only; no BLE, no clock, no Calendar. Deterministic given
the input samples, so it is unit-testable against synthetic second streams.
"""

from __future__ import annotations

import statistics
from dataclasses import dataclass

from .records import SPO2_CANDIDATE_MAX, SPO2_CANDIDATE_MIN, V18Sample

# A new burst starts after this many seconds without an in-band candidate. The
# strap emits ~30 s bursts minutes apart, so 60 s cleanly separates bursts while
# tolerating a one-second dropout inside a burst.
DEFAULT_BURST_GAP_S = 60

# LeonardSEO's validated minimum: a window with fewer valid seconds is dropped.
DEFAULT_MIN_VALID_SECONDS = 5


@dataclass
class Spo2Window:
    """One contiguous burst of in-band SpO2 candidate seconds."""

    start_unix: int
    end_unix: int
    median_pct: float
    valid_seconds: int

    @property
    def duration_s(self) -> int:
        return self.end_unix - self.start_unix + 1


@dataclass
class NightlySpo2Candidate:
    """Median of per-burst medians for one sleep period, or no value."""

    median_pct: float | None
    windows: int
    valid_seconds: int
    reason: str | None

    @property
    def available(self) -> bool:
        return self.median_pct is not None


def _in_band_pct(sample: V18Sample) -> int | None:
    """Return the candidate percentage only when it is a real in-band reading.

    A saturated sentinel, a diagnostic code, an absent byte and an out-of-range
    percentage all yield None so they never enter the median.
    """
    if not sample.wearing or sample.spo2_candidate_status != "pct":
        return None
    pct = sample.spo2_candidate_pct
    if pct is None:
        return None
    if SPO2_CANDIDATE_MIN <= pct <= SPO2_CANDIDATE_MAX:
        return pct
    return None


def spo2_windows(
    samples: list[V18Sample],
    min_valid_seconds: int = DEFAULT_MIN_VALID_SECONDS,
    burst_gap_s: int = DEFAULT_BURST_GAP_S,
) -> list[Spo2Window]:
    """Aggregate in-band candidate seconds into per-burst median windows.

    Seconds are grouped by their ``unix`` timestamp; a gap longer than
    ``burst_gap_s`` starts a new burst. Each burst with at least
    ``min_valid_seconds`` in-band seconds becomes one ``Spo2Window`` whose value
    is the median of its valid seconds. Bursts are returned in time order.
    """
    # Historical sync can replay the same second. Count distinct worn seconds,
    # not packets; contradictory eligible values are ambiguous and excluded.
    by_second: dict[int, set[int]] = {}
    for sample in samples:
        pct = _in_band_pct(sample)
        if pct is not None:
            by_second.setdefault(sample.unix, set()).add(pct)
    points = sorted((unix, next(iter(values))) for unix, values in by_second.items()
                    if len(values) == 1)
    if not points:
        return []

    windows: list[Spo2Window] = []
    cluster: list[tuple[int, int]] = []
    previous_unix: int | None = None
    for unix, pct in points:
        if previous_unix is not None and unix - previous_unix > burst_gap_s:
            _flush(cluster, min_valid_seconds, windows)
            cluster = []
        cluster.append((unix, pct))
        previous_unix = unix
    _flush(cluster, min_valid_seconds, windows)
    return windows


def _flush(
    cluster: list[tuple[int, int]],
    min_valid_seconds: int,
    out: list[Spo2Window],
) -> None:
    if len(cluster) < min_valid_seconds:
        return
    pcts = [pct for _, pct in cluster]
    out.append(
        Spo2Window(
            start_unix=cluster[0][0],
            end_unix=cluster[-1][0],
            median_pct=statistics.median(pcts),
            valid_seconds=len(cluster),
        )
    )


def nightly_spo2_candidate(
    samples: list[V18Sample],
    min_valid_seconds: int = DEFAULT_MIN_VALID_SECONDS,
    burst_gap_s: int = DEFAULT_BURST_GAP_S,
) -> NightlySpo2Candidate:
    """Median of per-burst medians for a night's candidate seconds.

    Returns no value (with a reason) when no burst reaches
    ``min_valid_seconds`` in-band seconds, mirroring the all-or-nothing
    behaviour of the existing candidate summary: missing stays missing.
    """
    windows = spo2_windows(
        samples, min_valid_seconds=min_valid_seconds, burst_gap_s=burst_gap_s
    )
    total_valid = sum(w.valid_seconds for w in windows)
    if not windows:
        return NightlySpo2Candidate(
            None,
            0,
            0,
            "no SpO2 burst reached "
            f"{min_valid_seconds} in-band (70-100) candidate seconds",
        )
    return NightlySpo2Candidate(
        round(statistics.median(w.median_pct for w in windows), 1),
        len(windows),
        total_valid,
        None,
    )
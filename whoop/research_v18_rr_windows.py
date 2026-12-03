"""Research-only five-minute V18 RR quality diagnostics.

No production HRV, Recovery, or SpO2 values are modified. Windows are
assessed for coverage and RR padding integrity before an exploratory RMSSD
candidate is returned. A window result is not WHOOP HRV parity.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Iterable

from .records import V18Sample
from .metrics import hrv

WINDOW_SECONDS = 300
MIN_SECONDS_COVERAGE = 240
MIN_RR_INTERVALS = 60


@dataclass(frozen=True)
class RRWindowDiagnostic:
    window_start_unix: int
    observed_seconds: int
    rr_count: int
    bad_padding_seconds: int
    duplicate_seconds: int
    rmssd_candidate_ms: float | None
    rejection_reason: str | None
    spo2_candidate_seconds: int


def analyze_v18_rr_windows(samples: Iterable[V18Sample]) -> list[RRWindowDiagnostic]:
    """Inspect non-overlapping UTC five-minute windows; never interpolate RR.

    Same-second records are deduplicated by record_index. A rejected window
    exposes no HRV candidate, preventing incomplete RR or nonzero padding from
    looking like a reliable overnight measurement.
    """
    windows: dict[int, list[V18Sample]] = {}
    for sample in samples:
        start = (sample.unix // WINDOW_SECONDS) * WINDOW_SECONDS
        windows.setdefault(start, []).append(sample)
    results = []
    for start, rows in sorted(windows.items()):
        by_second: dict[int, V18Sample] = {}
        seen_indices = set()
        duplicates = 0
        for row in sorted(rows, key=lambda r: (r.unix, r.header.record_index)):
            identity = (row.unix, row.header.record_index)
            if identity in seen_indices or row.unix in by_second:
                duplicates += 1
                continue
            seen_indices.add(identity)
            by_second[row.unix] = row
        ordered = [by_second[k] for k in sorted(by_second)]
        bad_padding = sum(not r.rr_padding_valid for r in ordered)
        rr = [beat for row in ordered for beat in row.rr_intervals_ms]
        reason = None
        if len(ordered) < MIN_SECONDS_COVERAGE:
            reason = "insufficient_seconds_coverage"
        elif bad_padding:
            reason = "rr_padding_untrusted"
        elif len(rr) < MIN_RR_INTERVALS:
            reason = "insufficient_rr_intervals"
        candidate = None
        if reason is None:
            # Reuse the production NN filter and segment-aware HRV routine.
            # It never joins successive differences across missing seconds or
            # empty-RR records, unlike a flat concatenation of RR words.
            result = hrv(ordered)
            candidate = result.rmssd_ms
            if candidate is None:
                reason = "insufficient_contiguous_nn_pairs"
        results.append(RRWindowDiagnostic(
            window_start_unix=start, observed_seconds=len(ordered),
            rr_count=len(rr), bad_padding_seconds=bad_padding,
            duplicate_seconds=duplicates, rmssd_candidate_ms=candidate,
            rejection_reason=reason,
            spo2_candidate_seconds=sum(r.spo2_candidate_status == "pct" for r in ordered),
        ))
    return results

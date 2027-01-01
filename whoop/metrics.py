"""Published physiological metrics computed locally from gen5 samples.

Standard, citable definitions - not WHOOP's proprietary scores. Every function
here is pure: samples in, numbers out, no I/O and no device dependency.

Provenance:
  * NN filtering - Malik et al. (1996), Heart rate variability standards of
    measurement, Circulation 93(5):1043-1065.
  * RMSSD / SDNN / pNN50 - the same Task Force standards.
  * TRIMP - Banister's training impulse, with the sex-specific exponential
    coefficients from Morton et al. (1990).
  * HR reserve - Karvonen (1957).
  * Age-predicted max HR - Tanaka et al. (2001), 208 - 0.7*age, which is more
    accurate than the older 220-age.
"""

import math
import statistics
from dataclasses import dataclass

from .records import MAX_RR_MS, MIN_RR_MS, V18Sample

# An interval this far from the local median is an ectopic beat or artefact.
NN_MAX_DEVIATION = 0.20
NN_REFERENCE_BEATS = 5

# Observation-only diagnostic thresholds (OpenStrap reference values)
# ACF1 floor: below this, RMSSD/pNN50 may reflect beat-timing jitter not physiology
ACF1_FLOOR = -0.35
# RR coverage ceiling: above this, stream holds more beat-time than elapsed time
RR_COVERAGE_CEILING = 1.10
# Minimum pairs for ACF1 estimate
ACF1_MIN_PAIRS = 30
# Minimum span for RR coverage (seconds)
RR_COVERAGE_MIN_SPAN_S = 600

TRIMP_COEFFICIENTS = {"male": (0.64, 1.92), "female": (0.86, 1.67)}


def nn_intervals(
    rr_ms: list[float],
    max_deviation: float = NN_MAX_DEVIATION,
    reference_beats: int = NN_REFERENCE_BEATS,
) -> list[float]:
    """Normal-to-normal intervals, with ectopic beats and artefacts removed.

    The reference is a rolling median of recently accepted beats rather than
    the single preceding interval: an ectopic beat produces a short-then-long
    pair, and comparing against the preceding raw interval would also reject
    the normal recovery beat that follows it.

    The reference is seeded only once two consecutive beats agree, and is
    abandoned after a full window of consecutive rejections. Without both, a
    lone artefact becomes the permanent reference: rejected beats never enter
    the median, so every normal beat that follows is rejected too.
    """
    accepted: list[float] = []
    recent: list[float] = []
    candidate: float | None = None
    rejected_run = 0
    for value in rr_ms:
        if not (MIN_RR_MS <= value <= MAX_RR_MS):
            recent.clear()
            rejected_run = 0
            continue
        if not recent:
            if candidate is None:
                candidate = value
                continue
            midpoint = statistics.median([candidate, value])
            if abs(value - candidate) > max_deviation * midpoint:
                candidate = value
                continue
            accepted.append(candidate)
            recent.append(candidate)
            candidate = None
        else:
            reference = statistics.median(recent)
            if abs(value - reference) > max_deviation * reference:
                rejected_run += 1
                if rejected_run >= reference_beats:
                    recent.clear()
                    rejected_run = 0
                continue
        accepted.append(value)
        recent.append(value)
        rejected_run = 0
        if len(recent) > reference_beats:
            recent.pop(0)
    return accepted


def rmssd(nn_ms: list[float]) -> float | None:
    """Root mean square of successive differences, in ms."""
    if len(nn_ms) < 2:
        return None
    diffs = [b - a for a, b in zip(nn_ms, nn_ms[1:])]
    return math.sqrt(sum(d * d for d in diffs) / len(diffs))


def sdnn(nn_ms: list[float]) -> float | None:
    """Sample standard deviation of NN intervals, in ms."""
    if len(nn_ms) < 2:
        return None
    return statistics.stdev(nn_ms)


def pnn50(nn_ms: list[float]) -> float | None:
    """Percentage of successive differences exceeding 50 ms."""
    if len(nn_ms) < 2:
        return None
    diffs = [abs(b - a) for a, b in zip(nn_ms, nn_ms[1:])]
    return 100.0 * sum(1 for d in diffs if d > 50) / len(diffs)


@dataclass
class HrvResult:
    beats: int
    nn_beats: int
    rmssd_ms: float | None
    sdnn_ms: float | None
    pnn50_pct: float | None
    ln_rmssd: float | None
    mean_rr_ms: float | None

    @property
    def rejected_beats(self) -> int:
        return self.beats - self.nn_beats


def hrv_from_rr(rr_ms: list[float]) -> HrvResult:
    nn = nn_intervals(rr_ms)
    value = rmssd(nn)
    return HrvResult(
        beats=len(rr_ms),
        nn_beats=len(nn),
        rmssd_ms=value,
        sdnn_ms=sdnn(nn),
        pnn50_pct=pnn50(nn),
        # lnRMSSD is the baseline-relative form: RMSSD is right-skewed, so
        # comparing raw values across days overstates high readings.
        ln_rmssd=math.log(value) if value is not None and value > 0 else None,
        mean_rr_ms=statistics.mean(nn) if nn else None,
    )


def prefer_retransmitted_rr(
    candidate: list[int | float], over: list[int | float]
) -> bool:
    """Return True if candidate RR list should replace existing one during deduplication.

    Prefers the list with more plausible valid intervals (200..3000 ms).
    If valid counts are equal, prefers the list with fewer out-of-range words.
    """
    cand_valid = sum(1 for v in candidate if MIN_RR_MS <= v <= MAX_RR_MS)
    over_valid = sum(1 for v in over if MIN_RR_MS <= v <= MAX_RR_MS)
    if cand_valid != over_valid:
        return cand_valid > over_valid
    cand_bad = sum(1 for v in candidate if not (MIN_RR_MS <= v <= MAX_RR_MS))
    over_bad = sum(1 for v in over if not (MIN_RR_MS <= v <= MAX_RR_MS))
    return cand_bad < over_bad


def hrv(samples: list[V18Sample]) -> HrvResult:
    """Cardiovascular HRV (RMSSD) from a list of records.

    Offload can re-stream a second after reconnect. Deduplicate by second,
    keeping the record with the most valid intervals, before pulling the R-Rs.
    """
    unique_by_second: dict[int, V18Sample] = {}
    for s in samples:
        if s.unix in unique_by_second:
            if not prefer_retransmitted_rr(
                s.rr_intervals_ms, unique_by_second[s.unix].rr_intervals_ms
            ):
                continue
        unique_by_second[s.unix] = s
    ordered = sorted(unique_by_second.values(), key=lambda s: s.unix)
    # Missing records and empty RR fields break successive-beat continuity.
    # Pool only within-segment NN differences, not differences between segments.
    segments = []
    current = []
    previous_unix = None
    for row in ordered:
        if previous_unix is not None and row.unix != previous_unix + 1 or not row.rr_intervals_ms:
            if current:
                segments.append(current)
                current = []
        current.extend(float(rr) for rr in row.rr_intervals_ms)
        previous_unix = row.unix
    if current:
        segments.append(current)
    cleaned = [nn_intervals(segment) for segment in segments]
    nn = [value for segment in cleaned for value in segment]
    differences = [b - a for segment in cleaned for a, b in zip(segment, segment[1:])]
    value = math.sqrt(sum(d * d for d in differences) / len(differences)) if differences else None
    return HrvResult(
        beats=sum(len(segment) for segment in segments), nn_beats=len(nn),
        rmssd_ms=value, sdnn_ms=sdnn(nn),
        pnn50_pct=100.0 * sum(abs(d) > 50 for d in differences) / len(differences) if differences else None,
        ln_rmssd=math.log(value) if value is not None and value > 0 else None,
        mean_rr_ms=statistics.mean(nn) if nn else None,
    )


def resting_hrv(
    samples: list[V18Sample],
    quiet_accel_g: float = 0.10,
    min_window_s: int = 60,
    require_rr_duration: bool = False,
) -> tuple[HrvResult, int]:
    """HRV from the longest verified-quiet contiguous run, and its length.

    RMSSD is only interpretable at rest. Pooling a whole capture lets motion
    artefacts that happen to fall in a plausible R-R range inflate it, and the
    NN filter cannot catch those because they look like normal intervals. A
    run is never joined across a gap: beats either side of a gap are not
    successive, so the difference between them is not a heartbeat variation.
    """
    eligible = sorted(
        (
            s
            for s in samples
            if s.wearing
            and 35 <= s.heart_rate <= 220
            and s.dynamic_accel_g is not None
            and 0 <= s.dynamic_accel_g <= quiet_accel_g
        ),
        key=lambda s: s.unix,
    )
    runs = [r for r in _contiguous_runs(eligible) if len(r) >= min_window_s]
    if min_window_s <= 0:
        return hrv_from_rr([]), 0
    for run in sorted(runs, key=len, reverse=True):
        candidate = run
        if require_rr_duration:
            # Keep the complete qualifying prefix; never score the short tail.
            candidate = run[:len(run) // min_window_s * min_window_s]
            if len(candidate) < min_window_s:
                continue
            def duration_ms(chunk):
                return sum(v for row in chunk for v in row.rr_intervals_ms
                           if MIN_RR_MS <= v <= MAX_RR_MS)
            aligned = {}
            for row in candidate:
                aligned.setdefault(row.unix // min_window_s, []).append(row)
            if any(duration_ms(chunk) > len(chunk) * 1050 for chunk in aligned.values()):
                continue
            chunks = (candidate[start:start + min_window_s]
                      for start in range(0, len(candidate), min_window_s))
            if not all(len(chunk) * 250 <= duration_ms(chunk) <= len(chunk) * 1050
                       for chunk in chunks):
                continue
        result = hrv(candidate)
        if result.rmssd_ms is not None and math.isfinite(result.rmssd_ms) and (
            not require_rr_duration or (result.rmssd_ms > 0 and result.nn_beats >= 21)
        ):
            return result, len(candidate)
    return hrv_from_rr([]), 0


def late_weighted_rmssd(
    values: list[float],
    midpoints: list[float],
    bounds: tuple[int, int],
) -> float | None:
    """Linear late-night RMSSD weighting (1x at sleep start -> 2x at sleep end).

    Exact Python parity twin of Swift ``Hrv.lateWeightedRMSSD``
    (``ios/Strap/Analysis/Hrv.swift``). Independent physiological weighting
    reflecting rising overnight vagal tone; not WHOOP's undisclosed weights.
    """
    if not values or len(values) != len(midpoints) or bounds[0] >= bounds[1]:
        return None
    if any(not math.isfinite(v) or v <= 0 for v in values):
        return None
    if any(not math.isfinite(m) for m in midpoints):
        return None
    start = float(bounds[0])
    span = float(bounds[1]) - start
    if span <= 0:
        return None
    weights = [1.0 + min(1.0, max(0.0, (m - start) / span)) for m in midpoints]
    total_w = sum(weights)
    if total_w <= 0:
        return None
    result = sum(v * w for v, w in zip(values, weights)) / total_w
    return result if math.isfinite(result) else None


def hrv_detailed_diagnostics(
    samples: list[V18Sample],
    sws_epochs: list[tuple[int, int]] | None = None,
) -> dict:
    """Detailed HRV diagnostics for provenance and audit trail."""
    unique_by_second: dict[int, V18Sample] = {}
    for s in samples:
        if s.unix in unique_by_second:
            if not prefer_retransmitted_rr(
                s.rr_intervals_ms, unique_by_second[s.unix].rr_intervals_ms
            ):
                continue
        unique_by_second[s.unix] = s
    ordered = sorted(unique_by_second.values(), key=lambda s: s.unix)

    sws_samples = ordered
    window_type = "ALL_VALID_SLEEP"
    if sws_epochs:
        filtered = [
            s for s in ordered
            if any(start <= s.unix <= end for start, end in sws_epochs)
        ]
        if filtered:
            sws_samples = filtered
            window_type = "SWS_DEEP_SLEEP"

    timestamp_gaps = 0
    if len(ordered) > 1:
        for i in range(1, len(ordered)):
            if ordered[i].unix > ordered[i - 1].unix + 1:
                timestamp_gaps += 1

    raw_beats = 0
    rejection_reasons = {
        "outOfPlausibleRange": 0,
        "ectopicDeviation": 0,
        "seedMismatch": 0,
    }

    runs = _contiguous_runs(sws_samples)
    all_nn: list[float] = []
    squared_diffs = 0.0
    pairs = 0

    for run in runs:
        previous: float | None = None
        recent: list[float] = []
        seed_candidate: float | None = None
        for s in run:
            rr = [float(val) for val in s.rr_intervals_ms]
            raw_beats += len(rr)
            if not rr:
                previous = None
                recent.clear()
                seed_candidate = None
                continue
            for val in rr:
                if not (MIN_RR_MS <= val <= MAX_RR_MS):
                    rejection_reasons["outOfPlausibleRange"] += 1
                    previous = None
                    recent.clear()
                    seed_candidate = None
                    continue
                if not recent:
                    if seed_candidate is None:
                        seed_candidate = val
                        continue
                    midpoint = statistics.median([seed_candidate, val])
                    if abs(val - seed_candidate) > NN_MAX_DEVIATION * midpoint:
                        rejection_reasons["seedMismatch"] += 1
                        seed_candidate = val
                        continue
                    all_nn.append(seed_candidate)
                    recent.append(seed_candidate)
                    previous = seed_candidate
                    seed_candidate = None
                else:
                    reference = statistics.median(recent)
                    if abs(val - reference) > NN_MAX_DEVIATION * reference:
                        rejection_reasons["ectopicDeviation"] += 1
                        previous = None
                        recent.clear()
                        seed_candidate = None
                        continue
                if previous is not None:
                    delta = val - previous
                    squared_diffs += delta * delta
                    pairs += 1
                all_nn.append(val)
                recent.append(val)
                if len(recent) > NN_REFERENCE_BEATS:
                    recent.pop(0)
                previous = val

    accepted_nn = len(all_nn)
    coverage_pct = (accepted_nn / raw_beats * 100.0) if raw_beats > 0 else 0.0
    final_rmssd = math.sqrt(squared_diffs / pairs) if (accepted_nn >= 20 and pairs > 0) else None
    final_ln = math.log(final_rmssd) if final_rmssd is not None and final_rmssd > 0 else None

    return {
        "raw_rr_count": raw_beats,
        "accepted_nn_count": accepted_nn,
        "rejected_beats_by_reason": rejection_reasons,
        "coverage_percentage": round(coverage_pct, 2),
        "timestamp_gaps": timestamp_gaps,
        "selected_calculation_window": window_type,
        "final_rmssd": round(final_rmssd, 2) if final_rmssd is not None else None,
        "final_ln_rmssd": round(final_ln, 2) if final_ln is not None else None,
    }


# MARK: - Observation-Only Diagnostics (Non-Production)

def nn_diff_acf1(nn_ms: list[float]) -> float | None:
    """Lag-1 autocorrelation of the NN successive-difference series.

    Returns None when there are fewer than ACF1_MIN_PAIRS pairs or the
    series is constant. This is an OBSERVATION-ONLY diagnostic. It does not
    gate or modify production HRV. OpenStrap uses ACF1_FLOOR = -0.35 as a
    refusal threshold; we compute and expose the value for comparison.
    """
    if len(nn_ms) < 2:
        return None
    diffs = [b - a for a, b in zip(nn_ms, nn_ms[1:])]
    if len(diffs) < ACF1_MIN_PAIRS:
        return None
    mean = sum(diffs) / len(diffs)
    cov = 0.0
    var_sum = 0.0
    for i, d in enumerate(diffs):
        a = d - mean
        var_sum += a * a
        if i > 0:
            b = diffs[i - 1] - mean
            cov += a * b
    if var_sum == 0:
        return None
    return cov / var_sum


def rr_coverage(rr_ms: list[float], timestamps: list[int]) -> float | None:
    """RR coverage diagnostic: sum of plausible RR / wall-clock span.

    Returns coverage ratio. A value > RR_COVERAGE_CEILING (1.10) indicates
    duplicate or interleaved beats (more beat-time than elapsed time).

    This is an OBSERVATION-ONLY diagnostic. It does not gate or modify
    production HRV. OpenStrap uses RR_COVERAGE_CEILING = 1.10.
    """
    if len(rr_ms) < 2 or len(rr_ms) != len(timestamps):
        return None
    lo = 0
    hi = 0
    for i in range(1, len(timestamps)):
        if timestamps[i] < timestamps[lo]:
            lo = i
        if timestamps[i] > timestamps[hi]:
            hi = i
    first = rr_ms[lo]
    span_sec = (timestamps[hi] - timestamps[lo] +
                (first if 300 <= first <= 2400 else 0)) / 1000.0
    if span_sec < RR_COVERAGE_MIN_SPAN_S:
        return None
    total = 0.0
    for v in rr_ms:
        if 300 <= v <= 2400:
            total += v
    return (total / 1000.0) / span_sec


@dataclass
class ExtendedHrvDiagnostics:
    """Extended HRV diagnostics including observation-only jitter/coverage metrics."""
    raw_rr_count: int
    accepted_nn_count: int
    coverage_percentage: float
    timestamp_gaps: int
    selected_calculation_window: str
    final_rmssd: float | None
    final_ln_rmssd: float | None
    # Observation-only jitter/coverage diagnostics
    nn_diff_acf1: float | None
    rr_coverage_ratio: float | None
    acf1_below_floor: bool | None
    rr_over_coverage: bool | None


def hrv_extended_diagnostics(
    samples: list[V18Sample],
    sws_epochs: list[tuple[int, int]] | None = None,
) -> ExtendedHrvDiagnostics:
    """Generates extended HRV calculation diagnostics including ACF1 and RR coverage.

    These are OBSERVATION-ONLY diagnostics that do not affect production HRV.
    """
    unique_by_second: dict[int, V18Sample] = {}
    for s in samples:
        if s.unix in unique_by_second:
            if not prefer_retransmitted_rr(
                s.rr_intervals_ms, unique_by_second[s.unix].rr_intervals_ms
            ):
                continue
        unique_by_second[s.unix] = s
    ordered = sorted(unique_by_second.values(), key=lambda s: s.unix)

    sws_samples = ordered
    window_type = "ALL_VALID_SLEEP"
    if sws_epochs:
        filtered = [
            s for s in ordered
            if any(start <= s.unix <= end for start, end in sws_epochs)
        ]
        if filtered:
            sws_samples = filtered
            window_type = "SWS_DEEP_SLEEP"

    timestamp_gaps = 0
    if len(ordered) > 1:
        for i in range(1, len(ordered)):
            if ordered[i].unix > ordered[i - 1].unix + 1:
                timestamp_gaps += 1

    raw_beats = 0
    rejection_reasons = {
        "outOfPlausibleRange": 0,
        "ectopicDeviation": 0,
        "seedMismatch": 0,
    }

    runs = _contiguous_runs(sws_samples)
    all_nn: list[float] = []
    all_nn_timestamps: list[int] = []
    squared_diffs = 0.0
    pairs = 0

    for run in runs:
        previous: float | None = None
        recent: list[float] = []
        seed_candidate: float | None = None
        # Track cumulative beat time in milliseconds for timestamp generation
        # Start from the first sample's unix * 1000
        beat_time_ms = run[0].unix * 1000 if run else 0
        for s in run:
            rr = [float(val) for val in s.rr_intervals_ms]
            raw_beats += len(rr)
            if not rr:
                previous = None
                recent.clear()
                seed_candidate = None
                continue
            for val in rr:
                if not (MIN_RR_MS <= val <= MAX_RR_MS):
                    rejection_reasons["outOfPlausibleRange"] += 1
                    previous = None
                    recent.clear()
                    seed_candidate = None
                    continue
                if not recent:
                    if seed_candidate is None:
                        seed_candidate = val
                        # Advance beat time by the seed candidate
                        beat_time_ms += int(seed_candidate)
                        continue
                    midpoint = statistics.median([seed_candidate, val])
                    if abs(val - seed_candidate) > NN_MAX_DEVIATION * midpoint:
                        rejection_reasons["seedMismatch"] += 1
                        seed_candidate = val
                        continue
                    all_nn.append(seed_candidate)
                    all_nn_timestamps.append(beat_time_ms)
                    recent.append(seed_candidate)
                    previous = seed_candidate
                    seed_candidate = None
                else:
                    reference = statistics.median(recent)
                    if abs(val - reference) > NN_MAX_DEVIATION * reference:
                        rejection_reasons["ectopicDeviation"] += 1
                        previous = None
                        recent.clear()
                        seed_candidate = None
                        continue
                if previous is not None:
                    delta = val - previous
                    squared_diffs += delta * delta
                    pairs += 1
                all_nn.append(val)
                beat_time_ms += int(val)
                all_nn_timestamps.append(beat_time_ms)
                recent.append(val)
                if len(recent) > NN_REFERENCE_BEATS:
                    recent.pop(0)
                previous = val

    accepted_nn = len(all_nn)
    coverage_pct = (accepted_nn / raw_beats * 100.0) if raw_beats > 0 else 0.0
    final_rmssd = math.sqrt(squared_diffs / pairs) if (accepted_nn >= 20 and pairs > 0) else None
    final_ln = math.log(final_rmssd) if final_rmssd is not None and final_rmssd > 0 else None

    # Observation-only diagnostics
    acf1 = nn_diff_acf1(all_nn)
    rr_cov = rr_coverage(all_nn, all_nn_timestamps)

    return ExtendedHrvDiagnostics(
        raw_rr_count=raw_beats,
        accepted_nn_count=accepted_nn,
        coverage_percentage=round(coverage_pct, 2),
        timestamp_gaps=timestamp_gaps,
        selected_calculation_window=window_type,
        final_rmssd=round(final_rmssd, 2) if final_rmssd is not None else None,
        final_ln_rmssd=round(final_ln, 2) if final_ln is not None else None,
        nn_diff_acf1=round(acf1, 3) if acf1 is not None else None,
        rr_coverage_ratio=round(rr_cov, 3) if rr_cov is not None else None,
        acf1_below_floor=acf1 < ACF1_FLOOR if acf1 is not None else None,
        rr_over_coverage=rr_cov > RR_COVERAGE_CEILING if rr_cov is not None else None,
    )


def median_of_windowed_rmssd(
    nn_ms: list[float],
    timestamps: list[int],
    window_seconds: int = 300,
) -> float | None:
    """Computes median-of-5-minute-window RMSSD for comparison.

    This is an ALTERNATIVE estimator for comparison, not the production
    estimator. It splits the NN series into 5-minute windows, computes
    RMSSD in each window with >= 20 clean successive differences, and
    returns the median across windows.
    """
    if len(nn_ms) < 2 or len(nn_ms) != len(timestamps):
        return None
    windows: dict[int, list[tuple[float, int]]] = {}
    for i in range(len(nn_ms)):
        window_idx = timestamps[i] // window_seconds
        windows.setdefault(window_idx, []).append((nn_ms[i], timestamps[i]))

    window_rmssds: list[float] = []
    for _, beats in sorted(windows.items()):
        if len(beats) < 21:  # need >= 20 diffs
            continue
        nn = [b[0] for b in beats]
        ts = [b[1] for b in beats]
        sq_diff = 0.0
        pairs = 0
        for j in range(1, len(nn)):
            # Only count successive differences within the same contiguous run
            if ts[j] - ts[j - 1] <= 2:
                d = nn[j] - nn[j - 1]
                sq_diff += d * d
                pairs += 1
        if pairs >= 20:
            window_rmssds.append(math.sqrt(sq_diff / pairs))

    if not window_rmssds:
        return None
    window_rmssds.sort()
    mid = len(window_rmssds) // 2
    if len(window_rmssds) % 2 == 0:
        return (window_rmssds[mid - 1] + window_rmssds[mid]) / 2
    return window_rmssds[mid]


def sws_resting_hrv(
    samples: list[V18Sample],
    deep_epochs: list[tuple[int, int]] | None = None,
    quiet_accel_g: float = 0.10,
    min_window_s: int = 60,
    require_rr_duration: bool = False,
) -> tuple[HrvResult, int, bool]:
    """HRV during Slow Wave Sleep (SWS / deep sleep) epochs.

    When deep sleep epochs contain at least min_window_s and valid RMSSD, returns
    SWS RMSSD. Otherwise safely falls back to the longest quiet-window resting HRV.
    """
    if deep_epochs:
        deep_samples = [
            s
            for s in samples
            if any(start <= s.unix <= end for start, end in deep_epochs)
        ]
        deep_res, deep_len = resting_hrv(
            deep_samples, quiet_accel_g=quiet_accel_g, min_window_s=min_window_s, require_rr_duration=require_rr_duration
        )
        if deep_res.rmssd_ms is not None and deep_res.nn_beats >= 20:
            return deep_res, deep_len, True
    fallback_res, fallback_len = resting_hrv(
        samples, quiet_accel_g=quiet_accel_g, min_window_s=min_window_s, require_rr_duration=require_rr_duration
    )
    return fallback_res, fallback_len, False


def windowed_sleep_hrv(
    samples: list[V18Sample],
    deep_epochs: list[tuple[int, int]] | None = None,
    quiet_accel_g: float = 0.10,
    window_seconds: int = 300,
    min_beats_per_window: int = 21,
    late_weighting_bounds: tuple[int, int] | None = None,
) -> tuple[HrvResult, int, int, bool]:
    """Multi-window 5-minute sleep RMSSD estimator (Accuracy Engine V2 + optional late weighting).

    Evaluates every 5-minute bucket in the sleep period independently with
    per-window RR coverage gating (<= 1.05 * elapsed) and gap-aware NN
    cleaning (>= 21 clean beats), returning the mean (or linear late-night
    weighted mean when ``late_weighting_bounds`` is supplied with >=2 windows)
    RMSSD across qualifying windows. Falls back to sws_resting_hrv when none
    qualify.

    Frozen 19-night benchmark (Dev12 / untouched HO7):
    - ``resting_hrv`` (longest 300s): 7.66 / 9.06 ms MAE (8.17 ms all)
    - ``windowed_sleep_hrv`` (unweighted): 2.23 / 3.13 ms MAE (2.56 ms all)
    - ``windowed_sleep_hrv(..., late_weighting_bounds=...)``: 1.79 / 2.66 ms MAE (2.11 ms all)
    """
    if window_seconds <= 0:
        return hrv_from_rr([]), 0, 0, False
    unique_by_sec: dict[int, V18Sample] = {}
    for sample in samples:
        prev = unique_by_sec.get(sample.unix)
        if prev is not None and not prefer_retransmitted_rr(
            sample.rr_intervals_ms, prev.rr_intervals_ms
        ):
            continue
        unique_by_sec[sample.unix] = sample

    eligible = sorted(
        (
            s
            for s in unique_by_sec.values()
            if s.wearing
            and 35 <= s.heart_rate <= 220
            and (s.dynamic_accel_g is not None and 0 <= s.dynamic_accel_g <= quiet_accel_g)
        ),
        key=lambda s: s.unix,
    )

    buckets: dict[int, list[V18Sample]] = {}
    for s in eligible:
        buckets.setdefault(s.unix // window_seconds, []).append(s)

    window_rmssds: list[float] = []
    window_midpoints: list[float] = []
    window_sdnns: list[float] = []
    window_pnn50s: list[float] = []
    window_mean_rrs: list[float] = []
    total_beats = 0
    total_nn_beats = 0
    total_seconds = 0

    min_covered_seconds = max(60, window_seconds // 2)
    min_rr_duration_s = window_seconds * 0.25

    for bucket, records in sorted(buckets.items()):
        if len(records) < min_covered_seconds:
            continue
        elapsed = records[-1].unix - records[0].unix + 1
        if elapsed < min_covered_seconds:
            continue
        valid_rr_sum_ms = sum(
            v
            for r in records
            for v in r.rr_intervals_ms
            if MIN_RR_MS <= v <= MAX_RR_MS
        )
        valid_rr_sum_s = valid_rr_sum_ms / 1000.0
        if valid_rr_sum_s < min_rr_duration_s or valid_rr_sum_s > elapsed * 1.05:
            continue
        res = hrv(records)
        if res.rmssd_ms is None or not math.isfinite(res.rmssd_ms) or res.rmssd_ms <= 0:
            continue
        if res.nn_beats < min_beats_per_window:
            continue
        window_rmssds.append(res.rmssd_ms)
        window_midpoints.append(float(bucket) * float(window_seconds) + float(window_seconds) / 2.0)
        if res.sdnn_ms is not None and math.isfinite(res.sdnn_ms):
            window_sdnns.append(res.sdnn_ms)
        if res.pnn50_pct is not None and math.isfinite(res.pnn50_pct):
            window_pnn50s.append(res.pnn50_pct)
        if res.mean_rr_ms is not None and math.isfinite(res.mean_rr_ms):
            window_mean_rrs.append(res.mean_rr_ms)
        total_beats += res.beats
        total_nn_beats += res.nn_beats
        total_seconds += len(records)

    if window_rmssds:
        agg_rmssd: float | None = None
        if late_weighting_bounds is not None and len(window_rmssds) >= 2:
            agg_rmssd = late_weighted_rmssd(window_rmssds, window_midpoints, late_weighting_bounds)
        mean_rmssd = agg_rmssd if agg_rmssd is not None else (sum(window_rmssds) / len(window_rmssds))
        result = HrvResult(
            beats=total_beats,
            nn_beats=total_nn_beats,
            rmssd_ms=mean_rmssd,
            sdnn_ms=sum(window_sdnns) / len(window_sdnns) if window_sdnns else None,
            pnn50_pct=sum(window_pnn50s) / len(window_pnn50s) if window_pnn50s else None,
            ln_rmssd=math.log(mean_rmssd) if mean_rmssd > 0 else None,
            mean_rr_ms=sum(window_mean_rrs) / len(window_mean_rrs) if window_mean_rrs else None,
        )
        return result, total_seconds, len(window_rmssds), False

    fb_res, fb_len, is_sws = sws_resting_hrv(
        samples,
        deep_epochs=deep_epochs,
        quiet_accel_g=min(quiet_accel_g, 0.10),
        min_window_s=window_seconds,
        require_rr_duration=True,
    )
    return fb_res, fb_len, (1 if fb_res.rmssd_ms is not None else 0), is_sws


def age_predicted_max_hr(age: int) -> float:
    """Tanaka (2001): 208 - 0.7*age. A population estimate, not a measurement."""
    if age <= 0:
        raise ValueError("age must be positive")
    return 208.0 - 0.7 * age


def _contiguous_runs(samples: list[V18Sample]) -> list[list[V18Sample]]:
    runs: list[list[V18Sample]] = []
    current: list[V18Sample] = []
    for sample in samples:
        if current and sample.unix != current[-1].unix + 1:
            runs.append(current)
            current = []
        current.append(sample)
    if current:
        runs.append(current)
    return runs


def _min_rolling_mean(values: list[float], window: int) -> float | None:
    if len(values) < window or window <= 0:
        return None
    total = sum(values[:window])
    best = total
    for i in range(window, len(values)):
        total += values[i] - values[i - window]
        best = min(best, total)
    return best / window


def _median_rolling_mean(values: list[float], window: int) -> float | None:
    """Median of rolling window means (matches Swift Hrv.restingHeartRate)."""
    if len(values) < window or window <= 0:
        return None
    total = sum(values[:window])
    window_means = [total / window]
    for i in range(window, len(values)):
        total += values[i] - values[i - window]
        window_means.append(total / window)
    window_means.sort()
    n = len(window_means)
    if n % 2 == 1:
        return window_means[n // 2]
    return (window_means[n // 2 - 1] + window_means[n // 2]) / 2


def resting_heart_rate(
    samples: list[V18Sample],
    window_s: int = 60,
    quiet_accel_g: float = 0.10,
) -> float | None:
    """Median of rolling window means during quiet periods (matches Swift Hrv.restingHeartRate).

    Resting HR is the median sustained rate during sleep or sustained quiet,
    not the single lowest instantaneous reading - one artefact beat must not
    set the value. Seconds must be contiguous so a gap cannot masquerade as a
    sustained window, and motion must be measured, not assumed: a sample with
    no accelerometer reading is excluded rather than treated as quiet.

    Heart rate must be in the plausible range 35-220 bpm (matches Swift).
    This rejects artefact beats that would otherwise split contiguous runs.

    This matches the Swift implementation which reduced MAE vs WHOOP export
    from 8.1 bpm (minimum) to 1.5 bpm (median) over 5 paired nights.
    """
    eligible = [
        s
        for s in samples
        if s.wearing
        and 35 <= s.heart_rate <= 220
        and s.dynamic_accel_g is not None
        and 0 <= s.dynamic_accel_g <= quiet_accel_g
    ]
    if window_s <= 0:
        return None
    eligible.sort(key=lambda s: s.unix)
    window_means: list[float] = []
    for run in _contiguous_runs(eligible):
        if len(run) >= window_s:
            values = [float(s.heart_rate) for s in run]
            total = sum(values[:window_s])
            window_means.append(total / window_s)
            for i in range(window_s, len(values)):
                total += values[i] - values[i - window_s]
                window_means.append(total / window_s)
    if not window_means:
        return None
    window_means.sort()
    n = len(window_means)
    if n % 2 == 1:
        return window_means[n // 2]
    return (window_means[n // 2 - 1] + window_means[n // 2]) / 2


def hr_reserve_ratio(hr: float, resting_hr: float, max_hr: float) -> float:
    """Karvonen HR reserve fraction, clipped to [0, 1]."""
    if max_hr <= resting_hr:
        raise ValueError("max_hr must exceed resting_hr")
    return max(0.0, min(1.0, (hr - resting_hr) / (max_hr - resting_hr)))


def get_reserve_with_heart_rate(
    heart_rate: float,
    resting_heart_rate: float,
    maximum_heart_rate: float,
) -> float:
    """WHOOP 5.80.2 parity (0x109a85a8c): getReserveWithHeartRate:restingHeartRate:maximumHeartRate:"""
    return hr_reserve_ratio(heart_rate, resting_heart_rate, maximum_heart_rate)


def get_heart_rate_for_reserve(
    reserve: float,
    resting_heart_rate: float,
    maximum_heart_rate: float,
) -> float:
    """WHOOP 5.80.2 parity (0x109a85158): getHeartRateForReserve:restingHeartRate:maximumHeartRate:"""
    if maximum_heart_rate <= resting_heart_rate:
        raise ValueError("maximum_heart_rate must exceed resting_heart_rate")
    clipped_reserve = max(0.0, min(1.0, reserve))
    return resting_heart_rate + clipped_reserve * (maximum_heart_rate - resting_heart_rate)


def effective_baselines(
    configured_max_hr: float | None = None,
    measured_resting_hr: float | None = None,
    age: int | None = None,
) -> tuple[float, float]:
    """Safe fallback calibration preventing strain withholding on uncalibrated profile."""
    max_hr = (
        configured_max_hr
        if configured_max_hr is not None and configured_max_hr > 60
        else (age_predicted_max_hr(age) if age is not None and age > 0 else 190.0)
    )
    rhr = (
        measured_resting_hr
        if measured_resting_hr is not None and measured_resting_hr > 30
        else 60.0
    )
    return rhr, max_hr


def trimp(
    samples: list[V18Sample],
    max_hr: float,
    resting_hr: float,
    sex: str = "male",
) -> float | None:
    """Banister's training impulse, integrated over observed seconds.

    TRIMP = duration_minutes * HRR * k1 * exp(k2 * HRR). Each sample stands for
    one second, so only observed seconds contribute - a capture with gaps
    yields a lower bound, not an estimate of the missing time.
    """
    if sex not in TRIMP_COEFFICIENTS:
        raise ValueError(f"sex must be one of {sorted(TRIMP_COEFFICIENTS)}")
    if max_hr <= resting_hr:
        raise ValueError("max_hr must exceed resting_hr")
    k1, k2 = TRIMP_COEFFICIENTS[sex]
    wearing = [s for s in samples if s.wearing]
    if not wearing:
        return None
    total = 0.0
    for sample in wearing:
        ratio = hr_reserve_ratio(float(sample.heart_rate), resting_hr, max_hr)
        total += (1.0 / 60.0) * ratio * k1 * math.exp(k2 * ratio)
    return total


def whoop_strain_intensity(hr: float, resting_hr: float, max_hr: float) -> float:
    """Non-linear strain intensity weighting from WHOOP 5.80.2 (0x1001eee6c)."""
    if max_hr <= resting_hr or resting_hr <= 0:
        return 0.0
    reserve = max(0.0, min(1.0, (hr - resting_hr) / (max_hr + 3.0 - resting_hr)))
    if reserve <= 0.30:
        return 0.0
    return 16.0 / (1.0 + math.exp((1.0 - reserve) / 0.15))


def accumulate_live_strain_step(
    current_raw: float, hr: float, delta_s: float, resting_hr: float, max_hr: float
) -> float:
    """Incremental live strain accumulation step with 3-second gap capping (WHOOP 5.80.2)."""
    weight = whoop_strain_intensity(hr, resting_hr, max_hr)
    dt = min(3.0, max(0.0, delta_s))
    return current_raw + weight * dt / 691200.0

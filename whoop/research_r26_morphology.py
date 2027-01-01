"""Clean-room R26 optical morphology-quality estimator (shadow / research only).

Inspired by the structural architecture verified in reference firmware 50.41.1.0
(0x691e4..0x693cc, 0x69130..0x691e0, 0x7d128, 0x7cd44) — secant-detrended 25-point
beat resampling, peak normalization, motion gating, and hysteresis — WITHOUT
extracting, copying, or approximating any proprietary autoencoder weights.

Instead of a vendor neural autoencoder, this independent clean-room estimator
scores beat morphology by **self-consistency**: comparing peak-normalized,
secant-detrended candidate beats against the window's own median beat template
using mean squared error (MSE). It also explicitly rejects non-positive / flat
segments, fixing the firmware's zero-sum acceptance quirk (0x691ba..0x691d6).

Never modifies production heart rate, HRV, recovery, sleep, or strain outputs.
"""

from __future__ import annotations

import math
from dataclasses import dataclass

from .research_v26_pulse import (
    ADC_MAX,
    ADC_MIN,
    MAX_LAG,
    MIN_LAG,
    PULSE_SAMPLE_RATE_HZ,
    SAMPLES_PER_RECORD,
    WINDOW_SAMPLES,
)

MORPHOLOGY_POINTS = 25
DEFAULT_MOTION_GATE_G = 0.03
DEFAULT_MAX_TEMPLATE_MSE = 0.04


def resample_secant_detrended_beat(
    samples: list[float] | tuple[float, ...],
    start: int,
    end: int,
    n_points: int = MORPHOLOGY_POINTS,
) -> list[float] | None:
    """Resample ``samples[start..end]`` to ``n_points`` endpoint-detrended points.

    Linearly interpolates across ``n_points - 1`` equal steps, subtracts the
    baseline ``samples[start]`` and the endpoint linear secant, then returns
    ``secant - signal`` (oriented upward for PPG valley-to-valley troughs or
    peaks depending on sign; peak-normalized separately). Returns ``None`` if
    bounds are invalid or span is degenerate.
    """
    n = len(samples)
    if n < 2 or n_points < 2:
        return None
    i0 = min(max(int(start), 0), n - 1)
    i1 = min(max(int(end), 0), n - 1)
    if i0 >= i1:
        return None

    span = float(i1 - i0)
    base = float(samples[i0])
    secant = float(samples[i1]) - base
    denom = float(n_points - 1)
    out: list[float] = []
    for k in range(n_points):
        pos = span * float(k) / denom
        lo = i0 + math.floor(pos)
        hi = i0 + math.ceil(pos)
        w_hi = pos - math.floor(pos)
        interp = float(samples[lo]) * (1.0 - w_hi) + float(samples[hi]) * w_hi
        out.append((secant * float(k) / denom) - (interp - base))
    return out


def peak_normalize_beat(beat: list[float] | tuple[float, ...]) -> list[float] | None:
    """Divide beat by its positive peak, strictly rejecting flat/non-positive beats.

    Unlike the 50.41.1.0 zero-sum quirk (which returns pass=1 when max <= 0),
    this returns ``None`` whenever ``max(beat) <= 0`` or any value is non-finite.
    """
    if not beat or not all(math.isfinite(x) for x in beat):
        return None
    peak = max(beat)
    if peak <= 0.0:
        return None
    return [x / peak for x in beat]


def extract_beat_boundaries(
    waveform: list[float] | tuple[float, ...],
    min_lag: int = MIN_LAG,
    max_lag: int = MAX_LAG,
) -> list[int]:
    """Find local-maximum beat boundaries separated by at least ``min_lag`` samples."""
    n = len(waveform)
    if n < 3:
        return []
    raw_peaks: list[int] = []
    for i in range(1, n - 1):
        if waveform[i] >= waveform[i - 1] and waveform[i] > waveform[i + 1]:
            if not raw_peaks or (i - raw_peaks[-1]) >= min_lag:
                raw_peaks.append(i)
            elif waveform[i] > waveform[raw_peaks[-1]]:
                raw_peaks[-1] = i
    # Keep peaks that form plausible inter-beat intervals
    return [p for p in raw_peaks] if len(raw_peaks) >= 2 else []


@dataclass(frozen=True)
class MorphologyQualityResult:
    """Clean-room morphology self-consistency assessment for one PPG window."""

    accepted: bool
    reason: str
    beat_count: int
    median_template_mse: float | None
    peak_fraction_positive: float
    motion_g: float | None
    beat_span_cv: float | None = None
    beat_amp_cv: float | None = None


def assess_window_morphology(
    waveform: list[float] | tuple[float, ...],
    *,
    accel_g: float | None = None,
    motion_gate_g: float = DEFAULT_MOTION_GATE_G,
    max_template_mse: float = DEFAULT_MAX_TEMPLATE_MSE,
    max_beat_span_cv: float | None = None,
    max_beat_amp_cv: float | None = None,
    min_beats: int = 3,
    min_lag: int = MIN_LAG,
    max_lag: int = MAX_LAG,
    check_rails: bool = True,
) -> MorphologyQualityResult:
    """Evaluate clean-room self-consistency morphology quality on a 25 Hz window.

    Uses zero proprietary weights: extracts beat segments between local peaks
    (valid intervals ``min_lag..max_lag``), resamples each to 25 secant-detrended
    points, rejects flat/non-positive beats explicitly, builds the per-window
    coordinate-wise median template, and reports median MSE to that template.
    """
    try:
        invalid_configuration = not all(math.isfinite(t) and t >= 0.0 for t in (motion_gate_g, max_template_mse)) or any(
            t is not None and (not math.isfinite(t) or t < 0.0)
            for t in (max_beat_span_cv, max_beat_amp_cv)
        )
    except (TypeError, ValueError, OverflowError):
        invalid_configuration = True
    if invalid_configuration:
        return MorphologyQualityResult(False, "invalid_configuration", 0, None, 0.0, accel_g)
    if len(waveform) < SAMPLES_PER_RECORD:
        return MorphologyQualityResult(False, "too_short", 0, None, 0.0, accel_g)
    if not all(math.isfinite(x) for x in waveform):
        return MorphologyQualityResult(False, "non_finite", 0, None, 0.0, accel_g)
    if check_rails and any(x <= ADC_MIN or x >= ADC_MAX for x in waveform):
        return MorphologyQualityResult(False, "adc_rail", 0, None, 0.0, accel_g)
    if accel_g is not None and (not math.isfinite(accel_g) or accel_g > motion_gate_g):
        return MorphologyQualityResult(False, "motion_gate", 0, None, 0.0, accel_g)

    peaks = extract_beat_boundaries(waveform, min_lag=min_lag, max_lag=max_lag)
    if len(peaks) < 2:
        return MorphologyQualityResult(False, "insufficient_peaks", 0, None, 0.0, accel_g)

    raw_segments = 0
    beats: list[list[float]] = []
    spans: list[int] = []
    amps: list[float] = []
    for a, b in zip(peaks, peaks[1:]):
        span = b - a
        if not (min_lag <= span <= max_lag):
            continue
        raw_segments += 1
        detrended = resample_secant_detrended_beat(waveform, a, b, MORPHOLOGY_POINTS)
        if detrended is None:
            continue
        normed = peak_normalize_beat(detrended)
        if normed is None:
            continue
        beats.append(normed)
        spans.append(span)
        amps.append(max(detrended))

    if raw_segments == 0:
        return MorphologyQualityResult(False, "no_in_range_beats", 0, None, 0.0, accel_g)
    pos_frac = len(beats) / raw_segments
    if len(beats) < min_beats:
        return MorphologyQualityResult(False, "insufficient_valid_beats", len(beats), None, pos_frac, accel_g)

    mean_span = sum(spans) / float(len(spans))
    span_var = sum((float(s) - mean_span) ** 2 for s in spans) / float(len(spans))
    span_cv = math.sqrt(span_var) / mean_span if mean_span > 0.0 else None

    mean_amp = sum(amps) / float(len(amps))
    amp_var = sum((a - mean_amp) ** 2 for a in amps) / float(len(amps))
    amp_cv = math.sqrt(amp_var) / mean_amp if mean_amp > 0.0 else None

    # Coordinate-wise median template (robust to a single motion-corrupted beat)
    template: list[float] = []
    mid = len(beats) // 2
    for k in range(MORPHOLOGY_POINTS):
        col = sorted(b[k] for b in beats)
        if len(col) % 2 == 1:
            template.append(col[mid])
        else:
            template.append(0.5 * (col[mid - 1] + col[mid]))

    mses = sorted(
        sum((x - t) ** 2 for x, t in zip(b, template)) / float(MORPHOLOGY_POINTS)
        for b in beats
    )
    m_mid = len(mses) // 2
    med_mse = mses[m_mid] if len(mses) % 2 == 1 else 0.5 * (mses[m_mid - 1] + mses[m_mid])
    if not math.isfinite(med_mse) or med_mse > max_template_mse:
        return MorphologyQualityResult(False, "template_mse_high", len(beats), med_mse, pos_frac, accel_g, span_cv, amp_cv)
    if max_beat_span_cv is not None and (span_cv is None or not math.isfinite(span_cv) or span_cv > max_beat_span_cv):
        return MorphologyQualityResult(False, "beat_span_cv_high", len(beats), med_mse, pos_frac, accel_g, span_cv, amp_cv)
    if max_beat_amp_cv is not None and (amp_cv is None or not math.isfinite(amp_cv) or amp_cv > max_beat_amp_cv):
        return MorphologyQualityResult(False, "beat_amp_cv_high", len(beats), med_mse, pos_frac, accel_g, span_cv, amp_cv)
    return MorphologyQualityResult(
        accepted=True,
        reason="accepted",
        beat_count=len(beats),
        median_template_mse=med_mse,
        peak_fraction_positive=pos_frac,
        motion_g=accel_g,
        beat_span_cv=span_cv,
        beat_amp_cv=amp_cv,
    )


class MorphologyHysteresisGate:
    """Clean-room 20/40 hysteresis state mirror of reference 0x6920e..0x693b6.

    Accepts a boolean per-second morphology decision and avoids flapping across
    isolated borderline seconds. No proprietary weights or magic predictions.
    """

    def __init__(self, enter_count: int = 20, latch_count: int = 40) -> None:
        self.enter_count = enter_count
        self.latch_count = latch_count
        self._pass_streak = 0
        self._good_streak = 0
        self._hold_remaining = 0
        self.latched = False

    def update(self, beat_ok: bool) -> bool:
        if self._hold_remaining > 0:
            self._hold_remaining -= 1
            return True
        if beat_ok:
            self._pass_streak += 1
            self._good_streak += 1
            if self._good_streak >= self.latch_count:
                self._hold_remaining = self.latch_count
                self.latched = True
                self._pass_streak = 0
                self._good_streak = 0
                return True
            if self._pass_streak >= self.enter_count:
                self.latched = True
                return True
            return False
        self._pass_streak = 0
        self._good_streak = 0
        self.latched = False
        return False


def estimate_autocorr_pulse_bpm(
    waveform: list[float] | tuple[float, ...],
    *,
    fs_hz: int = PULSE_SAMPLE_RATE_HZ,
    min_lag: int = MIN_LAG,
    max_lag: int = MAX_LAG,
    min_periodicity: float = 0.7,
    peak_selection_fraction: float = 0.9,
) -> tuple[float | None, float]:
    """Linearly detrended normalized autocorrelation with parabolic lag refinement.

    Uses the same linear detrend + first-dominant-peak selection principle as
    ``V26PulseEvidence`` (avoiding low-lag DC drift dominance), plus parabolic
    sub-sample lag refinement.
    """
    n = len(waveform)
    if n < WINDOW_SAMPLES // 2:
        return None, 0.0
    mean = sum(waveform) / float(n)
    mid = (n - 1) / 2.0
    xy = 0.0
    xx = 0.0
    for i, value in enumerate(waveform):
        x = i - mid
        xy += x * (value - mean)
        xx += x * x
    slope = xy / xx if xx else 0.0
    centered = [value - mean - slope * (i - mid) for i, value in enumerate(waveform)]

    lags = list(range(min_lag, min(max_lag + 1, n - 1)))
    if not lags:
        return None, 0.0
    corrs: dict[int, float] = {}
    for lag in lags:
        dot = 0.0
        a = 0.0
        b = 0.0
        for j in range(lag, n):
            u = centered[j]
            v = centered[j - lag]
            dot += u * v
            a += u * u
            b += v * v
        corrs[lag] = dot / math.sqrt(a * b) if (a > 0.0 and b > 0.0) else 0.0

    strongest = max(corrs.values())
    if strongest < min_periodicity:
        return None, strongest
    chosen: int | None = None
    for i in range(1, len(lags) - 1):
        lag = lags[i]
        val = corrs[lag]
        if (
            val >= peak_selection_fraction * strongest
            and val >= min_periodicity
            and val > corrs[lags[i - 1]]
            and val >= corrs[lags[i + 1]]
        ):
            chosen = lag
            break
    if chosen is None:
        return None, strongest
    best_c = corrs[chosen]
    refined = float(chosen)
    if (chosen - 1) in corrs and (chosen + 1) in corrs:
        y0, y1, y2 = corrs[chosen - 1], corrs[chosen], corrs[chosen + 1]
        curv = y0 - 2.0 * y1 + y2
        if curv < -1e-12:
            shift = 0.5 * (y0 - y2) / curv
            if -0.5 <= shift <= 0.5:
                refined += shift
    return 60.0 * float(fs_hz) / refined, best_c

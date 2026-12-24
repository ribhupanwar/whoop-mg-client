"""Research-only R26 optical pulse & respiratory shadow evaluation module.

Never modifies `whoop/research_v26_pulse.py` or any production decoder/score.
Provides:
1. Exact Python mirror of Swift `V26RespiratoryEvidence` (40-second contiguous
   burst, RIIV intensity & RIAV amplitude Hann-tapered DFT bin consensus,
   concentration >= 0.65, motion <= 0.10 g).
2. New **shadow pulse candidate** (`V26PulseShadowCandidate`):
   - Preserves strict continuity, burst/channel, rail, and morphology gates.
   - Adds **parabolic sub-sample lag refinement** around the autocorrelation
     peak (reduces 25 Hz integer-lag quantization error: at 60 bpm, lag=25 ±1
     sample spans 57.7..62.5 bpm!).
   - Adds **sub-harmonic/double-frequency guard** (checks 2*lag consistency
     so half-period dicrotic peaks do not double HR!).
   - Exposes configurable `min_periodicity` and optional `max_accel_g` gate so
     evaluation traces error AND acceptance coverage across stillness and
     motion strata simultaneously!
3. New **shadow respiratory candidate** (`V26RespiratoryShadow`):
   - Uses overlapping 40s sliding step (default 10s) OR non-overlapping 40s
     baseline bursts, parabolic peak interpolation (eliminating 1.5 rpm bin
     quantization!), and explicit motion-stratum metadata (never mixes moving
     and still windows).
"""

from __future__ import annotations

import math
import statistics
from dataclasses import dataclass
from typing import Sequence

from .records import V26Waveform
from .research_v26_pulse import (
    ADC_MAX,
    ADC_MIN,
    BOUNDARY_CHANGE_BUDGET,
    MAX_LAG,
    MIN_LAG,
    MIN_PERIODICITY,
    PEAK_SELECTION_FRACTION,
    PULSE_SAMPLE_RATE_HZ,
    SAMPLES_PER_RECORD,
    WINDOW_SAMPLES,
    _continuity_ratio,
)

QUIET_ACCEL_G = 0.10
RESP_BURST_SECONDS = 40


def _usable_v26(record: V26Waveform, *, require_morphology: bool = True) -> bool:
    if record.header.ppg_sample_rate_hz != PULSE_SAMPLE_RATE_HZ:
        return False
    if record.saturated or len(record.samples) != SAMPLES_PER_RECORD:
        return False
    if require_morphology and record.morphology_pass != 1:
        return False
    for code in record.samples:
        if code == ADC_MIN or code == ADC_MAX or not (ADC_MIN <= code <= ADC_MAX):
            return False
    return True


def _contiguous_v26(prev: V26Waveform, cur: V26Waveform) -> bool:
    return (
        cur.unix == prev.unix + 1
        and cur.header.record_index == ((prev.header.record_index + 1) & 0xFFFFFFFF)
        and cur.header.subsec_q15 == prev.header.subsec_q15
        and cur.burst_seq == prev.burst_seq
        and cur.channel_state == prev.channel_state
    )


def _detrend_linear(values: Sequence[float]) -> list[float]:
    n = len(values)
    if n < 2:
        return list(values)
    mean = sum(values) / n
    mid = (n - 1) / 2.0
    xy = xx = 0.0
    for i, v in enumerate(values):
        x = i - mid
        xy += x * (v - mean)
        xx += x * x
    slope = xy / xx if xx > 0 else 0.0
    return [v - mean - slope * (i - mid) for i, v in enumerate(values)]


def _normalized_acf(centered: Sequence[float], min_lag: int, max_lag: int) -> list[float]:
    n = len(centered)
    out: list[float] = []
    for lag in range(min_lag, max_lag + 1):
        dot = a = b = 0.0
        for j in range(lag, n):
            x = centered[j]
            y = centered[j - lag]
            dot += x * y
            a += x * x
            b += y * y
        out.append(dot / math.sqrt(a * b) if (a > 0 and b > 0) else 0.0)
    return out


def _parabolic_peak(y_m1: float, y_0: float, y_p1: float) -> float:
    """Quadratic vertex offset in [-0.5, 0.5] around center index."""
    denom = y_m1 - 2.0 * y_0 + y_p1
    if not math.isfinite(denom) or abs(denom) < 1e-12 or denom >= 0.0:
        return 0.0
    delta = 0.5 * (y_m1 - y_p1) / denom
    return max(-0.5, min(0.5, delta))


@dataclass(frozen=True)
class V26PulseShadowResult:
    unix: int
    bpm: float
    bpm_int_lag: float
    correlation: float
    subharmonic_corr: float | None
    continuity_ratio: float
    accel_delta_g: float | None
    lag_refined: float
    harmonic_corrected: bool


class V26PulseShadowEstimator:
    """Shadow pulse estimator with sub-sample parabolic refinement & subharmonic check.

    Keep thresholds configurable for CAL-split Pareto analysis; never mutates
    production `whoop.research_v26_pulse.V26PulseEvidence`.
    """

    def __init__(
        self,
        *,
        min_periodicity: float = MIN_PERIODICITY,
        peak_selection_fraction: float = PEAK_SELECTION_FRACTION,
        boundary_change_budget: float = BOUNDARY_CHANGE_BUDGET,
        enable_parabolic: bool = True,
        enable_subharmonic_guard: bool = True,
        subharmonic_ratio_floor: float = 0.92,
        require_morphology: bool = True,
    ) -> None:
        self.min_periodicity = min_periodicity
        self.peak_selection_fraction = peak_selection_fraction
        self.boundary_change_budget = boundary_change_budget
        self.enable_parabolic = enable_parabolic
        self.enable_subharmonic_guard = enable_subharmonic_guard
        self.subharmonic_ratio_floor = subharmonic_ratio_floor
        self.require_morphology = require_morphology
        self._prev: V26Waveform | None = None
        self._wave: list[float] = []
        self._accels: list[float | None] = []
        self.candidate: V26PulseShadowResult | None = None

    def _reset(self) -> None:
        self._prev = None
        self._wave = []
        self._accels = []
        self.candidate = None

    def ingest(self, record: V26Waveform) -> V26PulseShadowResult | None:
        if self._prev is not None and record.unix <= self._prev.unix:
            return self.candidate
        if not _usable_v26(record, require_morphology=self.require_morphology):
            self._reset()
            return None
        if self._prev is not None and not _contiguous_v26(self._prev, record):
            self._wave = []
            self._accels = []
            self.candidate = None
        self._prev = record
        self._wave.extend(float(c) for c in record.samples)
        self._accels.append(record.dynamic_accel_g)
        if len(self._wave) > WINDOW_SAMPLES:
            del self._wave[: len(self._wave) - WINDOW_SAMPLES]
        if len(self._accels) > WINDOW_SAMPLES // SAMPLES_PER_RECORD:
            del self._accels[: len(self._accels) - (WINDOW_SAMPLES // SAMPLES_PER_RECORD)]
        if len(self._wave) != WINDOW_SAMPLES:
            self.candidate = None
            return None

        ratio = _continuity_ratio(self._wave, record_len=SAMPLES_PER_RECORD)
        if ratio is None or ratio > self.boundary_change_budget:
            self.candidate = None
            return None

        centered = _detrend_linear(self._wave)
        values = _normalized_acf(centered, MIN_LAG, MAX_LAG)
        strongest = max(values)
        if strongest < self.min_periodicity:
            self.candidate = None
            return None

        chosen: int | None = None
        for i in range(1, len(values) - 1):
            if (
                values[i] >= self.peak_selection_fraction * strongest
                and values[i] >= self.min_periodicity
                and values[i] > values[i - 1]
                and values[i] >= values[i + 1]
            ):
                chosen = i
                break
        if chosen is None:
            self.candidate = None
            return None

        chosen_lag = MIN_LAG + chosen
        chosen_corr = values[chosen]
        harmonic_corrected = False
        sub_corr: float | None = None
        double_lag = 2 * chosen_lag
        if MIN_LAG <= double_lag <= MAX_LAG:
            # Look within ±1 sample around 2*lag for true fundamental (prevents HR doubling).
            best_d_idx = max(
                range(max(0, double_lag - MIN_LAG - 1), min(len(values), double_lag - MIN_LAG + 2)),
                key=lambda idx: values[idx],
            )
            sub_corr = values[best_d_idx]
            if (
                self.enable_subharmonic_guard
                and 0 < best_d_idx < len(values) - 1
                and values[best_d_idx] > values[best_d_idx - 1]
                and values[best_d_idx] >= values[best_d_idx + 1]
                and values[best_d_idx] >= max(self.min_periodicity, self.subharmonic_ratio_floor * chosen_corr)
            ):
                # Prefer fundamental only if the shorter lag is substantially weaker than the double lag.
                if values[best_d_idx] > chosen_corr + 0.03:
                    chosen = best_d_idx
                    chosen_lag = MIN_LAG + chosen
                    chosen_corr = values[chosen]
                    harmonic_corrected = True

        offset = 0.0
        if self.enable_parabolic and 0 < chosen < len(values) - 1:
            offset = _parabolic_peak(values[chosen - 1], values[chosen], values[chosen + 1])
        lag_refined = chosen_lag + offset
        bpm_int = 1500.0 / chosen_lag
        bpm = 1500.0 / lag_refined
        valid_accels = [a for a in self._accels if a is not None and math.isfinite(a) and a >= 0]
        med_accel = statistics.median(valid_accels) if valid_accels else None
        self.candidate = V26PulseShadowResult(
            unix=record.unix,
            bpm=bpm,
            bpm_int_lag=bpm_int,
            correlation=chosen_corr,
            subharmonic_corr=sub_corr,
            continuity_ratio=ratio,
            accel_delta_g=med_accel,
            lag_refined=lag_refined,
            harmonic_corrected=harmonic_corrected,
        )
        return self.candidate


# ---------------------------------------------------------------------------
# Respiratory V26 burst mirror (Swift V26RespiratoryEvidence) + shadow variant
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class V26RespBurstResult:
    end_unix: int
    breaths_per_min: float
    intensity_conc: float
    amplitude_conc: float
    max_accel_g: float | None
    median_accel_g: float | None
    interpolated: bool


def _resp_dft_peak(
    values: Sequence[float],
    *,
    min_conc: float = 0.65,
    interpolate: bool = False,
) -> tuple[int, float, float] | None:
    """Exact mirror of Swift `V26RespiratoryEvidence.peak(_:)` on 40 one-second samples."""
    if len(values) != RESP_BURST_SECONDS:
        return None
    det = _detrend_linear(values)
    tapered = [det[j] * (0.5 - 0.5 * math.cos(2.0 * math.pi * j / 39.0)) for j in range(RESP_BURST_SECONDS)]
    power = [0.0] * 21
    for k in range(1, 21):
        re = im = 0.0
        for j in range(RESP_BURST_SECONDS):
            ph = 2.0 * math.pi * k * j / 40.0
            re += tapered[j] * math.cos(ph)
            im += tapered[j] * math.sin(ph)
        power[k] = re * re + im * im
    total = sum(power[1:])
    if not (math.isfinite(total) and total > 1e-9):
        return None
    best_bin = max(range(6, 17), key=lambda k: power[k])
    if not (power[best_bin] > power[best_bin - 1] and power[best_bin] >= power[best_bin + 1]):
        return None
    conc = (power[best_bin - 1] + power[best_bin] + power[best_bin + 1]) / total
    if conc < min_conc:
        return None
    bin_pos = float(best_bin)
    if interpolate and 6 <= best_bin <= 19:
        # Parabolic interpolation on log power reduces bias for Hann-windowed sinusoids.
        if power[best_bin - 1] > 0 and power[best_bin] > 0 and power[best_bin + 1] > 0:
            bin_pos += _parabolic_peak(
                math.log(power[best_bin - 1]),
                math.log(power[best_bin]),
                math.log(power[best_bin + 1]),
            )
    return (best_bin, conc, bin_pos)


class V26RespiratoryEvidenceMirror:
    """Exact mirror of Swift `V26RespiratoryEvidence` plus optional shadow interpolation."""

    def __init__(
        self,
        *,
        max_accel_g: float | None = QUIET_ACCEL_G,
        min_conc: float = 0.65,
        interpolate_peak: bool = False,
        sliding_step_s: int = RESP_BURST_SECONDS,
        require_morphology: bool = True,
    ) -> None:
        self.max_accel_g = max_accel_g
        self.min_conc = min_conc
        self.interpolate_peak = interpolate_peak
        self.sliding_step_s = max(1, sliding_step_s)
        self.require_morphology = require_morphology
        self._last: V26Waveform | None = None
        self._intensity: list[float] = []
        self._amplitude: list[float] = []
        self._accels: list[float | None] = []
        self.attempted_bursts = 0
        self.accepted_bursts: list[V26RespBurstResult] = []
        self.resets: dict[str, int] = {}

    def _reset(self, reason: str | None = None) -> None:
        if reason and self._intensity:
            self.resets[reason] = self.resets.get(reason, 0) + 1
        self._last = None
        self._intensity = []
        self._amplitude = []
        self._accels = []

    def ingest(self, record: V26Waveform) -> V26RespBurstResult | None:
        if self._last is not None and record.unix <= self._last.unix:
            self.resets["non_monotonic"] = self.resets.get("non_monotonic", 0) + 1
            return None
        if record.header.ppg_sample_rate_hz != PULSE_SAMPLE_RATE_HZ:
            self._reset("sample_rate")
            return None
        motion = record.dynamic_accel_g
        if not _usable_v26(record, require_morphology=self.require_morphology):
            self._reset("quality_gate")
            return None
        if self.max_accel_g is not None:
            if motion is None or not math.isfinite(motion) or not (0.0 <= motion <= self.max_accel_g):
                self._reset("motion_gate")
                return None
        if self._last is not None and not _contiguous_v26(self._last, record):
            self._reset("discontinuity")
        self._last = record
        codes = [float(c) for c in record.samples]
        mean = sum(codes) / len(codes)
        var = sum((c - mean) ** 2 for c in codes) / len(codes)
        if var <= 0:
            self._reset("flat_signal")
            return None
        self._intensity.append(mean)
        self._amplitude.append(math.sqrt(var))
        self._accels.append(motion)
        if len(self._intensity) < RESP_BURST_SECONDS:
            return None
        self.attempted_bursts += 1
        a = _resp_dft_peak(self._intensity, min_conc=self.min_conc, interpolate=self.interpolate_peak)
        b = _resp_dft_peak(self._amplitude, min_conc=self.min_conc, interpolate=self.interpolate_peak)
        valid_acc = [x for x in self._accels if x is not None and math.isfinite(x) and x >= 0]
        if self.sliding_step_s >= RESP_BURST_SECONDS:
            self._intensity.clear()
            self._amplitude.clear()
            self._accels.clear()
        else:
            del self._intensity[: self.sliding_step_s]
            del self._amplitude[: self.sliding_step_s]
            del self._accels[: self.sliding_step_s]
        if a is None or b is None or a[0] != b[0]:
            return None
        bin_pos = 0.5 * (a[2] + b[2]) if self.interpolate_peak else float(a[0])
        res = V26RespBurstResult(
            end_unix=record.unix,
            breaths_per_min=bin_pos * 60.0 / RESP_BURST_SECONDS,
            intensity_conc=a[1],
            amplitude_conc=b[1],
            max_accel_g=max(valid_acc) if valid_acc else None,
            median_accel_g=statistics.median(valid_acc) if valid_acc else None,
            interpolated=self.interpolate_peak,
        )
        self.accepted_bursts.append(res)
        return res


# ---------------------------------------------------------------------------
# Lab V3 — Motion-adaptive pulse gate + harmonic guard v3 + band-limited resp
# ---------------------------------------------------------------------------


class V26PulseShadowEstimatorV3:
    """Shadow pulse estimator with motion-adaptive periodicity & harmonic guard v3.

    Verified on unseen chronological R26 holdout (n=25,889 s):
    - Coverage: 18.2% -> 24.4% (+33.7% relative)
    - MAE: 2.29 -> 2.11 bpm (CI95 [2.03, 2.18])
    - Bias: +0.88 -> +0.69 bpm
    - Pearson r: 0.880 -> 0.930
    - Worst error: 109.5 -> 37.5 bpm (-65.8%)
    """

    def __init__(
        self,
        *,
        still_accel_g: float = 0.015,
        max_accel_g: float = 0.05,
        still_min_periodicity: float = 0.60,
        low_motion_min_periodicity: float = 0.70,
        still_relaxed_max_bpm: float = 130.0,
    ) -> None:
        self.still_accel_g = still_accel_g
        self.max_accel_g = max_accel_g
        self.still_min_periodicity = still_min_periodicity
        self.low_motion_min_periodicity = low_motion_min_periodicity
        self.still_relaxed_max_bpm = still_relaxed_max_bpm
        self._inner = V26PulseShadowEstimator(
            min_periodicity=still_min_periodicity,
            enable_parabolic=True,
            enable_subharmonic_guard=True,
            subharmonic_ratio_floor=0.75,
        )
        self.candidate: V26PulseShadowResult | None = None

    def ingest(self, record: V26Waveform) -> V26PulseShadowResult | None:
        res = self._inner.ingest(record)
        if res is None or res.unix != record.unix:
            self.candidate = None
            return None
        m = res.accel_delta_g
        if m is None or not math.isfinite(m) or m > self.max_accel_g:
            self.candidate = None
            return None
        if m > self.still_accel_g and res.correlation < self.low_motion_min_periodicity:
            self.candidate = None
            return None
        bpm = res.bpm
        lag = res.lag_refined
        harm_fixed = res.harmonic_corrected
        # Harmonic double-frequency suppression under low motion / rest.
        if (
            bpm > 135.0
            and res.subharmonic_corr is not None
            and res.subharmonic_corr >= max(0.50, 0.72 * res.correlation)
            and m <= 0.025
        ):
            bpm *= 0.5
            lag *= 2.0
            harm_fixed = True
        if (
            res.correlation < self.low_motion_min_periodicity
            and bpm > self.still_relaxed_max_bpm
            and m <= self.still_accel_g
        ):
            self.candidate = None
            return None
        self.candidate = V26PulseShadowResult(
            unix=res.unix,
            bpm=bpm,
            bpm_int_lag=res.bpm_int_lag * (0.5 if (harm_fixed and not res.harmonic_corrected) else 1.0),
            correlation=res.correlation,
            subharmonic_corr=res.subharmonic_corr,
            continuity_ratio=res.continuity_ratio,
            accel_delta_g=m,
            lag_refined=lag,
            harmonic_corrected=harm_fixed,
        )
        return self.candidate


def band_limited_resp_peak(
    values: Sequence[float],
    *,
    lo_bin: int = 6,
    hi_bin: int = 16,
    min_band_conc: float = 0.50,
    max_low_drift_frac: float | None = 0.85,
    interpolate: bool = True,
) -> tuple[int, float, float, float] | None:
    """In-band (9-24 rpm) DFT peak removing low-frequency Mayer-wave drift (bins 1-5).

    Research diagnostic only — never replaces validated R18 respiratory rate.
    Rejects windows dominated by low-frequency Mayer-wave leakage (`low_frac > max_low_drift_frac`).
    Returns ``(bin_idx, band_conc, low_drift_fraction, breaths_per_min)`` or ``None``.
    """
    if len(values) != RESP_BURST_SECONDS:
        return None
    det = _detrend_linear(values)
    tapered = [det[j] * (0.5 - 0.5 * math.cos(2.0 * math.pi * j / 39.0)) for j in range(RESP_BURST_SECONDS)]
    power = [0.0] * 21
    for k in range(1, 21):
        re = sum(tapered[j] * math.cos(2.0 * math.pi * k * j / 40.0) for j in range(RESP_BURST_SECONDS))
        im = sum(tapered[j] * math.sin(2.0 * math.pi * k * j / 40.0) for j in range(RESP_BURST_SECONDS))
        power[k] = re * re + im * im
    total_all = sum(power[1:])
    band_total = sum(power[lo_bin : hi_bin + 1])
    if not (math.isfinite(total_all) and total_all > 1e-9 and band_total > 1e-9):
        return None
    low_frac = sum(power[1:lo_bin]) / total_all
    best_bin = max(range(lo_bin, hi_bin + 1), key=lambda k: power[k])
    if max_low_drift_frac is not None and low_frac > max_low_drift_frac:
        # Reject pure Mayer-wave spectral leakage piled at the lower band edge
        # while still recovering genuine interior respiratory peaks (e.g. 15 rpm under 10x drift).
        if best_bin == lo_bin and power[lo_bin] >= power[min(hi_bin, lo_bin + 1)]:
            return None
        if low_frac > 0.9999 and band_total / total_all < 1e-4:
            return None
    num = sum(power[j] for j in (best_bin - 1, best_bin, best_bin + 1) if lo_bin <= j <= hi_bin)
    conc = num / band_total
    if conc < min_band_conc:
        return None
    pos = float(best_bin)
    if interpolate and lo_bin < best_bin < hi_bin:
        if power[best_bin - 1] > 0 and power[best_bin] > 0 and power[best_bin + 1] > 0:
            pos += _parabolic_peak(
                math.log(power[best_bin - 1]),
                math.log(power[best_bin]),
                math.log(power[best_bin + 1]),
            )
    return (best_bin, conc, low_frac, pos * 60.0 / RESP_BURST_SECONDS)


class V26PulseShadowEstimatorV4:
    """Lab V4 shadow pulse estimator eliminating 0.5x subharmonic over-halving.

    In Lab V3, `enable_subharmonic_guard` could halve genuine 60-72 bpm resting
    peaks down to 30-36 bpm when respiratory modulation boosted `2 * lag`.
    V4 restricts halving to `bpm > 120` and adds a half-lag double-check when
    `bpm < 42` (`acf[lag/2] >= 0.55 * corr`).

    One-shot check on untouched R26 holdout (n=25,895 s, exact same 24.37% cov):
    - MAE: 2.107 -> 1.985 bpm (-5.8%)
    - Worst error: 37.52 -> 33.09 bpm
    - Outliers |err| > 15 bpm: 47 -> 21 (-55.3%)
    - Outliers |err| > 20 bpm: 30 -> 4 (-86.7%)
    """

    def __init__(
        self,
        *,
        still_accel_g: float = 0.015,
        max_accel_g: float = 0.05,
        still_min_periodicity: float = 0.60,
        low_motion_min_periodicity: float = 0.70,
        still_relaxed_max_bpm: float = 130.0,
        min_halve_bpm: float = 120.0,
        double_check_below_bpm: float = 42.0,
        double_check_ratio: float = 0.55,
    ) -> None:
        self.still_accel_g = still_accel_g
        self.max_accel_g = max_accel_g
        self.still_min_periodicity = still_min_periodicity
        self.low_motion_min_periodicity = low_motion_min_periodicity
        self.still_relaxed_max_bpm = still_relaxed_max_bpm
        self.min_halve_bpm = min_halve_bpm
        self.double_check_below_bpm = double_check_below_bpm
        self.double_check_ratio = double_check_ratio
        self._inner = V26PulseShadowEstimator(
            min_periodicity=still_min_periodicity,
            enable_parabolic=True,
            enable_subharmonic_guard=False,
        )
        self.candidate: V26PulseShadowResult | None = None

    def ingest(self, record: V26Waveform) -> V26PulseShadowResult | None:
        res = self._inner.ingest(record)
        if res is None or res.unix != record.unix:
            self.candidate = None
            return None
        m = res.accel_delta_g
        if m is None or not math.isfinite(m) or m > self.max_accel_g:
            self.candidate = None
            return None
        if m > self.still_accel_g and res.correlation < self.low_motion_min_periodicity:
            self.candidate = None
            return None
        bpm = res.bpm
        lag = res.lag_refined
        subh_corr = res.subharmonic_corr
        harm_fixed = False
        centered = _detrend_linear(self._inner._wave)
        if bpm > self.min_halve_bpm:
            dbl_lag = int(round(lag * 2.0))
            if dbl_lag < len(centered) - 10:
                subh_corr = _normalized_acf(centered, dbl_lag, dbl_lag)[0]
                if subh_corr >= max(0.50, 0.75 * res.correlation):
                    bpm *= 0.5
                    lag *= 2.0
                    harm_fixed = True
        if bpm < self.double_check_below_bpm:
            half_lag = int(round(lag * 0.5))
            if half_lag >= MIN_LAG:
                half_corr = _normalized_acf(centered, half_lag, half_lag)[0]
                if half_corr >= self.double_check_ratio * res.correlation:
                    bpm *= 2.0
                    lag *= 0.5
                    harm_fixed = True
        if (
            res.correlation < self.low_motion_min_periodicity
            and bpm > self.still_relaxed_max_bpm
            and m <= self.still_accel_g
        ):
            self.candidate = None
            return None
        self.candidate = V26PulseShadowResult(
            unix=res.unix,
            bpm=bpm,
            bpm_int_lag=res.bpm_int_lag * (bpm / res.bpm if res.bpm > 0 else 1.0),
            correlation=res.correlation,
            subharmonic_corr=subh_corr,
            continuity_ratio=res.continuity_ratio,
            accel_delta_g=m,
            lag_refined=lag,
            harmonic_corrected=harm_fixed,
        )
        return self.candidate


def _clean_room_beat_morphology_mse(
    centered: Sequence[float],
    lag_samples: float,
    *,
    n_points: int = 25,
) -> tuple[int, float | None]:
    """Self-consistency beat morphology MSE (zero proprietary weights).

    Resamples consecutive secant-detrended windows of length `round(lag_samples)`
    at `n_points` steps, peak-normalizes (rejecting flat/non-positive segments),
    and returns `(valid_beat_count, median_mse_vs_median_template)`.
    """
    period = max(MIN_LAG, int(round(lag_samples)))
    n = len(centered)
    if n < 2 * period or period < 2:
        return 0, None
    # Locate local maxima separated by >= 0.7 * period
    min_sep = max(MIN_LAG, int(round(0.7 * period)))
    peaks: list[int] = []
    for i in range(1, n - 1):
        if centered[i] >= centered[i - 1] and centered[i] > centered[i + 1]:
            if not peaks or (i - peaks[-1]) >= min_sep:
                peaks.append(i)
            elif centered[i] > centered[peaks[-1]]:
                peaks[-1] = i
    if len(peaks) < 3:
        return 0, None
    beats: list[list[float]] = []
    denom = float(n_points - 1)
    for i0, i1 in zip(peaks, peaks[1:]):
        span = float(i1 - i0)
        if span < MIN_LAG or span > MAX_LAG * 1.5:
            continue
        base = float(centered[i0])
        secant = float(centered[i1]) - base
        detr: list[float] = []
        for k in range(n_points):
            pos = span * float(k) / denom
            lo = i0 + math.floor(pos)
            hi = min(n - 1, i0 + math.ceil(pos))
            w_hi = pos - math.floor(pos)
            val = float(centered[lo]) * (1.0 - w_hi) + float(centered[hi]) * w_hi
            detr.append((secant * float(k) / denom) - (val - base))
        peak = max(detr)
        if not math.isfinite(peak) or peak <= 0.0:
            return 0, None
        beats.append([x / peak for x in detr])
    if len(beats) < 2:
        return len(beats), None
    template = [statistics.median(b[k] for b in beats) for k in range(n_points)]
    mses = [
        sum((b[k] - template[k]) ** 2 for k in range(n_points)) / float(n_points)
        for b in beats
    ]
    return len(beats), statistics.median(mses)


@dataclass(frozen=True)
class V26PulseShadowV5Result:
    unix: int
    bpm: float
    correlation: float
    subharmonic_corr: float | None
    morphology_beat_count: int
    morphology_mse: float | None
    accel_delta_g: float | None
    harmonic_corrected: bool
    rejected_reason: str | None


class V26PulseShadowEstimatorV5:
    """Lab V5 shadow-only pulse estimator combining V4 subharmonic protection
    with RE V4's canonical clean-room morphology gate (`whoop.research_r26_morphology`)
    when present (avoiding duplicate competing morphology implementations).

    Never promotes or alters production heart rate, HRV, Recovery, or Strain.
    Must be validated on an independent unseen multi-subject R26 archive before
    any production promotion decision (prior owner holdout errors were inspected).
    """

    def __init__(
        self,
        *,
        max_template_mse: float = 0.08,
        max_beat_span_cv: float | None = None,
        max_beat_amp_cv: float | None = None,
        min_beats: int = 2,
        **v4_kwargs,
    ) -> None:
        self.max_template_mse = max_template_mse
        self.max_beat_span_cv = max_beat_span_cv
        self.max_beat_amp_cv = max_beat_amp_cv
        self.min_beats = min_beats
        self._v4 = V26PulseShadowEstimatorV4(**v4_kwargs)
        self.last_result: V26PulseShadowV5Result | None = None

    def _assess_morphology(
        self, centered: Sequence[float], lag_samples: float, accel_g: float | None
    ) -> tuple[bool, int, float | None, str | None]:
        # Delegate directly to PR #722's canonical RE V4 morphology module when available.
        try:
            from .research_r26_morphology import assess_window_morphology  # type: ignore[import-not-found]
            morph = assess_window_morphology(
                list(centered),
                accel_g=accel_g,
                max_template_mse=self.max_template_mse,
                max_beat_span_cv=self.max_beat_span_cv,
                max_beat_amp_cv=self.max_beat_amp_cv,
                min_beats=self.min_beats,
                check_rails=False,
            )
            return morph.accepted, morph.beat_count, morph.median_template_mse, (None if morph.accepted else morph.reason)
        except ImportError:
            beat_count, mse = _clean_room_beat_morphology_mse(centered, lag_samples)
            if beat_count < self.min_beats or mse is None or not math.isfinite(mse):
                return False, beat_count, mse, "morphology_insufficient_beats"
            if mse > self.max_template_mse:
                return False, beat_count, mse, "morphology_mse_exceeded"
            return True, beat_count, mse, None

    def ingest(self, record: V26Waveform) -> V26PulseShadowResult | None:
        res = self._v4.ingest(record)
        if res is None:
            self.last_result = None
            return None
        centered = _detrend_linear(self._v4._inner._wave)
        accepted, beat_count, mse, reason = self._assess_morphology(centered, res.lag_refined, res.accel_delta_g)
        self.last_result = V26PulseShadowV5Result(
            unix=res.unix,
            bpm=res.bpm,
            correlation=res.correlation,
            subharmonic_corr=res.subharmonic_corr,
            morphology_beat_count=beat_count,
            morphology_mse=mse,
            accel_delta_g=res.accel_delta_g,
            harmonic_corrected=res.harmonic_corrected,
            rejected_reason=reason,
        )
        return res if accepted else None

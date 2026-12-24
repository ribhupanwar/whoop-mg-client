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

"""Continuous automatic workout detection & multi-sport classification.

Uses verified R21 100 Hz primary + R22 Tag-6 25 Hz fallback + R18 telemetry:
- R21 accel RMS & gyro RMS
- R22 Tag-6 dynamic peak jerk & X/Y/Z axis zero-crossings
- R18 0x000b2574 5s orientation shifts & stationary flatness
- Provenance-isolated EDMP / SW-MLP step rate (never bridges inner[56]&0x10 switches)
- EDMP activity_class & inner[97] PPG motion-harmonic consistency (not rep count)
- Hysteresis start/pause/resume/transition/end FSM with unknown-activity rejection
"""

from __future__ import annotations

import bisect
from dataclasses import dataclass, replace
from enum import Enum
import math
import statistics
from typing import Iterable, Sequence

from whoop.firmware_telemetry import evaluate_orientation_and_stillness
from whoop.records import V18Sample, V22Tag6WireFields


class SportKind(str, Enum):
    WALKING = "walking"
    RUNNING = "running"
    CYCLING = "cycling"
    INDOOR_CYCLING = "indoor_cycling"
    OUTDOOR_CYCLING = "outdoor_cycling"
    ELLIPTICAL = "elliptical"
    ROWING = "rowing"
    STRENGTH_TRAINING = "strength_training"
    MIXED_HIIT = "mixed_hiit"
    STATIONARY_REST = "stationary_rest"
    UNKNOWN = "unknown"

    @property
    def is_cycling(self) -> bool:
        return self in (SportKind.CYCLING, SportKind.INDOOR_CYCLING, SportKind.OUTDOOR_CYCLING)


class MotionSourceProvenance(str, Enum):
    R21_PRIMARY = "r21_primary_100hz"
    R22_TAG6_FALLBACK = "r22_tag6_25hz_fallback"
    V18_ONLY = "v18_only"


@dataclass(frozen=True)
class R21SecondSummary:
    unix: int
    accel_rms_g: float
    gyro_rms_dps: float


@dataclass(frozen=True)
class ContinuousWorkoutSession:
    start_unix: int
    end_unix: int
    sport: SportKind
    confidence: float
    provenance: MotionSourceProvenance
    mean_hr_bpm: float | None
    mean_dyn_accel_g: float
    step_delta: int
    paused_seconds: int
    orientation_changes: int
    spectral_consistency_cpm: float | None
    confirmed_unix: int | None = None
    detection_latency_s: int = 0


def _provenance_step_delta(samples: Sequence[V18Sample]) -> int:
    """Sum positive step increments without bridging provenance switches or transient counter wraps."""
    total_steps = 0
    prev_step: int | None = None
    prev_prov: str | None = None
    prev_unix: int | None = None
    for s in samples:
        prov = s.step_source_provenance
        cur = s.step_motion_counter
        if prev_prov is not None and prov != prev_prov:
            prev_step = cur
            prev_prov = prov
            prev_unix = s.unix
            continue
        if cur is not None and cur >= 0:
            if prev_step is not None:
                dt = max(1, s.unix - prev_unix) if prev_unix is not None else 1
                max_step_inc = 6 * dt
                if cur >= prev_step:
                    delta = cur - prev_step
                    if delta <= max_step_inc:
                        total_steps += delta
                elif cur <= max_step_inc:
                    total_steps += cur
            prev_step = cur
            prev_unix = s.unix
        prev_prov = prov
    return total_steps


def _provenance_step_rate_spm(samples: Sequence[V18Sample]) -> float:
    """Compute step rate (spm) without bridging inner[56]&0x10 provenance switches."""
    total_steps = 0
    total_secs = 0
    prev_step: int | None = None
    prev_prov: str | None = None
    for s in samples:
        prov = s.step_source_provenance
        cur = s.step_motion_counter
        if prev_prov is not None and prov != prev_prov:
            prev_step = cur
            prev_prov = prov
            continue
        if cur is not None and cur >= 0:
            if prev_step is not None:
                total_steps += (cur - prev_step) if cur >= prev_step else cur
                total_secs += 1
            prev_step = cur
        prev_prov = prov
    return (total_steps / max(1, total_secs)) * 60.0 if total_secs > 0 else 0.0


def _elliptical_signature_score(
    dynamic_accel: Sequence[float],
    orientation_changes: int,
    spectral_cpm: float | None,
    burst_ratio: float,
    r21_rows: Sequence[R21SecondSummary] | None = None,
) -> float:
    """Enhanced elliptical signature using R21 IMU when available.
    Single-wrist bilateral symmetry is a proxy; true bilateral requires both wrists.
    """
    score = 0.15 if spectral_cpm is not None and 60.0 <= spectral_cpm <= 180.0 else 0.0
    if len(dynamic_accel) >= 2 and orientation_changes <= 1 and statistics.pvariance(dynamic_accel) < 0.005:
        score += 0.10
    if burst_ratio >= 0.08:
        score -= 0.20

    # R21 IMU enhanced signatures (when available with detailed per-axis data)
    if r21_rows and len(r21_rows) >= 10:
        # Check if detailed per-axis data is available (V21SecondSummary from PhysiologicalFeatureProvider)
        has_detailed = all(hasattr(r, 'accel_x_g') and hasattr(r, 'accel_y_g') and hasattr(r, 'accel_z_g') for r in r21_rows[:5])
        
        if has_detailed:
            # Bilateral symmetry proxy: ratio of vertical/horizontal acceleration variance
            # Elliptical has more balanced vertical/horizontal motion
            accel_z = [r.accel_z_g for r in r21_rows if r.accel_z_g is not None]
            accel_xy = []
            for r in r21_rows:
                if r.accel_x_g is not None and r.accel_y_g is not None:
                    accel_xy.append(math.sqrt(r.accel_x_g ** 2 + r.accel_y_g ** 2))
            if accel_z and accel_xy:
                var_z = statistics.pvariance(accel_z) if len(accel_z) >= 2 else 0.0
                var_xy = statistics.pvariance(accel_xy) if len(accel_xy) >= 2 else 0.0
                if var_z > 0 and var_xy > 0:
                    # Elliptical: vertical and horizontal variance more balanced
                    symmetry = 1.0 - abs(var_z - var_xy) / max(var_z, var_xy)
                    if symmetry >= 0.5:
                        score += 0.15
            # Fixed hand trajectory: low gyro variance + consistent orientation
            gyro_vals = [r.gyro_rms_dps for r in r21_rows if r.gyro_rms_dps is not None]
            if len(gyro_vals) >= 5:
                gyro_var = statistics.pvariance(gyro_vals)
                if gyro_var < 50.0:  # low gyro variance = fixed handlebars
                    score += 0.10
            # Vertical oscillation constraint: spectral peak in 1-3 Hz band
            if spectral_cpm is not None and 60.0 <= spectral_cpm <= 180.0:
                score += 0.10
        else:
            # Fallback: use RMS gyro variance as proxy for fixed handlebars
            gyro_vals = [r.gyro_rms_dps for r in r21_rows if r.gyro_rms_dps is not None]
            if len(gyro_vals) >= 5:
                gyro_var = statistics.pvariance(gyro_vals)
                if gyro_var < 100.0:  # low gyro RMS variance = fixed handlebars
                    score += 0.05
            if spectral_cpm is not None and 60.0 <= spectral_cpm <= 180.0:
                score += 0.05

    return max(0.0, score)


def _rowing_signature_score(
    r21_rows: Sequence[R21SecondSummary] | None,
    spectral_cpm: float | None,
    zc_x: float,
    zc_z: float,
) -> float:
    """Enhanced rowing signature with drive/recovery asymmetry and elliptical margin.
    Rowing has distinct drive (high accel) / recovery (low accel) phases.
    """
    score = 0.0
    if not r21_rows or len(r21_rows) < 20:
        # Fallback to V22 tag6 zero-crossings when R21 not available
        if spectral_cpm is not None and 18.0 <= spectral_cpm <= 46.0:
            score += 0.15
        if zc_x > zc_z:
            score += 0.10
        return score

    # Estimate stroke rate from accel zero-crossings (drive phase = high accel, recovery = low accel)
    accel_series = [r.accel_rms_g for r in r21_rows if r.accel_rms_g is not None]
    if len(accel_series) < 20:
        return score

    # Zero-crossing rate on detrended accel gives stroke frequency
    mean_a = statistics.fmean(accel_series)
    detrended = [a - mean_a for a in accel_series]
    zc = sum(1 for i in range(1, len(detrended)) if detrended[i-1] * detrended[i] <= 0)
    # Scale to strokes per minute (2 zero-crossings per stroke)
    stroke_rate_cpm = (zc / 2.0) * (60.0 / len(accel_series)) * (30.0 / max(1, len(accel_series) / 30.0))
    if 18.0 <= stroke_rate_cpm <= 40.0:
        score += 0.30

    # Drive/recovery asymmetry: drive has higher accel than recovery
    pos_peaks = [a for a in detrended if a > 0.5 * max(detrended)] if detrended else []
    neg_peaks = [a for a in detrended if a < 0.5 * min(detrended)] if detrended else []
    if pos_peaks and neg_peaks:
        drive_recovery_ratio = statistics.fmean(pos_peaks) / max(1e-6, abs(statistics.fmean(neg_peaks)))
        if 1.5 <= drive_recovery_ratio <= 5.0:  # drive > recovery
            score += 0.25

    # Check if detailed per-axis data is available
    has_detailed = all(hasattr(r, 'accel_x_g') and hasattr(r, 'accel_y_g') and hasattr(r, 'accel_z_g') for r in r21_rows[:5])
    
    if has_detailed:
        # Elliptical margin: penalize if bilateral symmetry high (elliptical-like)
        # Rowing is unilateral/asymmetric; elliptical is bilateral/symmetric
        accel_z = [r.accel_z_g for r in r21_rows if r.accel_z_g is not None]
        accel_xy = []
        for r in r21_rows:
            if r.accel_x_g is not None and r.accel_y_g is not None:
                accel_xy.append(math.sqrt(r.accel_x_g ** 2 + r.accel_y_g ** 2))
        if accel_z and accel_xy:
            var_z = statistics.pvariance(accel_z) if len(accel_z) >= 2 else 0.0
            var_xy = statistics.pvariance(accel_xy) if len(accel_xy) >= 2 else 0.0
            if var_z > 0 and var_xy > 0:
                symmetry = 1.0 - abs(var_z - var_xy) / max(var_z, var_xy)
                if symmetry >= 0.6:  # too symmetric = elliptical-like
                    score -= 0.20

    return max(0.0, score)


def _score_window(
    window_v18: Sequence[V18Sample],
    r21_by_unix: dict[int, R21SecondSummary],
    tag6_by_unix: dict[int, V22Tag6WireFields],
    resting_hr: float,
) -> tuple[SportKind, float, MotionSourceProvenance, float, float, int, float | None]:
    if not window_v18 or sum(1 for s in window_v18 if s.wearing) < max(1, len(window_v18) // 2):
        return SportKind.UNKNOWN, 0.0, MotionSourceProvenance.V18_ONLY, 0.0, 0.0, 0, None

    r21_rows = [r21_by_unix[s.unix] for s in window_v18 if s.unix in r21_by_unix]
    tag6_rows = [tag6_by_unix[s.unix] for s in window_v18 if s.unix in tag6_by_unix]
    if r21_rows:
        prov = MotionSourceProvenance.R21_PRIMARY
        mean_accel = statistics.fmean(r.accel_rms_g for r in r21_rows)
        mean_gyro = statistics.fmean(r.gyro_rms_dps for r in r21_rows)
    elif tag6_rows:
        prov = MotionSourceProvenance.R22_TAG6_FALLBACK
        jerks = [j for r in tag6_rows if (j := r.dynamic_accel_peak_jerk_g) is not None]
        mean_accel = statistics.fmean(jerks) if jerks else 0.0
        mean_gyro = 0.0
    else:
        prov = MotionSourceProvenance.V18_ONLY
        acc = [s.dynamic_accel_g for s in window_v18 if s.dynamic_accel_g is not None and math.isfinite(s.dynamic_accel_g)]
        mean_accel = statistics.fmean(acc) if acc else 0.0
        mean_gyro = 0.0

    hrs = [float(s.heart_rate) for s in window_v18 if 35 <= s.heart_rate <= 220]
    mean_hr = statistics.fmean(hrs) if hrs else resting_hr
    hr_lift = mean_hr - resting_hr

    orient = evaluate_orientation_and_stillness(list(window_v18))
    flat_frac = orient.stationary_flat_fraction or 0.0
    orient_changes = orient.orientation_change_5s_count

    step_spm = _provenance_step_rate_spm(window_v18)
    walk_frac = sum(1 for s in window_v18 if s.activity_class == 1) / len(window_v18)
    run_frac = sum(1 for s in window_v18 if s.activity_class == 2) / len(window_v18)
    zc_means = [r.axis_zero_crossings for r in tag6_rows]
    zc_x = statistics.fmean(z[0] for z in zc_means) if zc_means else 0.0
    zc_z = statistics.fmean(z[2] for z in zc_means) if zc_means else 0.0

    dyn_vals = [s.dynamic_accel_g for s in window_v18 if s.dynamic_accel_g is not None and math.isfinite(s.dynamic_accel_g)]
    p90_dyn = sorted(dyn_vals)[min(len(dyn_vals) - 1, int(0.90 * len(dyn_vals)))] if dyn_vals else mean_accel
    med_dyn = statistics.median(dyn_vals) if dyn_vals else mean_accel
    burst_ratio = (p90_dyn - med_dyn) if dyn_vals else 0.0

    cpms = [s.spectral_peak_cpm for s in window_v18 if s.spectral_peak_cpm is not None and s.spectral_peak_cpm > 0]
    spectral_cpm = statistics.median(cpms) if cpms else None

    # Optical saturation / severe motion contamination check prevents overconfident sport guessing on bad data
    sat_frac = sum(1 for s in window_v18 if s.optical_saturated is True) / len(window_v18)
    if sat_frac > 0.70 and mean_accel < 0.08:
        return SportKind.UNKNOWN, 0.25, prov, mean_hr, mean_accel, orient_changes, spectral_cpm

    # Stationary rest & sleep protection (very low acceleration + negligible steps is rest even during HR recovery)
    if mean_accel < 0.03 and step_spm < 12.0:
        return SportKind.STATIONARY_REST, 0.90, prov, mean_hr, mean_accel, orient_changes, spectral_cpm

    if flat_frac >= 0.70 and mean_accel < 0.05 and step_spm < 12.0 and hr_lift < 20.0:
        return SportKind.STATIONARY_REST, 0.92, prov, mean_hr, mean_accel, orient_changes, spectral_cpm

    if (mean_accel < 0.05 and step_spm < 20.0 and mean_gyro < 18.0 and (hr_lift < 26.0 or mean_hr < 95.0)) or (
        step_spm < 12.0 and orient_changes == 0 and hr_lift < 14.0 and mean_accel < 0.09
    ):
        return SportKind.STATIONARY_REST, 0.85, prov, mean_hr, mean_accel, orient_changes, spectral_cpm

    # Ambiguous uncalibrated artifact check
    if hr_lift < 10.0 and burst_ratio > 0.35 and orient_changes == 0 and step_spm < 5.0 and mean_gyro < 10.0:
        return SportKind.UNKNOWN, 0.30, prov, mean_hr, mean_accel, orient_changes, spectral_cpm

    # Enhanced unknown rejection: reject windows with conflicting sport signatures
    # Compute signature consistency score
    sig_conflicts = 0
    if run_frac >= 0.2 and walk_frac >= 0.2:
        sig_conflicts += 1
    if mean_gyro >= 30.0 and step_spm >= 80.0:  # high gyro + high steps = ambiguous
        sig_conflicts += 1
    if burst_ratio >= 0.15 and step_spm < 15.0 and mean_gyro < 10.0:  # bursty but no gyro/steps
        sig_conflicts += 1
    if spectral_cpm is not None:
        if spectral_cpm < 30.0 and step_spm >= 100.0:  # low spectral but high steps
            sig_conflicts += 1
        if spectral_cpm > 120.0 and mean_gyro < 15.0 and step_spm < 20.0:  # high spectral but no motion
            sig_conflicts += 1

    if sig_conflicts >= 2 and hr_lift < 15.0:
        return SportKind.UNKNOWN, 0.25, prov, mean_hr, mean_accel, orient_changes, spectral_cpm

    # Reject low-information windows (insufficient sensor diversity)
    has_imu = prov != MotionSourceProvenance.V18_ONLY
    if not has_imu and hr_lift < 20.0 and step_spm < 30.0 and mean_accel < 0.08:
        return SportKind.UNKNOWN, 0.20, prov, mean_hr, mean_accel, orient_changes, spectral_cpm

    scores: dict[SportKind, float] = {k: 0.0 for k in SportKind}

    # Walking (requires real HR lift or corroborated gait+steps)
    if 65.0 <= step_spm <= 136.0 and (hr_lift >= 12.0 or walk_frac >= 0.35):
        scores[SportKind.WALKING] += 0.48
    if walk_frac >= 0.35 and hr_lift >= 10.0:
        scores[SportKind.WALKING] += 0.38
    if 0.05 <= mean_accel <= 0.23 and run_frac < 0.15 and step_spm >= 50.0:
        scores[SportKind.WALKING] += 0.20

    # Running
    if run_frac >= 0.25:
        scores[SportKind.RUNNING] += 0.45
    if step_spm >= 142.0:
        scores[SportKind.RUNNING] += 0.42
    if mean_accel >= 0.26 and step_spm >= 120.0:
        scores[SportKind.RUNNING] += 0.24

    # Cycling: steady HR elevation + steady handlebars; split Indoor vs Outdoor by road roughness/yaw
    # Enhanced with elliptical discrimination: cycling is unilateral, elliptical is bilateral
    bike_score = 0.0
    if hr_lift >= 20.0 and step_spm < 18.0 and burst_ratio < 0.08:
        bike_score += 0.40
    if 0.04 <= mean_accel <= 0.15 and burst_ratio < 0.08 and orient_changes <= 1 and step_spm < 25.0 and walk_frac < 0.30:
        bike_score += 0.34
    if (10.0 <= mean_gyro <= 42.0 and step_spm < 25.0 and walk_frac < 0.30) or (
        spectral_cpm is not None and 60.0 <= spectral_cpm <= 105.0 and step_spm < 18.0 and burst_ratio < 0.08
    ):
        bike_score += 0.26

    # Cycling vs Elliptical discrimination using R21 IMU when available
    # Cycling: unilateral (one-sided) pedaling, elliptical: bilateral (both sides)
    if r21_rows and len(r21_rows) >= 10:
        # Check if detailed per-axis data is available
        has_detailed = all(hasattr(r, 'accel_x_g') and hasattr(r, 'accel_y_g') and hasattr(r, 'accel_z_g') for r in r21_rows[:5])
        
        if has_detailed:
            accel_z = [r.accel_z_g for r in r21_rows if r.accel_z_g is not None]
            accel_xy = []
            for r in r21_rows:
                if r.accel_x_g is not None and r.accel_y_g is not None:
                    accel_xy.append(math.sqrt(r.accel_x_g ** 2 + r.accel_y_g ** 2))
            if accel_z and accel_xy:
                var_z = statistics.pvariance(accel_z) if len(accel_z) >= 2 else 0.0
                var_xy = statistics.pvariance(accel_xy) if len(accel_xy) >= 2 else 0.0
                if var_z > 0 and var_xy > 0:
                    symmetry = 1.0 - abs(var_z - var_xy) / max(var_z, var_xy)
                    if symmetry < 0.5:  # unilateral = cycling-like
                        bike_score += 0.15
                    elif symmetry >= 0.6:  # too symmetric = elliptical-like, penalize cycling
                        bike_score -= 0.15
        else:
            # Fallback: use RMS gyro variance as proxy for pedaling smoothness
            gyro_vals = [r.gyro_rms_dps for r in r21_rows if r.gyro_rms_dps is not None]
            if len(gyro_vals) >= 5:
                gyro_var = statistics.pvariance(gyro_vals)
                # Cycling has smoother, more consistent gyro than elliptical
                if gyro_var < 50.0:
                    bike_score += 0.10

    is_outdoor_bike = orient_changes >= 1 or burst_ratio >= 0.025 or mean_gyro >= 28.0
    scores[SportKind.OUTDOOR_CYCLING if is_outdoor_bike else SportKind.INDOOR_CYCLING] = bike_score

    # Elliptical: smooth bilateral swing without high impact jerk, elevated gyro (or accel+cadence smoothness when gyro absent)
    # Use only observed spectral and scalar motion evidence.
    elliptical_base = 0.0
    if 28.0 <= mean_gyro <= 95.0 and 0.09 <= mean_accel <= 0.26 and burst_ratio < 0.10:
        elliptical_base += 0.44
    elif mean_gyro == 0.0 and 0.09 <= mean_accel <= 0.26 and burst_ratio < 0.10 and 85.0 <= step_spm <= 145.0 and walk_frac < 0.40 and run_frac < 0.10:
        elliptical_base += 0.24
    if 85.0 <= step_spm <= 145.0 and run_frac < 0.10 and walk_frac < 0.40:
        elliptical_base += 0.36
    if spectral_cpm is not None and 95.0 <= spectral_cpm <= 150.0 and run_frac < 0.10:
        elliptical_base += 0.18

    scores[SportKind.ELLIPTICAL] += elliptical_base + _elliptical_signature_score(
        dyn_vals, orient_changes, spectral_cpm, burst_ratio, r21_rows,
    )

    # Rowing: rhythmic low-frequency stroke (~18..40 spm -> continuous cyclic gyro, or zc/spectral stroke when gyro absent)
    # Enhanced with drive/recovery duty cycle estimation from R21 IMU
    rowing_base = 0.0
    if step_spm < 12.0 and mean_gyro >= 42.0 and 0.09 <= mean_accel <= 0.32 and burst_ratio < 0.08:
        rowing_base += 0.48
    elif mean_gyro == 0.0 and step_spm < 12.0 and 0.09 <= mean_accel <= 0.32 and burst_ratio < 0.08 and orient_changes <= 2 and (zc_x > zc_z or (spectral_cpm is not None and 18.0 <= spectral_cpm <= 46.0)):
        rowing_base += 0.36
    if orient_changes <= 2 and burst_ratio < 0.08 and (zc_x > zc_z or (spectral_cpm is not None and 18.0 <= spectral_cpm <= 46.0)):
        rowing_base += 0.38
    if hr_lift >= 18.0 and step_spm < 12.0 and burst_ratio < 0.08:
        rowing_base += 0.16

    # Rowing-specific: enhanced signature with drive/recovery and elliptical margin
    rowing_sig = _rowing_signature_score(r21_rows, spectral_cpm, zc_x, zc_z)

    scores[SportKind.ROWING] += rowing_base + rowing_sig

    # Strength training / vigorous mixed other movement: intermittent bursts, orient shifts, or sustained vigorous accel/HR
    # Enhanced with IMU-only strength onset: impulsive crest-factor + sparse chaotic bursts + gravity posture stability
    non_smooth = orient_changes >= 1 or burst_ratio >= 0.06
    strength_base = 0.0
    if (step_spm < 42.0 and (
        (mean_accel >= 0.11 and (hr_lift >= 8.0 or orient_changes >= 2 or burst_ratio >= 0.08))
        or (mean_accel >= 0.062 and hr_lift >= 11.0 and (non_smooth or p90_dyn >= 0.075))
        or (mean_gyro >= 18.0 and (orient_changes >= 2 or burst_ratio >= 0.08))
    )) or (step_spm < 68.0 and walk_frac < 0.45 and mean_accel >= 0.14 and non_smooth and hr_lift >= 7.0):
        strength_base += 0.56
    if mean_gyro >= 18.0 and step_spm < 35.0 and walk_frac < 0.25 and (orient_changes >= 1 or burst_ratio >= 0.08):
        strength_base += 0.28
    if p90_dyn >= 0.070 and hr_lift >= 10.0 and step_spm < 68.0 and walk_frac < 0.45:
        strength_base += 0.22
    if mean_accel >= 0.062 and hr_lift >= 22.0 and step_spm < 65.0 and walk_frac < 0.35 and non_smooth:
        strength_base += 0.24

    # Strength-specific IMU onset signatures (works even without HR elevation)
    strength_sig = 0.0
    if r21_rows:
        # Crest factor: impulsive bursts have high peak/RMS ratio
        accel_series = [r.accel_rms_g for r in r21_rows]
        if len(accel_series) >= 10:
            rms = math.sqrt(statistics.fmean(a * a for a in accel_series))
            peak = max(accel_series)
            crest = peak / max(1e-6, rms)
            if crest >= 2.5:  # impulsive
                strength_sig += 0.20
            # Sparse chaotic bursts: high kurtosis (heavy tails)
            mean_a = statistics.fmean(accel_series)
            centered = [a - mean_a for a in accel_series]
            m4 = statistics.fmean(c ** 4 for c in centered)
            m2 = statistics.fmean(c ** 2 for c in centered)
            kurt = m4 / max(1e-12, m2 * m2) - 3.0
            if kurt >= 1.5:  # leptokurtic = sparse bursts
                strength_sig += 0.15
            # Gravity posture stability: low orientation variance during bursts
            if orient_changes <= 2 and mean_accel >= 0.08:
                strength_sig += 0.10

    scores[SportKind.STRENGTH_TRAINING] += strength_base + strength_sig

    # High-intensity mixed conditioning / HIIT (only activates at >=140 bpm + >=35 bpm HR lift to preserve strength margin)
    if hr_lift >= 35.0 and mean_hr >= 140.0 and mean_accel >= 0.18 and burst_ratio >= 0.08 and orient_changes >= 2 and run_frac < 0.20:
        scores[SportKind.MIXED_HIIT] += 0.68
        if mean_gyro >= 35.0:
            scores[SportKind.MIXED_HIIT] += 0.20

    ranked = sorted(scores.items(), key=lambda kv: kv[1], reverse=True)
    top_kind, top_score = ranked[0]
    second_score = ranked[1][1]
    margin = top_score - second_score
    if top_score < 0.55 or margin < 0.08:
        return SportKind.UNKNOWN, min(0.49, top_score), prov, mean_hr, mean_accel, orient_changes, spectral_cpm
    return top_kind, min(0.99, top_score), prov, mean_hr, mean_accel, orient_changes, spectral_cpm


def _rolling_baselines(ordered: list[V18Sample]) -> list[float | None]:
    """Trailing 3-15 min median HR so daytime desk ambient HR does not alias workout lift."""
    out: list[float | None] = []
    lo = hi = 0
    for i, s in enumerate(ordered):
        while lo < i and ordered[lo].unix < s.unix - 900:
            lo += 1
        while hi < i and ordered[hi].unix <= s.unix - 180:
            hi += 1
        hrs = [float(x.heart_rate) for x in ordered[lo:hi] if 35 <= x.heart_rate <= 220]
        out.append(statistics.median(hrs) if len(hrs) >= 30 else None)
    return out


def detect_continuous_workouts(
    samples: Iterable[V18Sample],
    r21_summaries: Iterable[R21SecondSummary] = (),
    r22_tag6_by_unix: dict[int, V22Tag6WireFields] | None = None,
    *,
    resting_hr: float = 62.0,
    min_duration_s: int = 120,
    max_pause_s: int = 90,
) -> list[ContinuousWorkoutSession]:
    """Stateful continuous workout onset, pause/resume, transition, and end detector."""
    by_unix: dict[int, V18Sample] = {}
    for s in samples:
        prev = by_unix.get(s.unix)
        if prev is None or s.header.record_index >= prev.header.record_index:
            by_unix[s.unix] = s
    ordered = [by_unix[u] for u in sorted(by_unix)]
    if len(ordered) < min_duration_s:
        return []

    r21_map = {r.unix: r for r in r21_summaries}
    tag6_map = r22_tag6_by_unix or {}
    pos_map = {s.unix: i_s for i_s, s in enumerate(ordered)}

    step_s = 15
    win_s = 30
    confirm_s = min(75, min_duration_s)
    windows = []
    idx = 0
    lo_b = hi_b = 0
    latched_base: float | None = None
    last_ev_u: int | None = None
    seg_floor_idx = 0
    seg_id = 0
    while idx < len(ordered):
        start_u = ordered[idx].unix
        while lo_b < idx and ordered[lo_b].unix < start_u - 900:
            lo_b += 1
        while hi_b < idx and ordered[hi_b].unix <= start_u - 180:
            hi_b += 1
        w = []
        for s in ordered[idx : idx + win_s]:
            if s.unix - start_u >= win_s:
                break
            if w and (s.unix - w[-1].unix - 1) > max_pause_s:
                break
            w.append(s)
        if len(w) >= 20:
            hrs_b = [float(x.heart_rate) for x in ordered[lo_b:hi_b] if 35 <= x.heart_rate <= 220]
            rb = statistics.median(hrs_b) if len(hrs_b) >= 30 else None
            eff_base = max(resting_hr, min(86.0, rb)) if rb is not None else resting_hr
            if last_ev_u is not None and start_u - last_ev_u > 120:
                latched_base = None
            use_base = latched_base if latched_base is not None else eff_base
            kind, conf, prov, mhr, macc, ocnt, scpm = _score_window(w, r21_map, tag6_map, use_base)
            if kind not in (SportKind.STATIONARY_REST, SportKind.UNKNOWN):
                if latched_base is None:
                    latched_base = eff_base
                last_ev_u = w[-1].unix
            steps = 0
            if len(w) >= 2:
                s0 = w[0].step_motion_counter
                s1 = w[-1].step_motion_counter
                if s0 is not None and s1 is not None and s1 >= s0:
                    steps = s1 - s0
            windows.append((w[0].unix, w[-1].unix, kind, conf, prov, mhr, macc, steps, ocnt, scpm, use_base, seg_id, seg_floor_idx))
        next_idx = min(len(ordered), idx + step_s)
        scan = idx + 1
        while scan <= next_idx and scan < len(ordered):
            if ordered[scan].unix - ordered[scan - 1].unix - 1 > max_pause_s:
                seg_floor_idx = scan
                seg_id += 1
                lo_b = scan
                hi_b = scan
                latched_base = None
                last_ev_u = None
                next_idx = scan
                break
            scan += 1
        idx = next_idx

    sessions: list[ContinuousWorkoutSession] = []
    active: list[tuple] = []
    paused: list[tuple] = []
    pending_shift: list[tuple] = []
    bridged_pause_seconds = 0
    causal_confirm_u: int | None = None
    last_emitted_end: int | None = None

    def _refine_boundaries(raw_start: int, raw_end: int, bhr: float, min_seg_idx: int) -> tuple[int, int] | None:
        min_i = min_seg_idx
        if last_emitted_end is not None:
            min_i = max(min_i, bisect.bisect_right(ordered, last_emitted_end, key=lambda s: s.unix))
        i_end = pos_map.get(raw_end, len(ordered) - 1)
        if min_i >= len(ordered) or min_i > i_end:
            return None
        i_start = max(min_i, pos_map.get(raw_start, min_i))
        if i_start > i_end:
            return None

        # Use R21 IMU for precise boundaries when available
        has_r21_start = raw_start in r21_map
        has_r21_end = raw_end in r21_map

        def _is_active_sec(idx_s: int) -> bool:
            s = ordered[idx_s]
            dyn = s.dynamic_accel_g if (s.dynamic_accel_g is not None and math.isfinite(s.dynamic_accel_g)) else 0.0
            hr_ok = 35 <= s.heart_rate <= 220 and (s.heart_rate - bhr) >= 14.0
            gait_ok = s.activity_class in (1, 2)
            # IMU-enhanced: check R21 if available at this second
            imu_ok = False
            if s.unix in r21_map:
                r21 = r21_map[s.unix]
                imu_ok = r21.accel_rms_g >= 0.05 or r21.gyro_rms_dps >= 20.0
            return dyn >= 0.060 or gait_ok or (hr_ok and dyn >= 0.030) or imu_ok

        while i_start <= i_end and not _is_active_sec(i_start):
            i_start += 1
        if i_start > i_end:
            return None
        while i_end > i_start and not _is_active_sec(i_end):
            i_end -= 1
        gap = 0
        cursor = i_start - 1
        anchor_s = i_start
        while cursor >= min_i and (ordered[anchor_s].unix - ordered[cursor].unix) <= 45:
            if _is_active_sec(cursor):
                i_start = cursor
                gap = 0
            else:
                gap += 1
                if gap > 8:
                    break
            cursor -= 1

        # Secondary pass: use IMU to detect precise movement onset/offset within ±5s
        if has_r21_start and i_start > min_i:
            for lookback in range(1, min(5, i_start - min_i) + 1):
                unix = ordered[i_start - lookback].unix
                if ordered[i_start].unix - unix > 5 or ordered[i_start - lookback + 1].unix - unix - 1 > max_pause_s:
                    break
                if unix in r21_map:
                    r21 = r21_map[unix]
                    if r21.accel_rms_g >= 0.08 or r21.gyro_rms_dps >= 30.0:
                        i_start -= lookback
                        break

        if has_r21_end and i_end < len(ordered) - 1:
            for lookahead in range(1, min(5, len(ordered) - 1 - i_end) + 1):
                unix = ordered[i_end + lookahead].unix
                if unix - ordered[i_end].unix > 5 or unix - ordered[i_end + lookahead - 1].unix - 1 > max_pause_s:
                    break
                if unix in r21_map:
                    r21 = r21_map[unix]
                    if r21.accel_rms_g < 0.03 and r21.gyro_rms_dps < 10.0:
                        i_end += lookahead
                        break
                    else:
                        break  # still moving

        return ordered[i_start].unix, ordered[i_end].unix

    def _flush() -> None:
        nonlocal active, paused, pending_shift, bridged_pause_seconds, causal_confirm_u, last_emitted_end
        if not active:
            paused = []
            pending_shift = []
            bridged_pause_seconds = 0
            causal_confirm_u = None
            return
        dur = active[-1][1] - active[0][0] + 1
        if dur >= min_duration_s:
            counts: dict[SportKind, int] = {}
            conf_sums: dict[SportKind, float] = {}
            first_idx: dict[SportKind, int] = {}
            for i_w, row in enumerate(active):
                k = row[2]
                if k not in (SportKind.STATIONARY_REST, SportKind.UNKNOWN):
                    counts[k] = counts.get(k, 0) + 1
                    conf_sums[k] = conf_sums.get(k, 0.0) + row[3]
                    if k not in first_idx:
                        first_idx[k] = i_w
            dom = (
                max(counts, key=lambda k: (counts[k], round(conf_sums[k], 6), -first_idx[k], k.value))
                if counts
                else SportKind.UNKNOWN
            )
            if dom != SportKind.UNKNOWN:
                confs = [row[3] for row in active]
                provs = [row[4] for row in active]
                prov = (
                    MotionSourceProvenance.R21_PRIMARY
                    if MotionSourceProvenance.R21_PRIMARY in provs
                    else (MotionSourceProvenance.R22_TAG6_FALLBACK if MotionSourceProvenance.R22_TAG6_FALLBACK in provs else MotionSourceProvenance.V18_ONLY)
                )
                mean_hr_val = round(statistics.fmean(row[5] for row in active), 1)
                base_used = statistics.fmean(row[10] for row in active)
                bounds = _refine_boundaries(active[0][0], active[-1][1], base_used, active[0][12])
                if bounds is not None:
                    refined_start, refined_end = bounds
                    ref_dur = refined_end - refined_start + 1
                    span_samples = ordered[pos_map.get(refined_start, 0) : pos_map.get(refined_end, len(ordered) - 1) + 1]
                    step_delta_val = _provenance_step_delta(span_samples)
                    spm = step_delta_val / max(1.0, ref_dur / 60.0)
                    has_imu = any(p != MotionSourceProvenance.V18_ONLY for p in provs)
                    active_frac = sum(counts.values()) / max(1, len(active))
                    min_frac = 0.40 if dom == SportKind.STRENGTH_TRAINING else 0.60
                    net_active_s = max(0, ref_dur - bridged_pause_seconds)
                    low_drive_brief = (mean_hr_val - base_used) < 28.0 and step_delta_val < 80 and net_active_s < 300
                    low_hr_non_locomotor = (not has_imu) and mean_hr_val < 96.5 and step_delta_val < 120
                    low_strain_low_power = (not has_imu) and dom == SportKind.STRENGTH_TRAINING and mean_hr_val < 103.0 and statistics.fmean(row[6] for row in active) < 0.135
                    mean_dyn_acc = statistics.fmean(row[6] for row in active)
                    mean_conf = statistics.fmean(confs)
                    low_dyn_non_step = (not has_imu) and mean_dyn_acc < 0.115 and step_delta_val < 20 and mean_hr_val < 118.0
                    low_hr_low_conf_brief = (not has_imu) and dom == SportKind.STRENGTH_TRAINING and mean_conf < 0.62 and step_delta_val < 20 and mean_hr_val < 105.0
                    brief_household = (not has_imu) and net_active_s < 270 and (mean_hr_val - base_used) < 36.0
                    excess_pause_non_imu = (not has_imu) and bridged_pause_seconds > 0.30 * max(1, ref_dur)
                    confirm_u = max(refined_start, causal_confirm_u if causal_confirm_u is not None else active[0][1])
                    if ref_dur >= min_duration_s and active_frac >= min_frac and not low_drive_brief and not low_hr_non_locomotor and not low_strain_low_power and not low_dyn_non_step and not low_hr_low_conf_brief and not brief_household and not excess_pause_non_imu:
                        final_sport = dom
                        if dom == SportKind.STRENGTH_TRAINING and (mean_hr_val - base_used) >= 35.0 and mean_hr_val >= 140.0 and spm >= 30.0 and mean_dyn_acc >= 0.16:
                            final_sport = SportKind.MIXED_HIIT
                        sessions.append(
                            ContinuousWorkoutSession(
                                start_unix=refined_start,
                                end_unix=refined_end,
                                sport=final_sport,
                                confidence=round(statistics.fmean(confs), 3),
                                provenance=prov,
                                mean_hr_bpm=mean_hr_val,
                                mean_dyn_accel_g=round(statistics.fmean(row[6] for row in active), 4),
                                step_delta=step_delta_val,
                                paused_seconds=bridged_pause_seconds,
                                orientation_changes=sum(row[8] for row in active),
                                spectral_consistency_cpm=(
                                    round(statistics.median(c), 1)
                                    if (c := [row[9] for row in active if row[9] is not None])
                                    else None
                                ),
                                confirmed_unix=confirm_u,
                                detection_latency_s=max(0, confirm_u - refined_start),
                            )
                        )
                        last_emitted_end = refined_end
        active = []
        paused = []
        pending_shift = []
        bridged_pause_seconds = 0
        causal_confirm_u = None

    onset_buf: list[tuple] = []
    onset_miss = 0
    prev_seg_id: int | None = None
    for row in windows:
        if prev_seg_id is not None and row[11] != prev_seg_id:
            _flush()
            onset_buf = []
            onset_miss = 0
        prev_seg_id = row[11]
        kind = row[2]
        is_rest_or_unknown = kind in (SportKind.STATIONARY_REST, SportKind.UNKNOWN)
        if not active:
            if not is_rest_or_unknown:
                onset_miss = 0
                onset_buf.append(row)
                active_cnt = sum(1 for r in onset_buf if r[2] not in (SportKind.STATIONARY_REST, SportKind.UNKNOWN))
                if onset_buf[-1][1] - onset_buf[0][0] + 1 >= confirm_s and active_cnt >= 2:
                    active = list(onset_buf)
                    causal_confirm_u = onset_buf[-1][1]
                    onset_buf = []
                    onset_miss = 0
            elif onset_buf and onset_miss < 1:
                onset_miss += 1
                onset_buf.append(row)
            else:
                onset_buf = []
                onset_miss = 0
            continue

        # Already inside an active workout
        if is_rest_or_unknown:
            pending_shift = []
            paused.append(row)
            pause_span = paused[-1][0] - paused[0][0] + step_s
            if pause_span > max_pause_s:
                _flush()
            continue

        # Resumed from short pause (account for sliding step overlap cleanly)
        if paused:
            bridged_pause_seconds += paused[-1][0] - paused[0][0] + step_s
            active.extend(paused)
            paused = []

        dom = active[0][2]
        if kind != dom:
            pending_shift.append(row)
            shift_span = pending_shift[-1][1] - pending_shift[0][0] + 1
            if shift_span >= confirm_s:
                next_active = list(pending_shift)
                next_cu = next_active[-1][1]
                _flush()
                active = next_active
                causal_confirm_u = next_cu
        else:
            if pending_shift:
                active.extend(pending_shift)
                pending_shift = []
            active.append(row)

    _flush()
    return sessions


@dataclass(frozen=True)
class UserFacingActivity:
    start_unix: int
    end_unix: int
    kind: str
    provenance_rank: int = 1
    confidence: float = 0.0
    correction_id: str | None = None

    @property
    def duration_s(self) -> int:
        return self.end_unix - self.start_unix + 1

    @property
    def effective_correction_key(self) -> str:
        return self.correction_id or f"band-{self.start_unix}-{self.end_unix}"


@dataclass(frozen=True)
class DetectedActivityCorrectionRecord:
    session_key: str
    start_unix: int
    end_unix: int
    kind_raw: str
    updated_at_unix: float


def _continuous_prov_rank(provenance: MotionSourceProvenance) -> int:
    if provenance == MotionSourceProvenance.R21_PRIMARY:
        return 3
    if provenance == MotionSourceProvenance.R22_TAG6_FALLBACK:
        return 2
    return 1


def project_continuous_user_facing(session: ContinuousWorkoutSession) -> UserFacingActivity | None:
    """Mirror AppStore.userFacingActivitySession preserving shadow-only gate & provenance rank."""
    if session.sport in (SportKind.STATIONARY_REST, SportKind.UNKNOWN):
        return None
    if session.sport == SportKind.WALKING:
        ukind = "walk"
    elif session.sport == SportKind.RUNNING:
        ukind = "run"
    else:
        ukind = "workout"
    return UserFacingActivity(
        start_unix=session.start_unix,
        end_unix=session.end_unix,
        kind=ukind,
        provenance_rank=_continuous_prov_rank(session.provenance),
        confidence=session.confidence,
    )


def _activities_overlap(a: UserFacingActivity, b: UserFacingActivity) -> bool:
    shared = min(a.end_unix, b.end_unix) - max(a.start_unix, b.start_unix) + 1
    if shared <= 0:
        return False
    shorter = min(a.duration_s, b.duration_s)
    return shorter > 0 and shared >= shorter * 0.5


def merge_user_facing_activities(
    existing: Sequence[UserFacingActivity],
    incoming: Sequence[UserFacingActivity],
    *,
    deletions: Sequence[tuple[int, int]] = (),
) -> list[UserFacingActivity]:
    """Mirror ActivityStore.mergeDetected with provenance > duration > confidence precedence."""
    def _is_deleted(sess: UserFacingActivity) -> bool:
        for d0, d1 in deletions:
            shared = min(sess.end_unix, d1) - max(sess.start_unix, d0) + 1
            shorter = min(sess.duration_s, d1 - d0 + 1)
            if shared > 0 and shorter > 0 and shared >= shorter * 0.5:
                return True
        return False

    items = [s for s in list(existing) + list(incoming) if not _is_deleted(s)]
    changed = True
    while changed:
        changed = False
        for i in range(len(items)):
            merged_hit = False
            for j in range(i + 1, len(items)):
                a, b = items[i], items[j]
                if not _activities_overlap(a, b):
                    continue
                if a.provenance_rank != b.provenance_rank:
                    winner = a if a.provenance_rank > b.provenance_rank else b
                elif a.duration_s != b.duration_s:
                    winner = a if a.duration_s > b.duration_s else b
                elif abs(a.confidence - b.confidence) > 1e-6:
                    winner = a if a.confidence > b.confidence else b
                else:
                    winner = a if a.start_unix <= b.start_unix else b
                if winner.correction_id is None:
                    winner = replace(winner, correction_id=a.correction_id or b.correction_id)
                items[i] = winner
                items.pop(j)
                changed = True
                merged_hit = True
                break
            if merged_hit:
                break
    items.sort(key=lambda s: s.start_unix)
    return items


def record_user_correction(
    v2_records: list[DetectedActivityCorrectionRecord],
    v1_map: dict[str, str],
    session: UserFacingActivity,
    kind_raw: str,
    *,
    updated_at_unix: float,
) -> list[DetectedActivityCorrectionRecord]:
    """Record deterministic V2 overlap-aware correction while keeping V1 map intact non-destructively."""
    v1_map[f"band-{session.start_unix}"] = kind_raw
    entry = DetectedActivityCorrectionRecord(
        session_key=session.effective_correction_key,
        start_unix=session.start_unix,
        end_unix=session.end_unix,
        kind_raw=kind_raw,
        updated_at_unix=updated_at_unix,
    )
    kept: list[DetectedActivityCorrectionRecord] = []
    for rec in v2_records:
        if rec.session_key == entry.session_key:
            continue
        shared = min(rec.end_unix, session.end_unix) - max(rec.start_unix, session.start_unix) + 1
        shorter = min(rec.end_unix - rec.start_unix + 1, session.duration_s)
        if shared > 0 and shorter > 0 and (shared / shorter) >= 0.5:
            continue
        kept.append(rec)
    kept.append(entry)
    kept.sort(key=lambda r: r.start_unix)
    return kept


def resolve_user_corrected_activity(
    session: UserFacingActivity,
    v2_records: Sequence[DetectedActivityCorrectionRecord],
    v1_map: dict[str, str],
    *,
    known_sessions: Sequence[UserFacingActivity] = (),
) -> str | None:
    """Resolve explicit user correction deterministically across V2 overlap and legacy V1 entries."""
    t_key = session.effective_correction_key
    for rec in v2_records:
        if rec.session_key == t_key:
            return rec.kind_raw
    overlapping: list[tuple[float, int, float, str, DetectedActivityCorrectionRecord]] = []
    for rec in v2_records:
        shared = min(rec.end_unix, session.end_unix) - max(rec.start_unix, session.start_unix) + 1
        shorter = min(rec.end_unix - rec.start_unix + 1, session.duration_s)
        if shared <= 0 or shorter <= 0 or (shared / shorter) < 0.5:
            continue
        union = max(rec.end_unix, session.end_unix) - min(rec.start_unix, session.start_unix) + 1
        iou = (shared / union) if union > 0 else 0.0
        overlapping.append((iou, -abs(rec.start_unix - session.start_unix), rec.updated_at_unix, rec.session_key, rec))
    if overlapping:
        overlapping.sort(key=lambda t: (-round(t[0], 9), -t[1], -round(t[2], 9), t[3]))
        return overlapping[0][4].kind_raw

    exact = v1_map.get(f"band-{session.start_unix}")
    if exact:
        return exact
    known_other_starts = {
        s.start_unix for s in known_sessions if not _activities_overlap(s, session)
    }
    cands: list[tuple[int, int, str]] = []
    for key, val in v1_map.items():
        if not key.startswith("band-"):
            continue
        try:
            ts = int(key[5:])
        except ValueError:
            continue
        if abs(ts - session.start_unix) > 60 or ts in known_other_starts or ts > session.end_unix:
            continue
        cands.append((abs(ts - session.start_unix), ts, val))
    if not cands:
        return None
    min_d = min(d for d, _, _ in cands)
    nearest_kinds = {val for d, _, val in cands if d == min_d}
    return next(iter(nearest_kinds)) if len(nearest_kinds) == 1 else None

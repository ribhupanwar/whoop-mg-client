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
from whoop.gym_exercise_intelligence import (
    SubspaceOODModel,
    analyze_gym_session,
    score_subspace_ood_gate,
)
from whoop.records import IMUBuffer, V18Sample, V22Tag6WireFields
from whoop.titan_activity_intelligence import (
    OrientationMode,
    TitanCausalHMMFilter,
    TitanV2Bundle,
    assess_r21_window_quality_v2,
    count_reps_physics_v2,
    extract_titan_cardio_features_v2,
    load_default_titan_v2_bundle,
    score_titan_forest_v2,
)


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
    gravity_x_g: float | None = None
    gravity_y_g: float | None = None
    gravity_z_g: float | None = None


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
    top_candidates: tuple[tuple[str, float], ...] = ()
    titan_v2_sport: str | None = None
    titan_v2_confidence: float | None = None
    shadow_gym_ood_accepted_windows: int = 0
    shadow_gym_ood_rejected_windows: int = 0
    shadow_gym_set_count: int = 0
    shadow_gym_rep_count: int = 0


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


def _gravity_plane_symmetry(
    window_v18: Sequence[V18Sample],
    r21_rows: Sequence[R21SecondSummary] | None = None,
) -> float | None:
    """Measure inter-axis gravity oscillation balance when dynamic motion is non-trivial.

    Single-wrist proxy for bilateral/multi-plane arm swing (elliptical handles) versus
    fixed-grip planar handlebars (cycling). Returns None when gravity variation is near static.
    """
    gx_vals: list[float] = []
    gy_vals: list[float] = []
    gz_vals: list[float] = []
    if r21_rows:
        for r in r21_rows:
            if r.gravity_x_g is not None and r.gravity_y_g is not None and r.gravity_z_g is not None:
                gx_vals.append(r.gravity_x_g)
                gy_vals.append(r.gravity_y_g)
                gz_vals.append(r.gravity_z_g)
    if len(gx_vals) < 10:
        gx_vals = [s.gravity_g[0] for s in window_v18 if s.gravity_g is not None]
        gy_vals = [s.gravity_g[1] for s in window_v18 if s.gravity_g is not None]
        gz_vals = [s.gravity_g[2] for s in window_v18 if s.gravity_g is not None]
    if len(gx_vals) < 10:
        return None
    var_z = statistics.pvariance(gz_vals)
    xy_mags = [math.hypot(x, y) for x, y in zip(gx_vals, gy_vals)]
    var_xy = statistics.pvariance(xy_mags)
    if var_z + var_xy < 0.004 or var_z <= 0.0 or var_xy <= 0.0:
        return None
    return 1.0 - abs(var_z - var_xy) / max(var_z, var_xy)


def _elliptical_signature_score(
    dynamic_accel: Sequence[float],
    orientation_changes: int,
    spectral_cpm: float | None,
    burst_ratio: float,
    r21_rows: Sequence[R21SecondSummary] | None = None,
    gravity_symmetry: float | None = None,
) -> float:
    """Elliptical signature combining scalar smoothness, R21 gyro consistency, and gravity symmetry."""
    score = 0.15 if spectral_cpm is not None and 60.0 <= spectral_cpm <= 180.0 else 0.0
    if len(dynamic_accel) >= 2 and orientation_changes <= 1 and statistics.pvariance(dynamic_accel) < 0.005:
        score += 0.10
    if burst_ratio >= 0.08:
        score -= 0.20
    if r21_rows and len(r21_rows) >= 10:
        gyro_vals = [r.gyro_rms_dps for r in r21_rows if r.gyro_rms_dps is not None]
        if len(gyro_vals) >= 5:
            gyro_var = statistics.pvariance(gyro_vals)
            if gyro_var < 50.0 and spectral_cpm is not None and 60.0 <= spectral_cpm <= 180.0:
                score += 0.10
            elif gyro_var < 100.0:
                score += 0.05
    if gravity_symmetry is not None and gravity_symmetry >= 0.55 and orientation_changes <= 2:
        score += 0.12
    return max(0.0, score)


def _rowing_signature_score(
    r21_rows: Sequence[R21SecondSummary] | None,
    spectral_cpm: float | None,
    zc_x: float,
    zc_z: float,
    step_spm: float,
    gravity_symmetry: float | None = None,
) -> float:
    """Rowing signature from stroke rate zero-crossings (18-40 SPM) and drive/recovery asymmetry."""
    score = 0.0
    if not r21_rows or len(r21_rows) < 20:
        if spectral_cpm is not None and 18.0 <= spectral_cpm <= 46.0:
            score += 0.15
        if zc_x > zc_z:
            score += 0.10
        return max(0.0, score)

    qualified = [
        (r.unix, r.accel_rms_g)
        for r in r21_rows
        if r.accel_rms_g is not None and math.isfinite(r.accel_rms_g) and r.accel_rms_g >= 0
    ]
    if len(qualified) < 20:
        return 0.0
    accel_series = [a for _, a in qualified]
    if min(accel_series) == max(accel_series):
        return 0.0

    mean_a = statistics.fmean(accel_series)
    detrended = [a - mean_a for a in accel_series]
    # A plateau at the mean contributes no crossing by itself; an absent
    # second breaks continuity instead of connecting unrelated strokes.
    zc = previous_sign = 0
    previous_unix: int | None = None
    for (unix, _), value in zip(qualified, detrended):
        if previous_unix is not None and unix != previous_unix + 1:
            previous_sign = 0
        previous_unix = unix
        if value == 0:
            continue
        sign = 1 if value > 0 else -1
        if previous_sign and previous_sign != sign:
            zc += 1
        previous_sign = sign
    duration_s = max(1, qualified[-1][0] - qualified[0][0] + 1)
    stroke_rate_cpm = (zc / 2.0) * (60.0 / duration_s)
    if 18.0 <= stroke_rate_cpm <= 40.0:
        score += 0.30

    pos_peaks = [a for a in detrended if a > 0.5 * max(detrended)] if detrended else []
    neg_peaks = [a for a in detrended if a < 0.5 * min(detrended)] if detrended else []
    if pos_peaks and neg_peaks:
        drive_recovery_ratio = statistics.fmean(pos_peaks) / max(1e-6, abs(statistics.fmean(neg_peaks)))
        if 1.5 <= drive_recovery_ratio <= 5.0:
            score += 0.20

    if gravity_symmetry is not None and gravity_symmetry >= 0.65 and step_spm >= 60.0:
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

    # Unknown rejection for physically inconsistent sensor combinations
    sig_conflicts = 0
    if run_frac >= 0.2 and walk_frac >= 0.2:
        sig_conflicts += 1
    if step_spm >= 80.0 and mean_accel < 0.05:
        sig_conflicts += 1
    if mean_gyro >= 30.0 and mean_accel < 0.03:
        sig_conflicts += 1
    if burst_ratio >= 0.15 and step_spm < 15.0 and mean_gyro < 10.0:
        sig_conflicts += 1
    if spectral_cpm is not None:
        if spectral_cpm < 30.0 and step_spm >= 100.0:
            sig_conflicts += 1
        if spectral_cpm > 120.0 and mean_gyro < 15.0 and step_spm < 20.0:
            sig_conflicts += 1
    if sig_conflicts >= 2 and hr_lift < 15.0:
        return SportKind.UNKNOWN, 0.25, prov, mean_hr, mean_accel, orient_changes, spectral_cpm

    # Reject low-information windows (insufficient sensor diversity)
    if prov == MotionSourceProvenance.V18_ONLY and hr_lift < 20.0 and step_spm < 30.0 and mean_accel < 0.08:
        return SportKind.UNKNOWN, 0.20, prov, mean_hr, mean_accel, orient_changes, spectral_cpm

    gravity_symmetry = _gravity_plane_symmetry(window_v18, r21_rows)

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
    bike_score = 0.0
    if hr_lift >= 20.0 and step_spm < 18.0 and burst_ratio < 0.08:
        bike_score += 0.40
    if 0.04 <= mean_accel <= 0.15 and burst_ratio < 0.08 and orient_changes <= 1 and step_spm < 25.0 and walk_frac < 0.30:
        bike_score += 0.34
    if (10.0 <= mean_gyro <= 42.0 and step_spm < 25.0 and walk_frac < 0.30) or (
        spectral_cpm is not None and 60.0 <= spectral_cpm <= 115.0 and step_spm < 18.0 and burst_ratio < 0.08
    ):
        bike_score += 0.26
    if r21_rows and len(r21_rows) >= 10:
        gyro_vals = [r.gyro_rms_dps for r in r21_rows if r.gyro_rms_dps is not None]
        if len(gyro_vals) >= 5 and statistics.pvariance(gyro_vals) < 50.0 and 10.0 <= mean_gyro <= 42.0 and step_spm < 20.0 and burst_ratio < 0.08:
            bike_score += 0.10
    if gravity_symmetry is not None:
        if gravity_symmetry < 0.45 and orient_changes <= 1 and step_spm < 25.0:
            bike_score += 0.12
        elif gravity_symmetry >= 0.65 and 28.0 <= mean_gyro <= 95.0:
            bike_score = max(0.0, bike_score - 0.12)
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
        dyn_vals, orient_changes, spectral_cpm, burst_ratio, r21_rows, gravity_symmetry,
    )

    # Rowing: rhythmic low-frequency stroke (~18..40 spm -> continuous cyclic gyro, or zc/spectral stroke when gyro absent)
    rowing_base = 0.0
    if step_spm < 12.0 and mean_gyro >= 42.0 and 0.09 <= mean_accel <= 0.32 and burst_ratio < 0.08:
        rowing_base += 0.48
    elif mean_gyro == 0.0 and step_spm < 12.0 and 0.09 <= mean_accel <= 0.32 and burst_ratio < 0.08 and orient_changes <= 2 and (zc_x > zc_z or (spectral_cpm is not None and 18.0 <= spectral_cpm <= 46.0)):
        rowing_base += 0.36
    if orient_changes <= 2 and burst_ratio < 0.08 and (zc_x > zc_z or (spectral_cpm is not None and 18.0 <= spectral_cpm <= 46.0)):
        rowing_base += 0.38
    if hr_lift >= 18.0 and step_spm < 12.0 and burst_ratio < 0.08:
        rowing_base += 0.16

    rowing_sig = _rowing_signature_score(
        r21_rows, spectral_cpm, zc_x, zc_z, step_spm, gravity_symmetry,
    )

    scores[SportKind.ROWING] += rowing_base + rowing_sig

    # Strength training / vigorous mixed other movement: intermittent bursts, orient shifts, or sustained vigorous accel/HR
    # Enhanced with IMU-only strength onset: impulsive crest-factor + sparse chaotic bursts + gravity posture stability
    non_smooth = orient_changes >= 1 or burst_ratio >= 0.06
    strength_base = 0.0
    if (step_spm < 42.0 and (
        (mean_accel >= 0.11 and (hr_lift >= 12.0 or orient_changes >= 2 or burst_ratio >= 0.08))
        or (mean_accel >= 0.085 and hr_lift >= 14.0 and (non_smooth or p90_dyn >= 0.085))
        or (mean_gyro >= 18.0 and (hr_lift >= 14.0 or mean_accel >= 0.145) and (orient_changes >= 2 or burst_ratio >= 0.08))
    )) or (step_spm < 68.0 and walk_frac < 0.45 and mean_accel >= 0.14 and non_smooth and hr_lift >= 10.0):
        strength_base += 0.56
    if mean_gyro >= 18.0 and step_spm < 35.0 and walk_frac < 0.25 and (hr_lift >= 14.0 or mean_accel >= 0.145) and (orient_changes >= 1 or burst_ratio >= 0.08):
        strength_base += 0.28
    if p90_dyn >= 0.080 and hr_lift >= 12.0 and step_spm < 68.0 and walk_frac < 0.45:
        strength_base += 0.22
    if mean_accel >= 0.080 and hr_lift >= 22.0 and step_spm < 65.0 and walk_frac < 0.35 and non_smooth:
        strength_base += 0.24

    # Strength-specific IMU onset signatures (guarded against resting daily arm gestures)
    strength_sig = 0.0
    if r21_rows and (hr_lift >= 12.0 or mean_accel >= 0.145):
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
            # Gravity posture stability accompanying impulsive/leptokurtic bursts
            if (crest >= 2.5 or kurt >= 1.5 or burst_ratio >= 0.06) and orient_changes <= 2 and mean_accel >= 0.08:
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


_TITAN_TO_SPORT: dict[str, SportKind] = {
    "rest": SportKind.STATIONARY_REST,
    "walking": SportKind.WALKING,
    "running": SportKind.RUNNING,
    "cycling": SportKind.CYCLING,
    "elliptical": SportKind.ELLIPTICAL,
    "rowing": SportKind.ROWING,
    "stair_climbing": SportKind.WALKING,
}


def _has_full_gyro(rec: IMUBuffer) -> bool:
    meta = rec.raw_metadata
    return rec.gyro_count == rec.accel_count and (
        meta is None or (meta.gyro_odr_raw == 100 and meta.gyro_count_raw == 100)
    )


def _extract_window_raw_imu(
    window_v18: Sequence[V18Sample],
    r21_raw_by_unix: dict[int, IMUBuffer] | None,
    *,
    target_hz: float = 25.0,
    max_seconds: int | None = None,
) -> tuple[list[float], list[float], list[float], list[float] | None, list[float] | None, list[float] | None, int, int] | None:
    if not r21_raw_by_unix:
        return None
    # Walk back from the decision time. An older complete run is stale if
    # the newest packet is absent, incomplete or from another acquisition.
    recs: list[IMUBuffer] = []
    # Derive availability and rail counts before reducing samples, on the
    # same interval the caller will consume. The default still exposes the
    # entire contiguous interval for the HMM join and the strength veto.
    source = window_v18 if max_seconds is None else window_v18[-max_seconds:]
    for sample in reversed(source):
        rec = r21_raw_by_unix.get(sample.unix)
        if rec is None or rec.unix != sample.unix or not 0 <= rec.header.subsec_q15 < 32768:
            break
        meta = rec.raw_metadata
        # Metadata-free callers may already supply one reduced 25 Hz second.
        if meta is not None:
            if meta.accel_odr_raw != 100 or meta.accel_count_raw != 100 or rec.accel_count != 100:
                break
        elif rec.accel_count not in (25, 100):
            break
        if recs:
            newer = recs[-1]
            if (newer.unix != rec.unix + 1
                    or newer.header.subsec_q15 != rec.header.subsec_q15
                    or newer.header.record_index != (rec.header.record_index + 1) % (1 << 32)
                    or newer.accel_count != rec.accel_count):
                break
        recs.append(rec)
    if len(recs) < 4:
        return None
    recs.reverse()

    ax: list[float] = []
    ay: list[float] = []
    az: list[float] = []
    gx: list[float] = []
    gy: list[float] = []
    gz: list[float] = []
    has_g = True
    a_rail = 0
    g_rail = 0
    for rec in recs:
        a_rail += rec.accel_rail_sample_count or 0
        g_rail += rec.gyro_rail_sample_count or 0
        na = len(rec.accel_g)
        stride = max(1, int(round(na / target_hz)))
        for j in range(0, na - stride + 1, stride):
            blk_a = rec.accel_g[j : j + stride]
            ax.append(sum(v[0] for v in blk_a) / stride)
            ay.append(sum(v[1] for v in blk_a) / stride)
            az.append(sum(v[2] for v in blk_a) / stride)
        if has_g and _has_full_gyro(rec):
            for j in range(0, na - stride + 1, stride):
                blk_g = rec.gyro_dps[j : j + stride]
                gx.append(sum(v[0] for v in blk_g) / stride)
                gy.append(sum(v[1] for v in blk_g) / stride)
                gz.append(sum(v[2] for v in blk_g) / stride)
        else:
            has_g = False
    if len(ax) < 25:
        return None
    return (ax, ay, az, gx if has_g else None, gy if has_g else None, gz if has_g else None, a_rail, g_rail)


def evaluate_shadow_gym_ood(
    span_samples: Sequence[V18Sample],
    r21_raw_by_unix: dict[int, IMUBuffer] | None,
    *,
    ood_model: SubspaceOODModel | None = None,
) -> tuple[int, int, int, int]:
    """Shadow V9 gym OOD gate + set/rep counter across contiguous 25 Hz 4s IMU windows.

    Returns (accepted_windows, rejected_windows, shadow_set_count, shadow_rep_count).
    Does not affect ContinuousWorkoutSession sport, timing boundaries, or confidence.
    """
    if not r21_raw_by_unix or len(span_samples) < 4:
        return 0, 0, 0, 0

    def _flush_chunk(
        recs: Sequence[IMUBuffer],
        acc_total: list[int],
    ) -> None:
        if len(recs) < 4:
            return
        ax_l: list[float] = []
        ay_l: list[float] = []
        az_l: list[float] = []
        gx_l: list[float] = []
        gy_l: list[float] = []
        gz_l: list[float] = []
        has_g = True
        for rec in recs:
            na = len(rec.accel_g)
            stride = max(1, int(round(na / 25.0)))
            for j in range(0, na - stride + 1, stride):
                blk_a = rec.accel_g[j : j + stride]
                ax_l.append(sum(v[0] for v in blk_a) / stride)
                ay_l.append(sum(v[1] for v in blk_a) / stride)
                az_l.append(sum(v[2] for v in blk_a) / stride)
            if has_g and rec.gyro_count == na and all(
                len(v) == 3 and all(math.isfinite(x) for x in v) for v in rec.gyro_dps
            ):
                for j in range(0, na - stride + 1, stride):
                    blk_g = rec.gyro_dps[j : j + stride]
                    gx_l.append(sum(v[0] for v in blk_g) / stride)
                    gy_l.append(sum(v[1] for v in blk_g) / stride)
                    gz_l.append(sum(v[2] for v in blk_g) / stride)
            else:
                has_g = False

        win_n = 100  # 4s @ 25 Hz
        n_samp = len(ax_l)
        accepted_ranges: list[tuple[int, int]] = []
        for s0 in range(0, n_samp - win_n + 1, win_n):
            s1 = s0 + win_n
            dec = score_subspace_ood_gate(
                ax_l[s0:s1], ay_l[s0:s1], az_l[s0:s1],
                gx_l[s0:s1] if has_g else None,
                gy_l[s0:s1] if has_g else None,
                gz_l[s0:s1] if has_g else None,
                model=ood_model,
                sample_rate_hz=25.0,
            )
            if dec.accepted:
                acc_total[0] += 1
                if accepted_ranges and accepted_ranges[-1][1] == s0:
                    accepted_ranges[-1] = (accepted_ranges[-1][0], s1)
                else:
                    accepted_ranges.append((s0, s1))
            else:
                acc_total[1] += 1
        for a0, a1 in accepted_ranges:
            # Analyze only OOD-accepted continuous sub-segments; pad context left/right when contiguous
            p0 = max(0, a0 - 25)
            p1 = min(n_samp, a1 + 25)
            gs = analyze_gym_session(
                ax_l[p0:p1], ay_l[p0:p1], az_l[p0:p1],
                gx_l[p0:p1] if has_g else None,
                gy_l[p0:p1] if has_g else None,
                gz_l[p0:p1] if has_g else None,
                sample_rate_hz=25.0,
            )
            acc_total[2] += len(gs.sets)
            acc_total[3] += gs.total_reps

    totals = [0, 0, 0, 0]
    run: list[IMUBuffer] = []
    for sample in span_samples:
        rec = r21_raw_by_unix.get(sample.unix)
        if (
            rec is None or rec.unix != sample.unix or rec.accel_count not in (25, 100)
            or not all(len(v) == 3 and all(math.isfinite(x) for x in v) for v in rec.accel_g)
        ):
            _flush_chunk(run, totals)
            run = []
            continue
        if run and rec.unix != run[-1].unix + 1:
            _flush_chunk(run, totals)
            run = []
        run.append(rec)
    _flush_chunk(run, totals)
    return totals[0], totals[1], totals[2], totals[3]


def detect_continuous_workouts(
    samples: Iterable[V18Sample],
    r21_summaries: Iterable[R21SecondSummary] = (),
    r22_tag6_by_unix: dict[int, V22Tag6WireFields] | None = None,
    *,
    resting_hr: float = 62.0,
    min_duration_s: int = 120,
    max_pause_s: int = 90,
    r21_raw_by_unix: dict[int, IMUBuffer] | None = None,
    enable_titan_v2: bool = True,
    titan_bundle: TitanV2Bundle | None = None,
    reconnect_unix: frozenset[int] | set[int] = frozenset(),
    enable_v9_gym_shadow: bool = True,
    shadow_gym_ood_model: SubspaceOODModel | None = None,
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

    bundle = (titan_bundle if titan_bundle is not None else load_default_titan_v2_bundle()) if (enable_titan_v2 and r21_raw_by_unix) else None
    hmm_filter = TitanCausalHMMFilter(sorted(_TITAN_TO_SPORT), stay_prob=0.88) if bundle is not None else None
    last_motion: tuple[int, bool] | None = None

    def discontinuity(left: V18Sample, right: V18Sample) -> bool:
        # Pause grace applies only to observed rest. Mark the first sample
        # after a known reconnect even when the device counters continued.
        return (right.unix != left.unix + 1 or right.unix in reconnect_unix
                or right.header.record_index != (left.header.record_index + 1) % (1 << 32))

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
            if w and discontinuity(w[-1], s):
                break
            w.append(s)
        previous_motion, last_motion = last_motion, None
        if len(w) >= 20:
            hrs_b = [float(x.heart_rate) for x in ordered[lo_b:hi_b] if 35 <= x.heart_rate <= 220]
            rb = statistics.median(hrs_b) if len(hrs_b) >= 30 else None
            eff_base = max(resting_hr, min(86.0, rb)) if rb is not None else resting_hr
            if last_ev_u is not None and start_u - last_ev_u > 120:
                latched_base = None
            use_base = latched_base if latched_base is not None else eff_base
            kind, conf, prov, mhr, macc, ocnt, scpm = _score_window(w, r21_map, tag6_map, use_base)

            # TITAN V2 + Causal HMM + Stage E corroboration when raw 100Hz R21 IMU is present
            w_cands: tuple[tuple[str, float], ...] = ()
            w_titan_sport: str | None = None
            w_titan_conf: float | None = None
            if bundle is not None and hmm_filter is not None and (kind != SportKind.STATIONARY_REST or macc >= 0.045):
                raw_win = _extract_window_raw_imu(w, r21_raw_by_unix, target_hz=25.0)
                cardio_win = _extract_window_raw_imu(w, r21_raw_by_unix, target_hz=25.0, max_seconds=5)
                if raw_win is not None and cardio_win is not None:
                    ax_w, ay_w, az_w, gx_w, gy_w, gz_w, ar_cnt, gr_cnt = raw_win
                    ax_sub, ay_sub, az_sub, gx_sub, gy_sub, gz_sub, ar_sub, gr_sub = cardio_win
                    q_ok, _, _ = assess_r21_window_quality_v2(
                        ax_sub, ay_sub, az_sub, gx_sub, gy_sub, gz_sub,
                        accel_rail_samples=ar_sub, gyro_rail_samples=gr_sub,
                    )
                    c_mod = bundle.cardio_6axis if gx_sub is not None else bundle.cardio_accel
                    if q_ok and c_mod is not None:
                        fv = extract_titan_cardio_features_v2(
                            ax_sub, ay_sub, az_sub, gx_sub, gy_sub, gz_sub,
                            sample_rate_hz=25.0,
                            orientation_mode=OrientationMode.MOUNT_INVARIANT,
                        )
                        pred = score_titan_forest_v2(fv, c_mod)
                        obs_probs = (
                            pred.all_probabilities
                            if pred.all_probabilities
                            else {c.label: max(0.01, c.probability) for c in pred.top_candidates}
                        )
                        # The 30 s windows overlap. Require the actual raw suffix
                        # to reach the previous observation, including its packet
                        # so a sequence break on the very next second is visible.
                        first_raw = w[-1].unix + 1 - len(ax_w) // 25
                        has_gyro = gx_sub is not None
                        # A six-axis observation cannot bridge a missing gyro
                        # packet between observations, even if the two scored
                        # suffixes are complete.
                        gyro_join_ok = not has_gyro or (
                            previous_motion is not None and previous_motion[0] >= first_raw
                            and all((row := r21_raw_by_unix.get(u)) is not None and _has_full_gyro(row)
                                    for u in range(previous_motion[0], w[-1].unix + 1))
                        )
                        if (previous_motion is None or previous_motion[0] < first_raw
                                or previous_motion[1] != has_gyro or not gyro_join_ok
                                or pred.rejected_reason == "ood_z_radius"):
                            hmm_filter.reset()
                        if pred.rejected_reason != "ood_z_radius":
                            last_motion = (w[-1].unix, has_gyro)
                        sm = hmm_filter.step(obs_probs)
                        ranked_sm = sorted(sm.items(), key=lambda kv: kv[1], reverse=True)
                        w_cands = tuple((lbl, round(p, 4)) for lbl, p in ranked_sm[:3])
                        top_s, top_sp = ranked_sm[0]
                        mar_s = top_sp - (ranked_sm[1][1] if len(ranked_sm) > 1 else 0.0)
                        lim_s = c_mod.limits.get(top_s)
                        hr_lift = mhr - use_base
                        step_spm = _provenance_step_rate_spm(w)
                        if (
                            pred.rejected_reason != "ood_z_radius"
                            and (lim_s is None or (top_sp >= lim_s.min_prob and mar_s >= lim_s.min_margin and pred.z_rms <= lim_s.max_z_rms))
                        ):
                            w_titan_sport = top_s
                            w_titan_conf = round(top_sp, 4)
                            mapped = _TITAN_TO_SPORT.get(top_s)
                            if top_s == "rest" and hr_lift >= 22.0 and step_spm < 25.0 and sm.get("cycling", 0.0) >= 0.22:
                                kind = SportKind.INDOOR_CYCLING if step_spm < 15.0 else SportKind.CYCLING
                                conf = max(conf, 0.68, sm.get("cycling", 0.0))
                            elif top_s == "rest" and hr_lift < 20.0:
                                kind = SportKind.STATIONARY_REST
                                conf = max(conf, top_sp)
                            elif mapped == SportKind.CYCLING and kind in (SportKind.INDOOR_CYCLING, SportKind.OUTDOOR_CYCLING):
                                conf = max(conf, top_sp)
                            elif mapped is not None and mapped != SportKind.STATIONARY_REST:
                                # Trust calibrated TITAN V2 cardio over heuristic strength confusion (e.g. walking/elliptical)
                                if kind in (SportKind.STRENGTH_TRAINING, SportKind.UNKNOWN) or top_sp >= 0.72:
                                    kind = mapped
                                    conf = max(conf, top_sp)
                        elif hr_lift >= 22.0 and step_spm < 25.0 and sm.get("cycling", 0.0) >= 0.24 and pred.rejected_reason != "ood_z_radius":
                            kind = SportKind.INDOOR_CYCLING
                            conf = max(conf, 0.66, sm.get("cycling", 0.0))

                    # Eliminate false daily strength_training when full IMU shows zero periodic sets & no high cardio drive
                    if q_ok and kind == SportKind.STRENGTH_TRAINING and w_titan_sport in (None, "rest"):
                        # This veto examines the longer run. Preserve its
                        # existing conservative admission and channel route;
                        # a clean cardio suffix cannot authorize older data.
                        sub = len(ax_sub)
                        full_ok, _, _ = assess_r21_window_quality_v2(
                            ax_w[-sub:], ay_w[-sub:], az_w[-sub:],
                            gx_w[-sub:] if gx_w is not None else None,
                            gy_w[-sub:] if gy_w is not None else None,
                            gz_w[-sub:] if gz_w is not None else None,
                            accel_rail_samples=ar_cnt, gyro_rail_samples=gr_cnt,
                        )
                        if full_ok:
                            _, rep_meta = count_reps_physics_v2(ax_w, ay_w, az_w, gx_w, gy_w, gz_w, hz=25.0)
                            if (not rep_meta.get("is_periodic_set", False)) and (mhr - use_base) < 24.0:
                                kind = SportKind.UNKNOWN
                                conf = min(0.45, conf)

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
            windows.append((w[0].unix, w[-1].unix, kind, conf, prov, mhr, macc, steps, ocnt, scpm, use_base, seg_id, seg_floor_idx, w_cands, w_titan_sport, w_titan_conf))
        next_idx = min(len(ordered), idx + step_s)
        scan = idx + 1
        while scan <= next_idx and scan < len(ordered):
            if discontinuity(ordered[scan - 1], ordered[scan]):
                if hmm_filter is not None:
                    hmm_filter.reset()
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
            # Missing seconds are not evidence that the active bout continued.
            gap += ordered[cursor + 1].unix - ordered[cursor].unix - 1
            if gap > 8:
                break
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
                if unix - ordered[i_end].unix > 5 or discontinuity(ordered[i_end + lookahead - 1], ordered[i_end + lookahead]):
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
                    low_strength_r21_daily = (
                        has_imu
                        and dom == SportKind.STRENGTH_TRAINING
                        and (mean_hr_val - base_used) < 20.0
                        and mean_dyn_acc < 0.145
                        and mean_hr_val < 96.0
                    )
                    if (
                        ref_dur >= min_duration_s
                        and active_frac >= min_frac
                        and not low_drive_brief
                        and not low_hr_non_locomotor
                        and not low_strain_low_power
                        and not low_dyn_non_step
                        and not low_hr_low_conf_brief
                        and not brief_household
                        and not excess_pause_non_imu
                        and not low_strength_r21_daily
                    ):
                        final_sport = dom
                        if dom == SportKind.STRENGTH_TRAINING and (mean_hr_val - base_used) >= 35.0 and mean_hr_val >= 140.0 and spm >= 30.0 and mean_dyn_acc >= 0.16:
                            final_sport = SportKind.MIXED_HIIT
                        cands_list = [row[13] for row in active if len(row) > 13 and row[13]]
                        agg_cands: dict[str, list[float]] = {}
                        for c_row in cands_list:
                            for lbl, pr in c_row:
                                agg_cands.setdefault(lbl, []).append(pr)
                        sess_cands = tuple(
                            sorted(
                                ((lbl, round(statistics.fmean(ps), 4)) for lbl, ps in agg_cands.items()),
                                key=lambda item: item[1],
                                reverse=True,
                            )[:3]
                        )
                        t_sports = [row[14] for row in active if len(row) > 14 and row[14] is not None]
                        t_confs = [row[15] for row in active if len(row) > 15 and row[15] is not None]
                        dom_titan = max(set(t_sports), key=t_sports.count) if t_sports else None
                        sg_acc = sg_rej = sg_sets = sg_reps = 0
                        if enable_v9_gym_shadow and r21_raw_by_unix and (
                            final_sport in (SportKind.STRENGTH_TRAINING, SportKind.MIXED_HIIT)
                            or shadow_gym_ood_model is not None
                        ):
                            sg_acc, sg_rej, sg_sets, sg_reps = evaluate_shadow_gym_ood(
                                span_samples, r21_raw_by_unix, ood_model=shadow_gym_ood_model
                            )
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
                                top_candidates=sess_cands,
                                titan_v2_sport=dom_titan,
                                titan_v2_confidence=(round(statistics.fmean(t_confs), 4) if t_confs else None),
                                shadow_gym_ood_accepted_windows=sg_acc,
                                shadow_gym_ood_rejected_windows=sg_rej,
                                shadow_gym_set_count=sg_sets,
                                shadow_gym_rep_count=sg_reps,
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
            if pending_shift and pending_shift[-1][2] != kind:
                active.extend(pending_shift)
                pending_shift = []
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

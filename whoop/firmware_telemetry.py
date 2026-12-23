"""Clean-room Maverick firmware telemetry aggregation across R18 and R22 fields.

Aggregates verified, previously underutilized firmware signals without mutating
frozen Sleep V1, HRV, Recovery, Strain, BLE, or temperature/respiration paths:
- 5-second orientation transitions and stationary flatness (0x000b2574 thresholds)
  with strict gap suppression so missing timestamps cannot create phantom transitions.
- Hardware ICM-45686 EDMP vs software 0x000bc030 MLP step provenance (inner[56] & 0x10).
- Optical quality (inner[32]), saturation (V18OpticalStatusWord), pSNR (-128 sentinel
  excluded), and inner[97] nominal motion-spectrum coordinates, not step cadence.
- R18 100 Hz peak jerk (dynamic_accel_g) and R22 Tag-6 25 Hz fallback intensity.
"""

from __future__ import annotations

from dataclasses import dataclass
import math
import statistics
from typing import Iterable

from whoop.records import V18Sample, V22Tag6WireFields
from whoop.reference_spectral_frequency import reference_coordinate_bounds

ORIENT_DELTA_X_G = 0.20
ORIENT_DELTA_Y_G = 0.12
STATIONARY_FLAT_X_G = 0.10
STATIONARY_FLAT_Y_G = 0.50


@dataclass(frozen=True)
class OrientationAndStillnessSummary:
    valid_gravity_seconds: int
    stationary_flat_seconds: int
    stationary_flat_fraction: float | None
    evaluable_five_second_pairs: int
    orientation_change_5s_count: int
    orientation_change_5s_rate: float | None


@dataclass(frozen=True)
class StepProvenanceSummary:
    total_step_delta: int
    hardware_edmp_step_delta: int
    software_mlp_override_step_delta: int
    hardware_edmp_seconds: int
    software_mlp_override_seconds: int
    unknown_provenance_seconds: int
    walk_gait_seconds: int
    run_gait_seconds: int
    median_edmp_cadence_raw: float | None


@dataclass(frozen=True)
class OpticalAndSpectralQualitySummary:
    optical_quality_sample_count: int
    median_optical_quality_raw: float | None
    saturated_seconds: int
    non_saturated_seconds: int
    valid_psnr_a_seconds: int
    median_psnr_a: float | None
    valid_psnr_b_seconds: int
    median_psnr_b: float | None
    nonzero_spectral_peak_seconds: int
    median_spectral_peak_cpm: float | None
    p90_spectral_peak_cpm: float | None
    # None means an older summary did not count ceiling codes. These are
    # spectral-grid observations, separate from the optical saturation flag.
    spectral_at_ceiling_seconds: int | None = None
    median_interior_spectral_coordinate_cpm: float | None = None


@dataclass(frozen=True)
class MotionIntensityFallbackSummary:
    r18_accel_seconds: int
    median_peak_jerk_g: float | None
    p95_peak_jerk_g: float | None
    r22_tag6_count: int
    r22_tag6_median_peak_jerk_g: float | None


@dataclass(frozen=True)
class FirmwareMotionTelemetrySummary:
    unique_seconds: int
    orientation: OrientationAndStillnessSummary
    steps: StepProvenanceSummary
    optical: OpticalAndSpectralQualitySummary
    motion: MotionIntensityFallbackSummary


def _percentile(sorted_vals: list[float], q: float) -> float | None:
    if not sorted_vals:
        return None
    if len(sorted_vals) == 1:
        return sorted_vals[0]
    pos = min(max(q, 0.0), 1.0) * (len(sorted_vals) - 1)
    lo = int(math.floor(pos))
    hi = min(len(sorted_vals) - 1, lo + 1)
    frac = pos - lo
    return sorted_vals[lo] + frac * (sorted_vals[hi] - sorted_vals[lo])


def _canonical_by_unix(samples: Iterable[V18Sample]) -> list[V18Sample]:
    dedup: dict[int, V18Sample] = {}
    for sample in samples:
        u = int(sample.header.unix)
        prev = dedup.get(u)
        if prev is None or int(sample.header.record_index) >= int(prev.header.record_index):
            dedup[u] = sample
    return [dedup[u] for u in sorted(dedup)]


def evaluate_orientation_and_stillness(ordered: list[V18Sample]) -> OrientationAndStillnessSummary:
    by_unix_grav: dict[int, tuple[float, float, float]] = {}
    flat_count = 0
    for sample in ordered:
        grav = sample.gravity_g
        if grav is None or len(grav) != 3 or not all(math.isfinite(c) for c in grav):
            continue
        u = int(sample.header.unix)
        by_unix_grav[u] = grav
        if abs(grav[0]) < STATIONARY_FLAT_X_G and abs(grav[1]) < STATIONARY_FLAT_Y_G:
            flat_count += 1

    evaluable = 0
    changes = 0
    for u, cur in by_unix_grav.items():
        if all((u - k) in by_unix_grav for k in range(1, 6)):
            prev5 = by_unix_grav[u - 5]
            evaluable += 1
            if abs(cur[0] - prev5[0]) >= ORIENT_DELTA_X_G or abs(cur[1] - prev5[1]) >= ORIENT_DELTA_Y_G:
                changes += 1

    valid_n = len(by_unix_grav)
    return OrientationAndStillnessSummary(
        valid_gravity_seconds=valid_n,
        stationary_flat_seconds=flat_count,
        stationary_flat_fraction=(flat_count / valid_n) if valid_n > 0 else None,
        evaluable_five_second_pairs=evaluable,
        orientation_change_5s_count=changes,
        orientation_change_5s_rate=(changes / evaluable) if evaluable > 0 else None,
    )


def summarize_step_provenance(ordered: list[V18Sample]) -> StepProvenanceSummary:
    total_delta = 0
    hw_delta = 0
    sw_delta = 0
    hw_sec = 0
    sw_sec = 0
    unk_sec = 0
    walk_ticks = 0
    run_ticks = 0
    cadences: list[float] = []
    prev_step: int | None = None

    for sample in ordered:
        prov = sample.step_source_provenance
        if prov == "hardware_edmp":
            hw_sec += 1
        elif prov == "software_mlp":
            sw_sec += 1
        else:
            unk_sec += 1

        if sample.activity_class == 1:
            walk_ticks += 1
        elif sample.activity_class == 2:
            run_ticks += 1

        if sample.step_cadence is not None and 0 < sample.step_cadence < 255:
            cadences.append(float(sample.step_cadence))

        cur_step = sample.step_motion_counter
        if cur_step is not None and cur_step >= 0:
            if prev_step is not None:
                delta = cur_step - prev_step if cur_step >= prev_step else cur_step
                total_delta += delta
                if prov == "hardware_edmp":
                    hw_delta += delta
                elif prov == "software_mlp":
                    sw_delta += delta
            prev_step = cur_step

    return StepProvenanceSummary(
        total_step_delta=total_delta,
        hardware_edmp_step_delta=hw_delta,
        software_mlp_override_step_delta=sw_delta,
        hardware_edmp_seconds=hw_sec,
        software_mlp_override_seconds=sw_sec,
        unknown_provenance_seconds=unk_sec,
        walk_gait_seconds=walk_ticks,
        run_gait_seconds=run_ticks,
        median_edmp_cadence_raw=statistics.median(cadences) if cadences else None,
    )


def summarize_optical_and_spectral_quality(ordered: list[V18Sample]) -> OpticalAndSpectralQualitySummary:
    qualities: list[float] = []
    sat = 0
    nonsat = 0
    psnr_a: list[float] = []
    psnr_b: list[float] = []
    spectral: list[float] = []
    interior: list[float] = []
    at_ceiling = 0

    for sample in ordered:
        q = sample.optical_quality_raw
        if q is not None:
            qualities.append(float(q))
        sat_flag = sample.optical_saturated
        if sat_flag is True:
            sat += 1
        elif sat_flag is False:
            nonsat += 1
        if sample.available_psnr_a is not None:
            psnr_a.append(float(sample.available_psnr_a))
        if sample.available_psnr_b is not None:
            psnr_b.append(float(sample.available_psnr_b))
        cpm = sample.spectral_peak_cpm
        if cpm is not None and cpm > 0:
            spectral.append(cpm)
        code = sample.spectral_peak_bin
        if code == 255:
            at_ceiling += 1
        elif code is not None:
            bounds = reference_coordinate_bounds(code)
            if bounds is not None:
                interior.append(float(bounds[0] * 60))

    spectral_sorted = sorted(spectral)
    return OpticalAndSpectralQualitySummary(
        optical_quality_sample_count=len(qualities),
        median_optical_quality_raw=statistics.median(qualities) if qualities else None,
        saturated_seconds=sat,
        non_saturated_seconds=nonsat,
        valid_psnr_a_seconds=len(psnr_a),
        median_psnr_a=statistics.median(psnr_a) if psnr_a else None,
        valid_psnr_b_seconds=len(psnr_b),
        median_psnr_b=statistics.median(psnr_b) if psnr_b else None,
        nonzero_spectral_peak_seconds=len(spectral_sorted),
        median_spectral_peak_cpm=statistics.median(spectral_sorted) if spectral_sorted else None,
        p90_spectral_peak_cpm=_percentile(spectral_sorted, 0.90),
        spectral_at_ceiling_seconds=at_ceiling,
        median_interior_spectral_coordinate_cpm=statistics.median(interior) if interior else None,
    )


def analyze_window(
    samples: Iterable[V18Sample],
    tag6_records: Iterable[V22Tag6WireFields] = (),
) -> FirmwareMotionTelemetrySummary:
    ordered = _canonical_by_unix(samples)
    accels = sorted(
        float(s.dynamic_accel_g)
        for s in ordered
        if s.dynamic_accel_g is not None and math.isfinite(s.dynamic_accel_g) and s.dynamic_accel_g >= 0.0
    )
    tag6_list = list(tag6_records)
    tag6_jerks = sorted(
        j for r in tag6_list if (j := r.dynamic_accel_peak_jerk_g) is not None and math.isfinite(j)
    )

    return FirmwareMotionTelemetrySummary(
        unique_seconds=len(ordered),
        orientation=evaluate_orientation_and_stillness(ordered),
        steps=summarize_step_provenance(ordered),
        optical=summarize_optical_and_spectral_quality(ordered),
        motion=MotionIntensityFallbackSummary(
            r18_accel_seconds=len(accels),
            median_peak_jerk_g=statistics.median(accels) if accels else None,
            p95_peak_jerk_g=_percentile(accels, 0.95),
            r22_tag6_count=len(tag6_list),
            r22_tag6_median_peak_jerk_g=statistics.median(tag6_jerks) if tag6_jerks else None,
        ),
    )

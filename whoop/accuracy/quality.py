"""Sensor Data Quality Monitor.

Monitors real-time and historical sensor telemetry from WHOOP straps:
- Packet loss rate and expected vs received sample counts
- RR interval validity rate and physiological plausibility
- Timestamp continuity, gap detection, and sample age/jitter
- Signal quality indices (accelerometer stillness, dynamic motion power, HR quality flags)
- Diagnostic health states: VALID, INSUFFICIENT_DATA, PENDING_SYNC, SENSOR_QUALITY_LOW, UNSUPPORTED
"""

from __future__ import annotations

import math
import statistics
from dataclasses import dataclass, field
from enum import Enum
from typing import Sequence

from ..firmware_telemetry import analyze_window, _canonical_by_unix
from ..records import V18Sample


class DiagnosticStatus(str, Enum):
    """Diagnostic operational status of the sensor stream."""

    VALID = "VALID"
    INSUFFICIENT_DATA = "INSUFFICIENT_DATA"
    PENDING_SYNC = "PENDING_SYNC"
    SENSOR_QUALITY_LOW = "SENSOR_QUALITY_LOW"
    UNSUPPORTED = "UNSUPPORTED"


@dataclass
class QualityReport:
    """Consolidated sensor telemetry quality assessment."""

    total_samples: int
    duration_seconds: float
    expected_samples: int
    packet_loss_rate_pct: float
    coverage_pct: float
    rr_total_count: int
    rr_valid_count: int
    rr_validity_rate_pct: float
    max_gap_seconds: float
    gaps_greater_than_5s: int
    avg_dynamic_accel_g: float | None
    stillness_ratio_pct: float
    hr_zero_count: int  # Off-skin / absent readings
    status: DiagnosticStatus
    issues: list[str] = field(default_factory=list)
    optical_quality_median: float | None = None
    optical_saturated_count: int = 0
    valid_psnr_a_count: int = 0
    valid_psnr_b_count: int = 0
    spectral_peak_cpm_median: float | None = None
    sw_step_override_count: int = 0
    stationary_flat_ratio_pct: float | None = None
    orientation_change_5s_count: int = 0
    # Shadow-only physiological quality evidence (never clinical or score-gating).
    respiratory_eligible_seconds: int = 0
    spo2_candidate_readings: int = 0
    spo2_saturated_count: int = 0
    spo2_diagnostic_count: int = 0
    motion_contaminated_optical_seconds: int = 0
    reliable_optical_seconds: int = 0
    optical_assessed_seconds: int = 0
    optical_non_saturated_seconds: int = 0
    optical_saturation_unknown_seconds: int = 0
    optical_unqualified_seconds: int = 0
    # Shadow-only R18 inner[105..108] log-variance diagnostic metadata.
    # Proven in Maverick 50.41.1.0 (0x63d08->logf, 0x589d4, 0x4f336) as
    # ln(pdaf_filter.variance [Hz^2]); sigma_bpm = 60 * exp(lv / 2).
    # Validated on 50.44.1.0 telemetry (non-overlapping AUC 0.9026-0.9296;
    # sleep-2 0.9727-0.9766). Never score-gating.
    signal_quality_log_variance_median: float | None = None
    signal_quality_log_variance_assessed_seconds: int = 0
    signal_quality_log_variance_elevated_seconds: int = 0
    signal_quality_log_variance_threshold: float = -5.2
    pdaf_hr_sigma_bpm_median: float | None = None


def pdaf_hr_sigma_bpm(log_variance: float | None) -> float | None:
    """Convert R18 inner[105..108] ln(Var[Hz^2]) to HR tracker 1-sigma in BPM.

    50.41.1.0 firmware trace: 0x63d08 passes pdaf_filter.variance (Hz^2) to
    natural logf (0xabfb8 -> 0xac374); 0x63d56 scales pdaf_filter.state by 60.
    Diagnostic-only; returns None for missing, non-finite, or implausible inputs.
    """
    if log_variance is None or not math.isfinite(log_variance) or not (-20.0 <= log_variance <= 20.0):
        return None
    return round(60.0 * math.exp(log_variance / 2.0), 3)


def pdaf_uncertainty_tier(log_variance: float | None) -> str | None:
    """Classify R18 PDAF log-variance into empirical dispersion tiers (non-gating).

    Tiers align with cross-stream Type-40 BLE live RR validation (n=98,349;
    separate telemetry stream, NOT clinical ECG/PSG). Returns None for
    missing, non-finite, or implausible inputs.
    """
    if log_variance is None or not math.isfinite(log_variance) or not (-20.0 <= log_variance <= 20.0):
        return None
    if log_variance <= -5.2:
        return "calibrated_band"
    if log_variance <= -4.5:
        return "elevated_dispersion"
    if log_variance <= -3.5:
        return "high_dispersion"
    return "multimodal_jump_risk"


class SensorQualityMonitor:
    """Evaluates telemetry stream health and flags data corruption or loss."""

    def __init__(
        self,
        min_rr_ms: int = 300,
        max_rr_ms: int = 2000,
        max_rr_delta_ratio: float = 0.20,
        stillness_accel_threshold_g: float = 0.05,
    ) -> None:
        self.min_rr_ms = min_rr_ms
        self.max_rr_ms = max_rr_ms
        self.max_rr_delta_ratio = max_rr_delta_ratio
        self.stillness_accel_threshold_g = stillness_accel_threshold_g

    def evaluate_rr_validity(self, rr_intervals: Sequence[int]) -> tuple[int, int]:
        """Count valid vs total RR intervals using bounds and successive delta filter.

        Returns (valid_count, total_count).
        """
        if not rr_intervals:
            return 0, 0

        total = len(rr_intervals)
        valid = 0
        last_valid: int | None = None

        for rr in rr_intervals:
            if rr < self.min_rr_ms or rr > self.max_rr_ms:
                continue

            if last_valid is not None:
                # Relative delta check: reject if > 20% jump between consecutive beats
                delta = abs(rr - last_valid) / float(last_valid)
                if delta > self.max_rr_delta_ratio:
                    continue

            valid += 1
            last_valid = rr

        return valid, total

    def assess_samples(
        self,
        samples: Sequence[V18Sample],
        expected_window_seconds: float | None = None,
    ) -> QualityReport:
        """Perform full quality assessment over a sequence of 1 Hz V18 samples."""
        issues: list[str] = []

        if not samples:
            return QualityReport(
                total_samples=0,
                duration_seconds=0.0,
                expected_samples=int(expected_window_seconds or 0),
                packet_loss_rate_pct=100.0,
                coverage_pct=0.0,
                rr_total_count=0,
                rr_valid_count=0,
                rr_validity_rate_pct=0.0,
                max_gap_seconds=0.0,
                gaps_greater_than_5s=0,
                avg_dynamic_accel_g=None,
                stillness_ratio_pct=0.0,
                hr_zero_count=0,
                status=DiagnosticStatus.INSUFFICIENT_DATA,
                issues=["No sensor samples provided for evaluation."],
            )

        # Sort samples chronologically by timestamp
        sorted_samples = sorted(samples, key=lambda s: s.header.timestamp)
        start_ts = sorted_samples[0].header.timestamp
        end_ts = sorted_samples[-1].header.timestamp
        span = max(0.0, end_ts - start_ts)
        duration_seconds = max(1.0, span)

        expected_count = int(expected_window_seconds or round(duration_seconds + 1))
        if expected_count < 1:
            expected_count = 1

        total_samples = len(sorted_samples)

        # Gap and continuity analysis
        max_gap = 0.0
        gaps_gt_5s = 0
        for i in range(1, len(sorted_samples)):
            gap = sorted_samples[i].header.timestamp - sorted_samples[i - 1].header.timestamp
            if gap > max_gap:
                max_gap = gap
            if gap > 5.0:
                gaps_gt_5s += 1

        coverage_pct = min(100.0, (total_samples / float(expected_count)) * 100.0)
        packet_loss_pct = max(0.0, 100.0 - coverage_pct)

        # RR interval quality
        all_rr: list[int] = []
        for s in sorted_samples:
            if s.rr_intervals_ms:
                all_rr.extend(s.rr_intervals_ms)

        valid_rr, total_rr = self.evaluate_rr_validity(all_rr)
        rr_validity_pct = (valid_rr / float(total_rr) * 100.0) if total_rr > 0 else 0.0

        # Motion & signal stability
        accels: list[float] = [
            s.dynamic_accel_g for s in sorted_samples if s.dynamic_accel_g is not None
        ]
        avg_accel = statistics.fmean(accels) if accels else None

        still_count = sum(1 for a in accels if a <= self.stillness_accel_threshold_g)
        stillness_pct = (still_count / float(len(accels)) * 100.0) if accels else 0.0

        # Off-skin / HR zero detection
        hr_zeros = sum(1 for s in sorted_samples if s.heart_rate == 0)

        telemetry = analyze_window(sorted_samples)
        resp_eligible_s = sum(
            1 for s in sorted_samples
            if s.wearing and 35 <= s.heart_rate <= 120
            and s.dynamic_accel_g is not None and math.isfinite(s.dynamic_accel_g)
            and 0.0 <= s.dynamic_accel_g <= 0.06
        )
        spo2_readings = sum(1 for s in sorted_samples if s.spo2_candidate_status == "pct")
        spo2_sat = sum(1 for s in sorted_samples if s.spo2_candidate_status == "saturated")
        spo2_diag = sum(1 for s in sorted_samples if s.spo2_candidate_status == "diagnostic")
        # Diagnostic-only populations over the same canonical seconds as
        # firmware telemetry. Absence of a saturation flag alone is not
        # positive signal-quality evidence. Do not use these for physiology.
        optical_rows = _canonical_by_unix(sorted_samples)
        motion_contam_opt = reliable_opt = non_saturated = saturation_unknown = 0
        log_var_values: list[float] = []
        log_var_threshold = -5.2
        log_var_elevated = 0
        for row in optical_rows:
            lv = row.signal_quality_log_variance
            if lv is not None and math.isfinite(lv):
                log_var_values.append(lv)
                if lv >= log_var_threshold:
                    log_var_elevated += 1
            saturation = row.optical_saturated
            motion = row.dynamic_accel_g
            quality = row.optical_quality_raw
            psnr = row.available_psnr_a
            non_saturated += int(saturation is False)
            saturation_unknown += int(saturation is None)
            measured_motion = motion is not None and math.isfinite(motion) and motion >= 0
            contaminated = measured_motion and motion > 0.10 and (
                (quality is not None and quality < 120)
                or (psnr is not None and psnr <= 5)
                or saturation is True
            )
            if contaminated:
                motion_contam_opt += 1
            elif (row.wearing and measured_motion and saturation is False
                  and quality is not None and 120 <= quality <= 255
                  and psnr is not None and 5 < psnr <= 127):
                # Positive agreement of existing diagnostic indicators only.
                # No new thresholds, calibration, or scoring admission.
                reliable_opt += 1

        # Diagnostic state determination
        if total_samples < 60:
            status = DiagnosticStatus.INSUFFICIENT_DATA
            issues.append(f"Insufficient samples ({total_samples} < 60) for robust metric calculation.")
        elif packet_loss_pct > 35.0:
            status = DiagnosticStatus.PENDING_SYNC
            issues.append(
                f"Severe packet loss ({packet_loss_pct:.1f}%). Missing chunks require flash history synchronization."
            )
        elif rr_validity_pct < 65.0 and total_rr > 20:
            status = DiagnosticStatus.SENSOR_QUALITY_LOW
            issues.append(
                f"Low physiological RR validity rate ({rr_validity_pct:.1f}%). High optical motion artifact."
            )
        elif (hr_zeros / float(total_samples)) > 0.40:
            status = DiagnosticStatus.SENSOR_QUALITY_LOW
            issues.append(
                f"High off-skin ratio ({(hr_zeros / total_samples * 100.0):.1f}% zero HR readings). Band fit loose or off wrist."
            )
        else:
            status = DiagnosticStatus.VALID

        if gaps_gt_5s > 0:
            issues.append(f"Detected {gaps_gt_5s} data gaps exceeding 5 seconds (max gap: {max_gap:.1f}s).")
        if telemetry.optical.saturated_seconds > 0:
            issues.append(f"Optical saturation detected across {telemetry.optical.saturated_seconds} seconds.")
        if motion_contam_opt > 0:
            issues.append(f"Motion-contaminated optical PPG detected in {motion_contam_opt} seconds.")

        flat_pct = (
            round(telemetry.orientation.stationary_flat_fraction * 100.0, 2)
            if telemetry.orientation.stationary_flat_fraction is not None
            else None
        )

        return QualityReport(
            total_samples=total_samples,
            duration_seconds=round(duration_seconds, 1),
            expected_samples=expected_count,
            packet_loss_rate_pct=round(packet_loss_pct, 2),
            coverage_pct=round(coverage_pct, 2),
            rr_total_count=total_rr,
            rr_valid_count=valid_rr,
            rr_validity_rate_pct=round(rr_validity_pct, 2),
            max_gap_seconds=round(max_gap, 2),
            gaps_greater_than_5s=gaps_gt_5s,
            avg_dynamic_accel_g=round(avg_accel, 4) if avg_accel is not None else None,
            stillness_ratio_pct=round(stillness_pct, 2),
            hr_zero_count=hr_zeros,
            status=status,
            issues=issues,
            optical_quality_median=telemetry.optical.median_optical_quality_raw,
            optical_saturated_count=telemetry.optical.saturated_seconds,
            valid_psnr_a_count=telemetry.optical.valid_psnr_a_seconds,
            valid_psnr_b_count=telemetry.optical.valid_psnr_b_seconds,
            spectral_peak_cpm_median=(
                round(telemetry.optical.median_spectral_peak_cpm, 2)
                if telemetry.optical.median_spectral_peak_cpm is not None
                else None
            ),
            sw_step_override_count=telemetry.steps.software_mlp_override_seconds,
            stationary_flat_ratio_pct=flat_pct,
            orientation_change_5s_count=telemetry.orientation.orientation_change_5s_count,
            respiratory_eligible_seconds=resp_eligible_s,
            spo2_candidate_readings=spo2_readings,
            spo2_saturated_count=spo2_sat,
            spo2_diagnostic_count=spo2_diag,
            motion_contaminated_optical_seconds=motion_contam_opt,
            reliable_optical_seconds=reliable_opt,
            optical_assessed_seconds=len(optical_rows),
            optical_non_saturated_seconds=non_saturated,
            optical_saturation_unknown_seconds=saturation_unknown,
            optical_unqualified_seconds=len(optical_rows) - reliable_opt - motion_contam_opt,
            signal_quality_log_variance_median=(
                round(float(statistics.median(log_var_values)), 4)
                if log_var_values
                else None
            ),
            signal_quality_log_variance_assessed_seconds=len(log_var_values),
            signal_quality_log_variance_elevated_seconds=log_var_elevated,
            signal_quality_log_variance_threshold=log_var_threshold,
            pdaf_hr_sigma_bpm_median=(
                pdaf_hr_sigma_bpm(float(statistics.median(log_var_values)))
                if log_var_values
                else None
            ),
        )

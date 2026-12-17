"""Deterministic tests for verified R18/R22 firmware decoders and telemetry aggregation."""

import math
import struct
import unittest

from whoop.accuracy.quality import SensorQualityMonitor
from whoop.firmware_telemetry import analyze_window
from whoop.records import (
    RecordHeader,
    V18Sample,
    V22ResearchRecord,
    V22Tag6WireFields,
    decode_v18,
)

AUX_OFFSETS = (24, 26, 27, 30, 31, 32, 53, 54, 56, 97, 98, 99)


def _v18_sample(
    unix: int,
    *,
    gx: float = 0.0,
    gy: float = 0.0,
    gz: float = 1.0,
    dyn: float = 0.01,
    steps: int = 0,
    cadence: int = 0,
    gait: int = 0,
    opt_q: int = 210,
    spectral_bin: int = 0,
    sw_override: int = 0,
    psnr_a: int = 18,
    psnr_b: int = 20,
    status0: int = 0x0000,
    status1: int = 0x0001,
    status2: int = 0x0002,
) -> V18Sample:
    raw_by_offset = {
        24: 0,
        26: 0,
        27: 0,
        30: 0,
        31: 0,
        32: opt_q,
        53: 0,
        54: 0,
        56: sw_override,
        97: spectral_bin,
        98: 64,
        99: 80,
    }
    aux_bytes = tuple(raw_by_offset[off] for off in AUX_OFFSETS)
    return V18Sample(
        header=RecordHeader(version=18, flags=0x80, record_index=unix, unix=unix, subsec_q15=0),
        heart_rate=62,
        rr_intervals_ms=[950],
        dynamic_accel_g=dyn,
        gravity_g=(gx, gy, gz),
        step_motion_counter=steps,
        step_cadence=cadence,
        activity_class=gait,
        skin_temp_c=34.1,
        psnr_b=psnr_b,
        psnr_a=psnr_a,
        status_word=status0,
        status_word_1=status1,
        status_word_2=status2,
        auxiliary_diagnostic_bytes=aux_bytes,
    )


class TestFirmwareMotionTelemetry(unittest.TestCase):
    def test_v18_wire_decode_exposes_spectral_peak_optical_quality_and_step_provenance(self):
        inner = bytearray(112)
        inner[0] = 0x2F
        inner[1] = 18
        struct.pack_into("<I", inner, 3, 12)  # record_index
        struct.pack_into("<I", inner, 7, 1_790_000_000)
        inner[14] = 68
        inner[15] = 1
        struct.pack_into("<H", inner, 16, 880)
        inner[32] = 198
        struct.pack_into("<f", inner, 33, 0.04)
        struct.pack_into("<fff", inner, 37, 0.02, -0.05, 0.99)
        struct.pack_into("<H", inner, 49, 120)
        inner[51] = 84
        inner[55] = 1
        inner[56] = 0x10
        struct.pack_into("<h", inner, 65, 3420)
        inner[73] = 0x20
        inner[97] = 160  # bin 160 * 0.732421875 = 117.1875 cpm
        inner[98] = 40
        inner[99] = 48
        inner[100] = 22
        inner[101] = 24
        sample = decode_v18(bytes(inner))
        self.assertIsNotNone(sample)
        assert sample is not None
        self.assertEqual(sample.optical_quality_raw, 198)
        self.assertEqual(sample.spectral_peak_bin, 160)
        self.assertAlmostEqual(sample.spectral_peak_cpm, 160 * 25.0 / 2048.0 * 60.0, places=6)
        self.assertEqual(sample.step_source_provenance, "software_mlp")
        self.assertEqual(sample.writer_mean_b_quantization.source_lower_inclusive, 5.0)
        self.assertEqual(sample.writer_mean_a_quantization.source_lower_inclusive, 6.0)

    def test_v22_tag6_acceleration_scaling_and_peak_jerk(self):
        # 25 samples alternating (0, 0, 4096) = 1.0g and (0, 0, 5120) = 1.25g -> jerk = 0.25g
        xs = tuple([0] * 25)
        ys = tuple([0] * 25)
        zs = tuple(4096 if i % 2 == 0 else 5120 for i in range(25))
        tag6 = V22Tag6WireFields(
            prefix_halfword_raw=0,
            prefix_byte_raw=0,
            acceleration_axes_raw=(xs, ys, zs),
            axis_activity_counters_raw=(1, 2, 3),
            suffix_byte_raw=0,
            suffix_halfword_raw=0,
            opaque_tail=b"\x00\x00",
        )
        mean_g = tag6.mean_gravity_g
        self.assertIsNotNone(mean_g)
        assert mean_g is not None
        self.assertAlmostEqual(mean_g[2], (1.0 * 13 + 1.25 * 12) / 25.0, places=4)
        self.assertAlmostEqual(tag6.dynamic_accel_peak_jerk_g, 0.25, places=4)

    def test_orientation_transitions_suppress_timestamp_gaps(self):
        # 0..4 flat (x=0,y=0), then gap at 5..9, then 10..15 shifted (x=0.5,y=0.5).
        # The gap prevents pairing t=10 with t=5 (missing), and within 10..15 pairs deltas are 0.
        first_run = [_v18_sample(t, gx=0.0, gy=0.0, gz=1.0) for t in range(5)]
        second_run = [_v18_sample(10 + t, gx=0.5, gy=0.5, gz=0.7) for t in range(6)]
        summary = analyze_window(first_run + second_run)
        self.assertEqual(summary.orientation.valid_gravity_seconds, 11)
        self.assertEqual(summary.orientation.stationary_flat_seconds, 5)
        self.assertEqual(summary.orientation.evaluable_five_second_pairs, 1)
        self.assertEqual(summary.orientation.orientation_change_5s_count, 0)

        # Contiguous 11 seconds with an actual 5s shift at t=5 triggers orientation change.
        contiguous = first_run + [_v18_sample(5 + t, gx=0.35, gy=0.0, gz=0.93) for t in range(6)]
        summary2 = analyze_window(contiguous)
        self.assertGreater(summary2.orientation.orientation_change_5s_count, 0)

    def test_step_provenance_separates_hw_edmp_and_sw_mlp_and_optical_sentinels(self):
        rows = [
            _v18_sample(100, steps=10, gait=1, sw_override=0, spectral_bin=100, psnr_a=-128),
            _v18_sample(101, steps=22, gait=1, sw_override=0, spectral_bin=120, status0=0x1000),
            _v18_sample(102, steps=30, gait=0, sw_override=0x10, spectral_bin=0, psnr_a=14),
        ]
        summary = analyze_window(rows)
        self.assertEqual(summary.steps.total_step_delta, 20)
        self.assertEqual(summary.steps.hardware_edmp_step_delta, 12)
        self.assertEqual(summary.steps.software_mlp_override_step_delta, 8)
        self.assertEqual(summary.steps.walk_gait_seconds, 2)
        self.assertEqual(summary.optical.saturated_seconds, 1)
        self.assertEqual(summary.optical.valid_psnr_a_seconds, 2)
        self.assertAlmostEqual(summary.optical.median_psnr_a, 16.0, places=4)
        self.assertEqual(summary.optical.nonzero_spectral_peak_seconds, 2)
        self.assertAlmostEqual(summary.optical.median_spectral_peak_cpm, 110.0 * 0.732421875, places=4)

    def test_v22_tag5_dedup_tag8_opacity_and_sensor_quality_monitor_integration(self):
        hdr = RecordHeader(version=22, flags=0x80, record_index=1, unix=500, subsec_q15=0)
        tag5_body = bytearray(163)
        tag5_body[0] = 5
        tag5_body[1] = 0
        tag5 = V22ResearchRecord(header=hdr, tag=5, raw_body=bytes(tag5_body))
        tag8_body = bytearray(163)
        tag8_body[0] = 8
        tag8 = V22ResearchRecord(header=hdr, tag=8, raw_body=bytes(tag8_body))
        self.assertTrue(tag5.is_optical_ring_copy_of_r26)
        self.assertTrue(tag8.is_unsupported_opaque_tag8)

        samples = [
            _v18_sample(1_000 + i, gx=0.0, gy=0.0, steps=i, sw_override=(0x10 if i < 10 else 0), spectral_bin=110, status0=(0x1000 if i == 0 else 0))
            for i in range(65)
        ]
        report = SensorQualityMonitor().assess_samples(samples)
        self.assertEqual(report.optical_quality_median, 210.0)
        self.assertEqual(report.optical_saturated_count, 1)
        self.assertEqual(report.sw_step_override_count, 10)
        self.assertAlmostEqual(report.spectral_peak_cpm_median, round(110.0 * 0.732421875, 2), places=2)
        self.assertEqual(report.respiratory_eligible_seconds, 65)
        self.assertTrue(any("Optical saturation" in msg for msg in report.issues))


if __name__ == "__main__":
    unittest.main()

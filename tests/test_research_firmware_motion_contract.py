"""Unit, hardening, and optional physical capture replay tests for research_firmware_motion_contract."""

from __future__ import annotations

import os
from pathlib import Path
import struct
import unittest

from whoop import research_firmware_motion_contract as contract
from whoop.framing import GEN4_PROFILE, GEN5_PROFILE, build_frame


def _build_synthetic_r18_inner(*, unix: int = 1797329000, spectral_hz: float = 1.5, pkt_type: int = 0x2F) -> bytearray:
    inner = bytearray(112)
    inner[0] = pkt_type
    inner[1] = 18
    inner[2] = 0x00
    struct.pack_into("<IIH", inner, 3, 42, unix, 0)
    inner[14] = 74
    inner[15] = 0
    # SLEEPFLAG bits 29..30 of output+4 -> inner[24:28], bits 5..6 of inner[27] = state 1 (STILL)
    inner[24] = 0xA5
    inner[27] = 1 << 5
    # Optical signal quality u8 at inner[32] (full frame offset 40 in Gen5, 36 in Gen4)
    inner[32] = 204
    struct.pack_into("<ffff", inner, 33, 0.25, 0.02, -0.04, 0.99)
    struct.pack_into("<H", inner, 49, 120)
    inner[51] = 96
    inner[55] = 1  # WALK
    inner[56] = 0x10  # SW step override bit
    inner[97] = contract.encode_r18_spectral_motion_byte(spectral_hz)
    inner[98] = 80
    inner[99] = 64
    inner[100] = 0x80  # int8(-128) uninitialized sentinel
    inner[101] = 14
    return inner


def _build_synthetic_r21_inner(*, unix: int = 1797329000, seq: int = 1, pkt_type: int = 0x2F) -> bytearray:
    inner = bytearray(1232)
    inner[0] = pkt_type
    inner[1] = 21
    inner[2] = 0
    struct.pack_into("<II", inner, 3, seq, unix)
    # R21 metadata: writer fixed fields + 100 accel/gyro samples at 100 Hz
    struct.pack_into("<H", inner, 16, 100)
    struct.pack_into("<H", inner, 622, 100)
    return inner


class FirmwareMotionContractTests(unittest.TestCase):
    def test_json_contract_and_utilization_matrix_schemas(self) -> None:
        doc = contract.load_motion_feature_contract()
        assert doc["schema_version"] == "maverick-50.41-motion-contract-v3"
        assert doc["reference_firmware"]["version"] == "50.41.1.0"
        assert doc["reference_firmware"]["binary_size_bytes"] == 1_734_960
        assert (
            doc["reference_firmware"]["binary_sha256"]
            == "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
        )
        assert doc["installed_mg_target"]["local_firmware_archive_available"] is False
        assert doc["installed_mg_target"]["cross_version_equivalence_assumed"] is False
        assert all(m["is_general_sport_classifier"] is False for m in doc["firmware_models_and_fsms"])
        assert set(doc["pr640_handoff_mapping"].keys()) == {
            "R21_HYBRID_DOMAIN",
            "MOTION_DOMAIN",
            "JOINT_DOMAIN",
        }
        assert doc["phase3_validation_summary"]["physical_r18_r21_cross_validation"]["paired_seconds_count"] == 20790

        matrix = contract.load_utilization_matrix()
        assert matrix["schema_version"] == "strap-firmware-utilization-matrix-v1"
        assert len(matrix["entries"]) == matrix["summary"]["total_entries"]
        assert all(
            {"id", "revision", "packet_field", "firmware_producer", "python_decoder", "ios_decoder", "persistence", "consumers", "validation_status", "remaining_opportunity"}
            <= set(entry.keys())
            for entry in matrix["entries"]
        )

    def test_spectral_equation_matches_bin_quantization_and_255_saturation(self) -> None:
        # 25 Hz / 2048 pts = 0.732421875 cpm/bin -> 90 cpm (1.5 Hz) = bin 123 (rounded from 122.88)
        b_15hz = contract.encode_r18_spectral_motion_byte(1.5)
        assert b_15hz == 123
        dec = contract.decode_r18_spectral_motion_byte(b_15hz)
        assert dec["fft_bin_index"] == 123
        self.assertAlmostEqual(dec["dominant_cpm"], 123 * 0.732421875, places=6)
        assert dec["is_saturated"] is False
        assert dec["is_absent_or_gated"] is False
        assert dec["is_below_harmonic_floor"] is False

        # Saturation at clamp_u8(round(bin)) = 255 bins (186.77 cpm / 3.1128 Hz)
        assert contract.encode_r18_spectral_motion_byte(3.5) == 255
        sat_dec = contract.decode_r18_spectral_motion_byte(255)
        assert sat_dec["is_saturated"] is True
        self.assertAlmostEqual(sat_dec["wire_saturation_max_cpm"], 186.767578125, places=6)

        # Sentinel 0 and harmonic floor < 21 bins
        assert contract.encode_r18_spectral_motion_byte(0.0) == 0
        assert contract.encode_r18_spectral_motion_byte(float("nan")) == 0
        assert contract.encode_r18_spectral_motion_byte(-2.0) == 0
        assert contract.decode_r18_spectral_motion_byte(0)["is_absent_or_gated"] is True
        assert contract.decode_r18_spectral_motion_byte(15)["is_below_harmonic_floor"] is True

        with self.assertRaises(ValueError):
            contract.decode_r18_spectral_motion_byte(256)
        with self.assertRaises(ValueError):
            contract.decode_r18_spectral_motion_byte(True)  # type: ignore[arg-type]

    def test_quantizers_clamp_u8_u8q_and_s8q(self) -> None:
        assert contract.clamp_u8(-5) == 0
        assert contract.clamp_u8(140) == 140
        assert contract.clamp_u8(573) == 255
        assert contract.float_to_u8_q(10.0, 3) == 80
        assert contract.float_to_u8_q(40.0, 3) == 255
        assert contract.float_to_s8_q(-200.0, 0) == -128
        assert contract.float_to_s8_q(200.0, 0) == 127

    def test_compute_r18_accel_stats_float32_rail_partial_and_validation(self) -> None:
        samples = [(0, 0, 4096)] * 50 + [(0, 0, 6144)] * 30  # 80 samples -> last-sample hold for 80..99
        stats = contract.compute_r18_accel_stats(samples, arithmetic="float32")
        assert stats["input_sample_count"] == 80
        assert stats["measured_samples"] == 80
        assert stats["repeated_samples"] == 20
        assert stats["is_partial_window"] is True
        assert stats["rail_clipped_axes"] == 0
        self.assertAlmostEqual(stats["dynamic_accel_g"], 0.5, places=6)
        self.assertAlmostEqual(stats["gravity_g"][2], 1.25, places=6)
        self.assertLess(stats["precision_audit"]["dynamic_accel_diff_g"], 1e-6)

        # Rail-clipped detection
        rail_stats = contract.compute_r18_accel_stats([(32767, -32768, 0)] * 100)
        assert rail_stats["rail_clipped_axes"] == 200
        assert rail_stats["rail_clipped_samples"] == 100

        with self.assertRaises(ValueError):
            contract.compute_r18_accel_stats([])
        with self.assertRaises(ValueError):
            contract.compute_r18_accel_stats([(40000, 0, 0)])
        with self.assertRaises(ValueError):
            contract.compute_r18_accel_stats([(0, 0, 0)], arithmetic="decimal")

    def test_orientation_stillness_indicators_and_gap_rejection(self) -> None:
        flat = contract.compute_orientation_stillness_indicators(
            (0.09, -0.49, 0.87),
            (0.0, 0.0, 1.0),
            unix_s=1005,
            prev_unix_s=1000,
        )
        assert flat["stationary_flat"] is True
        assert flat["gap_detected"] is False
        assert flat["orientation_changed_5s"] is True  # |dy|=0.49 >= 0.12

        # Discontinuous timestamp gap (e.g. +20s) suppresses orientation change rather than synthesizing false delta
        gapped = contract.compute_orientation_stillness_indicators(
            (0.09, -0.49, 0.87),
            (0.0, 0.0, 1.0),
            unix_s=1020,
            prev_unix_s=1000,
        )
        assert gapped["gap_detected"] is True
        assert gapped["orientation_changed_5s"] is None

        with self.assertRaises(ValueError):
            contract.compute_orientation_stillness_indicators((float("nan"), 0.0, 1.0))

    def test_format1_and_format2_framing_and_strict_packet_filtering(self) -> None:
        r18_inner = bytes(_build_synthetic_r18_inner(spectral_hz=1.5))
        frame_f1 = build_frame(r18_inner, GEN5_PROFILE)
        dis_f1 = contract.disambiguate_r18_byte_32(frame_f1)
        assert dis_f1["framing_profile"] == "gen5"
        assert dis_f1["full_frame_byte_32"] == 0xA5
        assert dis_f1["frame_32_equals_inner_24"] is True
        assert dis_f1["inner_offset_32_optical_quality_u8"] == 204
        assert dis_f1["full_frame_offset_for_inner_32"] == 40

        frame_f2 = build_frame(r18_inner, GEN4_PROFILE)
        dis_f2 = contract.disambiguate_r18_byte_32(frame_f2)
        assert dis_f2["framing_profile"] == "gen4"
        assert dis_f2["inner_offset_32_optical_quality_u8"] == 204
        assert dis_f2["full_frame_offset_for_inner_32"] == 36

        # Corrupt header CRC must fail
        bad_hdr = bytearray(frame_f1)
        bad_hdr[6] ^= 0xFF
        with self.assertRaises(ValueError):
            contract.disambiguate_r18_byte_32(bytes(bad_hdr))

        # Stream containing: Format-1 R18, Format-2 R18, Format-1 R21 x2 with a 10s gap, and CMD_ACK (0x24) masquerading as rev=18
        r21_a = build_frame(bytes(_build_synthetic_r21_inner(unix=2000, seq=1)), GEN5_PROFILE)
        r21_b = build_frame(bytes(_build_synthetic_r21_inner(unix=2010, seq=2)), GEN5_PROFILE)
        fake_ack = build_frame(bytes(_build_synthetic_r18_inner(pkt_type=0x24)), GEN5_PROFILE)
        corrupt_pld = bytearray(frame_f1)
        corrupt_pld[-1] ^= 0x55
        stream = frame_f1 + frame_f2 + r21_a + r21_b + fake_ack + bytes(corrupt_pld)

        scan = contract.scan_framed_stream(stream, framing="auto")
        assert scan["framing_mode_counts"]["format1_gen5"] == 4
        assert scan["framing_mode_counts"]["format2_gen4"] == 1
        assert scan["payload_crc_failures"] >= 1
        assert scan["rejected_packet_type_mismatch"] == 1
        assert scan["r18_frames"] == 2
        assert scan["r21_frames"] == 2
        assert scan["r21_timestamp_gaps"] == 1

    def test_pr640_full_adapter_and_ablation_framework(self) -> None:
        r18_rows = [
            contract.decode_r18_motion_summary(bytes(_build_synthetic_r18_inner(unix=3000 + i, spectral_hz=2.0)))
            for i in range(10)
        ]
        adapter = contract.extract_pr640_full_adapter_features(
            r18_rows,
            r21_accel_xyz_blocks=[[(0, 0, 4096)] * 50 + [(0, 0, 6144)] * 50],
            r21_gyro_xyz_blocks=[[(10, -20, 30)] * 100],
        )
        kin = adapter["kinematic_features"]
        qual = adapter["signal_quality_features"]
        assert adapter["window_seconds"] == 10
        assert kin["sw_step_override_fraction"] == 1.0
        assert kin["walk_fraction"] == 1.0
        assert kin["r18_spectral_valid_fraction"] == 1.0
        assert kin["r21_gyro_rms_dps"] is not None and kin["r21_gyro_rms_dps"] > 0.0
        assert qual["mean_optical_quality_u8"] == 204.0
        assert qual["mean_psnr_a"] == 14.0

        # Deterministic labelled ablation check (synthetic separable classes)
        dataset = []
        for i in range(10):
            dataset.append(("active", {"dyn": 0.4 + 0.01 * i, "noise": 0.1 if i % 2 else -0.1}))
            dataset.append(("rest", {"dyn": 0.02 + 0.002 * i, "noise": -0.1 if i % 2 else 0.1}))
        ab = contract.evaluate_feature_ablation(dataset, positive_label="active", cv_folds=5)
        assert ab["baseline"]["f1"] == 1.0
        assert ab["leave_one_out"]["dyn"]["delta_f1"] < 0.0

    def test_optional_local_mg_50_44_capture_replay(self) -> None:
        mg_log = Path(
            os.environ.get(
                "WHOOP_MG_CAPTURE_LOG",
                r"C:\STRAP-MCP\diagnostics\mg-activity-motion-20261215-153303.log",
            )
        )
        if not mg_log.exists():
            self.skipTest("Local physical MG 50.44.1.0 capture log not present")
        res = contract.replay_mg_capture_log(mg_log)
        assert res["framing_mode_counts"]["format1_gen5"] == 20
        assert res["framing_mode_counts"]["format2_gen4"] == 0
        assert res["header_crc_failures"] == 0
        assert res["payload_crc_failures"] == 0
        assert res["r21_timestamp_gaps"] == 0
        assert res["r21_frames"] == 12
        assert res["r21_valid_timestamps"] == 12
        assert res["r21_writer_fixed_fields_match_count"] == 12
        assert res["r21_monotonic_record_index"] is True
        assert res["r21_sample_counts_tail"][-1] == (100, 100)

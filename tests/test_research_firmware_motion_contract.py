"""Unit and optional physical capture replay tests for research_firmware_motion_contract."""

from __future__ import annotations

import os
from pathlib import Path
import struct
import unittest

from whoop import research_firmware_motion_contract as contract


def _build_synthetic_r18_inner() -> bytearray:
    inner = bytearray(112)
    inner[0] = 0x2F
    inner[1] = 18
    inner[2] = 0x00
    struct.pack_into("<IIH", inner, 3, 42, 1797329000, 0)
    inner[14] = 74
    inner[15] = 0
    # SLEEPFLAG bits 29..30 of output+4 -> inner[24:28], bits 5..6 of inner[27] = state 1 (STILL)
    inner[24] = 0xA5
    inner[27] = 1 << 5
    # Optical signal quality u8 at inner[32] (full frame offset 40)
    inner[32] = 204
    struct.pack_into("<ffff", inner, 33, 0.25, 0.02, -0.04, 0.99)
    struct.pack_into("<H", inner, 49, 120)
    inner[51] = 96
    inner[55] = 1  # WALK
    inner[56] = 0x10  # SW step override bit
    inner[97] = contract.encode_r18_spectral_motion_byte(2.0)  # 120 cpm
    inner[98] = 80
    inner[99] = 64
    inner[100] = 0x80  # int8(-128) uninitialized sentinel
    inner[101] = 14
    return inner


class FirmwareMotionContractTests(unittest.TestCase):
    def test_json_contract_integrity_and_schema(self) -> None:
        doc = contract.load_motion_feature_contract()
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

    def test_compute_r18_accel_stats_uses_max_adjacent_magnitude_delta_and_last_hold(self) -> None:
        # Constant magnitude then one single step jump of +0.5 g (2048 LSB) on z
        samples = [(0, 0, 4096)] * 50 + [(0, 0, 6144)] * 30  # 80 samples -> last-sample hold for 80..99
        stats = contract.compute_r18_accel_stats(samples)
        assert stats["input_sample_count"] == 80
        assert stats["padded_sample_count"] == 100
        self.assertAlmostEqual(stats["dynamic_accel_g"], 0.5, places=6)
        # Mean z uses 50*1.0 + 50*1.5 = 1.25 g due to last-sample hold
        self.assertAlmostEqual(stats["gravity_g"][2], 1.25, places=6)

        with self.assertRaises(ValueError):
            contract.compute_r18_accel_stats([])

    def test_orientation_stillness_indicators_exact_thresholds(self) -> None:
        flat = contract.compute_orientation_stillness_indicators((0.09, -0.49, 0.87), (0.0, 0.0, 1.0))
        assert flat["stationary_flat"] is True
        assert flat["orientation_changed_5s"] is True  # |dy|=0.49 >= 0.12

        non_flat = contract.compute_orientation_stillness_indicators((0.11, 0.05, 0.99), (0.0, 0.0, 1.0))
        assert non_flat["stationary_flat"] is False  # |x| >= 0.10
        assert non_flat["orientation_changed_5s"] is False  # |dx|=0.11 < 0.20 and |dy|=0.05 < 0.12

    def test_r18_byte32_disambiguation_and_optical_stats(self) -> None:
        inner = bytes(_build_synthetic_r18_inner())
        frame = b"\xaa\x01\x74\x00\x00\x00\x00\x00" + inner + b"\x00\x00\x00\x00"
        dis = contract.disambiguate_r18_byte_32(frame)
        assert dis["full_frame_byte_32"] == 0xA5
        assert dis["frame_32_equals_inner_24"] is True
        assert dis["inner_offset_32_optical_quality_u8"] == 204
        assert dis["full_frame_offset_for_inner_32"] == 40

        summary = contract.decode_r18_motion_summary(inner)
        assert summary["sw_step_override_active"] is True
        assert summary["gait_class_label"] == "WALK"
        assert summary["sleepflag_label"] == "STILL"
        assert summary["optical_quality_u8"] == 204
        assert summary["optical_stats_98_101"]["psnr_b"] is None
        assert summary["optical_stats_98_101"]["psnr_a"] == 14
        self.assertAlmostEqual(summary["optical_stats_98_101"]["mean_b_scaled"], 10.0, places=6)
        self.assertAlmostEqual(summary["spectral_peak"]["dominant_cpm"], 120.0, delta=2.5)

        with self.assertRaises(ValueError):
            contract.decode_r18_spectral_motion_byte(256)

    def test_pr640_handoff_bridge_outputs_finite_summary(self) -> None:
        block_a = [(0, 0, 4096)] * 100
        block_b = [(1024, 0, 4096)] * 100
        feats = contract.extract_pr640_handoff_features(
            [block_a, block_b],
            r18_spectral_bytes=[53, 53],
            r18_sw_step_flags=[True, False],
        )
        assert feats["r21_block_count"] == 2
        self.assertAlmostEqual(feats["stationary_flat_fraction"], 0.5, places=6)
        self.assertAlmostEqual(feats["sw_step_override_fraction"], 0.5, places=6)
        assert feats["mean_r18_spectral_cpm"] is not None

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
        assert res["r21_frames"] == 12
        assert res["r21_valid_timestamps"] == 12
        assert res["r21_writer_fixed_fields_match_count"] == 12
        assert res["r21_monotonic_record_index"] is True
        assert res["r21_sample_counts_tail"][-1] == (100, 100)

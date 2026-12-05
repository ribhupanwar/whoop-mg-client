"""Tests for Step Intelligence & Automatic Activity Accuracy V2."""

import math
import random
import struct
import unittest

from whoop.step_intelligence_v2 import (
    decode_event_124_opaque,
    estimate_steps_adaptive,
    is_valid_gyro_sample,
)


def _synthetic_walk(
    seconds: int, spm: float, fs: float = 100.0
) -> tuple[list[float], list[float], list[bool]]:
    freq = spm / 60.0
    n = int(seconds * fs)
    mag = []
    gyro = []
    valid = []
    for i in range(n):
        t = i / fs
        ax = 0.94 + 0.20 * math.sin(2 * math.pi * freq * t) + 0.06 * math.sin(2 * math.pi * (freq / 2.0) * t)
        ay = 0.35 + 0.12 * math.sin(2 * math.pi * (freq / 2.0) * t)
        az = 0.08 * math.cos(2 * math.pi * (freq / 2.0) * t)
        mag.append(math.sqrt(ax * ax + ay * ay + az * az))
        gx = 30.0 * math.sin(2 * math.pi * (freq / 2.0) * t)
        gz = 90.0 * math.sin(2 * math.pi * freq * t)
        gyro.append(math.sqrt(gx * gx + gz * gz))
        valid.append(True)
    return mag, gyro, valid


class TestStepIntelligenceV2(unittest.TestCase):
    def test_asymmetric_cadences_from_65_to_180_spm_within_two_percent(self):
        for spm in (65, 80, 100, 120, 140, 160, 180):
            mag, gyro, valid = _synthetic_walk(60, spm)
            res = estimate_steps_adaptive(mag, 100.0, gyro_speed_dps=gyro, gyro_valid=valid)
            pct_err = abs(res.steps - spm) / spm * 100.0
            self.assertLessEqual(pct_err, 2.0, f"spm={spm} got={res.steps}")

    def test_stationary_and_short_hand_shakes_produce_zero_steps(self):
        self.assertEqual(estimate_steps_adaptive([1.0] * 4000, 100.0).steps, 0)
        rng = random.Random(7)
        burst_mag = [
            1.0 + (0.35 * math.sin(i / 5.0) if 1000 <= i < 1150 else rng.gauss(0, 0.005))
            for i in range(3000)
        ]
        self.assertEqual(estimate_steps_adaptive(burst_mag, 100.0).steps, 0)

    def test_gyro_rail_sample_validation_and_exclusion(self):
        self.assertFalse(is_valid_gyro_sample(-2000.0, -2000.0, -2000.0))
        self.assertFalse(is_valid_gyro_sample(2000.0, 0.0, 0.0))
        self.assertTrue(is_valid_gyro_sample(45.0, -12.0, 90.0))

        mag, gyro, valid = _synthetic_walk(20, 68.0)
        for i in range(4):
            gyro[i] = 3464.1
            valid[i] = False
        res = estimate_steps_adaptive(mag, 100.0, gyro_speed_dps=gyro, gyro_valid=valid)
        self.assertGreaterEqual(res.steps, 21)
        self.assertLessEqual(res.steps, 24)

    def test_streaming_eleven_second_window_credits_interior_seconds(self):
        mag, gyro, valid = _synthetic_walk(20, 108.0)
        res = estimate_steps_adaptive(mag[:1100], 100.0, gyro_speed_dps=gyro[:1100], gyro_valid=valid[:1100])
        self.assertEqual([w[0] for w in res.qualified_windows], list(range(2, 10)))

    def test_decode_event_124_opaque_preserves_fields_without_semantics(self):
        inner = bytearray(24)
        inner[0] = 0x30
        inner[1] = 32
        inner[2] = 124
        inner[3] = 0
        struct.pack_into("<I", inner, 4, 1796465609)
        struct.pack_into("<I", inner, 8, 798228)
        inner[12:16] = bytes([0x01, 0x01, 0x01, 0x03])
        struct.pack_into("<I", inner, 16, 441)
        struct.pack_into("<f", inner, 20, 0.3)
        rec = decode_event_124_opaque(bytes(inner))
        self.assertIsNotNone(rec)
        self.assertEqual(rec.event_id, 124)
        self.assertEqual(rec.unix, 1796465609)
        self.assertEqual(rec.opaque_u32_16, 441)
        self.assertAlmostEqual(rec.opaque_f32_20, 0.3, places=5)


if __name__ == "__main__":
    unittest.main()

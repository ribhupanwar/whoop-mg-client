import math
import struct
import unittest

from tools.firmware_psnr_math import (
    COEFFICIENT_WORDS, FIRMWARE_SHA256, LOG_EPSILON, NOISE_CONSTANT, ROW1_WORDS, inspect_psnr_math,
)


def inspect(group, mean, numerator, sha=FIRMWARE_SHA256):
    return inspect_psnr_math(group, mean, numerator, reference_image_sha256=sha)


class FirmwarePSNRMathTests(unittest.TestCase):
    def test_exact_observed_constant_bits(self):
        self.assertEqual(struct.pack("<f", NOISE_CONSTANT).hex(), "9963b42a")
        self.assertEqual(struct.pack("<f", LOG_EPSILON).hex(), "ffe6db2e")
        self.assertEqual(ROW1_WORDS, (0x375A1A93, 0x38F59395, 0x3827C5AC, 0x3F800000))

    def test_noise_model_and_twenty_log_amplitude(self):
        a, b, c, d = [struct.unpack("<f", struct.pack("<I", w))[0] for w in ROW1_WORDS]
        m = 125.0
        expected = d * (a**2 * m**2 + NOISE_CONSTANT / b * m + c**2)
        obs = inspect(1, m, expected * 100.0)
        self.assertAlmostEqual(obs.noise_model_raw, expected, places=15)
        self.assertAlmostEqual(obs.power_ratio_raw, 100.0)
        self.assertAlmostEqual(obs.psnr_db_reference, 20.0, places=8)

    def test_zero_ratio_is_log_floor_not_validity_flag(self):
        obs = inspect(1, 0, 0)
        self.assertEqual(obs.power_ratio_raw, 0.0)
        self.assertAlmostEqual(obs.psnr_db_reference, 20 * math.log10(LOG_EPSILON))

    def test_all_six_rows_and_exact_words(self):
        common = (0x37D1B717, 0x3875C945, 0x38BCBE62, 0x3F800000)
        self.assertEqual(COEFFICIENT_WORDS, (common, ROW1_WORDS, common, common, common, common))
        for group, words in enumerate(COEFFICIENT_WORDS):
            a, b, c, d = [struct.unpack("<f", struct.pack("<I", w))[0] for w in words]
            noise = (a*a*125*125 + NOISE_CONSTANT/b*125 + c*c)*d
            obs = inspect(group, 125, noise*100)
            self.assertEqual(obs.group_index, group)
            self.assertAlmostEqual(obs.psnr_db_reference, 20, places=8)

    def test_out_of_range_groups_and_wrong_image_rejected(self):
        for group in (-1, 6, True, 1.0):
            self.assertIsNone(inspect(group, 1, 1))
        self.assertIsNone(inspect(1, 1, 1, "other"))

    def test_bad_or_overflowing_inputs(self):
        for m, n in ((-1, 1), (1, -1), (float("nan"), 1), (1, float("inf")),
                     (1e308, 1), (10**1000, 1), (True, 1), ("1", 1), (1, 1e308)):
            self.assertIsNone(inspect(1, m, n))


if __name__ == "__main__":
    unittest.main()

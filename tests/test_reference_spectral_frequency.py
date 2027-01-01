from collections import Counter
from fractions import Fraction
import unittest

from whoop.reference_spectral_frequency import (
    BIN_CYCLES_PER_MINUTE, BIN_HZ, reference_axis_pair_mean,
    reference_coordinate_bounds, reference_grid_metadata,
    count_reference_spectral_gait,
)


class ReferenceSpectralFrequencyTests(unittest.TestCase):
    def test_exact_grid_and_all_wire_codes(self):
        self.assertEqual(BIN_HZ, Fraction(25, 2048))
        self.assertEqual(BIN_CYCLES_PER_MINUTE, Fraction(375, 512))
        self.assertIsNone(reference_coordinate_bounds(0))
        for raw in range(1, 255):
            self.assertEqual(reference_coordinate_bounds(raw), (raw * BIN_HZ,) * 2)
        self.assertEqual(reference_coordinate_bounds(255), (255 * BIN_HZ, None))
        for bad in (-1, 256, 2.5, True):
            with self.assertRaises(ValueError):
                reference_coordinate_bounds(bad)

    def test_pair_agreement_tolerance_order_and_missing(self):
        for i in range(1, 1024):
            self.assertEqual(reference_axis_pair_mean(i, i), float(i))
            self.assertIsNone(reference_axis_pair_mean(i, 0))
            self.assertIsNone(reference_axis_pair_mean(0, i))
        self.assertEqual(reference_axis_pair_mean(10, 14), 12.0)
        self.assertIsNone(reference_axis_pair_mean(10, 15))
        self.assertIsNone(reference_axis_pair_mean(62, 67))
        self.assertEqual(reference_axis_pair_mean(67, 62), 64.5)
        self.assertEqual(reference_axis_pair_mean(200, 208), 204.0)
        self.assertIsNone(reference_axis_pair_mean(200, 209))
        for bad in (-1, 1024, 1.5, True):
            with self.assertRaises(ValueError):
                reference_axis_pair_mean(bad, 10)

    def test_raw_joint_counts_preserve_full_cadence_word(self):
        counts = Counter()
        for code in range(256):
            for gait in (0, 1, 2, 3, 255):
                for word in (0, 1, 254, 255, 256, 65535):
                    inner = bytearray(112)
                    inner[:2] = b"\x2f\x12"
                    inner[97], inner[55] = code, gait
                    inner[51:53] = word.to_bytes(2, "little")
                    count_reference_spectral_gait(inner, counts)
        self.assertEqual(counts["reference_spectral_gait_occurrences"], 7680)
        self.assertEqual(counts["reference_spectral_zero_gait_2_cadence_wide"], 2)
        self.assertEqual(counts["reference_spectral_interior_gait_other_cadence_byte"], 508)
        self.assertEqual(counts["reference_spectral_ceiling_gait_255_cadence_ff"], 1)
        before = counts.copy()
        count_reference_spectral_gait(b"\x2b\x12" + bytes(110), counts)
        count_reference_spectral_gait(b"\x2f\x12" + bytes(109), counts)
        self.assertEqual(counts, before)

    def test_metadata_does_not_claim_capture_or_metric(self):
        meta = reference_grid_metadata()
        self.assertEqual(meta["reference_real_fft_points"], 2048)
        self.assertEqual(meta["reference_bin_cycles_per_minute"], 0.732421875)
        self.assertTrue(meta["comparison_only"])
        self.assertFalse(meta["capture_provenance_verified"])
        self.assertFalse(meta["physical_frequency_verified"])
        self.assertFalse(meta["cadence_or_heart_rate_verified"])


if __name__ == "__main__":
    unittest.main()

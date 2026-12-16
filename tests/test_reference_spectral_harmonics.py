import unittest
from whoop.reference_spectral_harmonics import (
    FOUR_THIRDS, reference_harmonic_order, reference_history_gate,
)


class ReferenceHarmonicTests(unittest.TestCase):
    def test_exact_harmonics_across_reference_bins(self):
        for n in range(1, 512):
            self.assertEqual(reference_harmonic_order(n, 2 * n), 2.0)
            self.assertIsNone(reference_harmonic_order(n, n))
            self.assertIsNone(reference_harmonic_order(n, 0))
        for n in range(1, 342):
            self.assertEqual(reference_harmonic_order(n, 3 * n), 3.0)

    def test_optional_fractional_override(self):
        self.assertIsNone(reference_harmonic_order(100, 133))
        self.assertEqual(reference_harmonic_order(100, 133, allow_four_thirds=True), FOUR_THIRDS)
        self.assertEqual(reference_harmonic_order(3, 5), 2.0)
        self.assertEqual(reference_harmonic_order(3, 5, allow_four_thirds=True), FOUR_THIRDS)
        self.assertIsNone(reference_harmonic_order(100, 150))

    def test_tolerance_minimum_and_relative_branches(self):
        self.assertEqual(reference_harmonic_order(4, 12), 3.0)
        self.assertIsNone(reference_harmonic_order(100, 217))
        self.assertEqual(reference_harmonic_order(100, 217, relative=0.1), 2.0)
        for n in (0, 1, 20, 1023):
            self.assertIsNone(reference_harmonic_order(0, n))

    def test_coverage_strict_boundary_and_two_newest(self):
        self.assertFalse(reference_history_gate([100] * 12 + [0] * 9).passes_history_gate)
        self.assertTrue(reference_history_gate([100] * 13 + [0] * 8).passes_history_gate)
        gate = reference_history_gate([0, 100] + [100] * 12 + [0] * 7)
        self.assertEqual(gate.near_count, 13)
        self.assertFalse(gate.newest_two_near)
        self.assertFalse(gate.passes_history_gate)
        self.assertEqual(reference_history_gate([0] * 21).median_nonzero, 0)

    def test_nonzero_median_and_strict_twenty_percent(self):
        gate = reference_history_gate([100] * 15 + [80, 120, 79, 121, 0, 0])
        self.assertEqual(gate.median_nonzero, 100)
        self.assertEqual(gate.near_count, 15)
        self.assertEqual(gate.positive_count, 19)
        self.assertEqual(reference_history_gate([10, 20] + [0] * 19).median_nonzero, 15)
        self.assertFalse(reference_history_gate([80] + [100] * 20).passes_history_gate)

    def test_invalid_domains(self):
        for bad in (True, -1, 1024, 3.5):
            with self.assertRaises(ValueError):
                reference_harmonic_order(bad, 10)
        with self.assertRaises(ValueError):
            reference_harmonic_order(10, 20, relative=0.2)
        for vals in ([0] * 20, [float('nan')] + [1] * 20, [-1] + [1] * 20):
            with self.assertRaises(ValueError):
                reference_history_gate(vals)


if __name__ == '__main__':
    unittest.main()

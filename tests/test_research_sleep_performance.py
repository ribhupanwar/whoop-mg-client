"""Regression tests for research-only Sleep Performance candidate."""
import math
import unittest

from whoop.research_sleep_performance import leonardseo_sp_c2, paired_mae


class SleepPerformanceResearchTests(unittest.TestCase):
    def test_near_full_sleep_need(self):
        result = leonardseo_sp_c2(8.0, 8.0, 80.0)
        self.assertIsNotNone(result)
        self.assertAlmostEqual(result.score, 90.14036, places=4)

    def test_consistency_zero_uses_upstream_missing_rule(self):
        self.assertEqual(
            leonardseo_sp_c2(8, 8, 0).score,
            leonardseo_sp_c2(8, 8, None).score,
        )

    def test_consistency_effect(self):
        self.assertGreater(
            leonardseo_sp_c2(8, 8, 90).score,
            leonardseo_sp_c2(8, 8, 70).score,
        )

    def test_rejects_invalid_inputs(self):
        for args in [
            (0, 8, 80), (2, 0, 80), (8, -1, 80),
            (math.nan, 8, 80), (8, math.inf, 80),
            (8, 8, 101), (8, 8, math.nan),
        ]:
            with self.subTest(args=args):
                self.assertIsNone(leonardseo_sp_c2(*args))

    def test_bounds_and_label(self):
        result = leonardseo_sp_c2(3, 12, 80)
        self.assertGreaterEqual(result.score, 0)
        self.assertLessEqual(result.score, 100)
        self.assertIn("experimental", result.source)

    def test_paired_mae(self):
        self.assertEqual(paired_mae([(80, 82), (90, 86)]), 3.0)
        self.assertIsNone(paired_mae([]))
        self.assertIsNone(paired_mae([(80, math.nan)]))


if __name__ == "__main__":
    unittest.main()

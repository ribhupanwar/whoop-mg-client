import math
import unittest

from whoop.cardiac_training_shadow import (
    baevsky_stress_index,
    heart_rate_recovery,
    training_load,
)


class CardiacTrainingShadowTests(unittest.TestCase):
    def test_baevsky_stress_index_parity_and_gates(self):
        rr = [900.0] * 40 + [850.0] * 20 + [950.0] * 20
        res = baevsky_stress_index(rr)
        self.assertIsNotNone(res)
        assert res is not None
        self.assertAlmostEqual(res.stress_index, 270.27, delta=0.05)
        self.assertAlmostEqual(res.sqrt_stress_index, math.sqrt(270.27), delta=0.05)
        self.assertEqual(res.clean_beats, 80)
        self.assertIsNone(baevsky_stress_index([900.0] * 50))
        self.assertIsNone(baevsky_stress_index([900.0] * 80))  # zero range -> rejected

    def test_heart_rate_recovery_60_and_120(self):
        end_u = 1_796_700_000
        dense = [
            (end_u + off, max(130, 170 - (off * 40) // 60) if off <= 60 else max(110, 130 - ((off - 60) * 20) // 60))
            for off in range(1, 126)
        ]
        res = heart_rate_recovery(170.0, dense, end_u)
        self.assertIsNotNone(res)
        assert res is not None
        self.assertAlmostEqual(res.hrr60_bpm, 40.0, delta=2.0)
        self.assertAlmostEqual(res.hrr120_bpm or 0.0, 60.0, delta=2.0)
        self.assertIsNone(heart_rate_recovery(170.0, dense[:20], end_u))

    def test_training_load_ctl_atl_tsb(self):
        short = [(f"2026-12-{d:02d}", 10.0) for d in range(1, 7)]
        self.assertEqual(training_load(short), [])
        series = training_load([(f"2026-12-{d:02d}", 12.0) for d in range(1, 15)])
        self.assertEqual(len(series), 14)
        self.assertGreater(series[-1].atl, series[-1].ctl)
        self.assertLess(series[-1].tsb, 0.0)


if __name__ == "__main__":
    unittest.main()

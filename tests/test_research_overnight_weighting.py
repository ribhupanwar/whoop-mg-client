import unittest
from whoop.research_overnight_weighting import NightEpoch, estimate_weighted_night


class OvernightWeightingTests(unittest.TestCase):
    def test_late_deep_epoch_weighted_higher(self):
        early = NightEpoch(0, (800, 820)*6, 60, 0)
        late = NightEpoch(30, (800, 900)*6, 50, 1)
        result = estimate_weighted_night([late, early])
        self.assertLess(result.rhr_bpm, 55)
        self.assertGreater(result.hrv_rmssd_ms, 60)

    def test_wake_and_low_quality_excluded(self):
        good = NightEpoch(0, (800, 820)*6, 55, .5)
        wake = NightEpoch(30, (800, 1000)*6, 100, 1, awake=True)
        bad = NightEpoch(60, (800, 1000)*6, 110, 1, quality_ok=False)
        result = estimate_weighted_night([good, wake, bad])
        self.assertEqual(result.accepted_epochs, 1)
        self.assertEqual(result.rhr_bpm, 55)

    def test_missing_rr_does_not_create_hrv(self):
        result = estimate_weighted_night([NightEpoch(0, (), 58, None)])
        self.assertIsNone(result.hrv_rmssd_ms)
        self.assertEqual(result.rhr_bpm, 58)

    def test_duplicate_epoch_rejected(self):
        with self.assertRaises(ValueError):
            estimate_weighted_night([NightEpoch(0, (), 55, None)]*2)

    def test_empty(self):
        result = estimate_weighted_night([])
        self.assertEqual(result.accepted_epochs, 0)
        self.assertIsNone(result.hrv_rmssd_ms)


if __name__ == "__main__":
    unittest.main()

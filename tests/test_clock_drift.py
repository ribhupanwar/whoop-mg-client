import unittest

from whoop.clock_drift import ClockDriftDetector


class TestClockDriftDetector(unittest.TestCase):
    def setUp(self):
        self.detector = ClockDriftDetector(max_crystal_drift_seconds=300)

    def test_normal_crystal_drift_within_bounds(self):
        phone_time = 1786000050
        strap_time = 1786000000  # 50s drift
        obs = self.detector.observe(phone_time, strap_time, is_offload_active=False)

        self.assertEqual(obs.drift_seconds, 50)
        self.assertTrue(obs.is_crystal_drift_plausible)
        self.assertTrue(obs.should_quarantine_timestamp_drops)
        self.assertFalse(obs.should_postpone_set_clock)

    def test_anomalous_clock_drift_exceeding_300s(self):
        # Discrepancy that no crystal drift explains (e.g. 1800s / 30 mins)
        phone_time = 1786001800
        strap_time = 1786000000
        obs = self.detector.observe(phone_time, strap_time, is_offload_active=False)

        self.assertEqual(obs.drift_seconds, 1800)
        self.assertFalse(obs.is_crystal_drift_plausible)
        # Anomalous drift must NOT route timestamps into ingest quarantine
        self.assertFalse(obs.should_quarantine_timestamp_drops)
        # SET_CLOCK must be postponed
        self.assertTrue(obs.should_postpone_set_clock)

    def test_negative_drift_exceeding_bounds(self):
        phone_time = 1786000000
        strap_time = 1786001000  # strap is 1000s ahead
        obs = self.detector.observe(phone_time, strap_time, is_offload_active=False)

        self.assertEqual(obs.drift_seconds, -1000)
        self.assertFalse(obs.is_crystal_drift_plausible)
        self.assertFalse(obs.should_quarantine_timestamp_drops)
        self.assertTrue(obs.should_postpone_set_clock)

    def test_active_offload_postpones_set_clock_even_with_low_drift(self):
        # Never poke the strap mid-offload
        phone_time = 1786000010
        strap_time = 1786000000  # 10s drift
        obs = self.detector.observe(phone_time, strap_time, is_offload_active=True)

        self.assertTrue(obs.is_crystal_drift_plausible)
        self.assertTrue(obs.should_quarantine_timestamp_drops)
        self.assertTrue(obs.should_postpone_set_clock)

    def test_reset_clears_observation(self):
        self.detector.observe(1786000050, 1786000000)
        self.assertIsNotNone(self.detector.last_drift_seconds)
        self.detector.reset()
        self.assertIsNone(self.detector.last_drift_seconds)
        self.assertIsNone(self.detector.last_observation)


if __name__ == "__main__":
    unittest.main()

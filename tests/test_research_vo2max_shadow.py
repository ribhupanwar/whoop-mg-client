"""Deterministic policy tests; not empirical WHOOP validation."""
import unittest
from datetime import date, timedelta

from whoop.research_vo2max_shadow import VO2Input, VO2Shadow


class VO2ShadowTests(unittest.TestCase):
    def setUp(self):
        self.day = date(2026, 12, 1)

    def test_missing_recoveries_and_missing_passive(self):
        model = VO2Shadow()
        self.assertIsNone(model.evaluate(VO2Input(self.day, 48, recoveries_21d=13)).value)
        self.assertIsNone(model.evaluate(VO2Input(self.day, None, recoveries_21d=14)).value)

    def test_gps_and_bridge_decay(self):
        model = VO2Shadow(decay_days=30)
        first = model.evaluate(VO2Input(self.day, 45, 50, 14, self.day))
        self.assertEqual((first.value, first.tier), (50, "gps"))
        later = self.day + timedelta(days=91)
        expired = model.evaluate(VO2Input(later, 46, 50, 14, self.day))
        self.assertEqual(expired.tier, "passive-bridged")
        self.assertGreater(expired.value, 46)
        self.assertLess(expired.value, 51)

    def test_lab_anchor(self):
        model = VO2Shadow()
        out = model.evaluate(VO2Input(self.day, 45, recoveries_21d=14,
                                      lab_value=51, lab_model_at_test=45))
        self.assertEqual((out.value, out.tier), (51, "passive+lab"))

    def test_invalid_anchor_and_chronology(self):
        model = VO2Shadow()
        with self.assertRaises(ValueError):
            model.evaluate(VO2Input(self.day, 45, recoveries_21d=14, lab_value=55))
        model.evaluate(VO2Input(self.day, 45, recoveries_21d=14))
        with self.assertRaises(ValueError):
            model.evaluate(VO2Input(self.day - timedelta(days=1), 45, recoveries_21d=14))

    def test_stale_gps_without_prior_active_has_no_bridge(self):
        model = VO2Shadow()
        out = model.evaluate(VO2Input(self.day, 45, 52, 14, self.day - timedelta(days=91)))
        self.assertEqual((out.value, out.tier), (45, "passive"))


if __name__ == "__main__":
    unittest.main()

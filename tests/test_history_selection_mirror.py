"""Tier-by-tier checks mirroring HistoricalRecordSelection.prefers (V18Record.swift)."""

import unittest

from whoop.history_window import historical_record_prefers as prefers


def rec(hr=70, rr=(800,), idx=0, accel=None, cadence=None, skin=None):
    return {"heart_rate": hr, "rr_intervals_ms": list(rr), "record_index": idx,
            "dynamic_accel_g": accel, "step_cadence": cadence, "skin_temp_c": skin}


class HistoricalSelectionMirrorTests(unittest.TestCase):
    def test_valid_hr_tier_first(self):
        self.assertTrue(prefers(rec(hr=70), rec(hr=0)))
        self.assertFalse(prefers(rec(hr=0), rec(hr=70)))
        self.assertTrue(prefers(rec(hr=230), rec(hr=231)))  # 230 valid, 231 invalid

    def test_hr_bounds_are_inclusive(self):
        self.assertTrue(prefers(rec(hr=25), rec(hr=24)))
        self.assertTrue(prefers(rec(hr=230), rec(hr=231)))

    def test_auxiliary_richness_when_both_hr_zero(self):
        rich = rec(hr=0, accel=0.1, cadence=12, skin=33.0)
        bare = rec(hr=0)
        self.assertTrue(prefers(rich, bare))
        self.assertFalse(prefers(bare, rich))

    def test_richness_ignored_when_hr_nonzero_and_equal_validity(self):
        a = rec(hr=70, accel=0.1, cadence=3, skin=33.0)
        b = rec(hr=80)
        # Both valid HR; richness not considered, so RR/motion/index decide. Same RR -> motion decides.
        self.assertTrue(prefers(a, b))

    def test_valid_rr_count_tier(self):
        self.assertTrue(prefers(rec(rr=(800, 810)), rec(rr=(800,))))
        self.assertFalse(prefers(rec(rr=(800,)), rec(rr=(800, 810))))

    def test_rr_bounds_are_inclusive_200_and_3000(self):
        self.assertTrue(prefers(rec(rr=(200,)), rec(rr=(199,))))
        self.assertTrue(prefers(rec(rr=(3000,)), rec(rr=(3001,))))

    def test_fewer_invalid_rr_wins_when_valid_equal(self):
        self.assertTrue(prefers(rec(rr=(800, 900)), rec(rr=(800, 900, 50))))

    def test_motion_presence_tier(self):
        self.assertTrue(prefers(rec(accel=0.02), rec()))
        self.assertFalse(prefers(rec(), rec(accel=0.02)))

    def test_lower_record_index_wins_last(self):
        self.assertTrue(prefers(rec(idx=3), rec(idx=7)))
        self.assertFalse(prefers(rec(idx=7), rec(idx=3)))

    def test_identical_records_are_not_preferred(self):
        self.assertFalse(prefers(rec(idx=4), rec(idx=4)))


if __name__ == "__main__":
    unittest.main()

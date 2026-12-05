import unittest

from whoop.history_window import BoundedHistoryWindow, historical_record_prefers

T0 = 1_780_000_000


def rec(hr=70, rr=(800,), idx=0, accel=None, cadence=None, skin=None):
    return {"heart_rate": hr, "rr_intervals_ms": list(rr), "record_index": idx,
            "dynamic_accel_g": accel, "step_cadence": cadence, "skin_temp_c": skin}


class BoundedHistoryWindowTests(unittest.TestCase):
    def test_replay_of_same_records_is_idempotent(self):
        w = BoundedHistoryWindow(window_s=1000)
        rows = [(T0 + i, rec(idx=i)) for i in range(50)]
        self.assertEqual(w.apply(rows), 50)
        self.assertEqual(w.apply(rows), 0)
        self.assertEqual(w.size, 50)

    def test_lower_preference_duplicate_does_not_replace_stored(self):
        w = BoundedHistoryWindow(window_s=1000)
        good = rec(hr=70, rr=(800, 810), idx=5)
        w.apply([(T0, good)])
        self.assertEqual(w.apply([(T0, rec(hr=0, rr=(), idx=9))]), 0)
        self.assertEqual(w.snapshot(), [(T0, good)])

    def test_valid_hr_beats_invalid_hr_even_if_later(self):
        w = BoundedHistoryWindow(window_s=1000)
        w.apply([(T0, rec(hr=0, idx=1))])
        self.assertEqual(w.apply([(T0, rec(hr=72, idx=2))]), 1)
        self.assertEqual(w.snapshot()[0][1]["heart_rate"], 72)

    def test_window_is_bounded_and_evicts_oldest(self):
        w = BoundedHistoryWindow(window_s=100)
        for chunk in range(20):
            w.apply([(T0 + chunk * 10 + i, rec(idx=chunk * 10 + i)) for i in range(10)])
        self.assertLessEqual(w.size, 101)
        self.assertGreaterEqual(min(u for u, _ in w.snapshot()), w.newest - 100)

    def test_newest_moves_only_for_stored_rows(self):
        w = BoundedHistoryWindow(window_s=1000)
        w.apply([(T0 + 500, rec(idx=1))])
        w.apply([(T0 + 10, rec(idx=2))])
        self.assertEqual(w.newest, T0 + 500)

    def test_incremental_equals_bulk_load(self):
        """Integrity: incremental chunks yield the same window as one bulk load."""
        all_rows = [(T0 + i, rec(idx=i)) for i in range(500)]
        inc = BoundedHistoryWindow(window_s=200)
        for start in range(0, 500, 37):
            inc.apply(all_rows[start:start + 37])
        bulk = BoundedHistoryWindow(window_s=200)
        bulk.apply(all_rows)
        self.assertEqual(inc.snapshot(), bulk.snapshot())


if __name__ == "__main__":
    unittest.main()

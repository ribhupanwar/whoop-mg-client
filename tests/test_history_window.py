import unittest

from whoop.history_window import BoundedHistoryWindow

T0 = 1_780_000_000


class BoundedHistoryWindowTests(unittest.TestCase):
    def test_replay_is_idempotent(self):
        w = BoundedHistoryWindow(window_s=1000)
        rows = [(T0 + i, {"hr": i}) for i in range(50)]
        self.assertEqual(w.apply(rows), 50)
        self.assertEqual(w.apply(rows), 0)
        self.assertEqual(w.size, 50)

    def test_changed_payload_for_same_second_is_applied(self):
        w = BoundedHistoryWindow(window_s=1000)
        w.apply([(T0, {"hr": 60})])
        self.assertEqual(w.apply([(T0, {"hr": 61})]), 1)
        self.assertEqual(w.snapshot(), [(T0, {"hr": 61})])

    def test_window_is_bounded_and_evicts_oldest(self):
        w = BoundedHistoryWindow(window_s=100)
        for chunk in range(20):
            w.apply([(T0 + chunk * 10 + i, i) for i in range(10)])
        self.assertLessEqual(w.size, 101)
        self.assertGreaterEqual(min(u for u, _ in w.snapshot()), w.newest - 100)

    def test_out_of_order_chunk_does_not_move_newest_backwards(self):
        w = BoundedHistoryWindow(window_s=1000)
        w.apply([(T0 + 500, 1)])
        w.apply([(T0 + 10, 2)])
        self.assertEqual(w.newest, T0 + 500)

    def test_incremental_equals_full_rebuild(self):
        """Integrity: feeding chunks incrementally yields the same window as one bulk load."""
        all_rows = [(T0 + i, i) for i in range(500)]
        inc = BoundedHistoryWindow(window_s=200)
        for start in range(0, 500, 37):
            inc.apply(all_rows[start:start + 37])
        bulk = BoundedHistoryWindow(window_s=200)
        bulk.apply(all_rows)
        self.assertEqual(inc.snapshot(), bulk.snapshot())


if __name__ == "__main__":
    unittest.main()

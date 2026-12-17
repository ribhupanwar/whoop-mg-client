import unittest
from compare_native_sleep_replay import compare, parse

def night(onset="2026-12-07T23:00:00+05:30", wake="2026-12-08T06:00:00+05:30"):
    return dict(kind="sleep", onset=onset, wake=wake, durationSeconds=25200,
                lightMinutes=240, deepMinutes=100, remMinutes=80, awakeMinutes=0)

class ReplayGateTests(unittest.TestCase):
    limits = dict(onsetDeltaSeconds=300, wakeDeltaSeconds=300, durationDeltaSeconds=600)

    def test_identical(self):
        self.assertEqual(compare([night()], [night()], self.limits)["status"], "PASS")

    def test_large_shift(self):
        self.assertEqual(compare([night()], [night(onset="2026-12-07T23:15:00+05:30")], self.limits)["status"], "REVIEW")

    def test_no_nights_is_not_pass(self):
        self.assertEqual(compare([], [], self.limits)["status"], "REVIEW")

    def test_split_night(self):
        self.assertEqual(compare([night()], [night(), night()], self.limits)["status"], "REVIEW")

    def test_nonoverlap(self):
        self.assertEqual(compare([night()], [night("2026-12-08T23:00:00+05:30", "2026-12-09T06:00:00+05:30")], self.limits)["status"], "REVIEW")

    def test_missing_capture(self):
        with self.assertRaises(ValueError):
            parse("")

if __name__ == "__main__":
    unittest.main()

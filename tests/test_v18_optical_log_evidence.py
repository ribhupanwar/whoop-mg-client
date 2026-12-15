import unittest
from collections import Counter

from whoop.accuracy.v18_optical_log_evidence import optical_log_kind, optical_log_interval


class OpticalLogEvidenceTests(unittest.TestCase):
    def test_all_codes_and_unqualified_edges(self):
        self.assertEqual(Counter(map(optical_log_kind, range(-128, 128))),
                         dict(explicit80=1, lowerEdge=1, interior=253, upperEdge=1))
        self.assertEqual([raw for raw in range(-128, 128) if optical_log_interval(raw) is None],
                         [-128, -127, 127])
        for raw in (None, -129, 128, True, 0.0, "0"):
            self.assertIsNone(optical_log_kind(raw))
            self.assertIsNone(optical_log_interval(raw))

    def test_intervals_use_truncation_toward_zero(self):
        for raw in range(-126, 127):
            with self.subTest(raw=raw):
                bounds = optical_log_interval(raw)
                self.assertEqual(int((bounds.lower + bounds.upper) / 2), raw)
                self.assertEqual(bounds.includes_lower, int(bounds.lower) == raw)
                self.assertEqual(bounds.includes_upper, int(bounds.upper) == raw)


if __name__ == "__main__":
    unittest.main()

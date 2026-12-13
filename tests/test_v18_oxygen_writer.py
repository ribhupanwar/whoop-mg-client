import unittest
from collections import Counter

from whoop.accuracy.v18_oxygen_writer import classify_v18_oxygen_writer


class TestV18OxygenWriter(unittest.TestCase):
    def test_all_byte_values(self):
        self.assertEqual(Counter(map(classify_v18_oxygen_writer, range(256))), {
            "unavailable": 1, "rangeDiagnostic": 3, "numericCandidate": 30,
            "ambiguous98": 1, "diagnosticMask": 31, "opaque": 190,
        })

    def test_ambiguous_and_unknown_codes(self):
        self.assertEqual(classify_v18_oxygen_writer(98), "ambiguous98")
        self.assertEqual(classify_v18_oxygen_writer(93), "numericCandidate")
        self.assertEqual(classify_v18_oxygen_writer(0xBC), "diagnosticMask")
        self.assertEqual(classify_v18_oxygen_writer(0xC0), "opaque")
        self.assertEqual(classify_v18_oxygen_writer(None), "missing")
        for raw in (-1, 256, True, "98", 98.0):
            self.assertEqual(classify_v18_oxygen_writer(raw), "opaque")


if __name__ == "__main__":
    unittest.main()

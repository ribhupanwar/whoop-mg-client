import unittest
from collections import Counter

from whoop.accuracy.v18_writer_evidence import accumulate_writer_evidence


class V18ReferenceCardiacBit6Tests(unittest.TestCase):
    def test_directional_counts_preserve_first_only_and_reverse_disagreement(self):
        counts = Counter()
        for first, second in ((0xBF, 0xBF), (0x40, 0x40), (0x40, 0), (0x40, 0), (0, 0x40)):
            raw = bytearray(112)
            raw[:2] = b"\x2f\x12"
            raw[24], raw[28] = first, second
            accumulate_writer_evidence(bytes(raw), counts)
        p = "fw5041_r18_cardiac_bit6_"
        self.assertEqual(counts[p + "trials"], 5)
        self.assertEqual(counts[p + "reference_compatible"], 4)
        self.assertEqual([counts[p + k] for k in ("both_clear", "both_set", "first_only", "second_only")],
                         [1, 1, 2, 1])
        self.assertEqual(counts["fw5041_r18_trials"], 5)

    def test_wrong_shape_is_not_evidence(self):
        counts = Counter()
        raw = bytearray(112)
        raw[:2] = b"\x2b\x12"
        for inner in (raw, raw[:-1], b"", b"\x2f\x1a" + bytes(110)):
            accumulate_writer_evidence(bytes(inner), counts)
        self.assertFalse(counts)


if __name__ == "__main__":
    unittest.main()

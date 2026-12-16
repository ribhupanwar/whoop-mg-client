import unittest
from collections import Counter

from whoop.accuracy.v18_writer_evidence import accumulate_writer_evidence


class OpticalLogArchiveTests(unittest.TestCase):
    def test_wire_census_keeps_each_slot_and_all_codes(self):
        counts = Counter()
        for code in range(256):
            inner = bytearray(112)
            inner[:2] = b"\x2f\x12"
            inner[100] = code
            inner[101] = 255 - code
            accumulate_writer_evidence(bytes(inner), counts)
        self.assertEqual(counts["fw5041_r18_trials"], 256)
        for offset in (100, 101):
            for kind, expected in (("explicit80", 1), ("lowerEdge", 1),
                                   ("upperEdge", 1), ("interior", 253)):
                self.assertEqual(counts[f"fw5041_r18_signed{offset}_log_{kind}"], expected)
        self.assertEqual(counts["fw5041_r18_signed_pair_80_one"], 2)
        self.assertEqual(counts["fw5041_r18_signed_pair_80_neither"], 254)

    def test_invalid_record_never_contributes(self):
        counts = Counter()
        accumulate_writer_evidence(bytes(112), counts)
        accumulate_writer_evidence(b"\x2f\x12", counts)
        self.assertEqual(counts, Counter())

import collections
import unittest

from whoop.accuracy.v18_writer_evidence import (
    ZERO_REGIONS, accumulate_writer_evidence, inspect_writer_fields,
)


def fixture():
    inner = bytearray(112)
    inner[:2] = b"\x2f\x12"
    return inner


class V18WriterEvidenceTests(unittest.TestCase):
    def test_signed_unsigned_words_and_groups_preserve_wire_order(self):
        inner = fixture()
        inner[67:74] = bytes.fromhex("3412cdabffffe4")
        inner[96:102] = bytes.fromhex("01fffeff807f")
        view = inspect_writer_fields(bytes(inner))
        self.assertEqual(view.capped_unsigned_raw, 255)
        self.assertEqual(view.unsigned_pair_raw, (254, 255))
        self.assertEqual(view.signed_pair_raw, (-128, 127))
        self.assertEqual(view.signed_pair_bits, (128, 127))
        self.assertEqual(view.status_words_raw, (0x1234, 0xABCD, 0xFFFF))
        self.assertEqual(view.state_groups_raw, (0, 1, 2, 3))
        self.assertEqual(view.marker96_raw, 1)
        self.assertEqual(view.zero_region_mismatches, ())

    def test_each_static_zero_region_counts_but_record_survives(self):
        for lo, hi in ZERO_REGIONS:
            with self.subTest(region=(lo, hi)):
                inner = fixture()
                inner[hi - 1] = 1
                view = inspect_writer_fields(bytes(inner))
                self.assertEqual(view.zero_region_mismatches, ((lo, hi),))
                counts = collections.Counter()
                accumulate_writer_evidence(bytes(inner), counts)
                self.assertEqual(counts["fw5041_r18_trials"], 1)
                self.assertEqual(counts["fw5041_r18_zero_shape_mismatch"], 1)
                self.assertEqual(counts[f"fw5041_r18_nonzero_region_{lo}_{hi - 1}"], 1)

    def test_marker_is_not_a_constant_constraint(self):
        for marker in (0, 1, 255):
            inner = fixture()
            inner[96] = marker
            self.assertEqual(inspect_writer_fields(bytes(inner)).zero_region_mismatches, ())

    def test_aggregates_partition_unsigned_and_paired_sentinel_states(self):
        counts = collections.Counter()
        for value, pair in ((0, (128, 128)), (5, (128, 2)), (255, (127, 255))):
            inner = fixture()
            inner[97:102] = bytes((value, 255, 1, *pair))
            accumulate_writer_evidence(bytes(inner), counts)
        self.assertEqual(counts["fw5041_r18_trials"], 3)
        self.assertEqual(counts["fw5041_r18_zero_shape_match"], 3)
        for key in ("byte97_zero", "byte97_interior", "byte97_ceiling", "signed_pair_80_both",
                    "signed_pair_80_one", "signed_pair_80_neither"):
            self.assertEqual(counts["fw5041_r18_" + key], 1)
        self.assertEqual(counts["fw5041_r18_byte98_ff"], 3)
        self.assertEqual(counts["fw5041_r18_byte99_ff"], 0)

    def test_wrong_revision_type_or_length_never_contributes(self):
        a = fixture()
        b = fixture()
        a[0] = 0x28
        b[1] = 22
        counts = collections.Counter()
        for raw in (a, b, fixture()[:-1], fixture() + b"\x00", b""):
            self.assertIsNone(inspect_writer_fields(bytes(raw)))
            accumulate_writer_evidence(bytes(raw), counts)
        self.assertFalse(counts)


if __name__ == "__main__":
    unittest.main()

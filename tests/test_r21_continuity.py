import struct
import unittest

from whoop.accuracy.r21_continuity import audit_live_r21_continuity


def block(i, ac=100, gc=100, sub=123, rail=False, index=None):
    b = bytearray(1232)
    b[:2] = b"\x2b\x15"
    struct.pack_into("<IIH", b, 3, i if index is None else index, 1000+i, sub)
    struct.pack_into("<BHHBB", b, 13, 4, 100, ac, 3, 0)
    struct.pack_into("<HHBB", b, 620, 100, gc, 5, 2)
    if rail:
        for j in range(4):
            struct.pack_into("<h", b, 632+2*j, -32768)
    return bytes(b)


class R21ContinuityTests(unittest.TestCase):
    def test_reference_count_pattern(self):
        # Synthetic reproduction of the count/rail pattern, not raw capture.
        rows = [block(0, gc=0), block(1, ac=99, gc=99, rail=True)]
        rows += [block(i) for i in range(2, 91)]
        out = audit_live_r21_continuity(rows)
        self.assertEqual(out["blocks"], 91)
        self.assertEqual(out["eligible_blocks"], 89)
        self.assertEqual(out["partial_blocks"], 2)
        self.assertEqual(out["rail_blocks"], 1)
        self.assertEqual(out["gyro_rail_vectors"], 4)
        self.assertEqual(out["contiguous_timestamp_pairs"], 90)
        self.assertEqual(out["consecutive_index_pairs"], 90)
        self.assertEqual(out["longest_strict_run_blocks"], 89)
        self.assertEqual(out["strict_overlapping_input_windows"], 80)
        self.assertEqual(out["strict_disjoint_input_windows"], 8)
        self.assertEqual(out["strict_tail_blocks"], 9)

    def test_missing_time_and_nonconsecutive_index_split_spans(self):
        rows = [block(i) for i in range(6)] + [block(i) for i in range(7, 13)]
        out = audit_live_r21_continuity(rows)
        self.assertEqual(out["strict_runs"], 2)
        self.assertEqual(out["strict_disjoint_input_windows"], 0)
        self.assertEqual(out["strict_tail_blocks"], 12)
        rows = [block(i, index=i if i < 6 else i+2) for i in range(12)]
        out = audit_live_r21_continuity(rows)
        self.assertEqual(out["contiguous_timestamp_pairs"], 11)
        self.assertEqual(out["consecutive_index_pairs"], 10)
        self.assertEqual(out["strict_runs"], 2)

    def test_metadata_rail_and_subsecond_breaks(self):
        changed = bytearray(block(5))
        changed[624] = 4
        out = audit_live_r21_continuity([block(i) for i in range(5)] +
              [bytes(changed), block(6, rail=True), block(7, sub=32768)] +
              [block(i) for i in range(8, 13)])
        self.assertEqual(out["eligible_blocks"], 10)
        self.assertEqual(out["nonreference_metadata_blocks"], 1)
        self.assertEqual(out["rail_blocks"], 1)
        self.assertEqual(out["invalid_subsecond_blocks"], 1)
        self.assertEqual(out["strict_runs"], 2)
        self.assertEqual(out["strict_disjoint_input_windows"], 0)

    def test_wrap_and_duplicate(self):
        out = audit_live_r21_continuity([block(0, index=0xffffffff), block(1, index=0)])
        self.assertEqual(out["consecutive_index_pairs"], 1)
        self.assertEqual(out["strict_runs"], 1)
        out = audit_live_r21_continuity([block(0), block(0), block(1)])
        self.assertEqual(out["strict_runs"], 2)
        self.assertEqual(out["longest_strict_run_blocks"], 2)

    def test_reject_wrong_shape_and_empty_counts(self):
        for b in (b"", b"\x2f"+block(0)[1:], block(0, ac=0, gc=0),
                  block(0, ac=101)):
            with self.assertRaises(ValueError):
                audit_live_r21_continuity([b])
        self.assertEqual(audit_live_r21_continuity([])["strict_runs"], 0)


if __name__ == "__main__":
    unittest.main()

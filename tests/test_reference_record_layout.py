from collections import Counter
import unittest

from whoop.reference_record_layout import (
    LAYOUTS, count_reference_record_layout, reference_layout_metadata,
)


class ReferenceRecordLayoutTests(unittest.TestCase):
    def test_reference_lengths_and_checksum_domains(self):
        expected = {16: 1572, 17: 228, 18: 112, 20: 2128,
                    21: 1232, 22: 176, 26: 76}
        self.assertEqual({k: v.inner_bytes for k, v in LAYOUTS.items()}, expected)
        for layout in LAYOUTS.values():
            self.assertEqual(layout.declared_bytes, layout.inner_bytes + 4)
            self.assertEqual(layout.frame_bytes, layout.inner_bytes + 12)
            self.assertEqual(layout.inner_bytes % 4, 0)

    def test_both_routes_and_preserved_mismatches(self):
        counts = Counter()
        for revision, layout in LAYOUTS.items():
            for route in (0x2B, 0x2F):
                prefix = bytes([route, revision])
                for size in (layout.inner_bytes, layout.inner_bytes - 4,
                             layout.inner_bytes + 4):
                    count_reference_record_layout(prefix + bytes(size - 2), counts)
        self.assertEqual(counts["reference_record_layout_occurrences"], 42)
        self.assertEqual(counts["reference_record_layout_matching_size"], 14)
        self.assertEqual(counts["reference_record_layout_different_size"], 28)
        self.assertEqual(counts["reference_r16_live_different_size"], 2)
        self.assertEqual(counts["reference_r17_history_matching_size"], 1)

    def test_unqualified_routes_and_metadata(self):
        counts = Counter()
        for inner in (b"", b"\x2f", b"\x2f\x1c" + bytes(74),
                      b"\x31\x12" + bytes(110), b"\x33\x16" + bytes(174)):
            count_reference_record_layout(inner, counts)
        self.assertEqual(counts, {})
        meta = reference_layout_metadata()
        self.assertTrue(meta["comparison_only"])
        self.assertFalse(meta["capture_provenance_verified"])
        self.assertFalse(meta["complete_writer_inventory"])
        self.assertNotIn("28", meta["layouts"])

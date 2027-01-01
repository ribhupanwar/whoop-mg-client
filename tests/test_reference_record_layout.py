from collections import Counter
import unittest

from whoop.reference_record_layout import (
    LAYOUTS, DISPATCH_SITES, count_reference_record_layout, reference_layout_metadata,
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
        self.assertEqual(counts["reference_dispatch_observed_route"], 33)
        self.assertEqual(counts["reference_dispatch_route_not_seen_in_reference_block"], 9)
        self.assertEqual(counts["reference_r22_live_dispatch_route_not_seen_in_reference_block"], 3)
        self.assertEqual(counts["reference_r20_live_dispatch_observed_route"], 3)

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
        self.assertFalse(meta["dispatch_gate_policy_mapping_verified"])
        policy = meta["r22_r26_reference_policy"]
        self.assertTrue(policy["reference_r22_emission_gate_mapping_verified"])
        self.assertTrue(policy["reference_r26_emission_gate_mapping_verified"])
        self.assertFalse(policy["physical_emission_verified"])
        self.assertEqual(len(meta["dispatch_sites"]), 11)
        self.assertNotIn("r22_live", meta["dispatch_sites"])

    def test_verified_dispatch_block(self):
        self.assertEqual({rev for rev, route in DISPATCH_SITES if route == 0x2F}, set(LAYOUTS))
        self.assertEqual({rev for rev, route in DISPATCH_SITES if route == 0x2B}, {16, 17, 20, 21})
        self.assertEqual({s.gate_offset for s in DISPATCH_SITES.values()}, set(range(0x76, 0x81)))
        for (rev, route), site in DISPATCH_SITES.items():
            self.assertLess(site.gate_load_offset, site.wrapper_call_offset)
            self.assertEqual(site.handoff_call_offset, site.wrapper_call_offset + 6)
            self.assertEqual(site.allocator_selector, 0x50 if route == 0x2B else 0x4B)
            self.assertEqual(site.additional_source_gate_offset, 0x3B7 if rev == 26 else None)
        self.assertEqual(DISPATCH_SITES[22, 0x2F].gate_offset, 0x7D)
        self.assertEqual(DISPATCH_SITES[22, 0x2F].wrapper_call_offset, 0x4C66E)
        self.assertEqual(reference_layout_metadata()["dispatch_sites"]["r26_history"]["additional_source_gate_offset"], 0x3B7)

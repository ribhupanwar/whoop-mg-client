from collections import Counter
import unittest

from whoop.reference_ipa_revision_groups import (
    GROUPS, count_ipa_revision_group, ipa_revision_group_metadata,
)


class ReferenceIPARevisionGroupTests(unittest.TestCase):
    def test_exact_group_inventory(self):
        self.assertEqual(GROUPS, {
            0: (12, 18), 1: (), 2: (10,), 3: (11,), 4: (16, 17),
            5: (19,), 6: (20,), 7: (21,), 8: (22,), 9: (24,),
            10: (25,), 11: (26,), 12: (), 13: (), 14: (), 15: (),
            16: (), 17: (), 18: (), 19: (28,),
        })
        self.assertEqual(len({r for v in GROUPS.values() for r in v}), 14)

    def test_numeric_matches_on_both_routes(self):
        c = Counter()
        for selector, revisions in GROUPS.items():
            for rev in revisions:
                for route in (0x2B, 0x2F):
                    count_ipa_revision_group(bytes((route, rev)), c)
                self.assertEqual(c[f'ipa_reference_r{rev}_numeric_match'], 2)
            self.assertEqual(c[f'ipa_reference_family_{selector}_numeric_match'], 2 * len(revisions))
        self.assertEqual(c['ipa_reference_revision_observations'], 28)

    def test_all_revision_values_and_conditional_r9(self):
        c = Counter()
        for rev in range(256):
            count_ipa_revision_group(bytes((0x2F, rev)), c)
        self.assertEqual(c['ipa_reference_revision_observations'], 256)
        self.assertEqual(c['ipa_reference_conditional_r9'], 1)
        self.assertEqual(c['ipa_reference_revision_not_in_group_list'], 241)
        self.assertNotIn('ipa_reference_r9_numeric_match', c)

    def test_no_non_sensor_routes_or_short_frames(self):
        c = Counter()
        for route in range(256):
            if route not in (0x2B, 0x2F):
                count_ipa_revision_group(bytes((route, 28)), c)
        for inner in (b'', b'\x2f', b'\x2b'):
            count_ipa_revision_group(inner, c)
        self.assertEqual(c, {})

    def test_metadata_does_not_claim_decoder_support(self):
        m = ipa_revision_group_metadata()
        self.assertTrue(m['comparison_only'])
        self.assertFalse(m['wire_layout_verified_by_grouping'])
        self.assertFalse(m['device_emission_verified_by_grouping'])
        self.assertFalse(m['conditional_predicate_verified'])
        self.assertFalse(m['validation_callee_body_verified'])
        self.assertEqual(m['conditional_group_revisions'], {'0': [9]})
        self.assertEqual(m['exact_labels']['28'], 'Spectrum Information Packet (R28)')
        self.assertEqual(m['validation_callee_address'], 0x10188D74C)

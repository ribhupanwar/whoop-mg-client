from collections import Counter
import unittest

from whoop.reference_ipa_packet_registry import (
    LEGACY_TYPES, IPA_SHA, count_ipa_legacy_type, extract_legacy_registry,
    ipa_legacy_type_metadata,
)


class ReferenceIPAPacketRegistryTests(unittest.TestCase):
    def test_exact_types_and_shared_descriptors(self):
        self.assertEqual(set(LEGACY_TYPES), {35, 36, 40, 43, 47, 48, 49, 50, 51, 52})
        for a, b in ((43, 47), (48, 50), (51, 52)):
            self.assertEqual(LEGACY_TYPES[a], LEGACY_TYPES[b])
        self.assertEqual(LEGACY_TYPES[51], (0x10B54CC18, 0x101893320))
        self.assertEqual(len(set(LEGACY_TYPES.values())), 7)

    def test_exhaustive_type_byte_counting(self):
        c = Counter()
        for n in range(256):
            count_ipa_legacy_type(bytes([n, 0]), c)
        self.assertEqual(c['ipa_legacy_type_observations'], 256)
        self.assertEqual(c['ipa_legacy_type_not_in_registry'], 246)
        self.assertEqual(c['ipa_legacy_type_51_52_numeric_match'], 2)
        for n in LEGACY_TYPES:
            self.assertEqual(c[f'ipa_legacy_type_{n}_numeric_match'], 1)

    def test_no_revision_type_confusion(self):
        c = Counter()
        count_ipa_legacy_type(b'\x2f\x33', c)
        count_ipa_legacy_type(b'\x34\x1c', c)
        self.assertEqual(c['ipa_legacy_type_47_numeric_match'], 1)
        self.assertEqual(c['ipa_legacy_type_51_52_numeric_match'], 1)
        self.assertEqual(c['ipa_legacy_type_52_numeric_match'], 1)
        self.assertNotIn('ipa_legacy_type_51_numeric_match', c)

    def test_empty_inner(self):
        c = Counter()
        count_ipa_legacy_type(b'', c)
        self.assertEqual(c, {})

    def test_extraction_rejects_wrong_or_incomplete_trace(self):
        for trace in ('', 'program_sha256=bad', f'program_sha256={IPA_SHA}\n'):
            with self.assertRaises(ValueError):
                extract_legacy_registry(trace)

    def test_metadata_is_not_an_admission_claim(self):
        m = ipa_legacy_type_metadata()
        self.assertTrue(m['comparison_only'])
        self.assertFalse(m['gen5_admission_policy'])
        self.assertFalse(m['payload_layout_verified'])
        self.assertFalse(m['device_emission_verified'])

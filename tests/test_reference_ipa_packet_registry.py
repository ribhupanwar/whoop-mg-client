from collections import Counter
import unittest

from whoop.reference_ipa_packet_registry import (
    LEGACY_TYPES, IPA_SHA, count_ipa_legacy_type, extract_legacy_registry,
    ipa_legacy_type_metadata, EXTENDED_TYPES, LEGACY_HANDLER_CANDIDATES,
    extract_extended_registry, count_ipa_extended_type, ipa_extended_type_metadata,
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

    def test_extended_registry_is_exact_superset(self):
        self.assertEqual(set(EXTENDED_TYPES) - set(LEGACY_TYPES), {37, 38, 41, 53, 54, 55, 56})
        self.assertEqual(len(EXTENDED_TYPES), 17)
        for key, pair in LEGACY_TYPES.items():
            self.assertEqual(EXTENDED_TYPES[key], pair)
        self.assertEqual(EXTENDED_TYPES[37], LEGACY_TYPES[35])
        self.assertEqual(EXTENDED_TYPES[38], LEGACY_TYPES[36])

    def test_extended_numeric_counting(self):
        c = Counter()
        for n in range(256):
            count_ipa_extended_type(bytes([n, 51]), c)
        count_ipa_extended_type(b'', c)
        self.assertEqual(c['ipa_extended_type_observations'], 256)
        self.assertEqual(c['ipa_extended_type_not_in_registry'], 239)
        self.assertEqual(c['ipa_extended_type_additional_numeric_match'], 7)
        for n in EXTENDED_TYPES:
            self.assertEqual(c[f'ipa_extended_type_{n}_numeric_match'], 1)

    def test_extended_extraction_requires_complete_pinned_window(self):
        for trace in ('', 'program_sha256=bad', f'program_sha256={IPA_SHA}\n'):
            with self.assertRaises(ValueError):
                extract_extended_registry(trace)

    def test_witness_candidates_remain_static_only(self):
        m = ipa_extended_type_metadata()
        self.assertEqual(set(LEGACY_HANDLER_CANDIDATES), {v[1] for v in LEGACY_TYPES.values()})
        self.assertEqual(LEGACY_HANDLER_CANDIDATES[LEGACY_TYPES[51][1]][3], 0x10192EDE4)
        self.assertEqual(LEGACY_HANDLER_CANDIDATES[LEGACY_TYPES[47][1]][3], 0x1018A1414)
        for key in ('gen5_admission_policy', 'payload_layout_verified', 'device_emission_verified',
                    'runtime_witness_layout_verified', 'handler_body_verified'):
            self.assertFalse(m[key])

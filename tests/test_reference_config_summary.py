from collections import Counter
from itertools import product
import unittest

from whoop.reference_config_summary import (
    count_reference_config_summary, reference_config_summary_metadata,
)


def fixture(pair=(11, 1), mask=0):
    inner = bytearray(52)
    inner[:4] = bytes([0x30, 0, 0x3D, 0])
    inner[10:13] = bytes([40, 0, 2])
    inner[45:48] = bytes([*pair, mask])
    return inner


class ReferenceConfigSummaryTests(unittest.TestCase):
    def test_every_reference_triplet(self):
        counts = Counter()
        for pair, mask in product(((11, 1), (12, 0)), range(256)):
            count_reference_config_summary(fixture(pair, mask), counts)
        self.assertEqual(counts['reference_config_summary_event_occurrences'], 512)
        self.assertEqual(counts['reference_config_summary_matching_shape'], 512)
        self.assertEqual(counts['reference_config_summary_matching_triplet'], 256)
        self.assertEqual(counts['reference_config_summary_different_triplet'], 256)
        self.assertEqual(counts['reference_config_summary_pair_11_1'], 128)
        self.assertEqual(counts['reference_config_summary_pair_12_0'], 128)
        for bit in (0, 1, 2, 3, 5, 6, 7):
            self.assertEqual(counts[f'reference_config_summary_mask_bit{bit}_set'], 128)
        self.assertNotIn('reference_config_summary_mask_bit4_set', counts)

    def test_unexpected_shape_retained(self):
        counts = Counter()
        variants = [fixture()[:4], fixture()[:-1], fixture() + b'\x00']
        for offset, value in ((0, 0x32), (0, 0x36), (10, 39), (11, 1), (12, 3)):
            inner = fixture()
            inner[offset] = value
            variants.append(inner)
        for inner in variants:
            count_reference_config_summary(inner, counts)
        self.assertEqual(counts['reference_config_summary_event_occurrences'], 8)
        self.assertEqual(counts['reference_config_summary_different_shape'], 8)
        self.assertNotIn('reference_config_summary_matching_triplet', counts)

    def test_unrelated_and_short_frames(self):
        counts = Counter()
        for inner in (b'', b'\x30\x00\x3d', b'\x2f\x3d\x3d\x00', b'\x30\x00\x1a\x00'):
            count_reference_config_summary(inner, counts)
        self.assertEqual(counts, {})

    def test_pair_mismatch_and_no_r22_inference(self):
        counts = Counter()
        for pair in ((11, 0), (12, 1), (0, 0), (255, 255)):
            count_reference_config_summary(fixture(pair), counts)
        self.assertEqual(counts['reference_config_summary_different_triplet'], 4)
        self.assertTrue(all(key.startswith('reference_config_summary_') for key in counts))
        meta = reference_config_summary_metadata()
        self.assertFalse(meta['triplet_contains_r22_master_or_version_flags'])
        self.assertFalse(meta['physical_summary_verified'])
        self.assertFalse(meta['setter_to_refresh_linkage_verified'])
        self.assertFalse(meta['refresh_latency_verified'])


if __name__ == '__main__':
    unittest.main()

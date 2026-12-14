import struct
import tempfile
import unittest
from pathlib import Path

from tools.firmware_dispatch_batch import (
    CHECKSUM_CONTROLS, CHECKSUM_TARGET, checksum_call_census, load_pinned_image,
)


def branch_encoding(pos, target, tail=False):
    delta = (target - pos - 4) & ((1 << 25) - 1)
    s, i1, i2 = (delta >> 24) & 1, (delta >> 23) & 1, (delta >> 22) & 1
    first = 0xF000 | (s << 10) | ((delta >> 12) & 0x3FF)
    second = (0x9000 if tail else 0xD000) | ((1 ^ i1 ^ s) << 13) | ((1 ^ i2 ^ s) << 11) | ((delta >> 1) & 0x7FF)
    return struct.pack('<HH', first, second)


class ChecksumCallCensusTests(unittest.TestCase):
    def test_all_observed_direct_fragments(self):
        data = bytearray(0x50400)
        for pos, (_, encoded) in CHECKSUM_CONTROLS.items():
            data[pos:pos + 4] = bytes.fromhex(encoded)
        report = checksum_call_census(data, limit=1)
        self.assertEqual(report['total_candidate_calls'], 12)
        self.assertTrue(report['all_known_controls_matched'])
        self.assertEqual(report['unclassified_candidate_count'], 0)
        self.assertFalse(report['unclassified_candidates_truncated'])

    def test_unknown_candidates_and_cap(self):
        data = bytearray(0x21000)
        for pos, tail in ((0x100, False), (0x20000, False), (0x20004, True)):
            data[pos:pos + 4] = branch_encoding(pos, CHECKSUM_TARGET, tail)
        report = checksum_call_census(data, limit=2)
        self.assertEqual(report['total_candidate_calls'], 3)
        self.assertEqual(report['unclassified_candidate_count'], 3)
        self.assertTrue(report['unclassified_candidates_truncated'])
        self.assertEqual([r['file_offset'] for r in report['unclassified_candidates']], ['0x100', '0x20000'])
        self.assertFalse(report['all_known_controls_matched'])
        self.assertEqual(checksum_call_census(data)['unclassified_candidates'][2]['kind'], 'b.w')

    def test_changed_control_is_not_silently_excluded(self):
        pos = 0x30A2E
        data = bytearray(pos + 4)
        data[pos:pos + 4] = branch_encoding(pos, CHECKSUM_TARGET, tail=True)
        report = checksum_call_census(data)
        self.assertEqual(report['unclassified_candidate_count'], 1)
        self.assertTrue(report['unclassified_candidates'][0]['at_control_offset_with_different_encoding'])
        self.assertFalse(report['known_controls'][hex(pos)]['matched'])

    def test_wrong_target_short_input_and_limits(self):
        self.assertEqual(checksum_call_census(branch_encoding(0, CHECKSUM_TARGET + 2))['total_candidate_calls'], 0)
        self.assertEqual(checksum_call_census(b'\x00\xf0\x00')['total_candidate_calls'], 0)
        for bad in (0, 129, True):
            with self.assertRaises(ValueError):
                checksum_call_census(b'', limit=bad)

    def test_wrong_pinned_image(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'wrong.bin'
            path.write_bytes(b'\x00' * 1734960)
            with self.assertRaises(ValueError):
                load_pinned_image(path)


if __name__ == '__main__':
    unittest.main()

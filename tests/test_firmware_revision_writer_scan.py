from pathlib import Path
import struct
import tempfile
import unittest

from tools.firmware_revision_writer_scan import (
    audit, branch_target, immediate, scan_candidates, store,
)


def hw(*words):
    return struct.pack('<' + 'H' * len(words), *words)


class RevisionWriterScanTests(unittest.TestCase):
    def test_instruction_shapes(self):
        self.assertEqual(immediate(0x231C, None), (3, 28, 2))
        self.assertEqual(immediate(0xF04F, 0x021C), (2, 28, 4))
        self.assertEqual(immediate(0xF641, 0x432F), (3, 0x1C2F, 4))
        self.assertEqual(store(0x7243, None), (1, 3, 0, 9, 2))
        self.assertEqual(store(0xF884, 0x3009), (1, 3, 4, 9, 4))
        self.assertEqual(store(0x8103, None), (2, 3, 0, 8, 2))
        self.assertEqual(store(0xF8A4, 0x3008), (2, 3, 4, 8, 4))

    def test_revision_frame_inner_and_packed_header(self):
        data = hw(0x231C, 0x7243, 0xF04F, 0x021C, 0xF884, 0x2001,
                  0xF641, 0x432F, 0x8103)
        report = scan_candidates(data)
        groups = report['groups']
        self.assertEqual(groups['r28_frame']['total'], 2)
        self.assertEqual(groups['r28_inner']['total'], 1)
        self.assertTrue(groups['r28_frame']['candidates'][1]['packed_route_revision'])
        self.assertEqual(groups['r28_frame']['candidates'][1]['constant'], '0x1c2f')
        self.assertFalse(report['all_positive_controls_hit'])

    def test_wrong_register_overwrite_and_distance(self):
        self.assertEqual(scan_candidates(hw(0x231C, 0x7242))['groups']['r28_frame']['total'], 0)
        self.assertEqual(scan_candidates(hw(0x231C, 0x2300, 0x7243))['groups']['r28_frame']['total'], 0)
        self.assertEqual(scan_candidates(hw(0x231C, *([0xBF00] * 32), 0x7243))['groups']['r28_frame']['total'], 0)
        self.assertEqual(scan_candidates(b'\x1c')['groups']['r28_frame']['total'], 0)

    def test_known_branch_encodings(self):
        # Previously observed direct Thumb disassembly, not executable fixtures.
        self.assertEqual(branch_target(0x633CE, 0xF7FF, 0xBA87), (0x628E0, 'b.w'))
        self.assertEqual(branch_target(0x65456, 0xF03F, 0xFBAD), (0xA4BB4, 'bl'))
        self.assertIsNone(branch_target(0, 0xBF00, 0xBF00))
        self.assertIsNone(branch_target(0, 0xF000, 0x8000))

    def test_control_locations_and_spectral_tail_branch(self):
        data = bytearray(0x63400)
        for pos, rev in ((0x4F294, 18), (0x4F79E, 26), (0x4F7E0, 22)):
            data[pos:pos+4] = hw(0x2300 | rev, 0x7243)
        data[0x633CE:0x633D2] = hw(0xF7FF, 0xBA87)
        report = scan_candidates(bytes(data))
        self.assertTrue(report["all_positive_controls_hit"])
        self.assertEqual(report["positive_control_candidate_counts"], {"18": 1, "26": 1, "22": 1})
        self.assertEqual(report["groups"]["branch_spectral_combiner"]["total"], 1)
        self.assertEqual(report["groups"]["r28_frame"]["total"], 0)

    def test_limit_and_hash_gate(self):
        data = hw(0x231C, 0x7243) * 3
        out = scan_candidates(data, limit=1)['groups']['r28_frame']
        self.assertEqual(out['total'], 3)
        self.assertEqual(len(out['candidates']), 1)
        self.assertTrue(out['truncated'])
        with self.assertRaises(ValueError):
            scan_candidates(data, limit=0)
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp) / 'fake.bin'
            file.write_bytes(data)
            with self.assertRaises(ValueError):
                audit(file)


if __name__ == '__main__':
    unittest.main()

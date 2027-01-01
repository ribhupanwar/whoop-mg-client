import struct
import tempfile
import unittest
from pathlib import Path

from tools.firmware_dispatch_reference_scan import (
    CALL_CONTROLS, STATIC_BASE, audit, literal_load, mov_half,
    register_branch, scan_dispatch, short_branch,
)


def hw(*words):
    return struct.pack('<' + 'H' * len(words), *words)


def word(value):
    return struct.pack('<I', value)


def encode_half(reg, value, high=False):
    first = (0xF2C0 if high else 0xF240) | ((value >> 12) & 15) | ((value >> 11) & 1) << 10
    second = ((value >> 8) & 7) << 12 | reg << 8 | value & 255
    return hw(first, second)


class DispatchReferenceTests(unittest.TestCase):
    def test_observed_calls_all_seven(self):
        data = bytearray(0x50400)
        fragments = {0x5022A: 'fff7cdfb', 0x5033C: 'fff77dfa',
                     0x4FC80: 'fff708fb', 0x4FD98: 'fff7e8fb',
                     0x4FEB8: 'fff7ecfb', 0x4FFD6: 'fff703fc',
                     0x500FA: 'fff750fb'}
        for pos, encoded in fragments.items():
            data[pos:pos + 4] = bytes.fromhex(encoded)
        result = scan_dispatch(data)
        self.assertTrue(result['all_known_direct_call_controls_hit'])
        self.assertEqual(len(result['known_direct_call_controls']), len(CALL_CONTROLS))
        for rev in (16, 17, 18, 20, 21, 22, 26):
            self.assertEqual(result['groups'][f'r{rev}_writer']['direct_branch']['total'], 1)
        data[0x4FFD6:0x4FFDA] = b'\0' * 4
        self.assertFalse(scan_dispatch(data)['all_known_direct_call_controls_hit'])

    def test_pointer_address_spaces_and_alignment(self):
        address = STATIC_BASE + 0x4FC48
        data = word(address + 1) + word(address) + hw(0) + word(address + 1) + word(0x4FC49)
        group = scan_dispatch(data)['groups']['r18_wrapper']
        self.assertEqual(group['thumb_pointer_word']['total'], 2)
        self.assertEqual(group['even_address_word']['total'], 1)
        self.assertEqual([c['aligned_word'] for c in group['thumb_pointer_word']['candidates']], [True, False])
        self.assertEqual(group['literal_load']['total'], 0)

    def test_literal_load_and_nearby_blx(self):
        # LDR r3,[pc,#4] at 0 reads the aligned word at 8; BLX r3 at 2.
        address = STATIC_BASE + 0x4FC48 + 1
        data = hw(0x4B01, 0x4798, 0xBF00, 0xBF00) + word(address)
        group = scan_dispatch(data)['groups']['r18_wrapper']
        self.assertEqual(group['literal_load']['total'], 1)
        self.assertEqual(group['nearby_register_branch']['total'], 1)
        self.assertEqual(group['nearby_register_branch']['candidates'][0]['source_kind'], 'literal_load')
        wrong_reg = hw(0x4B01, 0x4790, 0xBF00, 0xBF00) + word(address)
        self.assertEqual(scan_dispatch(wrong_reg)['groups']['r18_wrapper']['nearby_register_branch']['total'], 0)
        overwritten = hw(0x4B01, 0x2300, 0x4798, 0xBF00) + word(address)
        self.assertEqual(scan_dispatch(overwritten)['groups']['r18_wrapper']['nearby_register_branch']['total'], 0)
        even = data[:-4] + word(address - 1)
        self.assertEqual(scan_dispatch(even)['groups']['r18_wrapper']['nearby_register_branch']['total'], 0)

    def test_materialized_pointer_and_overwrite(self):
        address = STATIC_BASE + 0x4FFA0 + 1
        low = encode_half(4, address & 0xffff)
        high = encode_half(4, address >> 16, True)
        group = scan_dispatch(low + high + hw(0x47A0))['groups']['r22_wrapper']
        self.assertEqual(group['materialized_address']['total'], 1)
        self.assertEqual(group['nearby_register_branch']['total'], 1)
        group = scan_dispatch(low + hw(0x2400) + high)['groups']['r22_wrapper']
        self.assertEqual(group['materialized_address']['total'], 0)
        self.assertEqual(scan_dispatch(low + hw(*([0xBF00] * 16)) + high)['groups']['r22_wrapper']['materialized_address']['total'], 0)

    def test_branch_and_literal_shapes(self):
        self.assertEqual(short_branch(100, 0xE001), (106, 'b.n'))
        self.assertEqual(short_branch(100, 0xE7FE), (100, 'b.n'))
        self.assertIsNone(short_branch(100, 0xD001))
        self.assertEqual(literal_load(2, 0xF8DF, 0x3010), (20, 3, 4))
        self.assertEqual(literal_load(18, 0xF85F, 0x3010), (4, 3, 4))
        self.assertEqual(register_branch(0x4770), (14, 'bx'))
        self.assertIsNone(register_branch(0x4799))
        self.assertIsNone(mov_half(0xF2C0, 0x8000))

    def test_bounded_results_and_wrong_image(self):
        data = word(STATIC_BASE + 0x4FC48 + 1) * 3
        group = scan_dispatch(data, limit=1)['groups']['r18_wrapper']['thumb_pointer_word']
        self.assertEqual(group['total'], 3)
        self.assertTrue(group['truncated'])
        self.assertEqual(len(group['candidates']), 1)
        with self.assertRaises(ValueError):
            scan_dispatch(data, limit=0)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'bad.bin'
            path.write_bytes(data)
            with self.assertRaises(ValueError):
                audit(path)

import struct
import unittest
from whoop.accuracy.firmware_activity_wire import read_verified_inner, reference_axis_counter


class FirmwareActivityWireTests(unittest.TestCase):
    def fixture(self, tag):
        b = bytearray(176)
        b[:2] = b"\x2f\x16"
        b[13] = tag
        return b

    def test_tag4_mirror_and_state(self):
        b = self.fixture(4)
        struct.pack_into("<H", b, 139, 0x1234)
        struct.pack_into("<H", b, 159, 0x1234)
        b[163] = 0x7e
        ref = read_verified_inner(bytes(b))
        self.assertTrue(ref.mirror_matches)
        self.assertEqual(ref.context_state_raw, 0x7e)
        self.assertIsNone(ref.gait_code_raw)
        b[159] ^= 1
        ref = read_verified_inner(bytes(b))
        self.assertFalse(ref.mirror_matches)
        self.assertEqual(ref.mirror_word_raw, 0x1235)

    def test_tag6_raw_fields_and_opaque_other_layouts(self):
        b = self.fixture(6)
        struct.pack_into("<H", b, 15, 0xbeef)
        b[17] = 0xff
        b[168:172] = bytes((1, 5, 24, 0x9a))
        struct.pack_into("<H", b, 172, 0xabfe)
        ref = read_verified_inner(bytes(b))
        self.assertEqual(ref.context_word_raw, 0xbeef)
        self.assertEqual(ref.gait_code_raw, 0xff)
        self.assertEqual(ref.axis_counters_raw, (1, 5, 24))
        self.assertEqual(ref.context_state_raw, 0x9a)
        self.assertEqual(ref.cadence_word_raw, 0xabfe)
        self.assertFalse(ref.cadence_high_byte_zero)
        self.assertIsNone(ref.mirror_matches)
        b[14] = 1
        self.assertIsNone(read_verified_inner(bytes(b)))
        self.assertIsNone(read_verified_inner(bytes(b[:-1])))
        self.assertIsNone(read_verified_inner(bytes(self.fixture(9))))

    def test_counter_prior_buffer_and_unsigned_arithmetic(self):
        current = tuple(1 if i % 2 == 0 else -1 for i in range(25))
        self.assertEqual(reference_axis_counter((0,) * 25, current), 24)
        self.assertEqual(reference_axis_counter((2,) * 25, current), 0)
        self.assertEqual(reference_axis_counter((-1,) * 25, (-1,) * 25), 24)
        self.assertEqual(reference_axis_counter((0,) * 25, (0,) * 25), 0)
        with self.assertRaises(ValueError):
            reference_axis_counter((0,) * 24, current)

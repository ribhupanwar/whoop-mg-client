"""Pinned firmware tag-6 layout regressions (synthetic bytes, not physical data)."""
import struct
import unittest

from whoop.records import decode_v22


def make_inner():
    raw = bytearray(176)
    raw[:2] = b"\x2f\x16"
    struct.pack_into("<IIH", raw, 3, 11, 1769000000, 0)
    raw[13:15] = b"\x06\x00"
    struct.pack_into("<H", raw, 15, 0xBEEF)
    raw[17] = 0xA2
    axes = (tuple(range(-12, 13)), tuple(range(100, 125)),
            (-32768, 32767) + (0,) * 23)
    for start, axis in zip((18, 68, 118), axes):
        struct.pack_into("<25h", raw, start, *axis)
    raw[168:172] = bytes((4, 9, 21, 0xAB))
    struct.pack_into("<H", raw, 172, 0x00FE)
    raw[174:176] = b"\xA5\x5A"
    return raw, axes


class V22FirmwareTag6Tests(unittest.TestCase):
    def test_exact_offsets_and_existing_scale_unchanged(self):
        raw, axes = make_inner()
        record = decode_v22(bytes(raw))
        self.assertIsNotNone(record)
        fields = record.tag6_wire_fields
        self.assertIsNotNone(fields)
        self.assertEqual(fields.prefix_halfword_raw, 0xBEEF)
        self.assertEqual(fields.prefix_byte_raw, 0xA2)
        self.assertEqual(fields.acceleration_axes_raw, axes)
        self.assertEqual(fields.axis_activity_counters_raw, (4, 9, 21))
        self.assertEqual(fields.suffix_byte_raw, 0xAB)
        self.assertEqual(fields.suffix_halfword_raw, 0xFE)
        self.assertTrue(fields.suffix_high_byte_zero)
        self.assertEqual(fields.opaque_tail, b"\xA5\x5A")
        self.assertEqual(record.raw_body, bytes(raw[13:]))
        self.assertEqual(record.tagged_fields.acceleration_axes_g,
                         [[x / 4096.0 for x in axis] for axis in axes])

    def test_unknown_suffix_not_erased_or_rejected(self):
        raw, _ = make_inner()
        struct.pack_into("<H", raw, 172, 0xABFE)
        fields = decode_v22(bytes(raw)).tag6_wire_fields
        self.assertEqual(fields.suffix_halfword_raw, 0xABFE)
        self.assertFalse(fields.suffix_high_byte_zero)
        self.assertEqual(fields.opaque_tail, b"\xA5\x5A")

    def test_wrong_tag_subversion_and_length_do_not_gain_layout(self):
        raw, _ = make_inner()
        self.assertIsNone(decode_v22(bytes(raw[:-1])))
        for offset, value in ((13, 5), (14, 1)):
            other = bytearray(raw)
            other[offset] = value
            self.assertIsNone(decode_v22(bytes(other)).tag6_wire_fields)


if __name__ == "__main__":
    unittest.main()

"""V26 wire anchor regression coverage for the production decoder.

Both zero-extended 20-bit and sign-extended negative encodings are accepted
for compatibility. Unknown upper-bit layouts are quarantined. The aggregate
capture counts alone do not establish which encoding is mandatory.
"""
import struct
import unittest

from whoop.records import decode_v26


def frame(raw):
    data = bytearray(76)
    data[0:3] = bytes((0x2F, 26, 0x80))
    struct.pack_into("<IIH", data, 3, 42, 1800000000, 0)
    struct.pack_into("<I", data, 15, raw)
    return bytes(data)


class V26AnchorWireTests(unittest.TestCase):
    def test_supported_encodings(self):
        valid = {
            0x00059271: 0x59271, 0x0007FFFF: 524287,
            0x00080000: -524288, 0x000FFFFF: -1,
            0xFFF80000: -524288, 0xFFFFFFFF: -1,
            0xFFFF9A7E: -25986, 0xFFFF9AA8: -25944,
            0xFFFF9C52: -25518,
        }
        for raw, expected in valid.items():
            with self.subTest(raw=hex(raw)):
                record = decode_v26(frame(raw))
                self.assertIsNotNone(record)
                self.assertEqual(record.samples[0], expected)

    def test_unknown_upper_bits_rejected(self):
        for raw in (0x00100005, 0x00200000, 0x7FF00000, 0xFFF00000, 0xFFF7FFFF):
            with self.subTest(raw=hex(raw)):
                self.assertIsNone(decode_v26(frame(raw)))


if __name__ == "__main__":
    unittest.main()

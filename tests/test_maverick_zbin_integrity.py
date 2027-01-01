import gzip
import struct
import unittest
import zlib

from tools.inspect_maverick_zbin import HEADER, MAX_INPUT, inspect


def make_envelope(payload, kind):
    header = bytearray(HEADER)
    body_crc = zlib.crc32(payload)
    struct.pack_into("<IIII", header, 0, body_crc, len(payload), 5, kind)
    if kind == 5:
        struct.pack_into("<III", header, 0x114, HEADER + len(payload),
                         HEADER + len(payload) - 2, HEADER)
    struct.pack_into("<II", header, 504, zlib.crc32(header[8:504]), body_crc)
    return bytes(header) + payload


def wrap(inner, tail=b"\x00\x00"):
    return make_envelope(gzip.compress(inner) + tail, 5)


class MaverickIntegrityTests(unittest.TestCase):
    def setUp(self):
        self.inner = make_envelope(b"synthetic firmware payload", 1)
        self.image = wrap(self.inner)

    def test_nested_integrity_does_not_authorize_install(self):
        report = inspect(self.image)
        self.assertEqual(report["outer"]["type"], 5)
        self.assertEqual(report["inner"]["type"], 1)
        self.assertTrue(report["gzip_integrity"])
        self.assertFalse(report["manufacturer_authenticity_verified"])
        self.assertFalse(report["installation_authorized"])

    def test_reject_outer_truncation_and_corruption(self):
        for bad in (self.image[:-1], self.image[:100] + bytes([self.image[100] ^ 1]) + self.image[101:],
                    self.image[:HEADER] + bytes([self.image[HEADER] ^ 1]) + self.image[HEADER+1:]):
            with self.assertRaises(ValueError):
                inspect(bad)

    def test_reject_inner_corruption_even_with_valid_outer_crc(self):
        bad = self.inner[:-1] + bytes([self.inner[-1] ^ 1])
        with self.assertRaisesRegex(ValueError, "CRC"):
            inspect(wrap(bad))

    def test_reject_unexpected_padding(self):
        with self.assertRaisesRegex(ValueError, "trailing"):
            inspect(wrap(self.inner, b"\x01\x00"))

    def test_input_bound(self):
        with self.assertRaisesRegex(ValueError, "bound"):
            inspect(b"\x00" * (MAX_INPUT + 1))


if __name__ == "__main__":
    unittest.main()

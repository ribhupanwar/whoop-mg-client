"""Synthetic envelope fixtures, not hardware captures."""
import binascii
import unittest

from whoop.accuracy.gen5_frame_validation import Frame, crc16_modbus, decode_frame, encode_frame
from whoop.accuracy.gen5_format2_evidence import PINNED_SHA256, inspect_format2


def fixture(inner, version=2, marker=b"\x01\x00", declared=None):
    length = len(inner) + 4 if declared is None else declared
    header = b"\xaa" + bytes([version]) + length.to_bytes(2, "little") + marker
    return header + crc16_modbus(header).to_bytes(2, "little") + inner + binascii.crc32(inner).to_bytes(4, "little")


class Format2EvidenceTests(unittest.TestCase):
    def inspect(self, frame, sha=PINNED_SHA256):
        return inspect_format2(frame, firmware_sha256=sha)

    def test_exact_frame_keeps_padding_and_unknown_bytes(self):
        payload = b"\x40\x01\xaa\x02\x00\x00\x00\x00"
        result = self.inspect(fixture(payload))
        self.assertEqual(result.opaque_padded_inner, payload)
        self.assertEqual(result.declared_length, 12)
        self.assertTrue(result.observed_caller_prefix)
        self.assertFalse(self.inspect(fixture(b"abcd")).observed_caller_prefix)

    def test_unknown_digest_version_and_direction_rejected(self):
        self.assertIsNone(self.inspect(fixture(b"abcd"), "0" * 64))
        for version in (1, 3, 255):
            self.assertIsNone(self.inspect(fixture(b"abcd", version=version)))
        self.assertIsNone(self.inspect(fixture(b"abcd", marker=b"\x00\x01")))

    def test_checksums_required_independently(self):
        for offset in (6, 7, 8, -1):
            raw = bytearray(fixture(b"abcd"))
            raw[offset] ^= 1
            self.assertIsNone(self.inspect(bytes(raw)))

    def test_length_alignment_truncation_and_trailing_bytes(self):
        good = fixture(b"abcd")
        for raw in (good[:-1], good + b"\x00", fixture(b"abc"), fixture(b"", declared=4),
                    fixture(b"abcd", declared=12)):
            self.assertIsNone(self.inspect(raw))

    def test_maximum_aligned_envelope_bound(self):
        self.assertIsNotNone(self.inspect(fixture(bytes(65520))))
        self.assertIsNone(self.inspect(fixture(bytes(65524))))

    def test_embedded_format1_remains_opaque_and_legacy_parser_stays_strict(self):
        embedded = encode_frame(Frame(1, b"abcd"))
        outer = fixture(b"\x40\x01\x00\x00" + embedded)
        self.assertEqual(self.inspect(outer).opaque_padded_inner[4:], embedded)
        with self.assertRaises(ValueError):
            decode_frame(outer)
        self.assertEqual(decode_frame(embedded).inner, b"abcd")


if __name__ == "__main__":
    unittest.main()

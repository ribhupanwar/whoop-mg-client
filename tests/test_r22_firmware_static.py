import struct
import unittest

from whoop.accuracy.r22_firmware_static import (
    PINNED_SHA256, StaticTag3, StaticTag6, decode_static_r22,
)


def fixture(tag):
    inner = bytearray(176)
    inner[:2] = b"\x2f\x16"
    inner[13] = tag
    return inner


class R22FirmwareStaticTests(unittest.TestCase):
    def decode(self, inner, sha=PINNED_SHA256):
        return decode_static_r22(bytes(inner), firmware_sha256=sha)

    def test_tag3_preserves_unassigned_words_without_decoding_as_deltas(self):
        inner = fixture(3)
        for start, anchor, extra in ((15, 0xFEDCBA98, 0x7FFF), (67, 7, 0x8000)):
            struct.pack_into("<I23hH", inner, start, anchor, -32768, *range(1, 23), extra)
        result = self.decode(inner)
        self.assertIsInstance(result, StaticTag3)
        self.assertEqual([w.anchor_bits for w in result.windows], [0xFEDCBA98, 7])
        self.assertEqual([len(w.deltas_raw) for w in result.windows], [23, 23])
        self.assertEqual([w.deltas_raw[0] for w in result.windows], [-32768, -32768])
        self.assertEqual([w.deltas_raw[-1] for w in result.windows], [22, 22])
        self.assertEqual([w.unassigned_word_raw for w in result.windows], [0x7FFF, 0x8000])

    def test_tag6_preserves_raw_axes_and_metadata(self):
        inner = fixture(6)
        struct.pack_into("<HB", inner, 15, 0xABCD, 0xEF)
        for start, value in ((18, -32768), (68, 32767), (118, -4)):
            struct.pack_into("<25h", inner, start, *([value] * 25))
        inner[168:176] = bytes.fromhex("01020304cdabbeef")
        result = self.decode(inner)
        self.assertIsInstance(result, StaticTag6)
        self.assertEqual((result.prefix_word_raw, result.prefix_byte_raw), (0xABCD, 0xEF))
        self.assertEqual(result.axes_raw, ((-32768,) * 25, (32767,) * 25, (-4,) * 25))
        self.assertEqual(result.axis_counter_bytes_raw, b"\x01\x02\x03")
        self.assertEqual((result.suffix_byte_raw, result.suffix_word_raw), (4, 0xABCD))
        self.assertEqual(result.opaque_tail, b"\xbe\xef")

    def test_requires_matching_source_hash(self):
        for tag in (3, 6):
            self.assertIsNone(self.decode(fixture(tag), "0" * 64))

    def test_unknown_subversion_or_tag_stays_opaque(self):
        for tag in (3, 6):
            inner = fixture(tag)
            inner[14] = 1
            self.assertIsNone(self.decode(inner))
        for tag in (0, 1, 2, 4, 5, 9, 255):
            self.assertIsNone(self.decode(fixture(tag)))

    def test_rejects_wrong_envelope(self):
        inner = fixture(3)
        self.assertIsNone(self.decode(inner[:-1]))
        self.assertIsNone(self.decode(inner + b"\0"))
        inner[1] = 18
        self.assertIsNone(self.decode(inner))
        inner[1] = 22
        inner[0] = 0x28
        self.assertIsNone(self.decode(inner))


if __name__ == "__main__":
    unittest.main()

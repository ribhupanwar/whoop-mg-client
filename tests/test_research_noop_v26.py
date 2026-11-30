import struct
import unittest
from whoop.research_noop_v26 import parse_noop_v26_frame


class NoopV26EvidenceTests(unittest.TestCase):
    def frame(self):
        b = bytearray(88)
        b[0], b[8], b[9], b[11], b[12], b[21] = 0xAA, 47, 26, 7, 0x41, 13
        struct.pack_into("<I", b, 15, 1_780_000_000)
        struct.pack_into("<24h", b, 27, *range(-12, 12))
        return bytes(b)

    def test_channel_at_21_not_12(self):
        parsed = parse_noop_v26_frame(self.frame(), crc_validated=True)
        self.assertIsNotNone(parsed)
        self.assertEqual(parsed.channel, 13)
        self.assertEqual(parsed.samples_raw[0], -12)
        self.assertEqual(len(parsed.samples_raw), 24)

    def test_requires_verified_crc(self):
        self.assertIsNone(parse_noop_v26_frame(self.frame()))

    def test_rejects_wrong_layout(self):
        self.assertIsNone(parse_noop_v26_frame(self.frame()[:76], crc_validated=True))

    def test_rejects_invalid_channel(self):
        b = bytearray(self.frame())
        b[21] = 0x41
        self.assertIsNone(parse_noop_v26_frame(bytes(b), crc_validated=True))


if __name__ == "__main__":
    unittest.main()

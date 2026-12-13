"""V26 Python/Swift anchor parity: synthetic-only forensic regression.

No upper-bit interpretation is promoted to production without a real CRC-valid
Gen5/MG fixture. The Swift branch is transcribed from
ios/Strap/Protocol/Gen5V26Record.swift (not executed by this test).
"""
import struct
import unittest


def python_anchor(raw):
    signed = struct.unpack("<i", struct.pack("<I", raw))[0]
    return signed - (1 << 20) if signed >= (1 << 19) else signed


def swift_anchor_reference(raw):
    if (1 << 19) <= raw < (1 << 20):
        return raw - (1 << 20)
    return struct.unpack("<i", struct.pack("<I", raw))[0]


class V26AnchorCrossLanguageTests(unittest.TestCase):
    def test_verified_shared_twenty_bit_domain(self):
        for raw in (0, 1, 0x7FFFF, 0x80000, 0xFFFFF):
            with self.subTest(raw=hex(raw)):
                self.assertEqual(python_anchor(raw), swift_anchor_reference(raw))

    @unittest.expectedFailure
    def test_upper_bit_20_disagreement(self):
        self.assertEqual(python_anchor(0x00100005), swift_anchor_reference(0x00100005))

    @unittest.expectedFailure
    def test_upper_bit_21_disagreement(self):
        self.assertEqual(python_anchor(0x00200000), swift_anchor_reference(0x00200000))

    @unittest.expectedFailure
    def test_high_positive_upper_bits_disagreement(self):
        self.assertEqual(python_anchor(0x7FF00000), swift_anchor_reference(0x7FF00000))


if __name__ == "__main__":
    unittest.main()

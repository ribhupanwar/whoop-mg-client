"""Signed 20-bit V26 anchor validation, based on aggregate real STRAP captures.

2026-12-02 diagnostic archive: 33,602 V26 frames; 32,615 anchors
with upper bits 0x000 and 987 with upper bits 0xFFF. No raw user
health traces are committed here. Noncanonical words are quarantined.
"""
import unittest


def decode_canonical_anchor(raw):
    low20 = raw & 0xFFFFF
    expected = low20 | (0xFFF00000 if low20 & 0x80000 else 0)
    if raw != expected:
        return None
    return low20 - (1 << 20) if low20 & 0x80000 else low20


class V26CanonicalAnchorTests(unittest.TestCase):
    def test_positive_real_fixture_anchor(self):
        self.assertEqual(decode_canonical_anchor(0x00059271), 0x59271)

    def test_negative_real_capture_examples(self):
        for raw in (0xFFFF9A7E, 0xFFFF9AA8, 0xFFFF9C52):
            with self.subTest(raw=hex(raw)):
                self.assertEqual(decode_canonical_anchor(raw), raw - (1 << 32))

    def test_signed_twenty_bit_boundaries(self):
        self.assertEqual(decode_canonical_anchor(0), 0)
        self.assertEqual(decode_canonical_anchor(0x0007FFFF), 524287)
        self.assertEqual(decode_canonical_anchor(0xFFF80000), -524288)
        self.assertEqual(decode_canonical_anchor(0xFFFFFFFF), -1)

    def test_unknown_upper_bits_rejected(self):
        for raw in (0x00080000, 0x000FFFFF, 0x00100005, 0x00200000, 0x7FF00000):
            with self.subTest(raw=hex(raw)):
                self.assertIsNone(decode_canonical_anchor(raw))


if __name__ == "__main__":
    unittest.main()

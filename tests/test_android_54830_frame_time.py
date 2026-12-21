import hashlib
import struct
import unittest

from tools.research.verify_android_54830_frame_time import SPANS, digest_windows


class AndroidFrameTimeFingerprintTests(unittest.TestCase):
    def test_ordered_bytes_and_locations(self):
        data = {1: b'abcde', 2: b'12345'}
        spans = ((1, 1, 2), (2, 2, 3))
        expected = hashlib.sha256(struct.pack('<III', 1, 1, 2) + b'bc' +
                                  struct.pack('<III', 2, 2, 3) + b'345').hexdigest()
        self.assertEqual(digest_windows(data, spans), expected)
        self.assertNotEqual(digest_windows(data, spans[::-1]), expected)
        self.assertNotEqual(digest_windows({1: b'abXde', 2: b'12345'}, spans), expected)

    def test_invalid_ranges(self):
        for span in ((1, -1, 1), (1, 0, 0), (1, 2, 3)):
            with self.subTest(span=span), self.assertRaises(ValueError):
                digest_windows({1: b'abc'}, (span,))

    def test_pinned_inventory(self):
        self.assertEqual(len(SPANS), 42)
        self.assertEqual({dex for dex, _, _ in SPANS}, {1, 2, 9})
        self.assertEqual(len(set(SPANS)), len(SPANS))

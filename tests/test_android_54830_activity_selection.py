import hashlib
import struct
import unittest

from tools.research.verify_android_54830_activity_selection import fingerprint, POINTS


class ActivitySelectionFingerprintTests(unittest.TestCase):
    def test_valid(self):
        b = b'dex\n' + bytes.fromhex('1a000000')
        self.assertEqual(
            fingerprint({1: b}, {1: (4,)}),
            hashlib.sha256(struct.pack('<III', 1, 4, 4) + b[4:]).hexdigest(),
        )

    def test_mutation(self):
        a = b'dex\n' + bytes.fromhex('1a000000')
        b = b'dex\n' + bytes.fromhex('1a000100')
        self.assertNotEqual(fingerprint({1: a}, {1: (4,)}), fingerprint({1: b}, {1: (4,)}))

    def test_reject(self):
        for b, p in (
            (b'xxxx' + bytes.fromhex('1a000000'), 4),
            (b'dex\n' + bytes.fromhex('1a000000'), 5),
            (b'dex\n' + bytes.fromhex('6e000000'), 4),
            (b'dex\n' + bytes.fromhex('00000000'), 4),
        ):
            with self.subTest(p=p), self.assertRaises(ValueError):
                fingerprint({1: b}, {1: (p,)})

    def test_inventory(self):
        self.assertEqual(sum(map(len, POINTS.values())), 54)

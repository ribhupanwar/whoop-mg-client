import math
import struct
import unittest
from whoop.accuracy.activity_family import BASIC_DOMAIN, R21_DOMAIN, features, fit, qualified_r21_features


def block(i):
    b = bytearray(1232)
    b[:2] = bytes((47, 21))
    struct.pack_into("<IIH", b, 3, i*3, 1000+i, 0)
    b[13:20] = bytes((4,100,0,100,0,3,0))
    struct.pack_into("<HH", b, 620, 100, 100)
    struct.pack_into("<100h", b, 20, *([4096]*100))
    return b


class MotionFamilyTests(unittest.TestCase):
    def test_constant_and_orientation(self):
        zero = [0.0]*100
        a = features([[1.0]*100, zero, zero, zero, zero, zero])
        self.assertEqual(a, features([zero, zero, [1.0]*100, zero, zero, zero]))
        self.assertAlmostEqual(a[0], math.log(2))
        self.assertEqual(a[1:3], (0.0, 0.0))
        self.assertEqual(a[8:], (0.0,)*8)
        self.assertIsNone(features([zero]*5))
        self.assertIsNone(features([zero]*5 + [[math.nan]*100]))

    def test_contiguous_r21_and_interleaved_indices(self):
        blocks = [block(i) for i in range(10)]
        v = qualified_r21_features(blocks)
        self.assertEqual(v, features([[1.0]*100]+[[0.0]*100]*5))
        self.assertIsNone(qualified_r21_features(blocks[:9]))
        self.assertIsNone(qualified_r21_features(blocks[:9]+[block(11)]))
        self.assertIsNone(qualified_r21_features(blocks[:9]+[block(8)]))
        blocks[-1][625] = 1
        self.assertIsNone(qualified_r21_features(blocks))

    def test_missing_gyro_and_rails(self):
        blocks = [block(i) for i in range(10)]
        struct.pack_into("<H", blocks[0], 622, 0)
        self.assertIsNone(qualified_r21_features(blocks))
        blocks[0] = block(0)
        struct.pack_into("<h", blocks[0], 632, -32768)
        self.assertIsNone(qualified_r21_features(blocks))

    def test_learned_ranking_and_domain_isolation(self):
        model = fit([((0.0,)*16, "rest"), ((2.0,)*16, "run")], BASIC_DOMAIN)
        self.assertEqual(model.rank((1.8,)*16, BASIC_DOMAIN)[0][0], "run")
        self.assertIsNone(model.rank((1.8,)*16, R21_DOMAIN))
        self.assertIsNone(model.rank((math.nan,)*16, BASIC_DOMAIN))
        with self.assertRaises(ValueError):
            fit([((0.0,)*16, "rest")], BASIC_DOMAIN)

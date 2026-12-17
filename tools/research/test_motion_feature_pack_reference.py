import unittest

from motion_feature_pack_reference import pack_motion_row


class MotionFeaturePackTests(unittest.TestCase):
    def test_nine_channels(self):
        row = pack_motion_row((3, 4, 0), (0, 0, 12), (0, 1, 0), 9)
        self.assertEqual(row, (3, 4, 0, 0, 0, 12, 5, 12, 4))

    def test_eleven_channels(self):
        row = pack_motion_row((3, 4, 0), (0, 0, 12), (0, 1, 0), 11)
        self.assertEqual(row, (3, 4, 0, 0, 0, 12, 0, 1, 0, 5, 12))

    def test_signed_projection(self):
        self.assertEqual(pack_motion_row((0, -2, 0), (0, 0, 0), (0, 1, 0), 9)[-1], -2)

    def test_stationary(self):
        self.assertEqual(pack_motion_row((0, 0, 0), (0, 0, 0), (0, 0, 1), 9), (0,)*9)

    def test_bad_inputs(self):
        for a, r, g, width in [((1, 2), (0,)*3, (0,)*3, 9),
                               ((0,)*3, (0,)*3, (float('nan'), 0, 0), 11),
                               ((0,)*3, (0,)*3, (0,)*3, 6),
                               ((1e308,)*3, (0,)*3, (1e308,)*3, 9)]:
            with self.subTest(width=width), self.assertRaises(ValueError):
                pack_motion_row(a, r, g, width)


if __name__ == '__main__':
    unittest.main()

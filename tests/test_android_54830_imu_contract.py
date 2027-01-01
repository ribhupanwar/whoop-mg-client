import struct
import unittest
from tools.research.verify_android_54830_imu_contract import paired_r21


def sample(n=99, gyro_n=None, ar=3, gr=5, rate=100):
    b = bytearray(1232)
    b[:2] = bytes((0x2f, 21))
    struct.pack_into('<HH', b, 14, rate, n)
    b[18] = ar
    struct.pack_into('<H', b, 622, n if gyro_n is None else gyro_n)
    b[624] = gr
    for base, value in zip((20, 220, 420, 632, 832, 1032), (4096, -4096, 0, 16384, -16384, 0)):
        struct.pack_into('<h', b, base, value)
    return b


class AndroidImuContractTests(unittest.TestCase):
    def test_nominal_range_and_axis_order(self):
        rate, a, g = paired_r21(sample())
        self.assertEqual((rate, len(a), len(g)), (100, 99, 99))
        self.assertEqual(a[0], (1, -1, 0))
        self.assertEqual(g[0], (1000, -1000, 0))

    def test_alternate_range(self):
        _, a, g = paired_r21(sample(ar=2, gr=4, n=100))
        self.assertEqual(a[0], (0.5, -0.5, 0))
        self.assertEqual(g[0], (500, -500, 0))

    def test_unknown_range_and_unpaired_rejection(self):
        for b in (sample(ar=0), sample(gr=6), sample(gyro_n=98), sample(n=0),
                  sample(n=101), sample(rate=0), sample(rate=50), sample()[:-1]):
            with self.assertRaises(ValueError):
                paired_r21(b)

    def test_startup_partial_not_padded(self):
        self.assertEqual(len(paired_r21(sample(n=1))[1]), 1)
        with self.assertRaises(ValueError):
            paired_r21(sample(n=100, gyro_n=0))

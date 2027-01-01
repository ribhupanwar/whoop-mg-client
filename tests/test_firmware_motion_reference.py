import struct
import unittest

from whoop.accuracy.firmware_motion_reference import compare_verified_inner


class FirmwareMotionReferenceTests(unittest.TestCase):
    def fixture(self, n=2):
        b = bytearray(1232)
        b[:2] = bytes((43, 21))
        b[13:20] = bytes((4, 100, 0, n, 0, 3, 0))
        struct.pack_into("<3h", b, 20, 4096, 8192, -32768)
        return b

    def test_partial_and_accel_only(self):
        b = self.fixture()
        ref = compare_verified_inner(bytes(b))
        self.assertIsNotNone(ref)
        self.assertEqual((ref.measured_samples, ref.repeated_positions), (2, 98))
        self.assertEqual(ref.axes[0].minimum, 1)
        self.assertEqual(ref.axes[0].maximum, 2)
        self.assertAlmostEqual(ref.magnitude.mean, 1.99, places=5)
        self.assertEqual(ref.max_adjacent_magnitude_delta, 1)
        self.assertEqual(struct.unpack_from("<H", b, 16)[0], 2)

    def test_reject_wrong_shape_metadata_and_declared_rails(self):
        for offset, value in ((0, 52), (1, 18), (13, 3), (14, 50), (18, 5),
                              (19, 1), (21, 0x80), (623, 1), (12, 0x80)):
            b = self.fixture()
            b[offset] = value
            self.assertIsNone(compare_verified_inner(bytes(b)))
        self.assertIsNone(compare_verified_inner(bytes(self.fixture(1))))
        self.assertIsNone(compare_verified_inner(bytes(self.fixture())[:-1]))

    def test_full_block(self):
        b = self.fixture(100)
        struct.pack_into("<100h", b, 20, *([4096] * 100))
        ref = compare_verified_inner(bytes(b))
        self.assertEqual((ref.measured_samples, ref.repeated_positions), (100, 0))
        self.assertEqual(ref.magnitude.mean, 1)
        self.assertEqual(ref.max_adjacent_magnitude_delta, 0)

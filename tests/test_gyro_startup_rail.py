"""Regression fixtures for gyroscope startup rail diagnostics.

These tests exercise the existing ``verify_v21_raw_bytes`` gyro rail counter
using synthetic sentinel values only. They do not invent any physical
calibration: a raw axis of -32768 is the int16 negative rail and is reported
as a ``gyro_rail_sample`` without assigning it a physical meaning.
"""

import struct
import unittest

from whoop.records import (
    V21_GYRO_OFFSET,
    V21_AXIS_STRIDE_BYTES,
    decode_v21,
)
from whoop.windows_bridge import verify_v21_raw_bytes


def imu_inner_with_gyro_rails(rail_axes):
    """Synthetic v21 buffer whose first gyro sample carries ``rail_axes``.

    ``rail_axes`` is a 3-tuple of raw int16 values for the first gyro sample;
    remaining samples are zero. Literal offsets are used so the fixture does
    not echo the decoder's own constants.
    """
    inner = bytearray(1232)
    inner[0] = 0x2F
    inner[1] = 21
    inner[2] = 0x80
    struct.pack_into("<I", inner, 3, 4242)
    struct.pack_into("<I", inner, 7, 1_800_000_000)
    struct.pack_into("<H", inner, 11, 16384)
    struct.pack_into("<H", inner, 16, 0)  # accel_count
    struct.pack_into("<H", inner, 622, 1)  # gyro_count
    for axis, val in enumerate(rail_axes):
        struct.pack_into("<h", inner, 632 + axis * V21_AXIS_STRIDE_BYTES, val)
    return bytes(inner)


class TestGyroStartupRail(unittest.TestCase):
    def test_single_axis_rail_counted(self):
        inner = imu_inner_with_gyro_rails((-32768, 0, 0))
        imu = decode_v21(inner)
        report = verify_v21_raw_bytes(inner, imu)
        self.assertEqual(report["gyro_rail_samples"], 1)

    def test_all_axes_rail_counted_once_per_sample(self):
        inner = imu_inner_with_gyro_rails((-32768, -32768, -32768))
        imu = decode_v21(inner)
        report = verify_v21_raw_bytes(inner, imu)
        # One sample with any rail axis counts as a single rail sample.
        self.assertEqual(report["gyro_rail_samples"], 1)
        self.assertEqual(report["raw_verify_mismatches"], 0)

    def test_no_rail_no_count(self):
        inner = imu_inner_with_gyro_rails((0, 0, 0))
        imu = decode_v21(inner)
        report = verify_v21_raw_bytes(inner, imu)
        self.assertEqual(report["gyro_rail_samples"], 0)

    def test_positive_rail_not_counted_as_legacy_startup_negative_rail(self):
        # Preserve the original negative-only API; independently report both endpoints.
        inner = imu_inner_with_gyro_rails((32767, 0, 0))
        imu = decode_v21(inner)
        report = verify_v21_raw_bytes(inner, imu)
        self.assertEqual(report["gyro_rail_samples"], 0)
        self.assertEqual(report["gyro_negative_rail_samples"], 0)
        self.assertEqual(report["gyro_positive_rail_samples"], 1)
        self.assertEqual(report["gyro_any_rail_samples"], 1)
        self.assertEqual(imu.gyro_rail_sample_count, 1)

    def test_both_endpoints_in_one_vector_count_once(self):
        inner = imu_inner_with_gyro_rails((-32768, 32767, 32767))
        imu = decode_v21(inner)
        report = verify_v21_raw_bytes(inner, imu)
        self.assertEqual(report["gyro_rail_samples"], 1)
        self.assertEqual(report["gyro_negative_rail_samples"], 1)
        self.assertEqual(report["gyro_positive_rail_samples"], 1)
        self.assertEqual(report["gyro_any_rail_samples"], 1)
        self.assertEqual(imu.gyro_rail_sample_count, 1)


if __name__ == "__main__":
    unittest.main()
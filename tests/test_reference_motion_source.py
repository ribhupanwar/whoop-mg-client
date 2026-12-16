from collections import Counter
import struct
import unittest

from whoop.reference_motion_source import count_reference_motion_source, inspect_reference_motion_source


def wire(accel, gyro=100, route=0x2F):
    inner = bytearray(1232)
    inner[:2] = bytes((route, 21))
    struct.pack_into("<H", inner, 16, accel)
    struct.pack_into("<H", inner, 622, gyro)
    for axis in range(3):
        for i in range(100):
            struct.pack_into("<h", inner, 20 + axis * 200 + i * 2,
                             (-4096, 0, 4096)[axis] + i)
    return bytes(inner)


class ReferenceMotionSourceTests(unittest.TestCase):
    def test_all_declared_counts_do_not_read_unused_capacity(self):
        for n in range(1, 101):
            result = inspect_reference_motion_source(wire(n))
            self.assertEqual(result.declared_positions, n)
            self.assertEqual(result.reference_hold_positions, 100 - n)
            for axis in range(3):
                raw = result.raw_axes[axis]
                projected = result.reference_processing_axes[axis]
                self.assertEqual(len(raw), n)
                self.assertEqual(len(projected), 100)
                self.assertEqual(projected[:n], tuple(x / 4096 for x in raw))
                self.assertEqual(projected[n:], (raw[-1] / 4096,) * (100 - n))
            self.assertEqual(result.reference_tag6_raw_axes is not None, n == 100)

    def test_signed_scale_and_full_block_tag6_decimation(self):
        data = bytearray(wire(100, 0, 0x2B))
        struct.pack_into("<h", data, 20, -32768)
        struct.pack_into("<h", data, 220, 32767)
        result = inspect_reference_motion_source(data)
        self.assertEqual(result.reference_processing_axes[0][0], -8.0)
        self.assertEqual(result.reference_processing_axes[1][0], 32767 / 4096)
        self.assertEqual(result.reference_processing_axes[2][0], 1.0)
        for i, axis in enumerate(result.reference_tag6_raw_axes):
            self.assertEqual(len(axis), 25)
            self.assertEqual(axis, result.raw_axes[i][::4])

    def test_wrong_route_shape_and_zero_or_invalid_counts(self):
        valid = wire(100)
        for inner in (b"", valid[:-1], wire(0), wire(101), wire(100, 101),
                      wire(100, route=0x31), valid[:1] + b"\x16" + valid[2:]):
            self.assertIsNone(inspect_reference_motion_source(inner))

    def test_occurrence_census_separates_routes_and_invalid_counts(self):
        counts = Counter()
        for inner in (wire(100), wire(99), wire(0), wire(101), wire(50, 101),
                      wire(50, 0, 0x2B), wire(100, route=0x31)):
            count_reference_motion_source(inner, counts)
        self.assertEqual(counts, Counter({
            "r21_reference_motion_history_occurrences": 5,
            "r21_reference_motion_history_full_accel": 1,
            "r21_reference_motion_history_short_accel": 1,
            "r21_reference_motion_history_zero_accel": 1,
            "r21_reference_motion_history_malformed_counts": 2,
            "r21_reference_motion_history_declared_positions": 199,
            "r21_reference_motion_history_reference_hold_positions": 1,
            "r21_reference_motion_live_occurrences": 1,
            "r21_reference_motion_live_short_accel": 1,
            "r21_reference_motion_live_declared_positions": 50,
            "r21_reference_motion_live_reference_hold_positions": 50,
        }))


if __name__ == "__main__":
    unittest.main()

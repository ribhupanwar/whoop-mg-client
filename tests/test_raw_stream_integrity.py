"""Research-only regression guards for WHOOP Gen5 multi-stream integrity.

Synthetic fixtures test existing decoder contracts, not real hardware parity.
Run: python -m unittest tests.test_raw_stream_integrity -v
No production scoring or archive writes are changed.
"""
import struct
import unittest

from whoop.records import decode_v20, decode_v21, decode_v26


def inner(version, size, sequence, sec, subsec, packet_type=0x2F):
    data = bytearray(size)
    data[0] = packet_type
    data[1] = version
    data[2] = 0x80
    struct.pack_into("<IIH", data, 3, sequence, sec, subsec)
    return data


def tick_key(record):
    header = record.header
    if not 0 <= header.subsec_q15 < 32768:
        raise ValueError("invalid 32768 Hz subsecond")
    return (header.unix << 15) | header.subsec_q15


class RawStreamIntegrityTests(unittest.TestCase):
    def test_v20_v21_shared_strap_tick_and_distinct_sequence(self):
        sec, subsec = 1800000000, 16384
        optical = decode_v20(bytes(inner(20, 2128, 100, sec, subsec)))
        imu_bytes = inner(21, 1232, 101, sec, subsec)
        struct.pack_into("<H", imu_bytes, 16, 1)
        struct.pack_into("<H", imu_bytes, 622, 1)
        imu = decode_v21(bytes(imu_bytes))
        self.assertIsNotNone(optical)
        self.assertIsNotNone(imu)
        self.assertEqual(tick_key(optical), tick_key(imu))
        self.assertNotEqual(optical.header.record_index, imu.header.record_index)

    def test_v21_partial_counts_not_assumed_complete(self):
        data = inner(21, 1232, 200, 1800000000, 8192)
        struct.pack_into("<H", data, 16, 5)
        struct.pack_into("<H", data, 622, 2)
        decoded = decode_v21(bytes(data))
        self.assertIsNotNone(decoded)
        self.assertEqual((len(decoded.accel_g), len(decoded.gyro_dps)), (5, 2))
        self.assertLess(len(decoded.accel_g), 100)
        self.assertLess(len(decoded.gyro_dps), 100)

    def test_v21_accepts_independent_single_axis_counts(self):
        # Hardware startup frames may contain accel data before gyro arrives.
        # A single populated sensor block is valid; do not discard its samples.
        for accel_count, gyro_count in ((0, 1), (1, 0), (100, 0), (0, 100)):
            with self.subTest(accel_count=accel_count, gyro_count=gyro_count):
                data = inner(21, 1232, 210, 1800000000, 0)
                struct.pack_into("<H", data, 16, accel_count)
                struct.pack_into("<H", data, 622, gyro_count)
                decoded = decode_v21(bytes(data))
                self.assertIsNotNone(decoded)
                self.assertEqual(len(decoded.accel_g), accel_count)
                self.assertEqual(len(decoded.gyro_dps), gyro_count)

    def test_v21_rejects_empty_or_out_of_range_counts(self):
        for accel_count, gyro_count in ((0, 0), (101, 1), (1, 101)):
            with self.subTest(accel_count=accel_count, gyro_count=gyro_count):
                data = inner(21, 1232, 210, 1800000000, 0)
                struct.pack_into("<H", data, 16, accel_count)
                struct.pack_into("<H", data, 622, gyro_count)
                self.assertIsNone(decode_v21(bytes(data)))

    def test_tick_key_rejects_invalid_subsecond(self):
        data = inner(21, 1232, 211, 1800000000, 32768)
        struct.pack_into("<H", data, 16, 1)
        struct.pack_into("<H", data, 622, 1)
        decoded = decode_v21(bytes(data))
        self.assertIsNotNone(decoded)
        with self.assertRaises(ValueError):
            tick_key(decoded)

    def test_v26_large_valid_deltas_accumulate_without_wrap(self):
        data = inner(26, 76, 300, 1800000000, 0)
        struct.pack_into("<i", data, 15, 500000)
        struct.pack_into("<24h", data, 19, *([32766] * 24))
        decoded = decode_v26(bytes(data))
        self.assertIsNotNone(decoded)
        self.assertEqual(decoded.samples[-1], 500000 + 24 * 32766)

    def test_v26_clipped_delta_does_not_poison_later_samples(self):
        data = inner(26, 76, 301, 1800000001, 0)
        struct.pack_into("<i", data, 15, 1000)
        struct.pack_into("<24h", data, 19, 3, 32767, *([1] * 22))
        decoded = decode_v26(bytes(data))
        self.assertIsNotNone(decoded)
        self.assertTrue(decoded.saturated)
        self.assertEqual(decoded.samples, [1000, 1003])


if __name__ == "__main__":
    unittest.main()

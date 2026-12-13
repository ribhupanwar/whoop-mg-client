"""Regression cases derived from 2026-12-03 WHOOP Gen5 passive capture.

The actual BLE capture is NOT committed (device-identifying/timestamped data).
Observed: 249 CRC-valid 100/100 V21 records, one 99/99 record,
and 976 trailing bytes before a disconnect. These tests use synthetic data.
"""
import struct
import unittest

from whoop.framing import FrameReassembler, build_frame, parse_frame
from whoop.records import decode_v21


def synthetic_v21(count: int) -> bytes:
    inner = bytearray(1232)
    inner[0:2] = b"\x2b\x15"
    struct.pack_into("<I", inner, 3, 42)
    struct.pack_into("<I", inner, 7, 1796296758)
    struct.pack_into("<H", inner, 16, count)
    struct.pack_into("<H", inner, 622, count)
    for axis in range(3):
        for sample in range(count):
            struct.pack_into("<h", inner, 20 + axis * 200 + sample * 2, 200 + axis + sample)
            struct.pack_into("<h", inner, 632 + axis * 200 + sample * 2, 100 + axis + sample)
    return bytes(inner)


class RealCaptureShapeRegressionTests(unittest.TestCase):
    def test_100_and_99_sample_records(self):
        for count in (100, 99):
            with self.subTest(count=count):
                frame = build_frame(synthetic_v21(count))
                inner = parse_frame(frame)
                self.assertIsNotNone(inner)
                record = decode_v21(inner)
                self.assertIsNotNone(record)
                self.assertEqual(len(record.accel_g), count)
                self.assertEqual(len(record.gyro_dps), count)

    def test_fragmented_reassembly(self):
        frame = build_frame(synthetic_v21(100))
        reassembler = FrameReassembler()
        output = []
        for offset in range(0, len(frame), 244):
            output.extend(reassembler.feed(frame[offset:offset + 244]))
        self.assertEqual(len(output), 1)
        self.assertIsNotNone(decode_v21(output[0]))

    def test_truncated_record_is_not_a_valid_frame(self):
        frame = build_frame(synthetic_v21(100))
        self.assertIsNone(parse_frame(frame[:976]))
        reassembler = FrameReassembler()
        self.assertEqual(reassembler.feed(frame[:976]), [])
        self.assertEqual(reassembler.pending, 976)
        # A new connection should use a fresh reassembler; never splice sessions.
        reassembler = FrameReassembler()
        output = reassembler.feed(build_frame(synthetic_v21(99)))
        self.assertEqual(len(output), 1)
        self.assertEqual(len(decode_v21(output[0]).accel_g), 99)

    def test_crc_corruption_is_rejected(self):
        frame = bytearray(build_frame(synthetic_v21(100)))
        frame[90] ^= 1
        self.assertIsNone(parse_frame(bytes(frame)))


if __name__ == "__main__":
    unittest.main()

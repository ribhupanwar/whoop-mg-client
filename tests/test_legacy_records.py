import struct
import unittest

from whoop.framing import GEN4_PROFILE, GEN5_PROFILE, build_frame
from whoop.legacy_records import decode_legacy_frame
from whoop.records import decode_record


def inner(revision, length, packet_type=0x2F):
    b = bytearray(length)
    b[:3] = bytes((packet_type, revision, 0x80))
    struct.pack_into("<IIH", b, 3, 123, 1800000000, 16384)
    return b


def decode(b):
    return decode_legacy_frame(build_frame(bytes(b), GEN4_PROFILE))


class LegacyRecordTests(unittest.TestCase):
    def test_v9_only_corroborated_fields(self):
        b = inner(9, 80)
        b[17] = 66
        b[18] = 1
        struct.pack_into("<h", b, 19, 900)
        r = decode(b)
        self.assertEqual(r.heart_rate_raw, 66)
        self.assertEqual(r.record_index, 123)
        self.assertEqual(r.timestamp_seconds, 1800000000.5)
        self.assertIsNone(r.rr_intervals_ms)
        self.assertIsNone(r.gravity_g)
        self.assertIsNone(r.optical_words_raw)

    def test_v12_v24_shared_field_map_without_calibration(self):
        for revision in (12, 24):
            for length in (72, 80, 92):
                with self.subTest(revision=revision, length=length):
                    b = inner(revision, length)
                    b[17:19] = bytes((72, 2))
                    struct.pack_into("<hh", b, 19, 810, 830)
                    struct.pack_into("<3f", b, 36, -0.5, 0.25, 1.0)
                    for i, o in enumerate((29, 31, 64, 66, 68, 70)):
                        struct.pack_into("<H", b, o, 200 + i)
                    r = decode(b)
                    self.assertEqual(r.rr_intervals_ms, (810, 830))
                    self.assertEqual(r.gravity_g, (-0.5, 0.25, 1.0))
                    self.assertEqual(r.optical_words_raw, tuple(range(200, 206)))
                    self.assertEqual(r.raw_inner, bytes(b))
                    b[18] = 6
                    self.assertEqual(decode(b).rr_intervals_ms, ())
                    struct.pack_into("<f", b, 36, float("nan"))
                    self.assertIsNone(decode(b).gravity_g)

    def test_v25_signed_anchor_and_deltas_no_fake_hr_or_motion(self):
        b = inner(25, 76)
        struct.pack_into("<i", b, 15, -100)
        struct.pack_into("<24h", b, 19, 5, -3, 32767, *([1] * 21))
        r = decode(b)
        self.assertEqual(r.optical_window_raw[:4], (-100, -95, -98, None))
        self.assertEqual(r.optical_window_raw[3:], (None,) * 22)
        self.assertIsNone(r.heart_rate_raw)
        self.assertIsNone(r.gravity_g)
        self.assertIsNone(r.rr_intervals_ms)
        self.assertEqual(len(r.optical_deltas_raw), 24)
        struct.pack_into("<24h", b, 19, *([-1] * 24))
        self.assertEqual(decode(b).optical_window_raw[-1], -124)
        struct.pack_into("<24h", b, 19, -32768, *([1] * 23))
        self.assertEqual(decode(b).optical_window_raw[1:], (None,) * 24)

    def test_r10_r11_are_raw_live_records(self):
        b = inner(10, 1920, 0x2B)
        struct.pack_into("<100h", b, 85, *range(-100, 0))
        struct.pack_into("<h", b, 1088, -32768)
        r = decode(b)
        self.assertEqual(r.accel_axes_raw[0][0], -100)
        self.assertEqual(r.gyro_axes_raw[2][0], -32768)
        b[0] = 0x2F
        archived = decode(b)
        self.assertEqual(archived.accel_axes_raw, r.accel_axes_raw)
        self.assertEqual(archived.gyro_axes_raw, r.gyro_axes_raw)
        self.assertIsNone(decode(inner(10, 96)))
        c = inner(11, 440, 0x2B)
        struct.pack_into("<50i", c, 38, *range(-50, 0))
        struct.pack_into("<50i", c, 238, *range(50))
        r = decode(c)
        self.assertEqual(r.optical_channels_raw[0], tuple(range(-50, 0)))
        self.assertEqual(r.optical_channels_raw[1], tuple(range(50)))
        self.assertEqual(len(r.optical_descriptor_raw), 25)
        self.assertIsNone(r.accel_axes_raw)
        self.assertIsNone(r.heart_rate_raw)

    def test_crc_generation_type_and_length_gates(self):
        for rev, length, pkt in ((9, 80, 0x2F), (12, 80, 0x2F),
                                  (24, 92, 0x2F), (25, 76, 0x2F),
                                  (10, 1920, 0x2B), (11, 440, 0x2B)):
            b = inner(rev, length, pkt)
            self.assertIsNotNone(decode(b))
            self.assertIsNone(decode_legacy_frame(build_frame(bytes(b), GEN5_PROFILE)))
            self.assertIsNone(decode_record(bytes(b)))
            frame = bytearray(build_frame(bytes(b), GEN4_PROFILE))
            frame[-1] ^= 1
            self.assertIsNone(decode_legacy_frame(bytes(frame)))
            b[0] = 0x32
            self.assertIsNone(decode(b))
        for rev, length, pkt in ((10, 96, 0x2F), (11, 96, 0x2F),
                                  (25, 72, 0x2F), (19, 76, 0x2F),
                                  (28, 76, 0x2F)):
            self.assertIsNone(decode(inner(rev, length, pkt)))


if __name__ == "__main__":
    unittest.main()

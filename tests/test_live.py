"""Hardware-free tests for live WHOOP 5.0/MG packet decoders (Type 40/43/51/52).

Covers the live inner packet types that arrive while streaming: 0x28 compact
HR/RR, 0x2B R10 (accel+gyro+HR) and R11 (raw channels), and 0x33/0x34 ten-sample
IMU streams. Also exercises malformed, truncated and implausible-count frames so
the decoders fail closed rather than fabricate data. Runs in CI on any OS.
"""

import struct
import unittest

from whoop.live import (
    ACCEL_SCALE_G,
    GYRO_SCALE_DPS,
    PACKET_HISTORICAL_IMU_STREAM,
    PACKET_REALTIME_DATA,
    PACKET_REALTIME_IMU_STREAM,
    PACKET_REALTIME_RAW,
    REC_R10,
    REC_R11,
    decode_imu_stream,
    decode_live,
    decode_r10,
    decode_r11,
    decode_type40,
    realtime_rr,
)


def _u32(v: int) -> bytes:
    return struct.pack("<I", v)


def _i16(v: int) -> bytes:
    return struct.pack("<h", v)


class TestType40(unittest.TestCase):
    def _frame(self, unix=1_700_000_000, hr=72, rr=(900, 910, 920, 930), declared=None):
        inner = bytearray(20)
        inner[0] = PACKET_REALTIME_DATA
        inner[1] = 0
        inner[2:6] = _u32(unix)
        inner[8] = hr
        inner[9] = len(rr) if declared is None else declared
        for i, v in enumerate(rr[:4]):
            inner[10 + 2 * i : 12 + 2 * i] = _i16(v)
        return bytes(inner)

    def test_decodes_hr_and_rr(self):
        sample = decode_type40(self._frame())
        self.assertIsNotNone(sample)
        self.assertEqual(sample.unix, 1_700_000_000)
        self.assertEqual(sample.heart_rate, 72)
        self.assertEqual(sample.rr_ms, (900, 910, 920, 930))
        self.assertTrue(sample.wearing)

    def test_zero_hr_is_off_wrist_not_bradycardia(self):
        sample = decode_type40(self._frame(hr=0))
        self.assertEqual(sample.heart_rate, 0)
        self.assertFalse(sample.wearing)

    def test_declared_count_over_four_slots_rejected(self):
        # 0x28 has exactly four R-R slots; a count of 5 means wrong offset.
        self.assertIsNone(realtime_rr(self._frame(rr=(900,) * 4, declared=5)))

    def test_rr_out_of_range_dropped(self):
        inner = bytearray(self._frame(rr=(900, 100, 3000, 910)))
        sample = decode_type40(bytes(inner))
        self.assertEqual(sample.rr_ms, (900, 910))

    def test_truncated_rejected(self):
        self.assertIsNone(decode_type40(self._frame()[:8]))

    def test_wrong_packet_type_rejected(self):
        frame = bytearray(self._frame())
        frame[0] = 0x2B
        self.assertIsNone(decode_type40(bytes(frame)))


class TestR10(unittest.TestCase):
    def _frame(self, unix=1_700_000_000, hr=88, accel=1000, gyro=2000, rec=REC_R10, pkt=PACKET_REALTIME_RAW):
        length = 1920
        inner = bytearray(length)
        inner[0] = pkt
        inner[1] = rec
        inner[7:11] = _u32(unix)
        inner[17] = hr
        for i in range(100):
            inner[85 + 2 * i : 87 + 2 * i] = _i16(accel)
            inner[285 + 2 * i : 287 + 2 * i] = _i16(accel)
            inner[485 + 2 * i : 487 + 2 * i] = _i16(accel)
            inner[688 + 2 * i : 690 + 2 * i] = _i16(gyro)
            inner[888 + 2 * i : 890 + 2 * i] = _i16(gyro)
            inner[1088 + 2 * i : 1090 + 2 * i] = _i16(gyro)
        return bytes(inner)

    def test_decodes_accel_and_gyro(self):
        sample = decode_r10(self._frame())
        self.assertIsNotNone(sample)
        self.assertEqual(sample.heart_rate, 88)
        self.assertEqual(sample.sample_count, 100)
        ax, ay, az = sample.accel_g[0]
        self.assertAlmostEqual(ax, 1000 * ACCEL_SCALE_G, places=4)
        gx, gy, gz = sample.gyro_dps[0]
        self.assertAlmostEqual(gx, 2000 * GYRO_SCALE_DPS, places=4)
        # Constant accel => zero motion stddev.
        self.assertEqual(sample.activity, 0.0)

    def test_live_frame_at_any_length_is_r10(self):
        # A 0x2B frame is R10 even if shorter than the historical floor.
        short = self._frame()[:700]
        self.assertIsNotNone(decode_r10(short))

    def test_historical_short_frame_not_r10(self):
        # A short 0x2F whose inner[1] == 10 is NOT R10.
        frame = self._frame(pkt=0x2F)[:200]
        self.assertIsNone(decode_r10(frame))

    def test_wrong_record_type_rejected(self):
        self.assertIsNone(decode_r10(self._frame(rec=0x0B)))


class TestR11(unittest.TestCase):
    def _frame(self, unix=1_700_000_000):
        inner = bytearray(436)
        inner[0] = PACKET_REALTIME_RAW
        inner[1] = REC_R11
        inner[7:11] = _u32(unix)
        for i in range(50):
            inner[36 + 4 * i : 40 + 4 * i] = struct.pack("<i", i)
            inner[236 + 4 * i : 240 + 4 * i] = struct.pack("<i", -i)
        return bytes(inner)

    def test_decodes_raw_channels(self):
        sample = decode_r11(self._frame())
        self.assertIsNotNone(sample)
        self.assertEqual(sample.channel_a[0], 0)
        self.assertEqual(sample.channel_a[1], 1)
        self.assertEqual(sample.channel_b[1], -1)

    def test_short_rejected(self):
        self.assertIsNone(decode_r11(self._frame()[:100]))


class TestImuStream(unittest.TestCase):
    def _frame(self, pkt=PACKET_REALTIME_IMU_STREAM, unix=1_700_000_000, index=7):
        inner = bytearray(84)
        inner[0] = pkt
        inner[4:8] = _u32(unix)
        inner[14:16] = struct.pack("<H", index)
        for i in range(10):
            inner[24 + 2 * i : 26 + 2 * i] = _i16(4096)          # X
            inner[24 + 2 * (10 + i) : 26 + 2 * (10 + i)] = _i16(0)  # Y
            inner[24 + 2 * (20 + i) : 26 + 2 * (20 + i)] = _i16(0)  # Z
        return bytes(inner)

    def test_decodes_ten_samples(self):
        sample = decode_imu_stream(self._frame())
        self.assertIsNotNone(sample)
        self.assertEqual(sample.sample_count, 10)
        self.assertEqual(sample.index, 7)
        self.assertAlmostEqual(sample.magnitude_g[0], 1.0, places=4)

    def test_historical_stream_variant(self):
        sample = decode_imu_stream(self._frame(pkt=PACKET_HISTORICAL_IMU_STREAM))
        self.assertIsNotNone(sample)
        self.assertEqual(sample.packet_type, PACKET_HISTORICAL_IMU_STREAM)

    def test_short_rejected(self):
        self.assertIsNone(decode_imu_stream(self._frame()[:30]))


class TestDispatch(unittest.TestCase):
    def test_dispatch_type40(self):
        inner = bytearray(20)
        inner[0] = PACKET_REALTIME_DATA
        inner[2:6] = _u32(1_700_000_000)
        inner[8] = 70
        result = decode_live(bytes(inner))
        self.assertEqual(result.kind, "type40")

    def test_dispatch_imu_stream(self):
        inner = bytearray(84)
        inner[0] = PACKET_REALTIME_IMU_STREAM
        inner[4:8] = _u32(1_700_000_000)
        result = decode_live(bytes(inner))
        self.assertEqual(result.kind, "imu_stream")

    def test_unknown_returns_none(self):
        self.assertIsNone(decode_live(b"\x99\x00\x00"))


if __name__ == "__main__":
    unittest.main()
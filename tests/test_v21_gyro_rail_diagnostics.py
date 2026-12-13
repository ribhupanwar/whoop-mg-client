"""Diagnostic-only V21 gyro sentinel regression from WHOOP 5.0 field capture.

No physiological metric or sensor sample is changed by this test.
"""
import unittest

from whoop.records import IMUBuffer, RecordHeader, decode_v21, diagnose_v21_rejection


class TestV21GyroRailDiagnostics(unittest.TestCase):
    def test_gyro_rail_is_reported_without_discarding_samples(self):
        buf = IMUBuffer(
            header=RecordHeader(version=21, flags=0, record_index=1, unix=0, subsec_q15=0),
            accel_g=[(0.0, 0.0, 1.0)] * 100,
            gyro_dps=[(-2000.0, 0.0, 0.0)] * 3 + [(1.0, 2.0, 3.0)] * 96,
        )
        self.assertEqual(buf.accel_count, 100)
        self.assertEqual(buf.gyro_count, 99)
        self.assertEqual(buf.gyro_warmup_sentinel_count, 3)
        self.assertTrue(buf.gyro_has_warmup_sentinel_candidate)
        self.assertEqual(buf.gyro_dps[0][0], -2000.0)

    def test_structural_rejection_reasons_match_decoder(self):
        import struct

        valid = bytearray(1232)
        valid[0] = 0x2F
        valid[1] = 21
        struct.pack_into("<H", valid, 16, 100)
        struct.pack_into("<H", valid, 622, 99)
        self.assertIsNone(diagnose_v21_rejection(valid))
        self.assertIsNotNone(decode_v21(valid))

        cases = [
            (b"", "v21_wrong_packet_type_empty"),
            (bytes([0x30]) + bytes(valid[1:]), "v21_wrong_packet_type_0x30"),
        ]
        for data, reason in cases:
            self.assertEqual(diagnose_v21_rejection(data), reason)
            self.assertIsNone(decode_v21(data))

        bad_accel = bytearray(valid)
        struct.pack_into("<H", bad_accel, 16, 0)
        self.assertIsNone(diagnose_v21_rejection(bad_accel))
        self.assertIsNotNone(decode_v21(bad_accel))

        bad_gyro = bytearray(valid)
        struct.pack_into("<H", bad_gyro, 622, 101)
        self.assertEqual(diagnose_v21_rejection(bad_gyro), "v21_gyro_count_gt_100_101")
        self.assertIsNone(decode_v21(bad_gyro))

    def test_no_rail_does_not_raise_candidate(self):
        buf = IMUBuffer(
            header=RecordHeader(version=21, flags=0, record_index=1, unix=0, subsec_q15=0),
            accel_g=[],
            gyro_dps=[(0.0, 1.0, -1.0)],
        )
        self.assertEqual(buf.gyro_warmup_sentinel_count, 0)
        self.assertFalse(buf.gyro_has_warmup_sentinel_candidate)


if __name__ == "__main__":
    unittest.main()

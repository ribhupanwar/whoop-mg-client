"""Diagnostic-only V21 gyro sentinel regression from WHOOP 5.0 field capture.

No physiological metric or sensor sample is changed by this test.
"""
import unittest

from whoop.records import IMUBuffer, RecordHeader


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

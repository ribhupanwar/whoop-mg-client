"""WG50 firmware 50.43.1.0 V21 hardware-capture regression observations.

Source: 2026-12-02, 30-second bounded Windows BLE capture; original raw
JSONL remains private/off-repository because it contains device metadata.
This test verifies the observed first-frame gyro rail pattern independently
of any speculative interpretation as physical angular velocity.
"""
import struct
import unittest

from whoop.records import decode_v21
from whoop.windows_bridge import verify_v21_raw_bytes


class WG50V21HardwareRegression(unittest.TestCase):
    def test_startup_gyro_rail_is_reported_not_silently_normalized(self):
        # 1232-byte V21 layout; 99 samples per sensor on the observed
        # startup frame, 100 on subsequent frames. Synthetic fixture
        # reproduces only the observed rail condition, not a raw capture.
        inner = bytearray(1232)
        inner[0] = 0x2B
        inner[1] = 21
        struct.pack_into("<H", inner, 16, 99)
        struct.pack_into("<H", inner, 622, 99)
        for axis in range(3):
            for sample in range(4):
                struct.pack_into("<h", inner, 632 + axis * 200 + sample * 2, -32768)
        imu = decode_v21(bytes(inner))
        self.assertIsNotNone(imu)
        self.assertEqual(imu.accel_count, 99)
        self.assertEqual(imu.gyro_count, 99)
        verification = verify_v21_raw_bytes(bytes(inner), imu)
        self.assertEqual(verification["gyro_rail_samples"], 4)
        self.assertEqual(verification["raw_g0"], [-32768] * 3)
        self.assertEqual(verification["raw_verify_mismatches"], 0)

    def test_normal_gyro_does_not_report_rail(self):
        inner = bytearray(1232)
        inner[0] = 0x2B
        inner[1] = 21
        struct.pack_into("<H", inner, 16, 100)
        struct.pack_into("<H", inner, 622, 100)
        imu = decode_v21(bytes(inner))
        self.assertIsNotNone(imu)
        self.assertEqual(verify_v21_raw_bytes(bytes(inner), imu)["gyro_rail_samples"], 0)


if __name__ == "__main__":
    unittest.main()

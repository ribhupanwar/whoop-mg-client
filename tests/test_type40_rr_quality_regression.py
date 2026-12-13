"""Hardware-free regression tests for Gen5 RR decoding and 0x2A37 flags.

Synthetic fixtures only: no personal sensor captures or identifiers.
These tests validate framing/field semantics, NOT clinical HRV accuracy.
"""
import struct
import unittest

from whoop.constants import PacketType
from whoop.windows_bridge import decode_type40_inner, parse_standard_hr_measurement


def type40(*, hr=80, rr=(750,), declared=None):
    buf = bytearray(20)
    buf[0] = PacketType.REALTIME_DATA
    buf[1] = 2
    struct.pack_into("<IH", buf, 2, 1796290000, 8192)
    buf[8] = hr
    buf[9] = len(rr) if declared is None else declared
    for i, ms in enumerate(rr[:4]):
        struct.pack_into("<H", buf, 10 + 2 * i, ms)
    buf[18] = 1
    return bytes(buf)


class Type40RRRegression(unittest.TestCase):
    def test_multiple_intervals_preserve_order_and_declared_count(self):
        decoded = decode_type40_inner(type40(rr=(819, 1438, 1337)))
        self.assertEqual(decoded["rr_count_declared"], 3)
        self.assertEqual(decoded["rr_ms"], [819, 1438, 1337])

    def test_rr_is_not_rejected_due_to_instantaneous_hr_disagreement(self):
        decoded = decode_type40_inner(type40(hr=80, rr=(1200, 750)))
        self.assertEqual(decoded["rr_ms"], [1200, 750])

    def test_no_rr_packet_remains_valid_hr(self):
        decoded = decode_type40_inner(type40(rr=()))
        self.assertTrue(decoded["has_valid_hr"])
        self.assertEqual(decoded["rr_count_declared"], 0)
        self.assertEqual(decoded["rr_ms"], [])

    def test_incomplete_rr_payload_is_not_partially_accepted(self):
        decoded = decode_type40_inner(type40(rr=(750,), declared=5))
        self.assertEqual(decoded["rr_count_declared"], 5)
        self.assertEqual(decoded["rr_ms"], [])

    def test_standard_hr_sensor_contact_bit_has_no_extra_byte(self):
        # Flags 0x16: sensor contact supported+detected, RR present.
        # Contact status is encoded in flags, not in a payload byte.
        payload = bytes([0x16, 80]) + struct.pack("<H", 1024)
        decoded = parse_standard_hr_measurement(payload)
        self.assertEqual(decoded["bpm"], 80)
        self.assertTrue(decoded["sensor_contact"])
        self.assertEqual(decoded["rr_ms"], [1000])

    def test_standard_hr_energy_expended_precedes_rr(self):
        payload = bytes([0x18, 80]) + struct.pack("<HH", 123, 1024)
        decoded = parse_standard_hr_measurement(payload)
        self.assertEqual(decoded["rr_ms"], [1000])

    def test_standard_hr_16bit_bpm(self):
        payload = bytes([0x11]) + struct.pack("<HH", 80, 1024)
        decoded = parse_standard_hr_measurement(payload)
        self.assertEqual(decoded["bpm"], 80)
        self.assertEqual(decoded["rr_ms"], [1000])


if __name__ == "__main__":
    unittest.main()

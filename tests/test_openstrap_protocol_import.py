import struct
import unittest

from whoop.framing import FrameReassembler, GEN5_PROFILE, build_frame
from whoop.realtime96 import REALTIME96_PACKET_SIZE, crc32_whoop_stream, parse_realtime96


class OpenStrapProtocolImportTests(unittest.TestCase):
    def test_realtime96_valid_and_corrupt_crc(self):
        payload = bytearray(REALTIME96_PACKET_SIZE)
        payload[0] = 42
        struct.pack_into("<HH", payload, 1, 7250, 828)
        payload[5] = 97  # raw SpO2 byte (not clinical SpO2)
        payload[6] = 10  # raw temperature byte
        crc = crc32_whoop_stream(bytes(payload[:92]))
        struct.pack_into("<I", payload, 92, crc)

        parsed = parse_realtime96(bytes(payload))
        self.assertIsNotNone(parsed)
        self.assertTrue(parsed.crc_valid)
        self.assertEqual(parsed.sequence, 42)
        self.assertEqual(parsed.hr_times_100, 7250)
        self.assertEqual(parsed.rr_ms_raw, 828)
        self.assertEqual(parsed.spo2_raw, 97)
        self.assertEqual(parsed.skin_temp_raw, 10)

        payload[91] ^= 0x01
        bad = parse_realtime96(bytes(payload))
        self.assertIsNotNone(bad)
        self.assertFalse(bad.crc_valid)

        self.assertIsNone(parse_realtime96(bytes(payload[:95])))

    def test_gen5_reassembler_rejects_non_format1(self):
        valid = build_frame(b"\x2f\x12\x80\x01\x02", GEN5_PROFILE)
        bad_fmt = bytearray(valid)
        bad_fmt[1] = 0x02
        reasm = FrameReassembler(GEN5_PROFILE)
        out = reasm.feed(bytes(bad_fmt) + valid)
        self.assertEqual(len(out), 1)
        self.assertEqual(reasm.bad_frames, 1)


if __name__ == "__main__":
    unittest.main()

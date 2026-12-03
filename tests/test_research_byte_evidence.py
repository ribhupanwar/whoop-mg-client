"""Synthetic structural fixtures, not hardware evidence or accuracy validation."""
import struct
import unittest

from whoop.framing import build_frame
from whoop.research_byte_evidence import (
    dedicated_imu_span_candidate, format2_reply_prefix_candidate,
    v18_wire_evidence, v22_metadata_evidence,
)


def wire(layout, length):
    inner = bytearray(length)
    inner[0:2] = bytes((47, layout))
    return inner


class TestByteEvidence(unittest.TestCase):
    def test_v18_keeps_raw_optical_fields_and_crc(self):
        inner = wire(18, 112)
        inner[28] = 0x30
        inner[98:102] = bytes((0x34, 0x12, 128, 246))
        struct.pack_into("<f", inner, 105, -2.5)
        frame = build_frame(bytes(inner))
        result = v18_wire_evidence(frame)
        self.assertEqual(result.raw_frame, frame)
        self.assertEqual(result.optical_baseline_u16_candidate, 0x1234)
        self.assertEqual(result.optical_channel_bytes, bytes((128, 246)))
        self.assertEqual(result.optical_invalid_channels, (True, False))
        self.assertEqual(result.unknown_finite_float, -2.5)
        self.assertTrue(result.source_selection_bit)
        self.assertTrue(result.hold_state_bit)
        self.assertIsNone(v18_wire_evidence(frame[:-1]))
        bad = bytearray(frame)
        bad[108] ^= 1
        self.assertIsNone(v18_wire_evidence(bytes(bad)))

    def test_v18_nonfinite_preserved_as_bits(self):
        inner = wire(18, 112)
        struct.pack_into("<I", inner, 105, 0x7fc00000)
        result = v18_wire_evidence(build_frame(bytes(inner)))
        self.assertIsNone(result.unknown_finite_float)
        self.assertEqual(result.unknown_float_bits, 0x7fc00000)

    def test_v22_metadata_and_stale_tail(self):
        inner = wire(22, 176)
        inner[13:15] = bytes((9, 0))
        struct.pack_into("<H", inner, 129, 0xACB2)
        inner[131] = 1
        inner[133] = 5
        inner[134:176] = bytes(range(42))
        result = v22_metadata_evidence(build_frame(bytes(inner)))
        self.assertEqual((result.group_raw, result.expected_group), (2, 2))
        self.assertEqual(result.bits4_5_raw, 3)
        self.assertEqual(result.bits6_7_raw, 2)
        self.assertEqual(result.bits8_11_raw, 12)
        self.assertEqual(result.upper_nibble_raw, 10)
        self.assertEqual(result.opaque_tail, bytes(range(42)))
        inner[14] = 1
        self.assertIsNone(v22_metadata_evidence(build_frame(bytes(inner))))

    def test_v22_pattern_is_not_availability_verdict(self):
        inner = wire(22, 176)
        inner[13] = 9
        inner[133] = 3
        struct.pack_into("<H", inner, 129, 0x0C01)
        self.assertEqual(v22_metadata_evidence(build_frame(bytes(inner))).packed_word_raw, 0x0C01)

    def test_dedicated_imu_unequal_counts_and_raw_words(self):
        inner = bytearray(40)
        inner[0] = 51
        struct.pack_into("<HH", inner, 16, 2, 1)
        struct.pack_into("<9H", inner, 20, 1, 65535, 3, 4, 5, 6, 7, 8, 9)
        result = dedicated_imu_span_candidate(build_frame(bytes(inner)))
        self.assertEqual(result.axis_words_raw, ((1, 65535), (3, 4), (5, 6), (7,), (8,), (9,)))
        self.assertEqual(result.opaque_suffix, bytes(2))
        inner[0] = 52
        self.assertEqual(dedicated_imu_span_candidate(build_frame(bytes(inner))).packet_type, 52)
        struct.pack_into("<H", inner, 16, 65535)
        self.assertIsNone(dedicated_imu_span_candidate(build_frame(bytes(inner))))
        inner[0] = 43
        self.assertIsNone(dedicated_imu_span_candidate(build_frame(bytes(inner))))

    def test_format2_prefix_remains_unverified(self):
        raw = bytearray(44)
        raw[:2] = bytes((0xaa, 2))
        raw[8:10] = bytes((0x40, 1))
        raw[25:28] = bytes((8, 0, 1))
        raw[34], raw[39] = 3, 1
        struct.pack_into("<I", raw, 17, 0x12345678)
        struct.pack_into("<H", raw, 28, 26)
        struct.pack_into("<I", raw, 30, 0x87654321)
        struct.pack_into("<I", raw, 35, 3)
        result = format2_reply_prefix_candidate(bytes(raw))
        self.assertEqual(result.generated_sequence_raw, 0x12345678)
        self.assertEqual(result.originating_sequence_raw, 0x87654321)
        self.assertEqual(result.command_raw, 26)
        self.assertEqual(result.result_raw, 3)
        self.assertEqual(result.unverified_remainder, bytes(4))
        self.assertIsNone(format2_reply_prefix_candidate(bytes(raw[:39])))
        raw[34] = 0
        self.assertIsNone(format2_reply_prefix_candidate(bytes(raw)))


if __name__ == "__main__":
    unittest.main()

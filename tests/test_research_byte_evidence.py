"""Synthetic structural fixtures, not hardware evidence or accuracy validation."""
import struct
import unittest

from whoop.framing import GEN4_PROFILE, build_frame
from whoop.research_byte_evidence import (
    dedicated_imu_span_candidate, format2_reply_prefix_candidate,
    v18_wire_evidence, v22_metadata_evidence,
    r11_body_evidence, format2_envelope_evidence, r22_variant_evidence,
    sensor_wire_identity_evidence, r10_wire_candidate,
)
from whoop.crc import crc16_modbus, crc32



def wire(layout, length):
    inner = bytearray(length)
    inner[0:2] = bytes((47, layout))
    return inner


class TestByteEvidence(unittest.TestCase):
    def test_r10_static_candidate_exact_axes_crc_and_family(self):
        inner = bytearray(1932)
        inner[:2] = b"\x28\x0a"
        struct.pack_into("<IH", inner, 7, 1795480000, 32767)
        inner[17] = 74
        expected = []
        for axis, offset in enumerate((85, 285, 485, 688, 888, 1088)):
            samples = (-32768,) + tuple(axis * 100 + i for i in range(1, 99)) + (32767,)
            struct.pack_into("<100h", inner, offset, *samples)
            expected.append(samples)
        inner[-1] = 0xD5
        frame = build_frame(bytes(inner))
        result = r10_wire_candidate(frame)
        self.assertIsNotNone(result)
        self.assertEqual(result.raw_frame, frame)
        self.assertEqual(result.raw_inner, bytes(inner))
        self.assertEqual(result.timestamp_raw, 1795480000)
        self.assertEqual(result.subsecond_raw, 32767)
        self.assertEqual(result.heart_rate_raw, 74)
        self.assertEqual(result.accelerometer_raw, tuple(expected[:3]))
        self.assertEqual(result.gyroscope_raw, tuple(expected[3:]))
        bad = bytearray(frame)
        bad[100] ^= 1
        self.assertIsNone(r10_wire_candidate(bytes(bad)))
        self.assertIsNone(r10_wire_candidate(frame[:-1]))
        self.assertIsNone(r10_wire_candidate(build_frame(bytes(inner[:-4]))))
        self.assertIsNone(r10_wire_candidate(build_frame(bytes(inner) + bytes(4))))
        self.assertIsNone(r10_wire_candidate(build_frame(bytes(inner), GEN4_PROFILE)))
        inner[0] = 0x2B
        self.assertEqual(r10_wire_candidate(build_frame(bytes(inner))).packet_type, 0x2B)
        inner[0] = 0x2F
        self.assertIsNone(r10_wire_candidate(build_frame(bytes(inner))))
        inner[0], inner[1] = 0x28, 11
        self.assertIsNone(r10_wire_candidate(build_frame(bytes(inner))))

    def test_v18_unqualified_byte_accessors_are_raw(self):
        inner = wire(18, 112)
        inner[32], inner[97] = 255, 173
        result = v18_wire_evidence(build_frame(bytes(inner)))
        self.assertEqual(result.auxiliary_byte32_raw, 255)
        self.assertEqual(result.optical_adjacent_byte97_raw, 173)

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

    def test_v18_corroborated_fields_preserve_contradictions(self):
        inner = wire(18, 112)
        inner[24] = 0x40
        inner[25] = 0x09
        inner[26:28] = b"\xab\xd2"
        inner[73] = 0x29
        inner[100:102] = b"\x80\x80"
        result = v18_wire_evidence(build_frame(bytes(inner)))
        self.assertEqual(result.packed_cardiac_state_word_raw, 0xD2AB)
        self.assertEqual(result.mirrored_band_state_raw, 2)
        self.assertEqual(result.unmapped_cardiac_word_low13_raw, 0x12AB)
        self.assertEqual(result.cardiac_word_high_bit_raw, 1)
        self.assertEqual(result.cardiac_byte24_bit6_raw, 1)
        self.assertEqual(result.cardiac_contact_bit_copy_raw, 1)
        self.assertEqual(result.band_contact_bit_raw, 1)
        self.assertTrue(result.cardiac_contact_bit_matches_band)
        self.assertTrue(result.cardiac_state_bits_match_band)
        self.assertTrue(result.paired_optical_baseline_zero)
        self.assertTrue(result.paired_optical_sentinel128)
        inner[73] = 0
        inner[98] = 1
        inner[101] = 20
        result = v18_wire_evidence(build_frame(bytes(inner)))
        self.assertFalse(result.cardiac_contact_bit_matches_band)
        self.assertFalse(result.cardiac_state_bits_match_band)
        self.assertFalse(result.paired_optical_baseline_zero)
        self.assertFalse(result.paired_optical_sentinel128)
        self.assertEqual(result.packed_cardiac_state_word_raw, 0xD2AB)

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


    def test_r11_static_body_signed_samples_and_exact_spans(self):
        body = bytearray(1911)
        for k, base in enumerate((0, 425, 850, 1275)):
            struct.pack_into("<BBBH B H B H B I h B I h", body, base,
                             k, 50, 1, 65535, 2, 1234, 3, 4321, 4,
                             0xffffffff, -32768, 5, 0xabcdef12, -1)
            struct.pack_into("<50i", body, base + 25, *[k * 100 + i for i in range(50)])
            struct.pack_into("<50i", body, base + 225, *[-k * 100 - i for i in range(50)])
        struct.pack_into("<BBBIh", body, 1700, 8, 50, 7, 0xffffffff, -9)
        struct.pack_into("<50i", body, 1709, *[-2147483648] + [2147483647] * 49)
        result = r11_body_evidence(bytes(body))
        self.assertEqual(result.raw_body, bytes(body))
        self.assertEqual(len(result.channels), 4)
        self.assertEqual(result.padding, bytes(2))
        for k, channel in enumerate(result.channels):
            self.assertEqual(channel.flags, k)
            self.assertEqual(channel.led_a_raw, 65535)
            self.assertEqual(channel.pd_a_range_raw, 0xffffffff)
            self.assertEqual(channel.pd_a_offset_raw, -32768)
            self.assertEqual(channel.pd_b_offset_raw, -1)
            self.assertEqual(channel.pd_a_samples[-1], k * 100 + 49)
            self.assertEqual(channel.pd_b_samples[-1], -k * 100 - 49)
        self.assertEqual(result.ambient_samples[0], -2147483648)
        self.assertEqual(result.ambient_samples[-1], 2147483647)
        self.assertEqual(result.ambient_offset_raw, -9)
        self.assertEqual(result.ambient_count_raw, 50)
        self.assertIsNone(r11_body_evidence(bytes(body[:1908])))
        self.assertIsNotNone(r11_body_evidence(bytes(body[:1909])))
        self.assertIsNotNone(r11_body_evidence(bytes(body) + bytes(1)))
        self.assertIsNone(r11_body_evidence(bytes(body) + bytes(2)))
        body[-1] = 1
        self.assertIsNone(r11_body_evidence(bytes(body)))

    def test_format2_envelope_integrity_not_production_dispatch(self):
        payload = bytes((0x40, 1)) + bytes(range(30))
        header = bytes((0xaa, 2)) + struct.pack("<HBB", len(payload) + 4, 1, 0)
        frame = header + struct.pack("<H", crc16_modbus(header))
        frame += payload + struct.pack("<I", crc32(payload))
        result = format2_envelope_evidence(frame)
        self.assertEqual(result.raw_frame, frame)
        self.assertEqual(result.payload, payload)
        self.assertEqual(result.category_selector_raw, 1)
        self.assertEqual((result.destination_raw, result.source_raw), (1, 0))
        self.assertEqual(result.payload_crc, crc32(payload))
        for offset in range(len(frame)):
            bad = bytearray(frame)
            bad[offset] ^= 1
            self.assertIsNone(format2_envelope_evidence(bytes(bad)))
        self.assertIsNone(format2_envelope_evidence(frame[:-1]))
        self.assertIsNone(format2_envelope_evidence(frame + bytes(1)))
        self.assertIsNone(format2_envelope_evidence(build_frame(payload)))

    def test_r22_v8_retained_without_v9_interpretation(self):
        inner = wire(22, 176)
        inner[13:15] = bytes((8, 0))
        inner[15:] = bytes(i & 255 for i in range(161))
        frame = build_frame(bytes(inner))
        result = r22_variant_evidence(frame)
        self.assertEqual((result.version_raw, result.subversion_raw), (8, 0))
        self.assertEqual(result.opaque_body, bytes(inner[15:]))
        self.assertEqual(result.raw_frame, frame)
        self.assertIsNone(v22_metadata_evidence(frame))
        inner[14] = 255
        self.assertEqual(r22_variant_evidence(build_frame(bytes(inner))).subversion_raw, 255)
        self.assertIsNone(r22_variant_evidence(frame[:-1]))
        bad = bytearray(frame)
        bad[50] ^= 1
        self.assertIsNone(r22_variant_evidence(bytes(bad)))
        inner[0] = 43
        self.assertIsNone(r22_variant_evidence(build_frame(bytes(inner))))


    def test_opaque_sensor_identity_not_blocked_by_revision_allowlist(self):
        for revision in (9, 10, 11, 12, 19, 24, 25, 28, 255):
            for packet_type in (0x2F, 0x2B):
                inner = bytes((packet_type, revision)) + bytes(range(62))
                frame = build_frame(inner)
                result = sensor_wire_identity_evidence(frame)
                self.assertEqual(result.raw_frame, frame)
                self.assertEqual(result.inner, inner)
                self.assertEqual(result.layout_key, (packet_type, revision, 64, None))
                bad = bytearray(frame)
                bad[-1] ^= 1
                self.assertIsNone(sensor_wire_identity_evidence(bytes(bad)))
                self.assertIsNone(sensor_wire_identity_evidence(frame[:-1]))
        self.assertIsNone(sensor_wire_identity_evidence(build_frame(bytes((0x24, 28, 0, 0)))))

    def test_opaque_r22_variants_are_not_pooled(self):
        keys = []
        inner = wire(22, 176)
        for variant in ((8, 0), (9, 0), (9, 1), (255, 255)):
            inner[13:15] = bytes(variant)
            frame = build_frame(bytes(inner))
            result = sensor_wire_identity_evidence(frame)
            self.assertEqual(result.r22_variant_raw, variant)
            self.assertEqual(result.raw_frame, frame)
            keys.append(result.layout_key)
        self.assertEqual(len(set(keys)), 4)
        short = sensor_wire_identity_evidence(build_frame(bytes(inner[:172])))
        self.assertIsNone(short.r22_variant_raw)
        inner[0] = 0x2B
        self.assertIsNone(sensor_wire_identity_evidence(build_frame(bytes(inner))).r22_variant_raw)


if __name__ == "__main__":
    unittest.main()

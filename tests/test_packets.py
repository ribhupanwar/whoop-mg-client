"""Tests for clean-room Gen5/MG BLE packet and extended record decoders."""

import struct
import unittest

from whoop.constants import Command, CommandResult, PacketType
from whoop.packets import (
    EVENT_NAMES,
    decode_command_response,
    decode_event,
    decode_gen5_hello_body,
    decode_metadata,
    decode_puffin_event,
    decode_type40,
)
from whoop.records import (
    R16_MIN_INNER_LEN,
    R17_FIXED_LEN,
    V18_INNER_LEN,
    V22_INNER_LEN,
    decode_historical_telemetry,
    decode_r16,
    decode_r17,
    decode_v18,
    decode_v22,
    decode_v26,
)
from tests.test_records import REAL_V18, REAL_V26


class TestType40LiveHR(unittest.TestCase):
    def test_real_capture_type40_with_two_rrs_and_wearing(self):
        # Genuine diag_nov28 frame payload: hr=87, 2 RR (690, 680 ms), wearing=1, loc=0
        inner = bytes.fromhex("28029e39fb6acc6c5702b202a802000000000100")
        reading = decode_type40(inner)
        self.assertIsNotNone(reading)
        self.assertEqual(reading.revision, 2)
        self.assertEqual(reading.hr_bpm, 87)
        self.assertTrue(reading.has_valid_hr)
        self.assertEqual(reading.rr_ms, (690, 680))
        self.assertTrue(reading.wearing)
        self.assertEqual(reading.location_raw, 0)
        self.assertIsNotNone(reading.subsec_q15)

    def test_type40_hr0_and_off_body_flag(self):
        inner = bytearray.fromhex("280253fdfb6a0020000000000000000000000000")
        reading = decode_type40(bytes(inner))
        self.assertIsNotNone(reading)
        self.assertEqual(reading.hr_bpm, 0)
        self.assertFalse(reading.has_valid_hr)
        self.assertEqual(reading.rr_ms, ())
        self.assertFalse(reading.wearing)

    def test_type40_rejects_short_or_wrong_packet_type(self):
        self.assertIsNone(decode_type40(b"\x28\x02\x00\x00"))
        self.assertIsNone(decode_type40(b"\x2f" + b"\x00" * 19))

    def test_type40_hardening_revisions_truncation_padding_offwrist_boundaries(self):
        # Unsupported rev 0 / 255 rejected
        for rev in (0, 3, 255):
            raw = bytearray.fromhex("28029e39fb6acc6c5702b202a802000000000100")
            raw[1] = rev
            self.assertIsNone(decode_type40(bytes(raw)))
        # Truncated declared=2 with only 1 RR slot present -> empty rr_ms, never prefix (800,)
        trunc = bytearray.fromhex("28029e39fb6acc6c57022003")
        dec_trunc = decode_type40(bytes(trunc))
        self.assertIsNotNone(dec_trunc)
        self.assertEqual(dec_trunc.rr_ms, ())
        self.assertFalse(dec_trunc.rr_padding_valid)
        self.assertEqual(dec_trunc.rr_rejection_reason, "truncated_rr")
        # Nonzero unused slot rejected
        bad_pad = bytearray.fromhex("28029e39fb6acc6c570120032a03000000000100")
        dec_pad = decode_type40(bytes(bad_pad))
        self.assertIsNotNone(dec_pad)
        self.assertEqual(dec_pad.rr_ms, ())
        self.assertFalse(dec_pad.rr_padding_valid)
        self.assertEqual(dec_pad.rr_rejection_reason, "nonzero_unused_padding")
        # Explicit off-wrist with HR=75 and valid RR -> wearing=False, rr_ms=()
        off = bytearray.fromhex("28029e39fb6acc6c4b0220032a03000000000000")
        dec_off = decode_type40(bytes(off))
        self.assertIsNotNone(dec_off)
        self.assertIs(dec_off.wearing, False)
        self.assertEqual(dec_off.rr_ms, ())
        self.assertEqual(dec_off.rr_rejection_reason, "off_wrist")
        # Invalid middle [800, 0, 820] preserves discontinuity boundary
        mid = bytearray.fromhex("28029e39fb6acc6c570320030000340300000100")
        dec_mid = decode_type40(bytes(mid))
        self.assertIsNotNone(dec_mid)
        self.assertEqual(dec_mid.rr_ms, (800, 820))
        self.assertEqual(dec_mid.rr_with_boundaries, (800, 0, 820))
        self.assertTrue(dec_mid.has_discontinuity)


class TestGen5HelloAndCommands(unittest.TestCase):
    def _build_hello(self, *, optical_disc: int, battery_tenths: int = 845, wrist_on: bool = True) -> bytes:
        body = bytearray(104)
        body[0] = 1
        struct.pack_into("<I", body, 1, battery_tenths)
        body[5] = 0x01
        struct.pack_into("<I", body, 6, 1_795_000_000)
        struct.pack_into("<I", body, 10, 12345)
        body[14:24] = b"5AG0240135"
        struct.pack_into("<I", body, 79, 5)
        struct.pack_into("<I", body, 83, 3)
        struct.pack_into("<I", body, 87, optical_disc)
        body[91], body[92], body[93] = 50, 43, 2
        struct.pack_into("<I", body, 94, 0)
        body[98], body[99], body[100] = 3, 2, 1
        body[101] = 1
        body[102] = 1 if wrist_on else 0
        struct.pack_into("<b", body, 103, 0)
        return bytes([PacketType.COMMAND_RESPONSE, 0x01, Command.HELLO_GEN5, 0x01, CommandResult.SUCCESS]) + bytes(body)

    def test_maverick_mg_vs_goose_discriminator(self):
        mg = decode_command_response(self._build_hello(optical_disc=10, wrist_on=True))
        self.assertIsNotNone(mg.hello)
        self.assertEqual(mg.hello.serial, "5AG0240135")
        self.assertEqual(mg.hello.battery_pct, 84.5)
        self.assertTrue(mg.hello.charging)
        self.assertTrue(mg.hello.wrist_on)
        self.assertTrue(mg.hello.is_maverick)
        self.assertFalse(mg.hello.is_whoop5)
        self.assertEqual(mg.hello.firmware_version, "50.43.2.0")
        self.assertEqual(mg.hello.sigproc_version, "3.2.1")

        goose = decode_command_response(self._build_hello(optical_disc=55, wrist_on=False))
        self.assertFalse(goose.hello.is_maverick)
        self.assertTrue(goose.hello.is_whoop5)
        self.assertFalse(goose.hello.wrist_on)

    def test_hello_boundary_invalid_battery_tenths(self):
        info = decode_gen5_hello_body(self._build_hello(optical_disc=10, battery_tenths=1500)[5:])
        self.assertIsNotNone(info)
        self.assertIsNone(info.battery_pct)
        self.assertIsNone(decode_gen5_hello_body(b"\x00" * 103))

    def test_hello_rejects_unsupported_revisions_and_keeps_unknown_wrist_none(self):
        for bad_rev in (0, 2, 255):
            raw = bytearray(self._build_hello(optical_disc=10, wrist_on=True)[5:])
            raw[0] = bad_rev
            self.assertIsNone(decode_gen5_hello_body(bytes(raw)))
        for unknown_wrist in (2, 255):
            raw = bytearray(self._build_hello(optical_disc=10, wrist_on=True)[5:])
            raw[102] = unknown_wrist
            info = decode_gen5_hello_body(bytes(raw))
            self.assertIsNotNone(info)
            self.assertIsNone(info.wrist_on)

    def test_event01_truncation_invalid_charger_0x97_and_puffin_guards(self):
        # 1. Truncated declared=20 / body=10 battery must NOT decode 33.7%
        eid3_full = bytes.fromhex("300303005c39fb6a856b14000251010000c00e00000000100505000801000000")
        ev_trunc = decode_event(eid3_full[:22])
        self.assertIsNotNone(ev_trunc)
        self.assertFalse(ev_trunc.envelope_complete)
        self.assertEqual(ev_trunc.decoded, {})
        self.assertEqual(ev_trunc.rejection_reason, "truncated_declared_body")

        # 2. Incomplete type48 wrist event (<12 bytes) must NOT mutate on_wrist
        ev_short = decode_event(bytes([0x30, 0x01, 0x0A, 0x00, 0x01, 0x00, 0x00, 0x00]))
        self.assertIsNotNone(ev_short)
        self.assertFalse(ev_short.envelope_complete)
        self.assertEqual(ev_short.decoded, {})
        self.assertEqual(ev_short.rejection_reason, "incomplete_event_envelope")

        # 3. charger=255 stays unknown (None/omitted), never True
        ev3_bad_chg = bytearray(eid3_full)
        ev3_bad_chg[21] = 255
        dec3_bad = decode_event(bytes(ev3_bad_chg))
        self.assertNotIn("charging", dec3_bad.decoded)
        ev117_bad_chg = bytes([0x30, 1, 117, 0, 0, 0, 0, 0, 0, 0, 4, 0, 1, 255, 0, 0])
        dec117_bad = decode_event(ev117_bad_chg)
        self.assertNotIn("charging", dec117_bad.decoded)

        # 4. Pack 0x97 unsupported rev 255 and invalid status=2 stay unknown
        pack_bad = bytearray(28)
        pack_bad[0] = 255
        pack_bad[1] = 0
        pack_bad[27] = 2
        resp_bad = decode_command_response(
            bytes([0x24, 2, Command.GET_BATTERY_PACK_INFO, 2, CommandResult.SUCCESS]) + bytes(pack_bad)
        )
        self.assertIsNotNone(resp_bad)
        self.assertFalse(resp_bad.decoded.get("revision_supported"))
        self.assertNotIn("attached", resp_bad.decoded)
        self.assertNotIn("status_raw", resp_bad.decoded)

        pack_status2 = bytearray(pack_bad)
        pack_status2[0] = 1
        pack_status2[1] = 1
        resp_status2 = decode_command_response(
            bytes([0x24, 2, Command.GET_BATTERY_PACK_INFO, 2, CommandResult.SUCCESS]) + bytes(pack_status2)
        )
        self.assertTrue(resp_status2.decoded.get("revision_supported"))
        self.assertIs(resp_status2.decoded.get("attached"), True)
        self.assertEqual(resp_status2.decoded.get("status_raw"), 2)
        self.assertIs(resp_status2.decoded.get("status_known"), False)
        self.assertNotIn("charging", resp_status2.decoded)

        # 5. Puffin truncated, unknown subtype, and attach-only/no valid SoC
        puffin_trunc = bytes([0x36, 0x00, 0x02, 0x00, 0, 0, 0, 0, 0, 0, 0x04, 0x00, 0x01, 0xC1])
        p_trunc = decode_puffin_event(puffin_trunc)
        self.assertIsNotNone(p_trunc)
        self.assertFalse(p_trunc.envelope_complete)
        self.assertIsNone(p_trunc.battery_pct)
        puffin_unknown = bytes([0x36, 0x00, 0xFE, 0x00, 0, 0, 0, 0, 0, 0, 0x04, 0x00, 0x01, 0x00, 0x00, 0x00])
        p_unk = decode_puffin_event(puffin_unknown)
        self.assertTrue(p_unk.envelope_complete)
        self.assertIsNone(p_unk.battery_pct)
        puffin_invalid_soc = bytes([0x36, 0x00, 0x02, 0x00, 0, 0, 0, 0, 0, 0, 0x04, 0x00, 0x01, 0xFF, 0x0F, 0x00])
        self.assertIsNone(decode_puffin_event(puffin_invalid_soc).battery_pct)

    def test_clock_and_battery_pack_command_responses(self):
        clk_resp = bytes([0x24, 1, Command.GET_CLOCK_GEN5, 1, CommandResult.SUCCESS, 0x01]) + struct.pack("<I", 1_795_100_000)
        dec_clk = decode_command_response(clk_resp)
        self.assertEqual(dec_clk.decoded.get("clock_epoch"), 1_795_100_000)

        pack_body = bytearray(28)
        pack_body[0] = 1
        pack_body[1] = 1
        pack_body[2:8] = bytes.fromhex("c127adc60cb3")
        pack_body[8:21] = b"WBB5AP2026280"
        pack_body[26] = 12
        pack_body[27] = 1
        pack_resp = bytes([0x24, 2, Command.GET_BATTERY_PACK_INFO, 2, CommandResult.SUCCESS]) + bytes(pack_body)
        dec_pack = decode_command_response(pack_resp)
        self.assertEqual(dec_pack.decoded.get("pack_name"), "WBB5AP2026280")
        self.assertEqual(dec_pack.decoded.get("bt_address"), "c1:27:ad:c6:0c:b3")


class TestHardwareEventsMetadataAndPuffin(unittest.TestCase):
    def test_real_battery_level_eid3_and_condition_eid29(self):
        # Genuine 32-byte eid=3 BATTERY_LEVEL frame from diag_nov28: 33.7%, 3776 mV, not charging
        eid3 = bytes.fromhex("300303005c39fb6a856b14000251010000c00e00000000100505000801000000")
        ev3 = decode_event(eid3)
        self.assertEqual(ev3.name, "BATTERY_LEVEL")
        self.assertEqual(ev3.decoded["battery_pct"], 33.7)
        self.assertEqual(ev3.decoded["battery_mv"], 3776)
        self.assertFalse(ev3.decoded["charging"])

        # Genuine 24-byte eid=29 STRAP_CONDITION_REPORT: pagesBehind=7, soc=34.0%, charging=False, wrist=1
        eid29 = bytes.fromhex("30021d005b39fb6ab85e0c0007000000000054010b000100")
        ev29 = decode_event(eid29)
        self.assertEqual(ev29.name, "STRAP_CONDITION_REPORT")
        self.assertEqual(ev29.decoded["condition_pages_behind"], 7)
        self.assertEqual(ev29.decoded["condition_soc_pct"], 34.0)
        self.assertFalse(ev29.decoded["condition_charging"])
        self.assertEqual(ev29.decoded["condition_wrist_state"], 1)

    def test_event_names_and_eid109_pack_info(self):
        self.assertEqual(EVENT_NAMES[31], "BLE_BONDED")
        self.assertEqual(EVENT_NAMES[111], "TEMPERATURE_LEVEL")
        eid109 = bytes.fromhex(
            "30316d006fbdfb6aeb111c0001c127adc60cb3574242354150323032363238300000009201010c00"
        )
        ev109 = decode_event(eid109)
        self.assertEqual(ev109.decoded["pack_name"], "WBB5AP2026280")
        self.assertEqual(ev109.decoded["pack_address"], "c1:27:ad:c6:0c:b3")
        self.assertEqual(ev109.decoded["pack_battery_raw"], 402)

    def test_metadata_history_end(self):
        meta2 = bytes.fromhex("31fa029f39fb6aa330400000006582010019000000000000")
        m = decode_metadata(meta2)
        self.assertIsNotNone(m)
        self.assertEqual(m.name, "HISTORY_END")
        self.assertEqual(m.expected_packet_count, 64)
        self.assertEqual(int.from_bytes(m.token[:4], "little"), 98917)
        self.assertEqual(m.wrap_count, 25)

    def test_puffin_0x36_events(self):
        p_sub2 = bytes.fromhex("3600020050befb6aa370040001c10100")
        d2 = decode_puffin_event(p_sub2)
        self.assertIsNotNone(d2)
        self.assertEqual(d2.sub_event_id, 2)
        self.assertEqual(d2.battery_pct, 44.9)

        p_sub20 = bytes.fromhex(
            "3601140022cafb6a47012000010c57424235415032303236323830000000c127adc60cb310031e0500019602"
        )
        d20 = decode_puffin_event(p_sub20)
        self.assertIsNotNone(d20)
        self.assertEqual(d20.sub_event_id, 20)
        self.assertEqual(d20.serial, "WBB5AP2026280")
        self.assertEqual(d20.bt_address, "c1:27:ad:c6:0c:b3")
        self.assertEqual(d20.battery_pct, 66.2)


class TestExtendedHistoricalDecoders(unittest.TestCase):
    def test_v18_diagnostic_status_and_alt_hr_fields(self):
        s = decode_v18(REAL_V18)
        self.assertIsNotNone(s)
        self.assertEqual(s.heart_rate_alt, 94)
        self.assertEqual(s.status_word, 0x0B40)
        self.assertEqual(s.status_word_1, 0x0C01)
        self.assertEqual(s.status_word_2, 0x0C06)
        self.assertIsNone(s.optical_saturated)
        self.assertEqual(s.strap_fit_state_raw, 0)
        self.assertEqual(s.primary_flags_raw, 1)

        sat = bytearray(REAL_V18)
        struct.pack_into("<H", sat, 71, 0x2C06)
        sat[73] = 0b00_10_01_10
        s2 = decode_v18(bytes(sat))
        self.assertTrue(s2.optical_saturated)
        self.assertEqual(s2.strap_fit_state_raw, 1)
        self.assertEqual(s2.primary_flags_raw, 2)

    def test_v18_optical_status_all_channels_and_missing_words(self):
        from dataclasses import replace
        sample = decode_v18(REAL_V18)
        self.assertIsNone(sample.optical_saturated)
        self.assertEqual([w.writer_non_reporting_pattern_compatible for w in sample.optical_status_words], [False, True, True])
        self.assertIs(replace(sample, status_word_1=0x0B01, status_word_2=0x0B06).optical_saturated, False)
        self.assertEqual([w.channel_index for w in sample.optical_status_words], [0, 1, 2])
        self.assertEqual(sample.optical_status_words[2].auxiliary_bits_raw, 1)
        self.assertEqual(sample.optical_status_words[0].led_current_index_raw, 11)
        for offset in (67, 69, 71):
            data = bytearray(REAL_V18)
            original = struct.unpack_from("<H", data, offset)[0]
            struct.pack_into("<H", data, offset, original | 0x2000)
            self.assertTrue(decode_v18(bytes(data)).optical_saturated)
        self.assertIsNone(replace(sample, status_word=None).optical_saturated)
        self.assertIsNone(replace(sample, status_word_1=0x0C00).optical_saturated)
        self.assertTrue(replace(sample, status_word=None, status_word_1=0x2C01).optical_saturated)
        self.assertIsNone(replace(sample, status_word=65536).optical_saturated)

    def test_v18_writer_optical_groups_and_quantization(self):
        from whoop.records import V18OpticalStatusWord, V18OpticalMeanQuantization
        word = V18OpticalStatusWord(0xAB90)
        self.assertEqual((word.writer_bits_4_to_5_raw, word.writer_bits_6_to_7_raw,
                          word.agc_offset_index_raw), (1, 2, 9))
        for raw in (0xC00, 0xC01, 0xC02, 0xC06):
            self.assertTrue(V18OpticalStatusWord(raw).writer_non_reporting_pattern_compatible)
        for raw in (0xC03, 0xC04, 0xC05, 0xC0A, 0xC42, 0x2C06):
            self.assertFalse(V18OpticalStatusWord(raw).writer_non_reporting_pattern_compatible)
        for code in range(1, 255):
            q = V18OpticalMeanQuantization(code)
            self.assertEqual((q.source_lower_inclusive, q.source_upper_exclusive),
                             (code / 8, (code + 1) / 8))
        self.assertIsNone(V18OpticalMeanQuantization(0).source_lower_inclusive)
        self.assertEqual(V18OpticalMeanQuantization(0).source_upper_exclusive, 0.125)
        self.assertEqual(V18OpticalMeanQuantization(255).source_lower_inclusive, 31.875)
        self.assertIsNone(V18OpticalMeanQuantization(255).source_upper_exclusive)
        for code in (-1, 256, None, True):
            with self.assertRaises(ValueError):
                V18OpticalMeanQuantization(code)
        data = bytearray(REAL_V18)
        data[98:100] = bytes([0, 255])
        decoded = decode_v18(bytes(data))
        self.assertEqual(decoded.writer_mean_b_quantization.raw_code, 0)
        self.assertEqual(decoded.writer_mean_a_quantization.raw_code, 255)

    def test_v18_packed_cardiac_state_preserves_unmapped_bits(self):
        data = bytearray(REAL_V18)
        struct.pack_into("<H", data, 26, 0xC123)
        sample = decode_v18(bytes(data))
        self.assertEqual(sample.packed_cardiac_state_word_raw, 0xC123)
        self.assertEqual(sample.mirrored_band_state_raw, 2)
        self.assertEqual(sample.unmapped_cardiac_word_low13_raw, 0x123)
        self.assertEqual(sample.cardiac_word_high_bit_raw, 1)

    def test_v26_firmware_32bit_sign_extension_and_corrupt_upper12_rejection(self):
        # 32-bit sign-extended negative anchor from genuine Gen5 firmware (upper12 == 0xFFF)
        fw_neg = bytearray(REAL_V26)
        fw_neg[15:19] = struct.pack("<i", -12345)
        w = decode_v26(bytes(fw_neg))
        self.assertIsNotNone(w)
        self.assertEqual(w.samples[0], -12345)
        self.assertEqual(w.aligned_tail_byte, 0)

        # Corrupt upper-12 bits (neither 0x000 nor 20-bit-in-range 0xFFF) must reject
        bad = bytearray(REAL_V26)
        struct.pack_into("<I", bad, 15, 0x12300001)
        self.assertIsNone(decode_v26(bytes(bad)))

    def test_v22_tagged_layouts_1_3_5_6_and_v9(self):
        # Tag 3 (dual 24-delta windows)
        b3 = bytearray(V22_INNER_LEN)
        b3[0], b3[1], b3[2] = 0x2F, 22, 0x80
        struct.pack_into("<IIH", b3, 3, 1, 1_780_000_003, 0)
        b3[13], b3[14] = 3, 0
        struct.pack_into("<i", b3, 15, 1000)
        struct.pack_into("<h", b3, 19, 25)
        struct.pack_into("<i", b3, 67, -500)
        struct.pack_into("<h", b3, 71, -10)
        struct.pack_into("<fHH", b3, 123, 0.25, 0, 0)
        struct.pack_into("<H", b3, 139, 0x0960)
        b3[145] = 0x01
        r3 = decode_v22(bytes(b3))
        self.assertIsNotNone(r3.tagged_fields)
        self.assertEqual(len(r3.tagged_fields.windows), 2)
        self.assertEqual(r3.tagged_fields.windows[0].approximate_codes[:2], [1000, 1025])
        self.assertEqual(r3.tagged_fields.windows[1].approximate_codes[:2], [-500, -510])
        self.assertEqual(r3.tagged_fields.channel_state_raw, 0x0960)

        # Tag 6 (25x 3-axis accel at /4096)
        b6 = bytearray(V22_INNER_LEN)
        b6[0], b6[1] = 0x2F, 22
        struct.pack_into("<IIH", b6, 3, 2, 1_780_000_006, 0)
        b6[13], b6[14] = 6, 0
        struct.pack_into("<h", b6, 18, 4096)
        struct.pack_into("<h", b6, 68, -2048)
        r6 = decode_v22(bytes(b6))
        self.assertAlmostEqual(r6.tagged_fields.acceleration_axes_g[0][0], 1.0)
        self.assertAlmostEqual(r6.tagged_fields.acceleration_axes_g[1][0], -0.5)

        # R22 v9 queued optical
        b9 = bytearray(V22_INNER_LEN)
        b9[0], b9[1] = 0x2F, 22
        b9[13], b9[14] = 9, 0
        b9[13 + 120] = 2
        struct.pack_into("<IH", b9, 23, 50000, -100 & 0xFFFF)
        r9 = decode_v22(bytes(b9))
        self.assertTrue(r9.has_known_layout)
        self.assertEqual(r9.queued_optical.channel, 2)
        self.assertTrue(r9.queued_optical.is_retained_channel)
        self.assertEqual(r9.queued_optical.sample_bits[:2], [50000, 49900])

    def test_r17_r16_and_dispatch(self):
        r17 = bytearray(R17_FIXED_LEN + 4)
        r17[0], r17[1], r17[2] = 0x2B, 17, 0x80
        struct.pack_into("<IIH", r17, 3, 99, 1_787_823_784, 1024)
        r17[23] = 7
        struct.pack_into("<H2h", r17, 24, 2, 120, -45)
        kind, pkt = decode_historical_telemetry(bytes(r17))
        self.assertEqual(kind, "r17")
        self.assertTrue(pkt.is_live)
        self.assertEqual(pkt.samples, (120, -45))
        self.assertEqual(pkt.status.reserved, 7)

        r16 = bytearray(R16_MIN_INNER_LEN + 1)
        r16[0], r16[1] = 0x2F, 16
        struct.pack_into("<H", r16, 24, 1)
        # 18-bit negative (-1 -> 0x3FFFF) with upper flag bits 0xA4
        r16[26], r16[27], r16[28] = 0xA7, 0xFF, 0xFF
        r16[1526] = 1
        struct.pack_into("<h", r16, 1527, 321)
        struct.pack_into("<h", r16, 1549, -654)
        kind16, pkt16 = decode_historical_telemetry(bytes(r16))
        self.assertEqual(kind16, "r16")
        self.assertFalse(pkt16.is_live)
        self.assertEqual(pkt16.samples[0].code, -1)
        self.assertEqual(pkt16.samples[0].flags_and_reserved, 0xA4)
        self.assertFalse(pkt16.samples[0].sample_flag6_raw)
        self.assertTrue(pkt16.samples[0].lead_state_flag7_raw)
        self.assertEqual(pkt16.samples[0].reserved_bits_raw, 0x24)
        self.assertEqual(pkt16.lead_i, (321,))
        self.assertEqual(pkt16.lead_q, (-654,))

    def test_r16_flags_preserve_sample_and_shared_state_bits(self):
        inner = bytearray(1572)
        inner[0:2] = b"\x2b\x10"
        inner[14] = 0xaf
        struct.pack_into("<H", inner, 21, 0xffff)
        struct.pack_into("<H", inner, 24, 4)
        for index, flags in enumerate((0, 0x40, 0x80, 0xc0)):
            inner[26+3*index:29+3*index] = bytes((flags | 0x17, 0xff, 0xff))
        packet = decode_r16(bytes(inner))
        self.assertIsNotNone(packet)
        self.assertEqual([sample.code for sample in packet.samples], [-1]*4)
        self.assertEqual([sample.sample_flag6_raw for sample in packet.samples],
                         [False, True, False, True])
        self.assertEqual([sample.lead_state_flag7_raw for sample in packet.samples],
                         [False, False, True, True])
        self.assertEqual([sample.reserved_bits_raw for sample in packet.samples], [0x14]*4)
        self.assertTrue(packet.status.entered_state_one_bit_raw)
        self.assertTrue(packet.status.state_one_bit_raw)
        self.assertTrue(packet.status.one_to_two_transition_bit_raw)
        self.assertTrue(packet.status.presence_bit_raw)
        self.assertEqual(packet.status.state_reserved_bits_raw, 0xa0)
        self.assertIsNone(packet.status.variability_raw)


if __name__ == "__main__":
    unittest.main()

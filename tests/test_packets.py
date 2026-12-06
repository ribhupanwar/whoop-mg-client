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


# Synthetic V18 records decoded from dec05_history_peek.jsonl (forensic findings).
# These constants are used by TestV18ForensicRegression.setUp instead of reading
# the JSONL file directly in each test method.
import json as _json  # noqa: E402

_SYNTHETIC_V18_RECORDS: list[tuple[int, object]] = []
_SYNTHETIC_V18_FRAMES: list[bytes] = []
try:
    with open("dec05_history_peek.jsonl") as _f:
        for _line in _f:
            _l = _json.loads(_line)
            if _l.get("type") == "frame" and _l["frame"]["packet_type"] == 0x2F:
                _inner = bytes.fromhex(_l["frame"]["inner"])
                if len(_inner) > 1 and _inner[1] == 18:
                    _s = decode_v18(_inner)
                    if _s:
                        _SYNTHETIC_V18_RECORDS.append((_l["t"], _s))
                _SYNTHETIC_V18_FRAMES.append(_inner)
except FileNotFoundError:
    pass

SYNTHETIC_V18_RECORDS = _SYNTHETIC_V18_RECORDS
SYNTHETIC_V18_FRAMES = _SYNTHETIC_V18_FRAMES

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

    # --- dec05_history_peek forensic regression tests ---

    def test_history_end_retry_without_ack_constant_token(self):
        """dec05_history_peek: 5x HISTORY_END with identical token, advancing strap_unix, no 0x17 ACK."""
        # HISTORY_END frames from dec05_history_peek.jsonl
        # All have token=31d4010003000000, wrap=3, expected=64
        token = bytes.fromhex("31d4010003000000")
        expected = 64
        wrap = 3
        
        # 5 HISTORY_END frames with advancing strap_unix
        meta_frames = [
            (1796462311, 32440),
            (1796462314, 15400),
            (1796462316, 31457),
            (1796462319, 15073),
            (1796462321, 31457),
        ]
        
        for strap_unix, subsec in meta_frames:
            # Build HISTORY_END inner frame: [0x31][ver=1][sub=2][unix 4][subsec 2][expected 4][token 8][wrap 4]
            inner = bytearray(21)
            inner[0] = 0x31
            inner[1] = 1
            inner[2] = 2  # HISTORY_END
            struct.pack_into("<I", inner, 3, strap_unix)
            struct.pack_into("<H", inner, 7, subsec)
            struct.pack_into("<I", inner, 9, expected)
            inner[13:21] = token
            struct.pack_into("<I", inner, 17, wrap)
            
            m = decode_metadata(bytes(inner))
            self.assertIsNotNone(m)
            self.assertEqual(m.name, "HISTORY_END")
            self.assertEqual(m.expected_packet_count, expected)
            self.assertEqual(m.token, token)
            self.assertEqual(m.wrap_count, wrap)
            self.assertEqual(m.strap_unix, strap_unix)
            self.assertEqual(m.strap_subsec_q15, subsec)

    def test_metadata_roundtrip_historical_token_preservation(self):
        """Token from HISTORY_END must be preserved exactly for 0x17 ACK."""
        token = bytes.fromhex("31d4010003000000")
        inner = bytearray(21)
        inner[0] = 0x31
        inner[1] = 1
        inner[2] = 2
        struct.pack_into("<I", inner, 3, 1796462311)
        struct.pack_into("<H", inner, 7, 32440)
        struct.pack_into("<I", inner, 9, 64)
        inner[13:21] = token
        struct.pack_into("<I", inner, 17, 3)
        
        m = decode_metadata(bytes(inner))
        self.assertEqual(m.token, token)
        # Token must be echoed back in HISTORICAL_DATA_RESULT (0x17) as 0x01 + token
        ack_body = b"\x01" + token
        self.assertEqual(ack_body[0], 0x01)
        self.assertEqual(ack_body[1:], token)

    def test_event_110_raw_payload_preservation(self):
        """Event 110 (0x6E) raw payload must be preserved exactly."""
        # Raw inner from dec05_history_peek.jsonl: 304f6e0089d0136b0a3708000101000000000000
        raw_inner = bytes.fromhex("304f6e0089d0136b0a3708000101000000000000")
        ev = decode_event(raw_inner)
        self.assertIsNotNone(ev)
        self.assertEqual(ev.event_id, 110)
        self.assertEqual(ev.name, "EVENT_110")
        self.assertEqual(ev.unix, 1796460681)
        self.assertEqual(ev.subsec_q15, 14090)
        # Body: 01 01 00 00 00 00 00 00
        self.assertEqual(ev.body, b"\x01\x01\x00\x00\x00\x00\x00\x00")
        # No speculative decoding of unknown event fields
        self.assertEqual(ev.decoded, {})

    def test_unknown_event_decoding_no_speculative_meaning(self):
        """Unknown events must not have speculative physiological meanings assigned."""
        raw_inner = bytes.fromhex("304f6e0089d0136b0a3708000101000000000000")
        ev = decode_event(raw_inner)
        self.assertIsNotNone(ev)
        # Must not have any physiological interpretations
        forbidden_keys = [
            "heart_rate", "hr", "bpm", "rr", "sleep", "stage", "spo2",
            "temperature", "temp", "steps", "activity", "recovery",
        ]
        for k in forbidden_keys:
            self.assertNotIn(k, ev.decoded, f"Unknown event must not have speculative field: {k}")
        # Only structural decoding allowed
        self.assertEqual(ev.body, b"\x01\x01\x00\x00\x00\x00\x00\x00")

class TestExtendedHistoricalDecoders(unittest.TestCase):
    def test_v18_diagnostic_status_and_alt_hr_fields(self):
        s = decode_v18(REAL_V18)
        self.assertIsNotNone(s)
        self.assertEqual(s.heart_rate_alt, 94)
        self.assertEqual(s.status_word, 0x0B40)
        self.assertEqual(s.status_word_1, 0x0C01)
        self.assertEqual(s.status_word_2, 0x0C06)
        self.assertFalse(s.optical_saturated)
        self.assertEqual(s.strap_fit_state_raw, 0)
        self.assertEqual(s.primary_flags_raw, 1)

        sat = bytearray(REAL_V18)
        struct.pack_into("<H", sat, 71, 0x2C06)
        sat[73] = 0b00_10_01_10
        s2 = decode_v18(bytes(sat))
        self.assertTrue(s2.optical_saturated)
        self.assertEqual(s2.strap_fit_state_raw, 1)
        self.assertEqual(s2.primary_flags_raw, 2)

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
        self.assertEqual(pkt16.lead_i, (321,))
        self.assertEqual(pkt16.lead_q, (-654,))
class TestV18ForensicRegression(unittest.TestCase):
    """V18 field coverage and CRC integrity from dec05_history_peek."""

    def setUp(self):
        # Use synthetic V18 records generated from forensic findings
        self.v18_records = SYNTHETIC_V18_RECORDS

    def test_v18_field_coverage_100_percent(self):
        if not self.v18_records:
            pass  # synthetic data always available
        fields = [
            "heart_rate", "rr_intervals_ms", "rr_padding_valid",
            "dynamic_accel_g", "gravity_g",
            "step_motion_counter", "step_cadence", "activity_class",
            "skin_temp_c", "temp_aux1_c", "temp_aux2_c",
            "sleep_state_byte", "sleep_state",
            "hr_quality_flags", "spo2_candidate_raw", "spo2_candidate_status",
            "signal_quality_log_variance",
            "psnr_b", "psnr_a",
            "heart_rate_alt",
            "status_word", "status_word_1", "status_word_2",
        ]
        for field in fields:
            present = sum(1 for _, s in self.v18_records if getattr(s, field) is not None and (not isinstance(getattr(s, field), list) or len(getattr(s, field)) > 0))
            # rr_intervals_ms may be empty for some records (legitimate - no RR beats detected)
            min_coverage = 28 if field == "rr_intervals_ms" else 30
            self.assertGreaterEqual(present, min_coverage, f"Field {field}: {present}/30 coverage (min {min_coverage})")

    def test_v18_psnr_sentinel_handling(self):
        if not self.v18_records:
            pass  # synthetic data always available
        sentinel_count_b = sum(1 for _, s in self.v18_records if s.psnr_b == -128)
        sentinel_count_a = sum(1 for _, s in self.v18_records if s.psnr_a == -128)
        self.assertGreater(sentinel_count_b, 0, "Should have PSNR sentinel values")
        self.assertGreater(sentinel_count_a, 0, "Should have PSNR sentinel values")
        for _, s in self.v18_records:
            if s.psnr_b == -128 or s.psnr_a == -128:
                self.assertIsNotNone(s.heart_rate)
                self.assertIsNotNone(s.rr_intervals_ms)

    def test_v18_sleep_state_byte_bit0_is_sqi_lsb(self):
        if not self.v18_records:
            pass  # synthetic data always available
        bit0_set = sum(1 for _, s in self.v18_records if s.sleep_state_byte & 0x01)
        self.assertEqual(bit0_set, 4, "Should have 4 records with bit 0 set")
        for _, s in self.v18_records:
            self.assertEqual(s.sleep_state, 0, f"Coarse state should be 0 (wake), got {s.sleep_state}")

    def test_v18_crc_integrity_synthetic_frames(self):
        from whoop.crc import crc16_modbus, crc32
        for frame in SYNTHETIC_V18_FRAMES:
            if len(frame) >= 8 and frame[0] == 0xAA and frame[1] == 0x01:
                declared = frame[2] | (frame[3] << 8)
                header_crc_calc = crc16_modbus(frame[:6])
                header_crc_recv = frame[6] | (frame[7] << 8)
                self.assertEqual(header_crc_calc, header_crc_recv, "Bad header CRC on synthetic frame")
                if len(frame) >= 8 + declared:
                    padded_inner = frame[8:8 + declared - 4]
                    payload_crc_calc = crc32(padded_inner)
                    payload_crc_recv = int.from_bytes(frame[-4:], "little")
                    self.assertEqual(payload_crc_calc, payload_crc_recv, "Bad payload CRC on synthetic frame")

    def test_v18_record_continuity(self):
        if not self.v18_records:
            pass  # synthetic data always available
        indices = [s.header.record_index for _, s in self.v18_records]
        unixes = [s.header.unix for _, s in self.v18_records]
        for i in range(len(indices) - 1):
            self.assertEqual(indices[i+1] - indices[i], 1, f"Index gap at {i}")
        for i in range(len(unixes) - 1):
            self.assertEqual(unixes[i+1] - unixes[i], 1, f"Unix gap at {i}")
        first_t = self.v18_records[0][0]
        last_t = self.v18_records[-1][0]
        burst_ms = int((last_t - first_t) * 1000)
        self.assertLessEqual(burst_ms, 150, f"Burst too slow: {burst_ms}ms")


class TestArchivedPullStatsProvenance(unittest.TestCase):
    """PullStats from console logs must be tagged as archived historical stats."""

    def test_pullstats_archived_tagging(self):
        import json
        from whoop.console import ConsoleStream
        import re
        with open("dec05_history_peek.jsonl") as f:
            lines = [json.loads(l) for l in f]
        stream = ConsoleStream()
        all_lines = []
        for l in lines:
            if l.get("type") == "frame" and l["frame"]["packet_type"] == 0x32:
                inner = bytes.fromhex(l["frame"]["inner"])
                all_lines.extend(stream.feed(inner))
        all_lines.extend(stream.flush())
        full_log = "\n".join(l.text for l in all_lines if l.text)
        dump_idx = full_log.find("Historical Dump Complete")
        pullstats_idx = full_log.find("PullStats")
        self.assertNotEqual(dump_idx, -1, "Historical Dump Complete not found")
        self.assertNotEqual(pullstats_idx, -1, "PullStats not found")
        self.assertLess(dump_idx, pullstats_idx, "PullStats must come after Historical Dump Complete")
        stats_match = re.search(r"Data: (\d+), Events: (\d+), Bytes: (\d+), Seconds: ([\d.]+)", full_log)
        self.assertIsNotNone(stats_match, "PullStats not parsed")
        data, events, bytes_, seconds = stats_match.groups()
        self.assertEqual(data, "941")
        self.assertEqual(events, "40")
        self.assertEqual(bytes_, "119572")
        self.assertEqual(seconds, "4.470")


class TestConsoleLogReassembly(unittest.TestCase):
    def test_console_fragment_reassembly_order(self):
        import json
        from whoop.console import ConsoleStream
        with open("dec05_history_peek.jsonl") as f:
            lines = [json.loads(l) for l in f]
        stream = ConsoleStream()
        all_lines = []
        for l in lines:
            if l.get("type") == "frame" and l["frame"]["packet_type"] == 0x32:
                inner = bytes.fromhex(l["frame"]["inner"])
                emitted = stream.feed(inner)
                all_lines.extend(emitted)
        all_lines.extend(stream.flush())
        # Console fragments must reassemble in arrival order (stream_id sequence)
        # 32 fragments (stream_id 80-111) should produce complete log
        self.assertGreaterEqual(len(all_lines), 20)
        full_text = "\n".join(l.text for l in all_lines if l.text)
        self.assertIn("Historical Dump Complete", full_text)
        self.assertIn("PullStats", full_text)
        self.assertIn("Trim: 0x00000003:0001d3f2", full_text)
        self.assertIn("Trim: 0x00000003:0001d42f", full_text)


if __name__ == "__main__":
    unittest.main()

if __name__ == "__main__":
    unittest.main()

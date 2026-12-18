import json
import struct
import unittest

from whoop.constants import (
    Command,
    PacketType,
    build_raw_imu_start_sequence,
    build_raw_imu_stop_sequence,
)
from whoop.framing import GEN5_PROFILE, build_frame
from whoop.raw_pipeline_diagnostics import (
    RawPipelineAudit,
    audit_capture_lines,
    decode_dedicated_imu_frame,
    decode_dedicated_imu_raw,
    short_characteristic_name,
)
from whoop.records import (
    V18_INNER_LEN,
    V20_INNER_LEN,
    V21_INNER_LEN,
    V22_INNER_LEN,
    V26_INNER_LEN,
)

DATA_UUID = "fd4b0005-cce1-4033-93ce-002d5875f58a"
CMD_UUID = "fd4b0003-cce1-4033-93ce-002d5875f58a"


def _make_hist_header(version: int, unix: int = 1795480000, idx: int = 100) -> bytearray:
    buf = bytearray(13)
    buf[0] = PacketType.HISTORICAL_DATA
    buf[1] = version
    buf[2] = 0x80
    struct.pack_into("<IIH", buf, 3, idx, unix, 0)
    return buf


def _make_v18_inner(unix: int = 1795480000) -> bytes:
    buf = bytearray(V18_INNER_LEN)
    buf[:13] = _make_hist_header(18, unix=unix)
    buf[14] = 62
    buf[15] = 1
    struct.pack_into("<h", buf, 16, 960)
    return bytes(buf)


def _make_v20_inner(unix: int = 1795480000) -> bytes:
    buf = bytearray(V20_INNER_LEN)
    buf[:13] = _make_hist_header(20, unix=unix)
    struct.pack_into("<H", buf, 15, 100)
    return bytes(buf)


def _make_v21_inner(packet_type: int = PacketType.HISTORICAL_DATA, unix: int = 1795480000) -> bytes:
    buf = bytearray(V21_INNER_LEN)
    buf[0] = packet_type
    buf[1] = 21
    buf[2] = 0x80
    struct.pack_into("<IIH", buf, 3, 200, unix, 0)
    struct.pack_into("<H", buf, 16, 10)
    struct.pack_into("<H", buf, 622, 10)
    return bytes(buf)


def _make_v22_inner(tag: int = 1, unix: int = 1795480000) -> bytes:
    buf = bytearray(V22_INNER_LEN)
    buf[:13] = _make_hist_header(22, unix=unix)
    buf[13] = tag
    return bytes(buf)


def _make_v26_inner(unix: int = 1795480000) -> bytes:
    buf = bytearray(V26_INNER_LEN)
    buf[:13] = _make_hist_header(26, unix=unix)
    struct.pack_into("<i", buf, 15, 12345)
    return bytes(buf)


def _make_dedicated_imu_inner(pkt_type: int, a: int = 2, g: int = 1) -> bytes:
    end = 20 + 6 * a + 6 * g
    aligned = ((end + 3) // 4) * 4
    buf = bytearray(aligned)
    buf[0] = pkt_type
    struct.pack_into("<HH", buf, 16, a, g)
    for idx in range(3 * a):
        struct.pack_into("<H", buf, 20 + 2 * idx, idx + 1)
    gyro_start = 20 + 6 * a
    for idx in range(3 * g):
        struct.pack_into("<H", buf, gyro_start + 2 * idx, 100 + idx)
    if aligned > end:
        buf[end] = 0xAB
    return bytes(buf)


def _jsonl_pair(char_uuid: str, inner: bytes, t: float = 1.0) -> list[str]:
    frame = build_frame(inner, GEN5_PROFILE)
    return [
        json.dumps({"t": t, "uuid": char_uuid, "chunk": frame.hex()}),
        json.dumps(
            {
                "frame": {
                    "t": t,
                    "uuid": char_uuid,
                    "packet_type": inner[0],
                    "len": len(inner),
                    "inner": inner.hex(),
                }
            }
        ),
    ]


class RawPipelineDiagnosticsTests(unittest.TestCase):
    def test_opaque_format2_chunk_audit_counts_transport_not_nested_history(self):
        from whoop.crc import crc16_modbus
        nested = build_frame(_make_v18_inner())
        opaque = bytearray(build_frame(b"\x40\x01\x00\x00" + nested))
        opaque[1] = 2
        opaque[4:6] = b"\x01\x00"
        opaque[6:8] = crc16_modbus(opaque[:6]).to_bytes(2, "little")
        genuine = build_frame(_make_v18_inner(unix=1795480001))
        audit = audit_capture_lines([
            json.dumps({"uuid": DATA_UUID, "chunk": bytes(opaque[:12]).hex()}),
            json.dumps({"uuid": DATA_UUID, "chunk": (bytes(opaque[12:]) + genuine).hex()}),
        ])
        key = "fd4b0005_data"
        self.assertEqual(audit.reassembled_frames_by_char[key], 1)
        self.assertEqual(audit.reassembly_quarantined_format2_frames_by_char[key], 1)
        self.assertEqual(audit.reassembly_quarantined_format2_bytes_by_char[key], len(opaque))
        self.assertEqual(audit.decoded_by_route["v18"], 1)

    def test_verified_whoop5_raw_imu_command_sequences(self):
        self.assertEqual(Command.START_RAW_DATA, 0x51)
        self.assertEqual(Command.STOP_RAW_DATA, 0x52)
        self.assertEqual(Command.TOGGLE_IMU_MODE, 0x6A)
        start_pkts = build_raw_imu_start_sequence(seq=7)
        self.assertEqual(
            start_pkts,
            [bytes([0x23, 7, 0x51, 0x01]), bytes([0x23, 8, 0x6A, 0x01, 0x01])],
        )
        stop_pkts = build_raw_imu_stop_sequence(seq=255)
        self.assertEqual(
            stop_pkts,
            [bytes([0x23, 255, 0x52, 0x01]), bytes([0x23, 0, 0x6A, 0x01, 0x00])],
        )

    def test_dedicated_imu_type51_52_layout_and_boundaries(self):
        for pkt_type in (0x33, 0x34):
            inner = _make_dedicated_imu_inner(pkt_type, a=2, g=1)
            rec = decode_dedicated_imu_raw(inner)
            self.assertIsNotNone(rec)
            self.assertEqual(rec.packet_type, pkt_type)
            self.assertEqual(rec.accelerometer, [[1, 2], [3, 4], [5, 6]])
            self.assertEqual(rec.gyroscope, [[100], [101], [102]])
            self.assertEqual(rec.alignment_bytes, b"\xAB\x00")

        # Reject non-51/52, zero counts, malformed counts, truncated, bad CRC, and count/length mismatch
        self.assertIsNone(decode_dedicated_imu_raw(_make_dedicated_imu_inner(0x2B, a=2, g=1)))
        self.assertIsNone(decode_dedicated_imu_raw(_make_dedicated_imu_inner(0x2F, a=2, g=1)))
        self.assertIsNone(decode_dedicated_imu_raw(bytes([0x33]) + bytes(19)))
        self.assertIsNone(decode_dedicated_imu_raw(bytes([0x33]) + bytes(18)))
        self.assertIsNone(decode_dedicated_imu_raw(_make_dedicated_imu_inner(0x33, a=2, g=1) + b"\x00\x00\x00\x00"))
        # Malformed huge overflow count (0xFFFF) rejected cleanly
        huge_cnt = bytearray(40)
        huge_cnt[0] = 0x33
        struct.pack_into("<HH", huge_cnt, 16, 0xFFFF, 1)
        self.assertIsNone(decode_dedicated_imu_raw(bytes(huge_cnt)))

    def test_revision_one_uses_live_24_byte_layout_without_legacy_fallback(self):
        for pkt_type in (51, 52):
            inner = bytearray(44)
            inner[0:4] = bytes((pkt_type, 1, 0x80, 7))
            struct.pack_into("<IHIHBBHHH", inner, 4,
                             0x12345678, 0x1234, 0x89ABCDEF, 0x4321, 8, 2, 100, 2, 1)
            words = (1, 32768, 32767, 65535, 4660, 43981, 32768, 16, 65535)
            struct.pack_into("<9H", inner, 24, *words)
            frame = build_frame(bytes(inner), GEN5_PROFILE)
            rec = decode_dedicated_imu_frame(frame)
            self.assertIsNotNone(rec)
            self.assertEqual(rec.accelerometer, [[1, 32768], [32767, 65535], [4660, 43981]])
            self.assertEqual(rec.signed_accelerometer, [[1, -32768], [32767, -1], [4660, -21555]])
            self.assertEqual(rec.signed_gyroscope, [[-32768], [16], [-1]])
            self.assertEqual(rec.revision_one.epoch_seconds_raw, 0x12345678)
            self.assertEqual(rec.revision_one.epoch_subseconds_raw, 0x1234)
            self.assertEqual(rec.revision_one.timestamp_seconds, 0x12345678 + 0x1234 / 32768.0)
            carry = bytearray(inner)
            struct.pack_into("<H", carry, 8, 0x8000)
            self.assertEqual(decode_dedicated_imu_raw(bytes(carry)).revision_one.timestamp_seconds,
                             0x12345678 + 1.0)
            self.assertEqual(rec.revision_one.metric_sequence, 0x89ABCDEF)
            self.assertEqual(rec.revision_one.sub_sequence, 0x4321)
            self.assertEqual(rec.revision_one.sample_rate_raw, 100)
            self.assertEqual(rec.alignment_bytes, bytes(2))
            self.assertIsNone(decode_dedicated_imu_frame(frame[:-1]))
            bad = bytearray(frame)
            bad[-1] ^= 1
            self.assertIsNone(decode_dedicated_imu_frame(bytes(bad)))
            malformed = bytearray(inner)
            malformed[20] = 255
            self.assertIsNone(decode_dedicated_imu_raw(bytes(malformed)))
            malformed = bytearray(inner)
            malformed[-1] = 1
            self.assertIsNone(decode_dedicated_imu_raw(bytes(malformed)))
            legacy = bytearray(_make_dedicated_imu_inner(pkt_type, a=1, g=0))
            self.assertIsNotNone(decode_dedicated_imu_raw(bytes(legacy)))
            legacy[1] = 1
            self.assertIsNone(decode_dedicated_imu_raw(bytes(legacy)))
            audit = RawPipelineAudit()
            audit.ingest_inner("fd4b0005_data", bytes(inner))
            audit.ingest_inner("fd4b0005_data", bytes(legacy))
            self.assertEqual(audit.decoded_by_route[f"type{pkt_type}_raw"], 1)
            self.assertEqual(audit.rejected_by_route[f"type{pkt_type}_invalid"], 1)

    def test_type51_52_full_frame_offset28_crc_raw_words_and_cross_type(self):
        # Build synthetic 0x33 / 0x34 Gen5 frame: full wire offset 28 == inner[20],
        # preserving raw u16 values (incl. 0x8000 / 0xFFFF) without R21 scaling.
        for pkt_type in (0x33, 0x34):
            a, g = 2, 1
            inner = bytearray(20 + 6 * a + 6 * g + 2)  # 40 bytes (4-byte aligned)
            inner[0] = pkt_type
            struct.pack_into("<HH", inner, 16, a, g)
            accel_words = [0x0001, 0x8000, 0x7FFF, 0xFFFF, 0x1234, 0xABCD]
            for idx, word in enumerate(accel_words):
                struct.pack_into("<H", inner, 20 + 2 * idx, word)
            gyro_words = [0x8000, 0x0010, 0xFFFF]
            for idx, word in enumerate(gyro_words):
                struct.pack_into("<H", inner, 32 + 2 * idx, word)

            frame = build_frame(bytes(inner), GEN5_PROFILE)
            # Confirm sensor payload sits at full-frame offset 28 (8B header + 20B inner prefix)
            self.assertEqual(struct.unpack_from("<HH", frame, 24), (a, g))
            self.assertEqual(struct.unpack_from("<H", frame, 28)[0], 0x0001)

            decoded = decode_dedicated_imu_frame(frame)
            self.assertIsNotNone(decoded)
            self.assertEqual(decoded.packet_type, pkt_type)
            self.assertEqual(decoded.accelerometer, [[0x0001, 0x8000], [0x7FFF, 0xFFFF], [0x1234, 0xABCD]])
            self.assertEqual(decoded.gyroscope, [[0x8000], [0x0010], [0xFFFF]])

            # Truncated full frame and CRC corruption rejected
            self.assertIsNone(decode_dedicated_imu_frame(frame[:-1]))
            bad_crc32 = bytearray(frame)
            bad_crc32[-1] ^= 0x01
            self.assertIsNone(decode_dedicated_imu_frame(bytes(bad_crc32)))
            bad_crc16 = bytearray(frame)
            bad_crc16[6] ^= 0x01
            self.assertIsNone(decode_dedicated_imu_frame(bytes(bad_crc16)))

            # Cross-type: 1232-byte 0x33/0x34 payload must not decode as V21/Type-43
            from whoop.records import decode_v21_with_reason

            v21_like = bytearray(V21_INNER_LEN)
            v21_like[0] = pkt_type
            v21_like[1] = 21
            struct.pack_into("<H", v21_like, 16, 1)
            struct.pack_into("<H", v21_like, 622, 1)
            self.assertEqual(decode_v21_with_reason(bytes(v21_like)), (None, f"v21_wrong_packet_type_0x{pkt_type:02X}"))

    def test_live_v20_explicit_route_does_not_count_as_history_or_imu(self):
        from whoop.records import decode_live_v20, decode_v20
        historical = _make_v20_inner()
        live = bytes([0x2B]) + historical[1:]
        self.assertIsNone(decode_v20(live))
        self.assertIsNone(decode_live_v20(historical))
        self.assertEqual(decode_live_v20(live), decode_v20(historical))
        self.assertIsNone(decode_live_v20(live[:-1]))
        malformed = bytearray(live)
        malformed[18] = 51
        self.assertIsNone(decode_live_v20(bytes(malformed)))
        audit = audit_capture_lines(_jsonl_pair(DATA_UUID, live))
        self.assertEqual(audit.decoded_by_route["type43_v20"], 1)
        self.assertEqual(audit.parsed_historical_versions, {})
        self.assertNotEqual(audit.missing_stage(), "observed")
        invalid = audit_capture_lines(_jsonl_pair(DATA_UUID, bytes(malformed)))
        self.assertEqual(invalid.rejected_by_route["type43_v20_invalid"], 1)

    def test_ecg_live_and_stored_routes_distinguish_idle_from_waveform(self):
        lines = []
        for packet_type, prefix in ((0x2B, "type43_r"), (0x2F, "hist_r")):
            for revision, size, capacity in ((16, 1572, 500), (17, 228, 100)):
                for count in (0, capacity, capacity + 1, 2):
                    inner = bytearray(size)
                    inner[:13] = _make_hist_header(revision)
                    inner[0] = packet_type
                    struct.pack_into("<H", inner, 24, count)
                    if count == 2:
                        # Two distinct ADC codes; R16 is big-endian 18-bit,
                        # R17 is little-endian signed 16-bit.
                        inner[28] = 1
                    lines.extend(_jsonl_pair(DATA_UUID, bytes(inner)))
        audit = audit_capture_lines(lines)
        for prefix in ("type43_r", "hist_r"):
            for revision in (16, 17):
                route = prefix + str(revision)
                self.assertEqual(audit.decoded_by_route[route + "_empty"], 1)
                self.assertEqual(audit.decoded_by_route[route + "_flatline"], 1)
                self.assertEqual(audit.decoded_by_route[route + "_varying"], 1)
                self.assertEqual(audit.rejected_by_route[route + "_invalid"], 1)
        self.assertNotEqual(audit.missing_stage(), "observed")

    def test_passive_audit_counts_all_layers_and_versions_18_20_21_22_26_and_51_52(self):
        lines = [json.dumps({"t": 0.0, "marker": "raw_imu_start", "firmware": "50.40.1.0"})]
        for inner in (
            _make_v21_inner(PacketType.REALTIME_RAW_DATA),
            _make_dedicated_imu_inner(0x33, a=2, g=1),
            _make_dedicated_imu_inner(0x34, a=2, g=1),
            _make_v18_inner(),
            _make_v20_inner(),
            _make_v21_inner(PacketType.HISTORICAL_DATA),
            _make_v22_inner(tag=1),
            _make_v22_inner(tag=99),
            _make_v26_inner(),
        ):
            lines.extend(_jsonl_pair(DATA_UUID, inner))

        audit = audit_capture_lines(lines)
        self.assertEqual(audit.firmware_revision, "50.40.1.0")
        self.assertEqual(audit.missing_stage(), "observed")
        self.assertEqual(audit.notification_chunks_by_char["fd4b0005_data"], 9)
        self.assertEqual(audit.reassembled_frames_by_char["fd4b0005_data"], 9)
        self.assertEqual(audit.jsonl_frames, 9)
        self.assertEqual(audit.decoded_by_route["type43_imu"], 1)
        self.assertEqual(audit.decoded_by_route["type51_raw"], 1)
        self.assertEqual(audit.decoded_by_route["type52_raw"], 1)
        self.assertEqual(audit.decoded_by_route["v18"], 1)
        self.assertEqual(audit.decoded_by_route["v20"], 1)
        self.assertEqual(audit.decoded_by_route["v21_hist"], 1)
        self.assertEqual(audit.decoded_by_route["v22_known"], 1)
        self.assertEqual(audit.decoded_by_route["v22_unknown"], 1)
        self.assertEqual(audit.decoded_by_route["v26"], 1)
        self.assertEqual(
            audit.parsed_historical_versions,
            {18: 1, 20: 1, 21: 1, 22: 2, 26: 1},
        )

    def test_missing_stage_classification_for_crc_drop_malformed_and_absent(self):
        # 1. Corrupt CRC bytes -> transport_reassembly_or_crc_drop
        corrupt = bytearray(build_frame(_make_v18_inner(), GEN5_PROFILE))
        corrupt[-1] ^= 0xFF
        crc_audit = audit_capture_lines([json.dumps({"t": 0.1, "uuid": DATA_UUID, "chunk": bytes(corrupt).hex()})])
        self.assertEqual(crc_audit.missing_stage(), "transport_reassembly_or_crc_drop")
        self.assertGreater(crc_audit.reassembly_bad_frames_by_char["fd4b0005_data"], 0)

        # 2. Malformed 0x33 frame -> decoder_unsupported_or_malformed
        bad_51 = bytes([0x33]) + bytes(23)
        mal_audit = audit_capture_lines(_jsonl_pair(DATA_UUID, bad_51))
        self.assertEqual(mal_audit.missing_stage(), "decoder_unsupported_or_malformed")
        self.assertEqual(mal_audit.rejected_by_route["type51_invalid"], 1)

        # 3. Only command ACK -> not_transmitted
        ack = bytes([PacketType.COMMAND_RESPONSE, 1, Command.TOGGLE_IMU_MODE, 1, 1])
        ack_audit = audit_capture_lines(_jsonl_pair(CMD_UUID, ack))
        self.assertEqual(ack_audit.missing_stage(), "not_transmitted")
        self.assertEqual(short_characteristic_name("12345678-aaaa-bbbb-cccc-ddddeeeeffff"), "12345678")


    def test_mixed_capture_counts_wire_only_and_adjacent_mirrors_once(self):
        first = _make_v21_inner(PacketType.REALTIME_RAW_DATA)
        repeated = _make_v18_inner()
        legacy = _make_v26_inner()
        lines = _jsonl_pair(DATA_UUID, first, t=1.0)
        # One raw-only notification, then two distinct identical observations.
        lines.extend(_jsonl_pair(DATA_UUID, repeated, t=2.0)[:1])
        lines.extend(_jsonl_pair(DATA_UUID, repeated, t=3.0))
        lines.extend(_jsonl_pair(CMD_UUID, repeated, t=3.0))
        lines.extend(_jsonl_pair(DATA_UUID, legacy, t=4.0)[1:])
        audit = audit_capture_lines(lines)
        self.assertEqual(audit.decoded_by_route["type43_imu"], 1)
        self.assertEqual(audit.decoded_by_route["v18"], 3)
        self.assertEqual(audit.decoded_by_route["v26"], 1)
        self.assertEqual(sum(audit.reassembled_frames_by_char.values()), 4)
        self.assertEqual(audit.jsonl_frames, 4)
        self.assertEqual(audit.jsonl_mirrored_frames, 3)
        self.assertEqual(audit.jsonl_unmatched_frames, 1)
        self.assertEqual(sum(audit.parsed_packet_types.values()), 5)

    def test_fragmented_multi_frame_notification_and_individual_mirror_counts(self):
        inner = _make_v18_inner()
        wire = build_frame(inner, GEN5_PROFILE)
        # Two identical frames finish in one notification. Only one has a mirror.
        lines = [
            json.dumps({"uuid": DATA_UUID, "t": 1, "chunk": wire[:19].hex()}),
            json.dumps({"uuid": DATA_UUID, "t": 2, "chunk": (wire[19:] + wire).hex()}),
            _jsonl_pair(DATA_UUID, inner, t=2)[1],
        ]
        # A later explicit record cannot match the old notification.
        lines.append(_jsonl_pair(DATA_UUID, inner, t=3)[1])
        audit = audit_capture_lines(lines)
        self.assertEqual(audit.decoded_by_route["v18"], 3)
        self.assertEqual(audit.reassembled_frames_by_char["fd4b0005_data"], 2)
        self.assertEqual(audit.jsonl_mirrored_frames, 1)
        self.assertEqual(audit.jsonl_unmatched_frames, 1)

    def test_capture_boundary_and_corrupt_chunk_cannot_join_partial_frames(self):
        wire = build_frame(_make_v18_inner(), GEN5_PROFILE)
        for separator in (
            json.dumps({"type": "marker", "marker": "session_start"}),
            json.dumps({"uuid": DATA_UUID, "chunk": "not-hex"}),
            "{corrupt json",
        ):
            with self.subTest(separator=separator):
                lines = [
                    json.dumps({"uuid": DATA_UUID, "chunk": wire[:19].hex()}),
                    separator,
                    json.dumps({"uuid": DATA_UUID, "chunk": wire[19:].hex()}),
                ]
                audit = audit_capture_lines(lines)
                self.assertEqual(audit.decoded_by_route["v18"], 0)
                self.assertGreaterEqual(audit.reassembly_pending_bytes_by_char["fd4b0005_data"], 19)

    def test_standard_hr_and_memfault_are_not_gen5_frames(self):
        lines = []
        for uuid in ("00002a37-0000-1000-8000-00805f9b34fb", "fd4b0007-cce1-4033-93ce-002d5875f58a"):
            lines.append(json.dumps({"uuid": uuid, "chunk": "0048"}))
        audit = audit_capture_lines(lines)
        self.assertEqual(audit.notification_chunks_by_char["2a37_hr"], 1)
        self.assertEqual(audit.notification_chunks_by_char["fd4b0007_memfault"], 1)
        self.assertEqual(sum(audit.reassembly_pending_bytes_by_char.values()), 0)
        self.assertEqual(sum(audit.reassembly_dropped_bytes_by_char.values()), 0)
        self.assertFalse(audit.parsed_packet_types)

    def test_malformed_live_v21_is_not_classified_as_absent(self):
        inner = bytearray(_make_v21_inner(PacketType.REALTIME_RAW_DATA))
        struct.pack_into("<H", inner, 16, 101)
        audit = audit_capture_lines(_jsonl_pair(DATA_UUID, bytes(inner)))
        self.assertEqual(audit.parsed_live_versions[21], 1)
        self.assertEqual(audit.missing_stage(), "decoder_unsupported_or_malformed")

    def test_unmatched_inner_without_wire_evidence_and_partial_tail_are_visible(self):
        inner = _make_v18_inner()
        wire = build_frame(inner, GEN5_PROFILE)
        audit = audit_capture_lines([
            _jsonl_pair(DATA_UUID, inner)[1],
            json.dumps({"uuid": DATA_UUID, "t": 2, "chunk": wire[:7].hex()}),
        ])
        self.assertEqual(audit.decoded_by_route["v18"], 1)
        self.assertEqual(audit.jsonl_unmatched_frames, 1)
        self.assertEqual(audit.reassembled_frames_by_char["fd4b0005_data"], 0)
        self.assertEqual(audit.reassembly_pending_bytes_by_char["fd4b0005_data"], 7)
        self.assertEqual(audit.to_summary()["jsonl_unmatched_frames"], 1)


if __name__ == "__main__":
    unittest.main()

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
    audit_capture_lines,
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

        # Reject non-51/52, zero counts, and count/length mismatch
        self.assertIsNone(decode_dedicated_imu_raw(_make_dedicated_imu_inner(0x2B, a=2, g=1)))
        self.assertIsNone(decode_dedicated_imu_raw(bytes([0x33]) + bytes(19)))
        self.assertIsNone(decode_dedicated_imu_raw(_make_dedicated_imu_inner(0x33, a=2, g=1) + b"\x00\x00\x00\x00"))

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


if __name__ == "__main__":
    unittest.main()

"""Hardware-free tests for whoop/windows_bridge.py & windows_bridge.py."""

from __future__ import annotations

import asyncio
import json
import struct
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

from whoop.constants import Command, CommandResult, PacketType
from whoop.crc import crc16_modbus, crc32
from whoop.framing import GEN5_PROFILE, INBOUND_MARKER, pad_inner, parse_frame
from whoop.gatt import BATTERY_SERVICE, DEVICE_INFO_SERVICE, GEN5
from whoop.records import V21_INNER_LEN
from whoop.windows_bridge import (
    BATTERY_LEVEL_UUID,
    CMD_ABORT_HISTORICAL,
    CMD_GET_CLOCK,
    CMD_GET_DATA_RANGE,
    CMD_GET_FEATURE_FLAG,
    CMD_HELLO_GEN5,
    CMD_SEND_HISTORICAL,
    CMD_START_RAW_DATA,
    CMD_STOP_RAW_DATA,
    CMD_TOGGLE_IMU_MODE,
    CMD_TOGGLE_REALTIME_HR,
    HR_MEASUREMENT_UUID,
    VERIFIED_CLIENT_HELLO_FRAME,
    BridgeState,
    CommandAck,
    R22_READBACK_KEYS,
    PrivateJsonlWriter,
    WhoopWindowsBridgeSession,
    build_client_hello_frame,
    build_r22_readback_body,
    decode_r22_readback,
    build_raw_imu_start_frames,
    build_raw_imu_stop_frames,
    build_toggle_realtime_hr_frame,
    build_verified_command_frame,
    diagnose_type43_rejection,
    resolve_non_clobber_out_path,
)
import windows_bridge as bridge_cli


def _build_inbound_gen5_frame(inner: bytes) -> bytes:
    """Construct a strap->host Gen5 Puffin frame ([0x01, 0x00] dir marker)."""
    padded = pad_inner(inner)
    declared = len(padded) + 4
    head = bytearray(8)
    head[0] = 0xAA
    head[1] = 0x01
    head[2:4] = declared.to_bytes(2, "little")
    head[4:6] = INBOUND_MARKER
    head[6:8] = crc16_modbus(bytes(head[0:6])).to_bytes(2, "little")
    return bytes(head) + padded + crc32(padded).to_bytes(4, "little")


def _make_hello_response_inner(
    *,
    req_seq: int,
    resp_seq: int = 1,
    result: int = CommandResult.SUCCESS,
    wrist_on: bool = True,
    hr_broadcast: bool = False,
    firmware: tuple[int, int, int, int] = (50, 43, 1, 0),
) -> bytes:
    body = bytearray(104)
    body[0] = 1
    struct.pack_into("<I", body, 1, 865)  # 86.5%
    body[5] = 0
    struct.pack_into("<II", body, 6, 1796190000, 123)
    body[14:25] = b"5AM99991234"
    struct.pack_into("<III", body, 79, 5, 2, 60)
    body[91], body[92], body[93] = firmware[0], firmware[1], firmware[2]
    struct.pack_into("<I", body, 94, firmware[3])
    body[98], body[99], body[100] = 5, 2, 1
    body[101] = 1 if hr_broadcast else 0
    body[102] = 1 if wrist_on else 0
    return bytes([PacketType.COMMAND_RESPONSE, resp_seq, CMD_HELLO_GEN5, req_seq & 0xFF, result]) + bytes(body)


def _make_type40_inner(hr: int = 72, rr_ms: list[int] | None = None, wearing: bool = True) -> bytes:
    rr = rr_ms or [810, 825]
    buf = bytearray(20)
    buf[0] = PacketType.REALTIME_DATA
    buf[1] = 2
    struct.pack_into("<IH", buf, 2, 1796190050, 4096)
    buf[8] = hr
    buf[9] = len(rr)
    for idx, val in enumerate(rr[:4]):
        struct.pack_into("<H", buf, 10 + 2 * idx, val)
    buf[18] = 1 if wearing else 0
    buf[19] = 1
    return bytes(buf)


def _make_v21_type43_inner(unix_ts: int = 1796190100, count: int = 100) -> bytes:
    buf = bytearray(V21_INNER_LEN)
    buf[0] = PacketType.REALTIME_RAW_DATA
    buf[1] = 21
    buf[2] = 0x80
    struct.pack_into("<IIH", buf, 3, 42, unix_ts, 0)
    struct.pack_into("<H", buf, 16, count)
    struct.pack_into("<H", buf, 622, count)
    # 1g on +Z (4096 LSB)
    for i in range(count):
        struct.pack_into("<h", buf, 420 + 2 * i, 4096)
    return bytes(buf)


class FakeChar:
    def __init__(self, uuid: str, properties: list[str]) -> None:
        self.uuid = uuid
        self.properties = properties


class FakeService:
    def __init__(self, uuid: str, characteristics: list[FakeChar]) -> None:
        self.uuid = uuid
        self.characteristics = characteristics


class FakeServices:
    def __init__(self, services: list[FakeService]) -> None:
        self._services = services
        self._by_uuid = {c.uuid.lower(): c for s in services for c in s.characteristics}

    def __iter__(self):
        return iter(self._services)

    def get_characteristic(self, uuid: str) -> FakeChar | None:
        return self._by_uuid.get(uuid.lower())


class FakeBleakClient:
    """In-memory mock BleakClient validating exact framing, sequences, and cleanup."""

    def __init__(self, *, require_bond_first: bool = False, reject_imu_start: bool = False) -> None:
        self.mtu_size = 247
        self.is_connected = True
        self.bonded = not require_bond_first
        self.reject_imu_start = reject_imu_start
        self.callbacks: dict[str, object] = {}
        self.written_frames: list[tuple[bytes, bool]] = []
        self.written_opcodes: list[tuple[int, int, bytes]] = []
        self.stop_notify_calls: list[str] = []

        self.services = FakeServices(
            [
                FakeService(
                    DEVICE_INFO_SERVICE,
                    [
                        FakeChar("00002a29-0000-1000-8000-00805f9b34fb", ["read"]),
                        FakeChar("00002a24-0000-1000-8000-00805f9b34fb", ["read"]),
                        FakeChar("00002a25-0000-1000-8000-00805f9b34fb", ["read"]),
                        FakeChar("00002a26-0000-1000-8000-00805f9b34fb", ["read"]),
                        FakeChar("00002a27-0000-1000-8000-00805f9b34fb", ["read"]),
                    ],
                ),
                FakeService(BATTERY_SERVICE, [FakeChar(BATTERY_LEVEL_UUID, ["read"])]),
                FakeService(
                    GEN5.service,
                    [
                        FakeChar(GEN5.cmd_to, ["write", "write-without-response"]),
                        FakeChar(GEN5.cmd_from, ["notify"]),
                        FakeChar(GEN5.events, ["notify"]),
                        FakeChar(GEN5.data, ["notify"]),
                        FakeChar(GEN5.memfault, ["notify"]),
                    ],
                ),
            ]
        )

    async def read_gatt_char(self, uuid: str) -> bytes:
        vals = {
            "00002a29-0000-1000-8000-00805f9b34fb": b"WHOOP\x00\x00",
            "00002a24-0000-1000-8000-00805f9b34fb": b"WHOOP 5.0\x00",
            "00002a25-0000-1000-8000-00805f9b34fb": b"5AG12349876\x00",
            "00002a26-0000-1000-8000-00805f9b34fb": b"50.43.1.0\x00",
            "00002a27-0000-1000-8000-00805f9b34fb": b"WG50_r45\x00",
            BATTERY_LEVEL_UUID: bytes([88]),
        }
        return vals[uuid.lower()]

    async def start_notify(self, uuid: str, callback) -> None:
        u = uuid.lower()
        if not self.bonded and u in (GEN5.cmd_from, GEN5.events, GEN5.data):
            raise RuntimeError("GATT Error: Insufficient Authentication")
        self.callbacks[u] = callback
        if u == GEN5.memfault:
            # Simulate initial device-info notification observed on 0007
            callback(SimpleNamespace(uuid=u), bytearray(b"\x01FW50.43.1.0 WG50_r45 device-info"))

    async def stop_notify(self, uuid: str) -> None:
        self.stop_notify_calls.append(uuid.lower())
        self.callbacks.pop(uuid.lower(), None)

    def _emit_puffin(self, char_uuid: str, inner: bytes, *, chunk_size: int = 244) -> None:
        cb = self.callbacks.get(char_uuid.lower())
        if cb is None:
            return
        frame = _build_inbound_gen5_frame(inner)
        for i in range(0, len(frame), chunk_size):
            cb(SimpleNamespace(uuid=char_uuid), bytearray(frame[i : i + chunk_size]))

    async def write_gatt_char(self, uuid: str, data: bytes, response: bool = True) -> None:
        assert uuid.lower() == GEN5.cmd_to.lower()
        self.written_frames.append((bytes(data), response))
        inner = parse_frame(bytes(data), GEN5_PROFILE)
        assert inner is not None, "outbound command failed Puffin frame CRC/header verification"
        seq = inner[1]
        op = inner[2]
        self.written_opcodes.append((op, seq, inner))

        if op == CMD_HELLO_GEN5:
            self.bonded = True
            self._emit_puffin(GEN5.cmd_from, _make_hello_response_inner(req_seq=seq))
        elif op == CMD_TOGGLE_REALTIME_HR:
            ack = bytes([PacketType.COMMAND_RESPONSE, seq, CMD_TOGGLE_REALTIME_HR, seq, CommandResult.SUCCESS])
            self._emit_puffin(GEN5.cmd_from, ack)
            if inner[3] == 1:
                self._emit_puffin(GEN5.data, _make_type40_inner(hr=68, rr_ms=[880, 895]), chunk_size=20)
                if HR_MEASUREMENT_UUID in self.callbacks:
                    # flags=0x16 (contact supported+detected, RR present), hr=68, rr=905 (927 ticks)
                    raw_2a37 = bytes([0x16, 68]) + struct.pack("<H", 927)
                    self.callbacks[HR_MEASUREMENT_UUID](
                        SimpleNamespace(uuid=HR_MEASUREMENT_UUID), bytearray(raw_2a37)
                    )
        elif op == CMD_START_RAW_DATA:
            res = CommandResult.FAILURE if self.reject_imu_start else CommandResult.SUCCESS
            ack = bytes([PacketType.COMMAND_RESPONSE, seq, CMD_START_RAW_DATA, seq, res])
            self._emit_puffin(GEN5.cmd_from, ack)
        elif op == CMD_TOGGLE_IMU_MODE:
            ack = bytes([PacketType.COMMAND_RESPONSE, seq, CMD_TOGGLE_IMU_MODE, seq, CommandResult.SUCCESS])
            self._emit_puffin(GEN5.cmd_from, ack)
            if len(inner) >= 5 and inner[3] == 1 and inner[4] == 1:
                self._emit_puffin(GEN5.data, _make_v21_type43_inner(), chunk_size=180)
        elif op == CMD_STOP_RAW_DATA:
            ack = bytes([PacketType.COMMAND_RESPONSE, seq, CMD_STOP_RAW_DATA, seq, CommandResult.SUCCESS])
            self._emit_puffin(GEN5.cmd_from, ack)
        elif op == CMD_GET_FEATURE_FLAG:
            assert inner[3] == 1
            key = inner[4:36]
            assert key.rstrip(b"\x00").decode("ascii") in R22_READBACK_KEYS
            payload = bytes([1]) + key + b"1".ljust(32, b"\x00")
            ack = bytes([PacketType.COMMAND_RESPONSE, seq, op, seq, CommandResult.SUCCESS]) + payload
            self._emit_puffin(GEN5.cmd_from, ack)
        elif op == CMD_GET_CLOCK:
            payload = struct.pack("<IH5s", 1796206895, 32440, b"\x00" * 5)
            ack = bytes([PacketType.COMMAND_RESPONSE, seq, CMD_GET_CLOCK, seq, CommandResult.SUCCESS]) + payload
            self._emit_puffin(GEN5.cmd_from, ack)
        elif op == CMD_GET_DATA_RANGE:
            body = bytearray(65)
            body[0] = 1
            struct.pack_into("<8I", body, 1, 84480, 84225, 84425, 84225, 3, 131072, 2461, 1963080)
            struct.pack_into("<8I", body, 33, 1793930728, 0, 1796203374, 0, 1796203374, 0, 1796206894, 0)
            ack = bytes([PacketType.COMMAND_RESPONSE, seq, CMD_GET_DATA_RANGE, seq, CommandResult.SUCCESS]) + bytes(body)
            self._emit_puffin(GEN5.cmd_from, ack)
        elif op == CMD_SEND_HISTORICAL:
            ack = bytes([PacketType.COMMAND_RESPONSE, seq, CMD_SEND_HISTORICAL, seq, CommandResult.SUCCESS])
            self._emit_puffin(GEN5.cmd_from, ack)
        elif op == CMD_ABORT_HISTORICAL:
            ack = bytes([PacketType.COMMAND_RESPONSE, seq, CMD_ABORT_HISTORICAL, seq, CommandResult.SUCCESS])
            self._emit_puffin(GEN5.cmd_from, ack)


class TestFramingAndCommands(unittest.TestCase):
    def test_r22_readback_contract_and_refusal(self) -> None:
        key = R22_READBACK_KEYS[0]
        request = build_r22_readback_body(key)
        self.assertEqual(len(request), 33)
        self.assertEqual(request[0], 1)
        self.assertEqual(request[1:].rstrip(b"\x00"), key.encode("ascii"))
        _, inner, wire = build_verified_command_frame(CMD_GET_FEATURE_FLAG, request, seq=7)
        self.assertEqual(inner[2], 0x80)
        self.assertEqual(parse_frame(wire, GEN5_PROFILE), pad_inner(inner))
        for op, body in ((0x80, b"\x01"), (0x78, request), (0x77, request)):
            with self.assertRaises(ValueError):
                build_verified_command_frame(op, body)
        with self.assertRaises(ValueError):
            build_r22_readback_body("unapproved")
        def ack(body, origin=7, result=CommandResult.SUCCESS):
            return CommandAck(CMD_GET_FEATURE_FLAG, origin, 1, result, body, 0x24)
        body = request + b"1".ljust(32, b"\x00")
        self.assertEqual(decode_r22_readback(ack(body), key, 7)["stored_policy"], 1)
        self.assertEqual(decode_r22_readback(ack(body + b"\x00\x00"), key, 7)["stored_policy"], 1)
        self.assertEqual(decode_r22_readback(ack(body, origin=8), key, 7)["status"], "uncorrelated")
        self.assertEqual(decode_r22_readback(ack(body, result=0), key, 7)["status"], "firmware_refused")
        self.assertEqual(decode_r22_readback(ack(body[:-1]), key, 7)["status"], "unqualified_shape")
        self.assertEqual(decode_r22_readback(ack(body + b"\x00\x01"), key, 7)["status"], "unqualified_shape")
        wrong = build_r22_readback_body(R22_READBACK_KEYS[1]) + body[33:]
        self.assertEqual(decode_r22_readback(ack(wrong), key, 7)["status"], "key_mismatch")
        self.assertEqual(decode_r22_readback(ack(request + b"3".ljust(32, b"\x00")), key, 7)["status"], "unqualified_value")
        zero = decode_r22_readback(ack(request + b"0".ljust(32, b"\x00")), key, 7)
        self.assertTrue(zero["zero_may_be_storage_fallback"])
        self.assertEqual(decode_r22_readback(None, key, 7)["status"], "timeout")

    def test_client_hello_exact_verified_frame(self) -> None:
        seq, inner, frame = build_client_hello_frame(seq=1)
        self.assertEqual(seq, 1)
        self.assertEqual(inner, b"\x23\x01\x91\x01")
        self.assertEqual(frame, VERIFIED_CLIENT_HELLO_FRAME)
        self.assertEqual(parse_frame(frame, GEN5_PROFILE), inner)

    def test_verified_command_roundtrips_and_word_alignment(self) -> None:
        s_on, _, f_on = build_toggle_realtime_hr_frame(True, seq=2)
        self.assertEqual(s_on, 2)
        self.assertEqual(len(f_on), 16)
        self.assertEqual(parse_frame(f_on, GEN5_PROFILE), b"\x23\x02\x03\x01")

        start_seq = build_raw_imu_start_frames(start_seq=3)
        self.assertEqual([op for op, _, _, _ in start_seq], [CMD_START_RAW_DATA, CMD_TOGGLE_IMU_MODE])
        self.assertEqual(parse_frame(start_seq[0][3], GEN5_PROFILE), b"\x23\x03\x51\x01")
        # 5-byte inner [0x23, 0x04, 0x6A, 0x01, 0x01] pads with 3 zeros to 8 bytes
        self.assertEqual(parse_frame(start_seq[1][3], GEN5_PROFILE), b"\x23\x04\x6A\x01\x01\x00\x00\x00")

        stop_seq = build_raw_imu_stop_frames(start_seq=5)
        self.assertEqual([op for op, _, _, _ in stop_seq], [CMD_STOP_RAW_DATA, CMD_TOGGLE_IMU_MODE])
        self.assertEqual(parse_frame(stop_seq[0][3], GEN5_PROFILE), b"\x23\x05\x52\x01")
        self.assertEqual(parse_frame(stop_seq[1][3], GEN5_PROFILE), b"\x23\x06\x6A\x01\x00\x00\x00\x00")

    def test_refuses_guessed_or_destructive_commands(self) -> None:
        for opcode in (
            Command.FORGET_BONDS,
            Command.POWER_CYCLE_STRAP,
            Command.FORCE_TRIM,
            Command.SET_CLOCK,
            Command.SET_GENERIC_HR_PROFILE,
            0xFF,
        ):
            with self.subTest(opcode=opcode):
                with self.assertRaises(ValueError):
                    build_verified_command_frame(int(opcode), b"\x01", seq=1)


class TestDiagnosticsAndMemfault(unittest.TestCase):
    def test_opaque_inbound_format2_does_not_reach_live_hr_route(self) -> None:
        state = BridgeState()
        nested = _build_inbound_gen5_frame(_make_type40_inner(hr=88))
        opaque = bytearray(_build_inbound_gen5_frame(b"\x40\x01\x00\x00" + nested))
        opaque[1] = 2
        opaque[6:8] = crc16_modbus(opaque[:6]).to_bytes(2, "little")
        genuine = _make_type40_inner(hr=72)
        self.assertEqual(state.ingest_notification(GEN5.data, bytes(opaque[:12])), [])
        self.assertEqual(state.ingest_notification(GEN5.data, bytes(opaque[12:]) +
                         _build_inbound_gen5_frame(genuine)), [genuine])
        self.assertEqual(state.type40_packets, 1)
        summary = state.summary_dict()
        key = "fd4b0005_data"
        self.assertEqual(summary["reassembly_quarantined_format2_frames_by_char"][key], 1)
        self.assertEqual(summary["reassembly_quarantined_format2_bytes_by_char"][key], len(opaque))
        self.assertEqual(summary["reassembly_format2_partial_timeouts_by_char"][key], 0)
        self.assertEqual(summary["reassembly_bad_frames_by_char"][key], 1)

    def test_memfault_0007_does_not_corrupt_puffin_reassembler(self) -> None:
        state = BridgeState()
        state.ingest_notification(GEN5.memfault, b"\x01device-info-fw50.43.1.0")
        summary = state.summary_dict()
        self.assertEqual(summary["memfault_chunks"], 1)
        self.assertEqual(summary["notification_chunks_by_char"]["fd4b0007_memfault"], 1)
        self.assertEqual(sum(summary["reassembly_bad_frames_by_char"].values()), 0)
        self.assertEqual(sum(summary["reassembly_dropped_bytes_by_char"].values()), 0)
        self.assertEqual(summary["hr_diagnosis"], "handshake_unacked")

    def test_puffin_event_known_and_opaque_layouts_are_not_unknown_packets(self) -> None:
        def event(sub_id: int, body: bytes) -> bytes:
            return struct.pack("<BBHIHH", 0x36, 0, sub_id, 1796190050, 0, len(body)) + body

        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "puffin.jsonl"
            writer = PrivateJsonlWriter(out)
            state = BridgeState(writer=writer)
            try:
                charge = event(2, bytes([0, 0xC1, 0x01, 0]))
                pack = bytearray(32)
                pack[2:11] = b"TESTPACK1"
                struct.pack_into("<H", pack, 30, 1000)
                opaque = event(9, bytes([1, 2, 3, 4]))
                unavailable = event(2, bytes([0, 0xE9, 0x03, 0]))
                for inner in (charge, event(20, bytes(pack)), opaque, unavailable):
                    frame = _build_inbound_gen5_frame(inner)
                    for i in range(0, len(frame), 7):
                        state.ingest_notification(GEN5.events, frame[i:i + 7])
            finally:
                writer.close()

            rows = [json.loads(line) for line in out.read_text(encoding="utf-8").splitlines()]
            decoded = [r for r in rows if r.get("kind") == "puffin_event"]
            self.assertEqual([r["sub_event_id"] for r in decoded], [2, 20, 9, 2])
            self.assertEqual([r["layout"] for r in decoded], ["battery", "battery", "opaque", "battery"])
            self.assertEqual([r["battery_pct"] for r in decoded], [44.9, 100.0, None, None])
            self.assertTrue(all("serial" not in r and "bt_address" not in r for r in decoded))
            self.assertEqual(state.summary_dict()["rejected_frames_by_reason"], {})
            self.assertEqual(state.summary_dict()["parsed_packet_types"]["0x36"], 4)

    def test_puffin_event_malformed_body_or_padding_is_rejected(self) -> None:
        state = BridgeState()
        # All outer frames have valid CRCs; their inner layouts are invalid.
        for inner in (
            bytes([0x36, 0, 2, 0]),
            struct.pack("<BBHIHH", 0x36, 0, 2, 1796190050, 0, 8) + bytes(4),
            struct.pack("<BBHIHH", 0x36, 0, 9, 1796190050, 0, 1) + bytes([1, 1, 0, 0]),
            struct.pack("<BBHIHH", 0x36, 0, 9, 1796190050, 0, 0) + bytes(4),
        ):
            state.ingest_notification(GEN5.events, _build_inbound_gen5_frame(inner))
        self.assertEqual(state.summary_dict()["rejected_frames_by_reason"], {"puffin_event_invalid": 4})

    def test_type51_and_zero_hr_and_wrist_off_diagnoses(self) -> None:
        # 1. Zero-HR Type-40 after valid CLIENT_HELLO ACK -> zero_hr_only
        state = BridgeState()
        hello_inner = _make_hello_response_inner(req_seq=1, wrist_on=True)
        hello_frame = _build_inbound_gen5_frame(hello_inner)
        # Feed 20-byte fragmented chunks across cmd_from
        for i in range(0, len(hello_frame), 20):
            state.ingest_notification(GEN5.cmd_from, hello_frame[i : i + 20])
        self.assertIsNotNone(state.hello_info)
        self.assertEqual(state.diagnose_hr(), "not_transmitted_after_ack")

        state.ingest_notification(GEN5.data, _build_inbound_gen5_frame(_make_type40_inner(hr=0, rr_ms=[], wearing=False)))
        self.assertEqual(state.diagnose_hr(), "zero_hr_only")

        # 2. Dedicated Type-51 (0x33) 2 accel + 1 gyro word-aligned inner
        t51 = bytearray(20 + 6 * 2 + 6 * 1 + 2)  # 38 -> aligned 40
        t51[0] = PacketType.REALTIME_IMU_STREAM
        struct.pack_into("<HH", t51, 16, 2, 1)
        state.ingest_notification(GEN5.data, _build_inbound_gen5_frame(bytes(t51)))
        self.assertEqual(state.imu_type51_frames, 1)
        self.assertEqual(state.diagnose_imu(), "observed")

    def test_puffin_0x26_command_response_accepted(self) -> None:
        state = BridgeState()
        ack_inner = bytearray(_make_hello_response_inner(req_seq=1))
        ack_inner[0] = PacketType.PUFFIN_COMMAND_RESPONSE
        state.ingest_notification(GEN5.cmd_from, _build_inbound_gen5_frame(bytes(ack_inner)))
        self.assertEqual(state.command_acks_by_op_result["CLIENT_HELLO:SUCCESS"], 1)

    def test_type43_startup_accel_only_gyro_rail_and_rejections(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "diag.jsonl"
            # Non-clobber check: existing file produces a distinct suffixed path
            existing = Path(tmp) / "existing.jsonl"
            existing.write_text("keep\n", encoding="utf-8")
            alt = resolve_non_clobber_out_path(existing)
            self.assertNotEqual(alt, existing)
            self.assertFalse(alt.exists())

            writer = PrivateJsonlWriter(out)
            state = BridgeState(writer=writer)
            try:
                # 1. Startup frame: accel=100, gyro=0 (allowed, counted as accel-only)
                f1 = bytearray(_make_v21_type43_inner(unix_ts=1800000000, count=100))
                struct.pack_into("<H", f1, 622, 0)
                state.ingest_notification(GEN5.data, _build_inbound_gen5_frame(bytes(f1)))

                # 2. Warmup rail frame: accel=99, gyro=99 with Int16.min on sample 0
                f2 = bytearray(_make_v21_type43_inner(unix_ts=1800000001, count=99))
                struct.pack_into("<h", f2, 632, -32768)
                state.ingest_notification(GEN5.data, _build_inbound_gen5_frame(bytes(f2)))

                # 3. Rejected malformed Type-43 (bad length & zero/zero counts)
                bad_len = bytes([PacketType.REALTIME_RAW_DATA]) + bytes(39)
                self.assertEqual(diagnose_type43_rejection(bad_len), "type43_bad_length_40")
                state.ingest_notification(GEN5.data, _build_inbound_gen5_frame(bad_len))

                zero_cnt = bytearray(_make_v21_type43_inner(unix_ts=1800000002, count=0))
                self.assertEqual(diagnose_type43_rejection(bytes(zero_cnt)), "type43_both_counts_zero")
                state.ingest_notification(GEN5.data, _build_inbound_gen5_frame(bytes(zero_cnt)))
            finally:
                writer.close()

            s = state.summary_dict()
            self.assertEqual(s["imu_type43_raw_frames"], 4)
            self.assertEqual(s["imu_type43_frames"], 2)
            self.assertEqual(s["imu_type43_rejected_frames"], 2)
            self.assertEqual(s["imu_type43_accel_only_frames"], 1)
            self.assertEqual(s["imu_type43_legacy_partial_frames"], 1)
            self.assertEqual(s["imu_type43_samples"], 199)
            self.assertEqual(s["imu_type43_gyro_samples"], 99)
            self.assertEqual(s["imu_type43_gyro_rail_samples"], 1)
            self.assertEqual(s["imu_type43_raw_verify_mismatches"], 0)
            self.assertEqual(
                s["rejected_frames_by_reason"],
                {"type43_bad_length_40": 1, "type43_both_counts_zero": 1},
            )
            rows = [json.loads(line) for line in out.read_text(encoding="utf-8").splitlines() if line.strip()]
            rejected_rows = [r for r in rows if r.get("type") == "rejected"]
            self.assertEqual(len(rejected_rows), 2)


class TestBridgeLifecycleAsync(unittest.IsolatedAsyncioTestCase):
    async def test_dis_disconnect_stops_before_any_command(self) -> None:
        class DisconnectingClient(FakeBleakClient):
            async def read_gatt_char(self, uuid: str) -> bytes:
                self.is_connected = False
                raise RuntimeError("simulated WinRT link loss")

        client = DisconnectingClient()
        session = WhoopWindowsBridgeSession(client, BridgeState(), ack_timeout=1.0, command_spacing=0.01)
        try:
            with self.assertRaisesRegex(RuntimeError, "device_info:manufacturer:after"):
                await session.initialize()
        finally:
            await session.cleanup()
        self.assertEqual(client.written_opcodes, [])

    async def test_hello_first_defers_dis_until_hello_and_keeps_gets_read_only(self) -> None:
        class HelloFirstClient(FakeBleakClient):
            async def read_gatt_char(self, uuid: str) -> bytes:
                if not any(op == CMD_HELLO_GEN5 for op, _, _ in self.written_opcodes):
                    raise RuntimeError("DIS attempted before HELLO")
                return await super().read_gatt_char(uuid)

        client = HelloFirstClient()
        session = WhoopWindowsBridgeSession(client, BridgeState(), ack_timeout=1.0, command_spacing=0.01)
        try:
            ack = await session.initialize(hello_first=True)
            self.assertTrue(ack.is_success)
            self.assertEqual(session.dis_info["firmware_revision"], "50.43.1.0")
            report = await session.probe_r22_readback()
        finally:
            await session.cleanup()
        self.assertFalse(report["effective_emission_verified"])
        self.assertEqual([op for op, _, _ in client.written_opcodes],
                         [CMD_HELLO_GEN5] + [CMD_GET_FEATURE_FLAG] * len(R22_READBACK_KEYS))

    async def test_r22_readback_only_sends_allowlisted_gets(self) -> None:
        client = FakeBleakClient()
        state = BridgeState()
        session = WhoopWindowsBridgeSession(client, state, ack_timeout=1.0, command_spacing=0.01)
        try:
            hello = await session.initialize()
            self.assertTrue(hello.is_success)
            report = await session.probe_r22_readback()
        finally:
            await session.cleanup()
        self.assertEqual(set(report["readings"]), set(R22_READBACK_KEYS))
        self.assertTrue(all(v["status"] == "readback" for v in report["readings"].values()))
        self.assertFalse(report["effective_emission_verified"])
        self.assertFalse(report["reference_policy"]["runtime_policy_verified"])
        self.assertFalse(report["reference_policy"]["effective_emission_verified"])
        self.assertEqual(report["reference_policy"]["reference_policy_firmware"], "50.42.1.0")
        self.assertFalse(report["reference_policy"]["v8_selector_semantics_verified"])
        self.assertEqual([op for op, _, _ in client.written_opcodes],
                         [CMD_HELLO_GEN5] + [CMD_GET_FEATURE_FLAG] * len(R22_READBACK_KEYS))

    async def test_bonded_full_hr_then_imu_capture_and_cleanup(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "capture.jsonl"
            writer = PrivateJsonlWriter(out)
            state = BridgeState(writer=writer)
            client = FakeBleakClient(require_bond_first=False)
            session = WhoopWindowsBridgeSession(client, state, ack_timeout=1.0, command_spacing=0.01)

            try:
                ack = await session.initialize()
                self.assertIsNotNone(ack)
                self.assertTrue(ack.is_success)
                self.assertIsNotNone(ack.hello_info)
                self.assertEqual(ack.hello_info["firmware_version"], "50.43.1.0")
                self.assertEqual(ack.hello_info["serial_redacted"], "*******1234")

                await session.run_bounded_hr(0.05)
                await session.run_bounded_imu(0.05)
            finally:
                await session.cleanup()

            sent_ops = [op for op, _, _ in client.written_opcodes]
            self.assertEqual(
                sent_ops,
                [
                    CMD_HELLO_GEN5,
                    CMD_TOGGLE_REALTIME_HR,  # on
                    CMD_TOGGLE_REALTIME_HR,  # off
                    CMD_START_RAW_DATA,
                    CMD_TOGGLE_IMU_MODE,     # [1, 1]
                    CMD_STOP_RAW_DATA,
                    CMD_TOGGLE_IMU_MODE,     # [1, 0]
                ],
            )
            # Every command frame was written with response=True
            self.assertTrue(all(resp for _, resp in client.written_frames))

            summary = state.summary_dict()
            self.assertEqual(summary["hr_diagnosis"], "observed")
            self.assertEqual(summary["imu_diagnosis"], "observed")
            self.assertEqual(summary["memfault_chunks"], 1)
            self.assertEqual(summary["type40_valid_hr_packets"], 1)
            self.assertEqual(summary["hr_2a37_valid_bpm_packets"], 1)
            self.assertEqual(summary["imu_type43_frames"], 1)
            self.assertEqual(summary["imu_type43_samples"], 100)
            self.assertEqual(summary["bpm_min"], 68)
            self.assertEqual(summary["bpm_max"], 68)

            lines = [json.loads(line) for line in out.read_text(encoding="utf-8").splitlines() if line.strip()]
            self.assertTrue(any(row.get("type") == "chunk" and row.get("char") == "fd4b0007_memfault" for row in lines))
            self.assertTrue(any(row.get("type") == "frame" for row in lines))
            self.assertEqual(lines[-1].get("marker"), "session_end")

    async def test_unbonded_auth_required_triggers_hello_then_subscribes(self) -> None:
        client = FakeBleakClient(require_bond_first=True)
        state = BridgeState()
        session = WhoopWindowsBridgeSession(client, state, ack_timeout=1.0, command_spacing=0.01)
        try:
            ack = await session.initialize()
            self.assertIsNotNone(ack)
            self.assertTrue(ack.is_success)
            self.assertEqual(client.written_opcodes[0][0], CMD_HELLO_GEN5)
            self.assertEqual(client.written_opcodes[1][0], CMD_HELLO_GEN5)
        finally:
            await session.cleanup()

    async def test_guaranteed_cleanup_disarms_imu_when_cancelled(self) -> None:
        client = FakeBleakClient(require_bond_first=False)
        state = BridgeState()
        session = WhoopWindowsBridgeSession(client, state, ack_timeout=1.0, command_spacing=0.01)
        try:
            await session.initialize()
            session.realtime_hr_armed = True
            session.imu_armed = True
        finally:
            await session.cleanup()

        sent_ops = [op for op, _, _ in client.written_opcodes]
        self.assertIn(CMD_STOP_RAW_DATA, sent_ops)
        self.assertIn(CMD_TOGGLE_IMU_MODE, sent_ops)
        self.assertIn(CMD_TOGGLE_REALTIME_HR, sent_ops)
        self.assertGreaterEqual(len(client.stop_notify_calls), 4)

    async def test_rejected_start_raw_data_reports_command_rejected(self) -> None:
        client = FakeBleakClient(require_bond_first=False, reject_imu_start=True)
        state = BridgeState()
        session = WhoopWindowsBridgeSession(client, state, ack_timeout=1.0, command_spacing=0.01)
        try:
            await session.initialize()
            await session.run_bounded_imu(0.05)
        finally:
            await session.cleanup()

        # Did not proceed to TOGGLE_IMU_MODE when START_RAW_DATA failed
        self.assertEqual([op for op, _, _ in client.written_opcodes], [CMD_HELLO_GEN5, CMD_START_RAW_DATA])
        self.assertEqual(state.diagnose_imu(), "command_rejected")

    async def test_read_only_probe_and_history_peek_never_send_trim_ack(self) -> None:
        client = FakeBleakClient(require_bond_first=False)
        state = BridgeState()
        session = WhoopWindowsBridgeSession(client, state, ack_timeout=1.0, command_spacing=0.01)
        try:
            await session.initialize()
            await session.probe_read_only_modes()
            await session.run_bounded_history_peek(0.05)
        finally:
            await session.cleanup()

        sent_ops = [op for op, _, _ in client.written_opcodes]
        self.assertEqual(
            sent_ops,
            [
                CMD_HELLO_GEN5,
                CMD_GET_CLOCK,
                CMD_GET_DATA_RANGE,
                CMD_SEND_HISTORICAL,
                CMD_ABORT_HISTORICAL,
            ],
        )
        self.assertEqual(state.strap_clock_info["strap_unix"], 1796206895)
        self.assertEqual(state.data_range_info["pages_behind"], 200)
        self.assertNotIn(int(Command.HISTORICAL_DATA_RESULT), sent_ops)


class TestCliArgs(unittest.TestCase):
    def test_r22_readback_exclusive_mode(self) -> None:
        self.assertTrue(bridge_cli.parse_args(["--r22-readback-only"]).r22_readback_only)
        for mode in (["--hello-only"], ["--probe-modes"], ["--history-peek-seconds", "5"]):
            with self.assertRaises(SystemExit):
                bridge_cli.parse_args(["--r22-readback-only", *mode])

    def test_parse_args_defaults(self) -> None:
        args = bridge_cli.parse_args([])
        self.assertEqual(args.hr_seconds, 20.0)
        self.assertEqual(args.imu_seconds, 15.0)
        self.assertEqual(args.out, "whoop5_bridge_capture.jsonl")
        self.assertFalse(args.hello_only)


class TestV21WireMetadata(unittest.TestCase):
    def test_live_and_history_diagnostics_preserve_independent_counts(self) -> None:
        from whoop.windows_bridge import observe_v21_wire_metadata

        for packet_type, counts in ((0x2B, (100, 0)), (0x2F, (99, 99)),
                                    (0x2B, (100, 100))):
            with self.subTest(packet_type=packet_type, counts=counts):
                inner = bytearray(_make_v21_type43_inner(count=counts[0]))
                inner[0] = packet_type
                struct.pack_into("<BHHBB", inner, 13, 4, 100, counts[0], 3, 0)
                struct.pack_into("<HHBBhhh", inner, 620, 100, counts[1],
                                 5, 2, -32768, 0, 32767)
                expected = observe_v21_wire_metadata(bytes(inner))
                self.assertIsNotNone(expected)
                self.assertEqual(expected["accel_count_raw"], counts[0])
                self.assertEqual(expected["gyro_count_raw"], counts[1])
                self.assertEqual(expected["gyro_bias_raw"], [-32768, 0, 32767])
                self.assertEqual(expected["accel_prefix_hex"], inner[13:20].hex())
                self.assertEqual(expected["gyro_prefix_hex"], inner[620:632].hex())
                with tempfile.TemporaryDirectory() as tmp:
                    out = Path(tmp) / "metadata.jsonl"
                    writer = PrivateJsonlWriter(out)
                    state = BridgeState(writer=writer)
                    try:
                        state.ingest_notification(GEN5.data, _build_inbound_gen5_frame(bytes(inner)))
                    finally:
                        writer.close()
                    rows = [json.loads(line) for line in out.read_text(encoding="utf-8").splitlines()]
                    decoded = [row for row in rows if row.get("kind") in ("type43_v21", "v21_hist")]
                    self.assertEqual(len(decoded), 1)
                    self.assertEqual(decoded[0]["v21_wire_metadata"], expected)
                    self.assertEqual(decoded[0]["gyro_count"], counts[1])

    def test_invalid_shape_and_revision_are_not_labeled(self) -> None:
        from whoop.windows_bridge import observe_v21_wire_metadata

        valid = _make_v21_type43_inner()
        for offset, value in ((0, 0x33), (1, 22), (16, 101)):
            invalid = bytearray(valid)
            invalid[offset] = value
            self.assertIsNone(observe_v21_wire_metadata(bytes(invalid)))
        self.assertIsNone(observe_v21_wire_metadata(valid[:-1]))
        self.assertIsNone(observe_v21_wire_metadata(_make_v21_type43_inner(count=0)))


class TestLiveECGDiagnostics(unittest.TestCase):
    @staticmethod
    def inner(revision: int, count: int, leads: int = 0) -> bytearray:
        inner = bytearray(1572 if revision == 16 else 228)
        inner[:2] = bytes((0x2B, revision))
        struct.pack_into("<IIH", inner, 3, 1, 1_800_000_000, 0)
        struct.pack_into("<H", inner, 21, 0xFFFF)
        struct.pack_into("<H", inner, 24, count)
        if revision == 16:
            inner[1526] = leads
        return inner

    def test_captured_shapes_and_status_only_do_not_enter_imu(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "ecg.jsonl"
            writer = PrivateJsonlWriter(out)
            state = BridgeState(writer=writer)
            imu_events = []
            state.on_imu_reading = imu_events.append
            try:
                for revision, count, leads in (
                    (16, 0, 0), (16, 245, 10), (16, 496, 10), (16, 500, 11),
                    (17, 0, 0), (17, 49, 0), (17, 99, 0), (17, 100, 0),
                ):
                    state.ingest_notification(
                        GEN5.data, _build_inbound_gen5_frame(bytes(self.inner(revision, count, leads))))
            finally:
                writer.close()
            summary = state.summary_dict()
            self.assertEqual(summary["ecg_live_frames_by_revision"], {16: 4, 17: 4})
            self.assertEqual(summary["ecg_live_samples_by_revision"], {16: 1241, 17: 248})
            self.assertEqual(summary["ecg_live_r16_lead_pairs"], 31)
            self.assertEqual(summary["ecg_live_status_only_by_revision"], {16: 1, 17: 1})
            self.assertEqual(summary["ecg_live_variability_unavailable_by_revision"], {16: 4, 17: 4})
            self.assertEqual(summary["imu_type43_raw_frames"], 0)
            self.assertEqual(summary["imu_type43_rejected_frames"], 0)
            self.assertEqual(imu_events, [])
            decoded = [row for row in map(json.loads, out.read_text(encoding="utf-8").splitlines())
                       if row.get("kind") in ("type43_r16", "type43_r17")]
            self.assertEqual(len(decoded), 8)
            self.assertTrue(all(row["variability_unavailable"] for row in decoded))
            self.assertEqual(sum(row["status_only"] for row in decoded), 2)

    def test_malformed_ecg_is_rejected_without_imu_fallback(self) -> None:
        state = BridgeState()
        bad_r16_pad = self.inner(16, 500, 11)
        bad_r16_pad[-1] = 1
        bad_r17_pad = self.inner(17, 100)
        bad_r17_pad[-1] = 1
        for inner in (bad_r16_pad, self.inner(16, 501), self.inner(16, 500, 12),
                      bad_r17_pad, self.inner(17, 101), self.inner(17, 100)[:-4]):
            state.ingest_notification(GEN5.data, _build_inbound_gen5_frame(bytes(inner)))
        summary = state.summary_dict()
        self.assertEqual(summary["ecg_live_frames_by_revision"], {})
        self.assertEqual(summary["ecg_live_rejected_by_revision"], {16: 3, 17: 3})
        self.assertEqual(summary["imu_type43_raw_frames"], 0)
        self.assertEqual(summary["rejected_frames_by_reason"],
                         {"r16_live_invalid_structure": 3, "r17_live_invalid_structure": 3})


if __name__ == "__main__":
    unittest.main()

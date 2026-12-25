"""Windows WHOOP 5.0 / MG (Gen5 / WG50) BLE Bridge for firmware 50.43.x+.

Clean-room Windows Bleak implementation driven by verified WHOOP 5/MG protocol
facts (NOOP WHOOP5/MG reference research + STRAP CoreBluetooth protocol):
  1. Connect + read standard Device Information (0x180A) & Battery (0x180F).
  2. Subscribe to fd4b0003/0004/0005/0007 and standard SIG 2A37 (handling
     unbonded AuthRequired by triggering the verified Just-Works bond via
     CLIENT_HELLO 0x91 with response=True, then subscribing).
  3. Send verified CLIENT_HELLO (0x91, [0x01]) in Gen5 Puffin framing and await
     the COMMAND_RESPONSE (0x24/0x26) ACK on fd4b0003 before starting any
     stream. Do not feed fd4b0007 (Memfault diagnostic transport) into the
     Puffin frame reassembler.
  4. Phase 1 (bounded): send TOGGLE_REALTIME_HR (0x03, [0x01]), await ACK, and
     capture Type-40 (0x28) + 2A37 HR/RR packets, then send TOGGLE_REALTIME_HR
     (0x03, [0x00]).
  5. Phase 2 (bounded): send START_RAW_DATA (0x51/81, [0x01]), await ACK, then
     TOGGLE_IMU_MODE (0x6A/106, [0x01, 0x01]), await ACK, and capture 100 Hz
     6-axis IMU frames (0x2B / 0x33 / 0x34 / 0x2F v21).
  6. Guaranteed cleanup in ``finally``: STOP_RAW_DATA (0x52/82, [0x01]) +
     TOGGLE_IMU_MODE (0x6A, [0x01, 0x00]), TOGGLE_REALTIME_HR (0x03, [0x00]),
     unsubscribe notifications, disconnect, and flush/fsync private JSONL.

Never imports ``bleak`` at module import time so hardware-free unit tests run
cleanly across all CI runners (Ubuntu, Windows, macOS).
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import os
import struct
import time
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Awaitable, Callable

from .constants import (
    DESTRUCTIVE_COMMANDS,
    Command,
    CommandResult,
    HardwareEvent,
    PacketType,
    build_command,
    parse_inner_command_response,
)
from .data_range import DataRangeResponse, decode_data_range_response
from .framing import GEN5_PROFILE, FrameReassembler, build_frame, pad_inner, parse_frame
from .gatt import BATTERY_SERVICE, DEVICE_INFO_SERVICE, GEN5, HEART_RATE_SERVICE
from .r22_reference_policy import interpret_reference_r22_policy
from .packets import decode_puffin_event
from .records import (
    MAX_RR_MS,
    MIN_RR_MS,
    V18,
    V20,
    V21,
    V22,
    V26,
    V21_ACCEL_COUNT_OFFSET,
    V21_ACCEL_G_PER_LSB,
    V21_ACCEL_OFFSET,
    V21_AXIS_STRIDE_BYTES,
    V21_GYRO_DPS_PER_LSB,
    V21_GYRO_OFFSET,
    decode_r16,
    decode_r17,
    decode_v18,
    decode_v20,
    decode_v21,
    decode_v22,
    decode_v26,
    diagnose_v21_rejection,
)

# Verified Gen5 / WG50 command opcodes (safe, non-destructive subset only).
CMD_TOGGLE_REALTIME_HR = int(Command.TOGGLE_REALTIME_HR)  # 0x03 (3)
CMD_GET_CLOCK = int(Command.GET_CLOCK)  # 0x0B (11)
CMD_ABORT_HISTORICAL = int(Command.ABORT_HISTORICAL_TRANSMITS)  # 0x14 (20)
CMD_SEND_HISTORICAL = int(Command.SEND_HISTORICAL_DATA)  # 0x16 (22)
CMD_GET_DATA_RANGE = int(Command.GET_DATA_RANGE)  # 0x22 (34)
CMD_START_RAW_DATA = int(getattr(Command, "START_RAW_DATA", 0x51))  # 0x51 (81)
CMD_STOP_RAW_DATA = int(getattr(Command, "STOP_RAW_DATA", 0x52))  # 0x52 (82)
CMD_TOGGLE_IMU_MODE = int(getattr(Command, "TOGGLE_IMU_MODE", 0x6A))  # 0x6A (106)
CMD_HELLO_GEN5 = int(Command.HELLO_GEN5)  # 0x91 (145)

# Reference-derived, opt-in GET only. NOOP PROTOCOL_CONFIGURATION.md
# describes the 50.42.1.0 named-key interface. Actual support on other
# firmware is reported by readback, never presumed from this table.
CMD_GET_FEATURE_FLAG = 0x80
R22_READBACK_KEYS = (
    "enable_r22_packets",
    "enable_r22_v2_packets",
    "enable_r22_v3_packets",
    "enable_r22_v4_packets",
    "enable_r22_v5_packets",
    "enable_r22_v6_packets",
    "enable_r22_v8_packets",
    "enable_r22_v9_packets",
    "disable_pip_r26_packets",
)


def build_r22_readback_body(key: str) -> bytes:
    if key not in R22_READBACK_KEYS:
        raise ValueError("unapproved readback key")
    return b"\x01" + key.encode("ascii").ljust(32, b"\x00")


def decode_r22_readback(ack: CommandAck | None, key: str, seq: int) -> dict:
    """Report a named GET result, never an assertion of effective sensing."""
    if key not in R22_READBACK_KEYS:
        raise ValueError("unapproved readback key")
    if ack is None:
        return {"status": "timeout", "stored_policy": None}
    if ack.opcode != CMD_GET_FEATURE_FLAG or ack.origin_seq != (seq & 0xFF):
        return {"status": "uncorrelated", "stored_policy": None}
    if not ack.is_success:
        return {"status": "firmware_refused", "stored_policy": None, "result": ack.result}
    # Payload excludes the five-byte command response header. The named GET
    # reply is 65 bytes; format-1 word alignment permits two trailing zeros.
    body = ack.payload
    if len(body) not in (65, 67) or any(body[65:]) or body[0] != 1:
        return {"status": "unqualified_shape", "stored_policy": None}
    expected_key = key.encode("ascii").ljust(32, b"\x00")
    if body[1:33] != expected_key:
        return {"status": "key_mismatch", "stored_policy": None}
    value = body[33:65]
    if value[:1] not in (b"0", b"1", b"2") or any(value[1:]):
        return {"status": "unqualified_value", "stored_policy": None}
    return {
        "status": "readback",
        "stored_policy": int(value[:1]),
        "zero_may_be_storage_fallback": value[:1] == b"0",
    }

VERIFIED_BRIDGE_COMMANDS = frozenset(
    {
        CMD_TOGGLE_REALTIME_HR,
        CMD_GET_CLOCK,
        CMD_ABORT_HISTORICAL,
        CMD_SEND_HISTORICAL,
        CMD_GET_DATA_RANGE,
        CMD_START_RAW_DATA,
        CMD_STOP_RAW_DATA,
        CMD_TOGGLE_IMU_MODE,
        CMD_HELLO_GEN5,
    }
)

# Exact 16-byte CLIENT_HELLO frame verified on real WHOOP 5.0 / MG hardware:
# [AA 01 08 00 00 01 E6 71] [23 01 91 01] [36 3E 5C 8D]
VERIFIED_CLIENT_HELLO_FRAME = bytes.fromhex("aa0108000001e67123019101363e5c8d")

HR_MEASUREMENT_UUID = "00002a37-0000-1000-8000-00805f9b34fb"
BATTERY_LEVEL_UUID = "00002a19-0000-1000-8000-00805f9b34fb"

# ATT bearer starts at 23 bytes before any MTU exchange. The negotiated MTU is
# read from the live client (client.mtu_size) and is never hardcoded, so
# diagnostics always reflect what the link actually agreed.
ATT_DEFAULT_MTU = 23


def mtu_report(client):
    """Report the initial and negotiated ATT MTU separately."""
    try:
        negotiated = getattr(client, "mtu_size", None)
    except AssertionError:
        # WinRT can clear its GATT session before the diagnostic property read.
        # MTU is then unknown; never substitute a negotiated value.
        negotiated = None
    return {
        "initial_mtu": ATT_DEFAULT_MTU,
        "negotiated_mtu": negotiated,
    }

DIS_CHAR_MAP = {
    "00002a29-0000-1000-8000-00805f9b34fb": "manufacturer",
    "00002a24-0000-1000-8000-00805f9b34fb": "model",
    "00002a25-0000-1000-8000-00805f9b34fb": "serial",
    "00002a26-0000-1000-8000-00805f9b34fb": "firmware_revision",
    "00002a27-0000-1000-8000-00805f9b34fb": "hardware_revision",
    "00002a28-0000-1000-8000-00805f9b34fb": "software_revision",
}

PUFFIN_NOTIFY_UUIDS = (GEN5.cmd_from, GEN5.events, GEN5.data)
ALL_NOTIFY_UUIDS = GEN5.notifiable  # cmd_from (0003), events (0004), data (0005), memfault (0007)

CHAR_SHORT_NAMES = {
    GEN5.cmd_to.lower(): "fd4b0002_cmd_tx",
    GEN5.cmd_from.lower(): "fd4b0003_cmd",
    GEN5.events.lower(): "fd4b0004_evt",
    GEN5.data.lower(): "fd4b0005_data",
    GEN5.memfault.lower(): "fd4b0007_memfault",
    HR_MEASUREMENT_UUID.lower(): "2a37_hr",
    "2a37": "2a37_hr",
}

COMMAND_NAMES = {
    CMD_TOGGLE_REALTIME_HR: "TOGGLE_REALTIME_HR",
    CMD_GET_CLOCK: "GET_CLOCK",
    CMD_ABORT_HISTORICAL: "ABORT_HISTORICAL_TRANSMITS",
    CMD_SEND_HISTORICAL: "SEND_HISTORICAL_DATA",
    CMD_GET_DATA_RANGE: "GET_DATA_RANGE",
    CMD_START_RAW_DATA: "START_RAW_DATA",
    CMD_STOP_RAW_DATA: "STOP_RAW_DATA",
    CMD_TOGGLE_IMU_MODE: "TOGGLE_IMU_MODE",
    CMD_HELLO_GEN5: "CLIENT_HELLO",
}

EXTRA_EVENT_NAMES = {
    3: "BATTERY_LEVEL",
    7: "CHARGING_ON",
    8: "CHARGING_OFF",
    9: "WRIST_ON",
    10: "WRIST_OFF",
    11: "BLE_CONNECTION_UP",
    12: "BLE_CONNECTION_DOWN",
    13: "RTC_LOST",
    14: "DOUBLE_TAP",
    15: "BOOT",
    16: "SET_RTC",
    18: "PAIRING_MODE",
    21: "BATTERY_PACK_CONNECTED",
    22: "BATTERY_PACK_REMOVED",
    24: "BLE_HR_PROFILE_ENABLE",
    29: "STRAP_CONDITION_REPORT",
    31: "BLE_BONDED",
    33: "BLE_REALTIME_HR_ON",
    34: "BLE_REALTIME_HR_OFF",
    63: "EXTENDED_BATTERY_INFO",
    100: "HAPTICS_TERMINATED",
    109: "BATTERY_PACK_INFO",
    123: "GENERIC_FIRMWARE_EVENT",
}


def short_char_name(uuid_str: str) -> str:
    lower = (uuid_str or "").lower()
    if lower in CHAR_SHORT_NAMES:
        return CHAR_SHORT_NAMES[lower]
    return lower[:8] if len(lower) >= 8 else (lower or "unknown")


def sanitize_dis_string(raw: bytes) -> str:
    """Decode DIS ASCII value, stripping NUL padding and whitespace."""
    return raw.decode("utf-8", errors="replace").replace("\x00", "").strip()


def redact_serial(serial: str) -> str:
    clean = serial.strip()
    if len(clean) <= 4:
        return clean
    return ("*" * (len(clean) - 4)) + clean[-4:]


def build_verified_command_frame(
    opcode: int,
    body: bytes = b"",
    seq: int = 1,
) -> tuple[int, bytes, bytes]:
    """Build a verified, non-destructive Gen5 Puffin command frame.

    Refuses any opcode outside VERIFIED_BRIDGE_COMMANDS or inside
    DESTRUCTIVE_COMMANDS so no guessed or destructive command can be sent.
    """
    if opcode == CMD_GET_FEATURE_FLAG:
        if body not in tuple(build_r22_readback_body(key) for key in R22_READBACK_KEYS):
            raise ValueError("refusing non-allowlisted feature read request")
    elif opcode in DESTRUCTIVE_COMMANDS or opcode not in VERIFIED_BRIDGE_COMMANDS:
        raise ValueError(f"refusing unverified or destructive opcode 0x{opcode:02X}")
    seq_u8 = seq & 0xFF
    inner = build_command(opcode, body=body, seq=seq_u8)
    frame = build_frame(inner, GEN5_PROFILE)
    return seq_u8, inner, frame


def build_client_hello_frame(seq: int = 1) -> tuple[int, bytes, bytes]:
    """Build CLIENT_HELLO (0x91, body=[0x01]). seq=1 yields VERIFIED_CLIENT_HELLO_FRAME."""
    return build_verified_command_frame(CMD_HELLO_GEN5, body=b"\x01", seq=seq)


def build_toggle_realtime_hr_frame(enabled: bool, seq: int) -> tuple[int, bytes, bytes]:
    """Build TOGGLE_REALTIME_HR (0x03, body=[0x01]/[0x00])."""
    return build_verified_command_frame(
        CMD_TOGGLE_REALTIME_HR, body=b"\x01" if enabled else b"\x00", seq=seq
    )


def build_raw_imu_start_frames(start_seq: int) -> list[tuple[int, int, bytes, bytes]]:
    """Build hardware-verified START_RAW_DATA (81) -> TOGGLE_IMU_MODE (106) start sequence."""
    s1, i1, f1 = build_verified_command_frame(CMD_START_RAW_DATA, body=b"\x01", seq=start_seq)
    s2, i2, f2 = build_verified_command_frame(
        CMD_TOGGLE_IMU_MODE, body=b"\x01\x01", seq=(start_seq + 1) & 0xFF
    )
    return [
        (CMD_START_RAW_DATA, s1, i1, f1),
        (CMD_TOGGLE_IMU_MODE, s2, i2, f2),
    ]


def build_raw_imu_stop_frames(start_seq: int) -> list[tuple[int, int, bytes, bytes]]:
    """Build hardware-verified STOP_RAW_DATA (82) -> TOGGLE_IMU_MODE (106) stop sequence."""
    s1, i1, f1 = build_verified_command_frame(CMD_STOP_RAW_DATA, body=b"\x01", seq=start_seq)
    s2, i2, f2 = build_verified_command_frame(
        CMD_TOGGLE_IMU_MODE, body=b"\x01\x00", seq=(start_seq + 1) & 0xFF
    )
    return [
        (CMD_STOP_RAW_DATA, s1, i1, f1),
        (CMD_TOGGLE_IMU_MODE, s2, i2, f2),
    ]


def parse_standard_hr_measurement(data: bytes) -> dict[str, Any] | None:
    """Parse Bluetooth SIG 0x2A37 Heart Rate Measurement (RR in 1/1024 s)."""
    if len(data) < 2:
        return None
    flags = data[0]
    wide = (flags & 0x01) != 0
    idx = 1
    if wide:
        if len(data) < 3:
            return None
        bpm = struct.unpack_from("<H", data, idx)[0]
        idx += 2
    else:
        bpm = data[idx]
        idx += 1
    if flags & 0x08:
        if len(data) < idx + 2:
            return None
        idx += 2
    rr_ms: list[int] = []
    if flags & 0x10:
        while idx + 2 <= len(data):
            raw_ticks = struct.unpack_from("<H", data, idx)[0]
            idx += 2
            ms = round(raw_ticks * 1000.0 / 1024.0)
            if MIN_RR_MS <= ms <= MAX_RR_MS:
                rr_ms.append(ms)
    contact_supported = (flags & 0x04) != 0
    contact_detected = bool(flags & 0x02) if contact_supported else None
    return {
        "bpm": bpm,
        "has_valid_hr": 25 <= bpm <= 230,
        "rr_ms": rr_ms,
        "sensor_contact_supported": contact_supported,
        "sensor_contact": contact_detected,
    }


def decode_type40_inner(inner: bytes) -> dict[str, Any] | None:
    """Decode Gen5 Type-40 (0x28) REALTIME_DATA inner payload (revisions 1 and 2)."""
    if len(inner) <= 8 or inner[0] != PacketType.REALTIME_DATA:
        return None
    revision = inner[1]
    if revision not in (1, 2):
        return None
    strap_unix = struct.unpack_from("<I", inner, 2)[0] if len(inner) >= 6 else None
    subsec_q15 = struct.unpack_from("<H", inner, 6)[0] if len(inner) >= 8 else None
    hr_bpm = inner[8]
    rr_count = inner[9] if len(inner) > 9 else 0
    wearing: bool | None
    if len(inner) > 18:
        wearing = True if inner[18] == 1 else (False if inner[18] == 0 else None)
    else:
        wearing = None
    location_raw = inner[19] if len(inner) > 19 else None
    rr_ms: list[int] = []
    rr_slots_raw: list[int] = []
    rr_with_boundaries: list[int] = []
    rr_padding_valid = True
    rr_rejection_reason: str | None = None
    if wearing is False:
        rr_rejection_reason = "off_wrist"
    elif len(inner) > 18 and wearing is None:
        rr_rejection_reason = "unknown_wearing"
    elif rr_count > 4:
        rr_padding_valid = False
        rr_rejection_reason = "count_too_large"
    elif len(inner) < 10 + 2 * rr_count:
        rr_padding_valid = False
        rr_rejection_reason = "truncated_rr"
    else:
        unused_end = min(len(inner), 18)
        if any(inner[pos] != 0 for pos in range(10 + 2 * rr_count, unused_end)):
            rr_padding_valid = False
            rr_rejection_reason = "nonzero_unused_padding"
        elif rr_count > 0:
            for i in range(rr_count):
                ms = struct.unpack_from("<H", inner, 10 + 2 * i)[0]
                rr_slots_raw.append(ms)
                if MIN_RR_MS <= ms <= MAX_RR_MS:
                    rr_ms.append(ms)
                    rr_with_boundaries.append(ms)
                else:
                    rr_with_boundaries.append(0)
            if not rr_ms:
                rr_with_boundaries = []
                rr_rejection_reason = "no_valid_rr"
    return {
        "revision": revision,
        "strap_unix": strap_unix,
        "subsec_q15": subsec_q15,
        "bpm": hr_bpm,
        "has_valid_hr": 25 <= hr_bpm <= 230,
        "rr_count_declared": rr_count,
        "rr_ms": rr_ms,
        "rr_slots_raw": rr_slots_raw,
        "rr_with_boundaries": rr_with_boundaries,
        "rr_padding_valid": rr_padding_valid,
        "rr_rejection_reason": rr_rejection_reason,
        "wearing": wearing,
        "location_raw": location_raw,
    }


def decode_client_hello_response(body: bytes) -> dict[str, Any] | None:
    """Decode 104-byte fixed CLIENT_HELLO (0x91) response body (redacting serial)."""
    if len(body) < 104:
        return None
    batt_raw = struct.unpack_from("<I", body, 1)[0]
    batt_pct = round(batt_raw / 10.0, 1) if batt_raw <= 1000 else None
    raw_serial = sanitize_dis_string(body[14:25])
    return {
        "hello_revision": body[0],
        "battery_pct": batt_pct,
        "charging": (body[5] & 0x01) != 0,
        "ts_seconds": struct.unpack_from("<I", body, 6)[0],
        "ts_subseconds": struct.unpack_from("<I", body, 10)[0],
        "serial_redacted": redact_serial(raw_serial),
        "hardware_family": struct.unpack_from("<I", body, 79)[0],
        "pcba_revision": struct.unpack_from("<I", body, 83)[0],
        "optical_discriminator": struct.unpack_from("<I", body, 87)[0],
        "firmware_version": f"{body[91]}.{body[92]}.{body[93]}.{struct.unpack_from('<I', body, 94)[0]}",
        "sigproc_version": f"{body[98]}.{body[99]}.{body[100]}",
        "hr_broadcast": body[101] != 0,
        "wrist_on": body[102] == 1,
        "error_byte": struct.unpack_from("<b", body, 103)[0],
    }


def decode_hardware_event_inner(inner: bytes) -> dict[str, Any] | None:
    """Decode Gen5 EVENT (0x30) inner frame."""
    if len(inner) < 4 or inner[0] != PacketType.EVENT:
        return None
    eid = struct.unpack_from("<H", inner, 2)[0]
    name = EXTRA_EVENT_NAMES.get(eid)
    if name is None:
        try:
            name = HardwareEvent(eid).name
        except ValueError:
            name = f"EVENT_{eid}"
    strap_unix = struct.unpack_from("<I", inner, 4)[0] if len(inner) >= 8 else None
    out: dict[str, Any] = {"event_id": eid, "name": name, "strap_unix": strap_unix}
    from .binary_evidence_5810 import event_label
    evidence = event_label(eid)
    if evidence is not None:
        out["static_binary_label"] = evidence.label
        out["static_binary_label_offset"] = evidence.file_offset
        out["static_binary_label_wire_verified"] = False
    if eid in (7, 8):
        out["charging"] = eid == 7
    elif eid in (9, 10):
        out["wrist_on"] = eid == 9
    elif eid in (21, 22):
        out["pack_connected"] = eid == 21
    elif eid in (33, 34):
        out["realtime_hr_stream"] = eid == 33
    return out


def decode_dedicated_imu_summary(inner: bytes) -> dict[str, Any] | None:
    """Validate word-aligned Type 51 (0x33) / Type 52 (0x34) IMU inner framing."""
    if len(inner) < 20 or len(inner) > 65520 or inner[0] not in (0x33, 0x34):
        return None
    a, g = struct.unpack_from("<HH", inner, 16)
    if a == 0 and g == 0:
        return None
    end = 20 + 6 * a + 6 * g
    aligned = ((end + 3) // 4) * 4
    if aligned != len(inner):
        return None
    return {
        "packet_type": inner[0],
        "accel_count": a,
        "gyro_count": g,
        "inner_len": len(inner),
    }


def resolve_non_clobber_out_path(path: str | Path) -> Path:
    """Return a non-existing output path so existing capture files are never overwritten."""
    target = Path(path)
    if not target.exists():
        return target
    stamp = time.strftime("%Y%m%d_%H%M%S")
    stem = target.stem
    suffix = target.suffix or ".jsonl"
    candidate = target.with_name(f"{stem}_{stamp}{suffix}")
    idx = 1
    while candidate.exists():
        candidate = target.with_name(f"{stem}_{stamp}_{idx}{suffix}")
        idx += 1
    return candidate


def diagnose_type43_rejection(inner: bytes) -> str | None:
    """Return exact rejection reason if a 0x2B / 0x2F v21 buffer fails decode_v21."""
    reason = diagnose_v21_rejection(inner)
    if reason is None:
        return None
    if reason.startswith("v21_"):
        return f"type43_{reason[4:]}"
    return reason


def observe_v21_wire_metadata(inner: bytes) -> dict[str, Any] | None:
    """Preserve V21 metadata in private capture diagnostics, not score inputs.

    Matches the Swift RawMetadata offsets. The range/flags/bias values are
    raw observations; they never select a new scale, rate or calibration.
    Only exact revision 21 on the existing live/historical routes is labeled.
    """
    if (len(inner) != 1232 or inner[0] not in (0x2B, 0x2F)
            or inner[1] != V21 or diagnose_v21_rejection(inner) is not None):
        return None
    word = lambda offset: struct.unpack_from("<H", inner, offset)[0]
    return {
        "accel_prefix_hex": inner[13:20].hex(),
        "gyro_prefix_hex": inner[620:632].hex(),
        "imu_peripheral_raw": inner[13],
        "accel_odr_raw": word(14),
        "accel_count_raw": word(16),
        "accel_range_raw": inner[18],
        "accel_flags_raw": inner[19],
        "gyro_odr_raw": word(620),
        "gyro_count_raw": word(622),
        "gyro_range_raw": inner[624],
        "gyro_flags_raw": inner[625],
        "gyro_bias_raw": list(struct.unpack_from("<hhh", inner, 626)),
    }


def verify_v21_raw_bytes(inner: bytes, imu: Any) -> dict[str, Any]:
    """Verify decoded IMUBuffer values directly against raw <hhh int16 bytes."""
    import math

    mismatches = 0
    for idx, decoded_triple in enumerate(imu.accel_g):
        expected = tuple(
            round(
                struct.unpack_from(
                    "<h", inner, V21_ACCEL_OFFSET + axis * V21_AXIS_STRIDE_BYTES + 2 * idx
                )[0]
                * V21_ACCEL_G_PER_LSB,
                4,
            )
            for axis in range(3)
        )
        if decoded_triple != expected:
            mismatches += 1

    gyro_any_rail_samples = 0
    gyro_negative_rail_samples = 0
    gyro_positive_rail_samples = 0
    for idx, decoded_triple in enumerate(imu.gyro_dps):
        raw_axes = [
            struct.unpack_from(
                "<h", inner, V21_GYRO_OFFSET + axis * V21_AXIS_STRIDE_BYTES + 2 * idx
            )[0]
            for axis in range(3)
        ]
        if any(val in (-32768, 32767) for val in raw_axes):
            gyro_any_rail_samples += 1
        if -32768 in raw_axes:
            gyro_negative_rail_samples += 1
        if 32767 in raw_axes:
            gyro_positive_rail_samples += 1
        expected = tuple(round(val * V21_GYRO_DPS_PER_LSB, 2) for val in raw_axes)
        if decoded_triple != expected:
            mismatches += 1

    mags = [round(math.sqrt(x * x + y * y + z * z), 4) for x, y, z in imu.accel_g]
    raw_a0 = (
        [
            struct.unpack_from("<h", inner, V21_ACCEL_OFFSET + axis * V21_AXIS_STRIDE_BYTES)[0]
            for axis in range(3)
        ]
        if imu.accel_count > 0
        else None
    )
    raw_g0 = (
        [
            struct.unpack_from("<h", inner, V21_GYRO_OFFSET + axis * V21_AXIS_STRIDE_BYTES)[0]
            for axis in range(3)
        ]
        if imu.gyro_count > 0
        else None
    )
    return {
        "raw_verify_mismatches": mismatches,
        # Keep the legacy startup-negative vector counter stable.
        "gyro_rail_samples": gyro_negative_rail_samples,
        "gyro_any_rail_samples": gyro_any_rail_samples,
        "gyro_negative_rail_samples": gyro_negative_rail_samples,
        "gyro_positive_rail_samples": gyro_positive_rail_samples,
        "accel_rail_sample_count": imu.accel_rail_sample_count,
        "accel_mag_min_g": min(mags) if mags else None,
        "accel_mag_max_g": max(mags) if mags else None,
        "raw_a0": raw_a0,
        "accel0_g": list(imu.accel_g[0]) if imu.accel_count > 0 else None,
        "raw_g0": raw_g0,
        "gyro0_dps": list(imu.gyro_dps[0]) if imu.gyro_count > 0 else None,
        "v21_wire_metadata": observe_v21_wire_metadata(inner),
    }


def extract_memfault_preview(data: bytes, max_chars: int = 96) -> str:
    """Extract printable ASCII summary from an unframed Memfault (0007) chunk."""
    printable = "".join(chr(b) if 0x20 <= b < 0x7F else " " for b in data)
    collapsed = " ".join(printable.split())
    if len(collapsed) > max_chars:
        return collapsed[:max_chars] + "..."
    return collapsed


class AuthRequired(RuntimeError):
    """Raised when proprietary fd4b GATT access requires a paired/bonded link."""


@dataclass(frozen=True)
class CommandAck:
    opcode: int
    origin_seq: int
    resp_seq: int
    result: int
    payload: bytes
    response_type: int
    hello_info: dict[str, Any] | None = None

    @property
    def is_success(self) -> bool:
        return self.result == CommandResult.SUCCESS

    @property
    def result_name(self) -> str:
        try:
            return CommandResult(self.result).name
        except ValueError:
            return f"RESULT_{self.result}"


class PendingAckTracker:
    """Correlates inbound COMMAND_RESPONSE (0x24/0x26) frames with sent commands."""

    def __init__(self) -> None:
        self._waiters: list[tuple[int, int, asyncio.Future[CommandAck]]] = []
        self.acks_received: list[CommandAck] = []

    def expect(self, opcode: int, seq: int) -> asyncio.Future[CommandAck]:
        loop = asyncio.get_running_loop()
        fut: asyncio.Future[CommandAck] = loop.create_future()
        self._waiters.append((opcode & 0xFF, seq & 0xFF, fut))
        return fut

    def cancel(self, fut: asyncio.Future[CommandAck]) -> None:
        self._waiters = [w for w in self._waiters if w[2] is not fut]
        if not fut.done():
            fut.cancel()

    def on_command_response(self, inner: bytes) -> CommandAck | None:
        parsed = parse_inner_command_response(inner)
        if parsed is None:
            return None
        hello_info = None
        if parsed["cmd"] == CMD_HELLO_GEN5 and parsed["is_success"]:
            hello_info = decode_client_hello_response(parsed["payload"])
        ack = CommandAck(
            opcode=parsed["cmd"],
            origin_seq=parsed["origin_seq"],
            resp_seq=parsed["resp_seq"],
            result=parsed["result"],
            payload=parsed["payload"],
            response_type=parsed["packet_type"],
            hello_info=hello_info,
        )
        self.acks_received.append(ack)

        # Keep waiting if firmware says PENDING (2); resolve on terminal result.
        if ack.result == CommandResult.PENDING:
            return ack

        remaining: list[tuple[int, int, asyncio.Future[CommandAck]]] = []
        matched = False
        for op, seq, fut in self._waiters:
            if not matched and not fut.done() and op == ack.opcode and seq == ack.origin_seq:
                fut.set_result(ack)
                matched = True
            elif not fut.done():
                remaining.append((op, seq, fut))
        self._waiters = remaining

        # Preserve the documented origin_seq=0 compatibility fallback only
        # for one same-op waiter. An unmatched nonzero origin is a different
        # command occurrence, never confirmation of the current request.
        if not matched and ack.origin_seq == 0:
            same_op = [w for w in self._waiters if not w[2].done() and w[0] == ack.opcode]
            if len(same_op) == 1:
                _, _, fut = same_op[0]
                fut.set_result(ack)
                self._waiters = [w for w in self._waiters if w[2] is not fut]
        return ack


class PrivateJsonlWriter:
    """Append-only, immediately-flushed JSONL writer for private diagnostics."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._fh = self.path.open("w", encoding="utf-8")
        self.records_written = 0
        self._closed = False

    def write(self, payload: dict[str, Any]) -> None:
        if self._closed:
            return
        self._fh.write(json.dumps(payload, separators=(",", ":")) + "\n")
        self._fh.flush()
        self.records_written += 1

    def close(self) -> None:
        if self._closed:
            return
        self._closed = True
        try:
            self._fh.flush()
            with contextlib.suppress(OSError):
                os.fsync(self._fh.fileno())
        finally:
            self._fh.close()


@dataclass
class BridgeState:
    """Pure protocol state machine + per-layer packet counters + JSONL exporter."""

    writer: PrivateJsonlWriter | None = None
    t0: float = field(default_factory=time.monotonic)
    reassemblers: dict[str, FrameReassembler] = field(
        default_factory=lambda: {uuid.lower(): FrameReassembler(GEN5_PROFILE) for uuid in PUFFIN_NOTIFY_UUIDS}
    )
    ack_tracker: PendingAckTracker = field(default_factory=PendingAckTracker)

    notification_chunks_by_char: Counter[str] = field(default_factory=Counter)
    notification_bytes_by_char: Counter[str] = field(default_factory=Counter)
    reassembled_frames_by_char: Counter[str] = field(default_factory=Counter)
    reassembly_dropped_bytes_by_char: Counter[str] = field(default_factory=Counter)
    reassembly_bad_frames_by_char: Counter[str] = field(default_factory=Counter)
    reassembly_quarantined_format2_frames_by_char: Counter[str] = field(default_factory=Counter)
    reassembly_quarantined_format2_bytes_by_char: Counter[str] = field(default_factory=Counter)
    reassembly_format2_partial_timeouts_by_char: Counter[str] = field(default_factory=Counter)
    parsed_packet_types: Counter[str] = field(default_factory=Counter)
    parsed_historical_versions: Counter[int] = field(default_factory=Counter)
    parsed_payload_lengths: Counter[int] = field(default_factory=Counter)
    parsed_inner_groups: Counter[str] = field(default_factory=Counter)

    memfault_chunks: int = 0
    memfault_bytes: int = 0
    memfault_previews: list[str] = field(default_factory=list)

    commands_sent: Counter[str] = field(default_factory=Counter)
    command_acks_by_op_result: Counter[str] = field(default_factory=Counter)

    type40_packets: int = 0
    type40_valid_hr_packets: int = 0
    type40_zero_hr_packets: int = 0
    type40_rr_beats: int = 0

    hr_2a37_packets: int = 0
    hr_2a37_valid_bpm_packets: int = 0
    hr_2a37_rr_beats: int = 0

    # ECG shares Type 43 with IMU, but has a distinct revision and wire shape.
    ecg_live_frames_by_revision: Counter[int] = field(default_factory=Counter)
    ecg_live_samples_by_revision: Counter[int] = field(default_factory=Counter)
    ecg_live_status_only_by_revision: Counter[int] = field(default_factory=Counter)
    ecg_live_variability_unavailable_by_revision: Counter[int] = field(default_factory=Counter)
    ecg_live_rejected_by_revision: Counter[int] = field(default_factory=Counter)
    ecg_live_r16_lead_pairs: int = 0

    imu_type43_raw_frames: int = 0
    imu_type43_frames: int = 0
    imu_type43_rejected_frames: int = 0
    imu_type43_accel_only_frames: int = 0
    imu_type43_legacy_partial_frames: int = 0
    imu_type43_samples: int = 0
    imu_type43_gyro_samples: int = 0
    imu_type43_gyro_rail_samples: int = 0  # legacy negative-rail count
    imu_type43_gyro_any_rail_samples: int = 0
    imu_type43_gyro_positive_rail_samples: int = 0
    imu_type43_raw_verify_mismatches: int = 0
    imu_type43_accel_mag_min_g: float | None = None
    imu_type43_accel_mag_max_g: float | None = None
    imu_type51_frames: int = 0
    imu_type52_frames: int = 0
    imu_v21_hist_frames: int = 0
    historical_frames_total: int = 0
    historical_metadata_frames: int = 0
    rejected_frames_by_reason: Counter[str] = field(default_factory=Counter)
    data_range_info: dict[str, Any] | None = None
    strap_clock_info: dict[str, Any] | None = None
    imu_first_unix: int | None = None
    imu_last_unix: int | None = None

    last_bpm: int | None = None
    bpm_min: int | None = None
    bpm_max: int | None = None
    bpm_sum: int = 0
    bpm_count: int = 0

    wrist_on: bool | None = None
    charging: bool | None = None
    hello_info: dict[str, Any] | None = None

    on_hr_reading: Callable[[dict[str, Any]], None] | None = None
    on_imu_reading: Callable[[dict[str, Any]], None] | None = None
    # Live event observations only. Archived copies have an independent
    # diagnostic callback and remain in the raw/decoded capture.
    on_event_reading: Callable[[dict[str, Any]], None] | None = None
    on_archived_event_reading: Callable[[dict[str, Any]], None] | None = None

    def elapsed(self) -> float:
        return round(time.monotonic() - self.t0, 4)

    def _write(self, obj: dict[str, Any]) -> None:
        if self.writer is not None:
            self.writer.write(obj)

    def marker(self, name: str, **meta: Any) -> None:
        self._write({"type": "marker", "marker": name, "t": self.elapsed(), **meta})

    def record_command_tx(self, opcode: int, seq: int, frame: bytes) -> None:
        name = COMMAND_NAMES.get(opcode, f"CMD_0x{opcode:02X}")
        self.commands_sent[name] += 1
        self._write(
            {
                "type": "command_tx",
                "t": self.elapsed(),
                "opcode": opcode,
                "opcode_hex": f"0x{opcode:02X}",
                "name": name,
                "seq": seq,
                "frame": frame.hex(),
            }
        )

    def _record_bpm(self, bpm: int) -> None:
        self.last_bpm = bpm
        self.bpm_min = bpm if self.bpm_min is None else min(self.bpm_min, bpm)
        self.bpm_max = bpm if self.bpm_max is None else max(self.bpm_max, bpm)
        self.bpm_sum += bpm
        self.bpm_count += 1

    def ingest_notification(self, uuid_str: str, data: bytes) -> list[bytes]:
        """Ingest one raw BLE notification chunk from any subscribed characteristic."""
        uuid_lower = (uuid_str or "").lower()
        char_key = short_char_name(uuid_lower)
        t = self.elapsed()
        self.notification_chunks_by_char[char_key] += 1
        self.notification_bytes_by_char[char_key] += len(data)
        self._write(
            {
                "type": "chunk",
                "t": t,
                "uuid": uuid_lower,
                "char": char_key,
                "len": len(data),
                "chunk": data.hex(),
            }
        )

        # Standard SIG 0x2A37 Heart Rate Measurement
        if uuid_lower == HR_MEASUREMENT_UUID or char_key == "2a37_hr":
            self.hr_2a37_packets += 1
            parsed = parse_standard_hr_measurement(data)
            if parsed is not None:
                self.hr_2a37_rr_beats += len(parsed["rr_ms"])
                if parsed["has_valid_hr"]:
                    self.hr_2a37_valid_bpm_packets += 1
                    self._record_bpm(parsed["bpm"])
                self._write({"type": "decoded", "kind": "2a37", "t": t, **parsed})
                if self.on_hr_reading is not None:
                    self.on_hr_reading({"source": "2a37", "t": t, **parsed})
            return []

        # Memfault diagnostic/device-info channel (0007): NEVER feed into Gen5 FrameReassembler
        if uuid_lower == GEN5.memfault.lower() or char_key == "fd4b0007_memfault":
            self.memfault_chunks += 1
            self.memfault_bytes += len(data)
            preview = extract_memfault_preview(data)
            if preview and len(self.memfault_previews) < 10:
                self.memfault_previews.append(preview)
            return []

        reasm = self.reassemblers.setdefault(uuid_lower, FrameReassembler(GEN5_PROFILE))
        before_drop = reasm.dropped_bytes
        before_bad = reasm.bad_frames
        before_quarantine = reasm.quarantined_format2_frames
        before_quarantine_bytes = reasm.quarantined_format2_bytes
        before_timeout = reasm.format2_partial_timeouts
        frames = reasm.feed(data, now=t)
        self.reassembly_quarantined_format2_frames_by_char[char_key] += reasm.quarantined_format2_frames - before_quarantine
        self.reassembly_quarantined_format2_bytes_by_char[char_key] += reasm.quarantined_format2_bytes - before_quarantine_bytes
        self.reassembly_format2_partial_timeouts_by_char[char_key] += reasm.format2_partial_timeouts - before_timeout
        self.reassembly_dropped_bytes_by_char[char_key] += reasm.dropped_bytes - before_drop
        self.reassembly_bad_frames_by_char[char_key] += reasm.bad_frames - before_bad
        self.reassembled_frames_by_char[char_key] += len(frames)

        for inner in frames:
            self._handle_inner(uuid_lower, char_key, inner, t)
        return frames

    def _handle_inner(self, uuid_lower: str, char_key: str, inner: bytes, t: float) -> None:
        if not inner:
            return
        pkt_type = inner[0]
        seq = inner[1] if len(inner) > 1 else None
        opcode = inner[2] if len(inner) > 2 else None
        ver = seq if pkt_type == PacketType.HISTORICAL_DATA else None
        ver_str = f"v{ver}" if ver is not None else "-"
        type_hex = f"0x{pkt_type:02X}"

        self.parsed_packet_types[type_hex] += 1
        if ver is not None:
            self.parsed_historical_versions[ver] += 1
        self.parsed_payload_lengths[len(inner)] += 1
        self.parsed_inner_groups[f"{char_key}|{type_hex}|{ver_str}|len={len(inner)}"] += 1

        self._write(
            {
                "type": "frame",
                "t": t,
                "frame": {
                    "t": t,
                    "uuid": uuid_lower,
                    "char": char_key,
                    "packet_type": pkt_type,
                    "seq": seq,
                    "opcode": opcode,
                    "len": len(inner),
                    "inner": inner.hex(),
                },
            }
        )

        # 1. Command Responses (0x24 / 0x26)
        if pkt_type in (PacketType.COMMAND_RESPONSE, PacketType.PUFFIN_COMMAND_RESPONSE):
            ack = self.ack_tracker.on_command_response(inner)
            if ack is not None:
                cmd_name = COMMAND_NAMES.get(ack.opcode, f"0x{ack.opcode:02X}")
                self.command_acks_by_op_result[f"{cmd_name}:{ack.result_name}"] += 1
                if ack.hello_info is not None:
                    self.hello_info = ack.hello_info
                    self.wrist_on = ack.hello_info["wrist_on"]
                    self.charging = ack.hello_info["charging"]
                extra_ack: dict[str, Any] = {}
                if ack.opcode == CMD_GET_DATA_RANGE and ack.is_success:
                    dr = decode_data_range_response(ack.payload)
                    if dr is not None:
                        self.data_range_info = {
                            "revision": dr.revision,
                            "raw_old_page": dr.raw_old_page,
                            "read_page": dr.read_page,
                            "write_page": dr.write_page,
                            "trim_page": dr.trim_page,
                            "wrap_count": dr.wrap_count,
                            "total_pages": dr.total_pages,
                            "pages_behind": dr.pages_behind,
                            "used_records": dr.used_records,
                            "free_records": dr.free_records,
                            "oldest_unix": dr.oldest_unix,
                            "trim_unix": dr.trim_unix,
                            "current_read_unix": dr.current_read_unix,
                            "newest_unix": dr.newest_unix,
                            "is_empty": dr.is_empty,
                            "has_valid_ring_geometry": dr.has_valid_ring_geometry,
                            "has_zero_backlog": dr.has_zero_backlog,
                        }
                        extra_ack["data_range"] = self.data_range_info
                elif ack.opcode == CMD_GET_CLOCK and ack.is_success and len(ack.payload) >= 4:
                    clock_unix = struct.unpack_from("<I", ack.payload, 0)[0]
                    self.strap_clock_info = {
                        "strap_unix": clock_unix,
                        "payload_len": len(ack.payload),
                        "payload_hex": ack.payload.hex(),
                    }
                    extra_ack["clock"] = self.strap_clock_info
                self._write(
                    {
                        "type": "decoded",
                        "kind": "command_ack",
                        "t": t,
                        "opcode": ack.opcode,
                        "name": cmd_name,
                        "origin_seq": ack.origin_seq,
                        "resp_seq": ack.resp_seq,
                        "result": ack.result,
                        "result_name": ack.result_name,
                        "hello": ack.hello_info,
                        **extra_ack,
                    }
                )
            else:
                self._record_rejection(char_key, type_hex, len(inner), "command_response_malformed", t)
            return

        # 2. Live Type-40 HR/RR (0x28)
        if pkt_type == PacketType.REALTIME_DATA:
            self.type40_packets += 1
            t40 = decode_type40_inner(inner)
            if t40 is not None:
                if t40["wearing"] is not None:
                    self.wrist_on = t40["wearing"]
                self.type40_rr_beats += len(t40["rr_ms"])
                if t40["has_valid_hr"]:
                    self.type40_valid_hr_packets += 1
                    self._record_bpm(t40["bpm"])
                else:
                    self.type40_zero_hr_packets += 1
                self._write({"type": "decoded", "kind": "type40", "t": t, **t40})
                if self.on_hr_reading is not None:
                    self.on_hr_reading({"source": "type40", "t": t, **t40})
            else:
                self._record_rejection(char_key, type_hex, len(inner), "type40_invalid", t)
            return

        # 3. Hardware events (0x30)
        if pkt_type == PacketType.EVENT:
            evt = decode_hardware_event_inner(inner)
            if evt is not None:
                # Only the actual subscribed event characteristic can carry
                # live state transitions. Stored copies on DATA belong to the
                # archive; unknown routes stay diagnostic rather than live.
                live = uuid_lower == GEN5.events.lower()
                archived = uuid_lower == GEN5.data.lower()
                if live:
                    if "wrist_on" in evt:
                        self.wrist_on = evt["wrist_on"]
                    if "charging" in evt:
                        self.charging = evt["charging"]
                source = "live_event" if live else ("historical_data" if archived else "unknown_route")
                self._write({"type": "decoded", "kind": "event", "t": t,
                             "event_source": source, **evt})
                if live and self.on_event_reading is not None:
                    self.on_event_reading({"t": t, **evt})
                elif archived and self.on_archived_event_reading is not None:
                    self.on_archived_event_reading({"t": t, "event_source": source, **evt})
            else:
                self._record_rejection(char_key, type_hex, len(inner), "event_invalid", t)
            return

        # Live MG ECG shares 0x2B with IMU. Route the exact observed R16/R17
        # layouts before the IMU attempt; never reinterpret an ECG sample as motion.
        if pkt_type == PacketType.REALTIME_RAW_DATA and seq in (16, 17):
            if seq == 16:
                ecg = (decode_r16(inner, allow_stored=False)
                       if len(inner) == 1572 and inner[1571] == 0 else None)
                lead_pairs = len(ecg.lead_i) if ecg is not None else 0
            else:
                ecg = (decode_r17(inner, allow_stored=False)
                       if len(inner) == 228 and inner[226:228] == b"\x00\x00" else None)
                lead_pairs = 0
            if ecg is None:
                self.ecg_live_rejected_by_revision[seq] += 1
                self._record_rejection(char_key, type_hex, len(inner),
                                       f"r{seq}_live_invalid_structure", t)
                return
            sample_count = len(ecg.samples)
            unavailable = ecg.status.variability_raw is None
            self.ecg_live_frames_by_revision[seq] += 1
            self.ecg_live_samples_by_revision[seq] += sample_count
            self.ecg_live_r16_lead_pairs += lead_pairs
            if sample_count == 0:
                self.ecg_live_status_only_by_revision[seq] += 1
            if unavailable:
                self.ecg_live_variability_unavailable_by_revision[seq] += 1
            # The raw frame was already retained above. Log only bounded counts;
            # no HRV interpretation, scale, physiological consumer or new BLE write.
            self._write({
                "type": "decoded",
                "kind": f"type43_r{seq}",
                "t": t,
                "sample_count": sample_count,
                "lead_pairs": lead_pairs,
                "status_only": sample_count == 0,
                "variability_unavailable": unavailable,
            })
            return

        # 4. Raw IMU streams: 0x2B (realtime V21), 0x33/0x34 (dedicated raw), 0x2F v21
        if pkt_type == PacketType.REALTIME_RAW_DATA:
            self.imu_type43_raw_frames += 1
            imu = decode_v21(inner)
            if imu is not None:
                self.imu_type43_frames += 1
                self.imu_type43_samples += imu.accel_count
                self.imu_type43_gyro_samples += imu.gyro_count
                if imu.gyro_count == 0 and imu.accel_count > 0:
                    self.imu_type43_accel_only_frames += 1
                if imu.accel_count == 0 or imu.gyro_count == 0:
                    self.imu_type43_legacy_partial_frames += 1
                raw_check = verify_v21_raw_bytes(inner, imu)
                self.imu_type43_raw_verify_mismatches += raw_check["raw_verify_mismatches"]
                self.imu_type43_gyro_rail_samples += raw_check["gyro_rail_samples"]
                self.imu_type43_gyro_any_rail_samples += raw_check["gyro_any_rail_samples"]
                self.imu_type43_gyro_positive_rail_samples += raw_check["gyro_positive_rail_samples"]
                mag_min = raw_check["accel_mag_min_g"]
                mag_max = raw_check["accel_mag_max_g"]
                if mag_min is not None:
                    self.imu_type43_accel_mag_min_g = (
                        mag_min
                        if self.imu_type43_accel_mag_min_g is None
                        else min(self.imu_type43_accel_mag_min_g, mag_min)
                    )
                if mag_max is not None:
                    self.imu_type43_accel_mag_max_g = (
                        mag_max
                        if self.imu_type43_accel_mag_max_g is None
                        else max(self.imu_type43_accel_mag_max_g, mag_max)
                    )
                self._update_imu_window(imu.header.timestamp)
                info = {
                    "kind": "type43_v21",
                    "t": t,
                    "strap_unix": imu.header.timestamp,
                    "accel_count": imu.accel_count,
                    "gyro_count": imu.gyro_count,
                    **raw_check,
                }
                self._write({"type": "decoded", **info})
                if self.on_imu_reading is not None:
                    self.on_imu_reading(info)
            else:
                reason = diagnose_type43_rejection(inner) or "type43_rejected"
                self.imu_type43_rejected_frames += 1
                self._record_rejection(char_key, type_hex, len(inner), reason, t)
            return

        if pkt_type in (PacketType.REALTIME_IMU_STREAM, PacketType.HISTORICAL_IMU_STREAM):
            ded = decode_dedicated_imu_summary(inner)
            if pkt_type == PacketType.REALTIME_IMU_STREAM:
                self.imu_type51_frames += 1
            else:
                self.imu_type52_frames += 1
            if ded is not None:
                self._write({"type": "decoded", "kind": f"type{pkt_type}", "t": t, **ded})
                if self.on_imu_reading is not None:
                    self.on_imu_reading({"kind": f"type{pkt_type}", "t": t, **ded})
            else:
                reason = "type51_invalid" if pkt_type == PacketType.REALTIME_IMU_STREAM else "type52_invalid"
                self._record_rejection(char_key, type_hex, len(inner), reason, t)
            return

        if pkt_type == PacketType.HISTORICAL_DATA:
            self.historical_frames_total += 1
            if ver == V21:
                imu = decode_v21(inner)
                if imu is not None:
                    self.imu_v21_hist_frames += 1
                    self._update_imu_window(imu.header.timestamp)
                    self._write(
                        {
                            "type": "decoded",
                            "kind": "v21_hist",
                            "t": t,
                            "strap_unix": imu.header.timestamp,
                            "accel_count": imu.accel_count,
                            "gyro_count": imu.gyro_count,
                            "v21_wire_metadata": observe_v21_wire_metadata(inner),
                        }
                    )
                else:
                    reason = diagnose_type43_rejection(inner) or "v21_hist_invalid"
                    self._record_rejection(char_key, type_hex, len(inner), f"hist_{reason}", t)
            elif ver == V18 and decode_v18(inner) is None:
                self._record_rejection(char_key, type_hex, len(inner), "hist_v18_invalid", t)
            elif ver == V20 and decode_v20(inner) is None:
                self._record_rejection(char_key, type_hex, len(inner), "hist_v20_invalid", t)
            elif ver == V22 and decode_v22(inner) is None:
                self._record_rejection(char_key, type_hex, len(inner), "hist_v22_invalid", t)
            elif ver == V26 and decode_v26(inner) is None:
                self._record_rejection(char_key, type_hex, len(inner), "hist_v26_invalid", t)
            return

        # Puffin battery-pack telemetry is a known packet family, not an
        # unknown sensor revision. Preserve opaque sub-events without assigning
        # a physiological meaning or changing the strap's battery state.
        if pkt_type == PacketType.PUFFIN_EVENTS:
            if len(inner) < 12:
                self._record_rejection(char_key, type_hex, len(inner), "puffin_event_invalid", t)
                return
            body_len = struct.unpack_from("<H", inner, 10)[0]
            body_end = 12 + body_len
            if len(inner) != ((body_end + 3) & ~3) or any(inner[body_end:]):
                self._record_rejection(char_key, type_hex, len(inner), "puffin_event_invalid", t)
                return
            event = decode_puffin_event(inner)
            if event is None:
                self._record_rejection(char_key, type_hex, len(inner), "puffin_event_invalid", t)
                return
            known_battery_layout = (
                (event.sub_event_id == 2 and body_len == 4)
                or (event.sub_event_id == 20 and body_len == 32)
            )
            self._write({
                "type": "decoded",
                "kind": "puffin_event",
                "t": t,
                "sub_event_id": event.sub_event_id,
                "body_length": body_len,
                "layout": "battery" if known_battery_layout else "opaque",
                "battery_pct": event.battery_pct if known_battery_layout else None,
            })
            return

        if pkt_type == PacketType.METADATA:
            self.historical_metadata_frames += 1
            return

        if pkt_type not in (PacketType.CONSOLE_LOGS, PacketType.METADATA):
            self._record_rejection(char_key, type_hex, len(inner), f"unknown_packet_type_{type_hex}", t)

    def _record_rejection(
        self, char_key: str, type_hex: str, length: int, reason: str, t: float
    ) -> None:
        self.rejected_frames_by_reason[reason] += 1
        self._write(
            {
                "type": "rejected",
                "t": t,
                "char": char_key,
                "packet_type": type_hex,
                "len": length,
                "reason": reason,
            }
        )

    def _update_imu_window(self, unix_ts: int) -> None:
        if unix_ts <= 0:
            return
        self.imu_first_unix = unix_ts if self.imu_first_unix is None else min(self.imu_first_unix, unix_ts)
        self.imu_last_unix = unix_ts if self.imu_last_unix is None else max(self.imu_last_unix, unix_ts)

    def diagnose_hr(self) -> str:
        if self.type40_valid_hr_packets > 0 or self.hr_2a37_valid_bpm_packets > 0:
            return "observed"
        if not any(k.startswith("CLIENT_HELLO:SUCCESS") for k in self.command_acks_by_op_result):
            return "handshake_unacked"
        if any(
            k.startswith("TOGGLE_REALTIME_HR:") and not k.endswith(":SUCCESS")
            for k in self.command_acks_by_op_result
        ):
            return "command_rejected"
        if self.type40_zero_hr_packets > 0 or self.hr_2a37_packets > 0:
            return "zero_hr_only"
        if self.charging is True or self.wrist_on is False:
            return "wrist_off_or_charging"
        if (
            self.reassembly_dropped_bytes_by_char.get("fd4b0005_data", 0) > 0
            or self.reassembly_bad_frames_by_char.get("fd4b0005_data", 0) > 0
        ):
            return "transport_reassembly_or_crc_drop"
        return "not_transmitted_after_ack"

    def diagnose_imu(self) -> str:
        if (
            self.imu_type43_frames
            + self.imu_type51_frames
            + self.imu_type52_frames
            + self.imu_v21_hist_frames
            > 0
        ):
            return "observed"
        if not any(k.startswith("CLIENT_HELLO:SUCCESS") for k in self.command_acks_by_op_result):
            return "handshake_unacked"
        if any(
            (k.startswith("START_RAW_DATA:") or k.startswith("TOGGLE_IMU_MODE:"))
            and not k.endswith(":SUCCESS")
            for k in self.command_acks_by_op_result
        ):
            return "command_rejected"
        if (
            self.reassembly_dropped_bytes_by_char.get("fd4b0005_data", 0) > 0
            or self.reassembly_bad_frames_by_char.get("fd4b0005_data", 0) > 0
        ):
            return "transport_reassembly_or_crc_drop"
        return "not_transmitted_after_ack"

    def summary_dict(self) -> dict[str, Any]:
        return {
            "hr_diagnosis": self.diagnose_hr(),
            "imu_diagnosis": self.diagnose_imu(),
            "wrist_on": self.wrist_on,
            "charging": self.charging,
            "hello": self.hello_info,
            "commands_sent": dict(self.commands_sent),
            "command_acks": dict(self.command_acks_by_op_result),
            "notification_chunks_by_char": dict(self.notification_chunks_by_char),
            "notification_bytes_by_char": dict(self.notification_bytes_by_char),
            "reassembled_frames_by_char": dict(self.reassembled_frames_by_char),
            "reassembly_dropped_bytes_by_char": dict(self.reassembly_dropped_bytes_by_char),
            "reassembly_bad_frames_by_char": dict(self.reassembly_bad_frames_by_char),
            "reassembly_quarantined_format2_frames_by_char": dict(self.reassembly_quarantined_format2_frames_by_char),
            "reassembly_quarantined_format2_bytes_by_char": dict(self.reassembly_quarantined_format2_bytes_by_char),
            "reassembly_format2_partial_timeouts_by_char": dict(self.reassembly_format2_partial_timeouts_by_char),
            "parsed_packet_types": dict(self.parsed_packet_types),
            "parsed_historical_versions": dict(self.parsed_historical_versions),
            "memfault_chunks": self.memfault_chunks,
            "memfault_bytes": self.memfault_bytes,
            "type40_packets": self.type40_packets,
            "type40_valid_hr_packets": self.type40_valid_hr_packets,
            "type40_zero_hr_packets": self.type40_zero_hr_packets,
            "type40_rr_beats": self.type40_rr_beats,
            "hr_2a37_packets": self.hr_2a37_packets,
            "hr_2a37_valid_bpm_packets": self.hr_2a37_valid_bpm_packets,
            "hr_2a37_rr_beats": self.hr_2a37_rr_beats,
            "bpm_min": self.bpm_min,
            "bpm_max": self.bpm_max,
            "bpm_mean": round(self.bpm_sum / self.bpm_count, 1) if self.bpm_count else None,
            "ecg_live_frames_by_revision": dict(self.ecg_live_frames_by_revision),
            "ecg_live_samples_by_revision": dict(self.ecg_live_samples_by_revision),
            "ecg_live_status_only_by_revision": dict(self.ecg_live_status_only_by_revision),
            "ecg_live_variability_unavailable_by_revision": dict(self.ecg_live_variability_unavailable_by_revision),
            "ecg_live_rejected_by_revision": dict(self.ecg_live_rejected_by_revision),
            "ecg_live_r16_lead_pairs": self.ecg_live_r16_lead_pairs,
            "imu_type43_raw_frames": self.imu_type43_raw_frames,
            "imu_type43_frames": self.imu_type43_frames,
            "imu_type43_rejected_frames": self.imu_type43_rejected_frames,
            "imu_type43_accel_only_frames": self.imu_type43_accel_only_frames,
            "imu_type43_legacy_partial_frames": self.imu_type43_legacy_partial_frames,
            "imu_type43_samples": self.imu_type43_samples,
            "imu_type43_gyro_samples": self.imu_type43_gyro_samples,
            "imu_type43_gyro_rail_samples": self.imu_type43_gyro_rail_samples,
            "imu_type43_gyro_any_rail_samples": self.imu_type43_gyro_any_rail_samples,
            "imu_type43_gyro_positive_rail_samples": self.imu_type43_gyro_positive_rail_samples,
            "imu_type43_raw_verify_mismatches": self.imu_type43_raw_verify_mismatches,
            "imu_type43_accel_mag_min_g": self.imu_type43_accel_mag_min_g,
            "imu_type43_accel_mag_max_g": self.imu_type43_accel_mag_max_g,
            "imu_type51_frames": self.imu_type51_frames,
            "imu_type52_frames": self.imu_type52_frames,
            "imu_v21_hist_frames": self.imu_v21_hist_frames,
            "historical_frames_total": self.historical_frames_total,
            "historical_metadata_frames": self.historical_metadata_frames,
            "rejected_frames_by_reason": dict(self.rejected_frames_by_reason),
            "data_range": self.data_range_info,
            "strap_clock": self.strap_clock_info,
            "imu_first_unix": self.imu_first_unix,
            "imu_last_unix": self.imu_last_unix,
            "jsonl_records_written": self.writer.records_written if self.writer else 0,
        }


def is_auth_error(exc: Exception) -> bool:
    text = str(exc).lower()
    return any(
        token in text
        for token in (
            "authentication",
            "encryption",
            "insufficient",
            "access is denied",
            "not paired",
            "unauthorized",
        )
    )


def _select_write_response(client: Any, cmd_char_uuid: str, force_response: bool = False) -> bool:
    if force_response:
        return True
    services = getattr(client, "services", None)
    if services is None:
        return True
    char = services.get_characteristic(cmd_char_uuid)
    if char is None:
        return True
    props = {str(p).lower() for p in getattr(char, "properties", ())}
    if "write" in props:
        return True
    if "write-without-response" in props:
        return False
    return True


async def _find_whoop_target(
    timeout: float,
    address: str | None = None,
    name_filter: str | None = None,
) -> Any:
    from bleak import BleakScanner

    if address:
        device = await BleakScanner.find_device_by_address(address, timeout=min(timeout, 20.0))
        return device if device is not None else address

    devices = await BleakScanner.discover(timeout=timeout, return_adv=True)
    candidates: list[tuple[int, int, Any, Any]] = []
    for dev, adv in devices.values():
        name = (getattr(dev, "name", None) or getattr(adv, "local_name", None) or "").strip()
        uuids = [str(u).lower() for u in (getattr(adv, "service_uuids", None) or ())]
        has_fd4b = any(u.startswith("fd4b") for u in uuids)
        has_whoop_name = "whoop" in name.lower()
        if name_filter:
            if name_filter.lower() in name.lower():
                candidates.append((2 if has_fd4b else 1, getattr(adv, "rssi", -127) or -127, dev, adv))
        elif has_fd4b or has_whoop_name:
            candidates.append((2 if has_fd4b else 1, getattr(adv, "rssi", -127) or -127, dev, adv))

    if not candidates:
        raise RuntimeError(
            "No WHOOP 5.0/MG band found. Turn Bluetooth OFF on your phone and wake the strap."
        )
    candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
    best_score, rssi, dev, _adv = candidates[0]
    label = getattr(dev, "name", None) or "(anonymous)"
    print(f"Found {label!r} at {dev.address} (rssi={rssi}, fd4b_adv={best_score == 2})")
    return dev


class WhoopWindowsBridgeSession:
    """Async BLE driver over a connected BleakClient-compatible transport."""

    def __init__(
        self,
        client: Any,
        state: BridgeState,
        *,
        ack_timeout: float = 5.0,
        command_spacing: float = 0.12,
        verbose: bool = False,
    ) -> None:
        self.client = client
        self.state = state
        self.ack_timeout = ack_timeout
        self.command_spacing = command_spacing
        self.verbose = verbose
        self.seq = 1
        self.subscribed_uuids: list[str] = []
        self.hr_2a37_subscribed_before_hello = False
        self.realtime_hr_armed = False
        self.imu_armed = False
        self.dis_info: dict[str, Any] = {}

    def _next_seq(self) -> int:
        cur = self.seq & 0xFF
        self.seq = (self.seq + 1) & 0xFF
        return cur

    def _make_handler(self, uuid: str):
        def handler(_sender: Any, data: bytearray) -> None:
            self.state.ingest_notification(uuid, bytes(data))

        return handler

    def _require_initialization_link(self, stage: str) -> None:
        if not self.client.is_connected:
            self.state.marker("initialization_link_lost", stage=stage)
            raise RuntimeError(f"BLE link disconnected at {stage}; reconnect before sending commands")

    async def _read_dis_value(self, uuid: str, key: str) -> bytes:
        stage = f"device_info:{key}"
        self._require_initialization_link(stage + ":before")
        self.state.marker("dis_read_start", field=key)
        try:
            raw = await self.client.read_gatt_char(uuid)
        except Exception as exc:
            self.state.marker("dis_read_error", field=key, error_type=type(exc).__name__, connected=bool(self.client.is_connected))
            raise
        self.state.marker("dis_read_end", field=key, connected=bool(self.client.is_connected))
        return raw

    async def read_device_info(self) -> dict[str, Any]:
        info: dict[str, Any] = {}
        services = getattr(self.client, "services", None)
        if services is None:
            return info
        for service in services:
            suuid = str(service.uuid).lower()
            if suuid == DEVICE_INFO_SERVICE:
                for char in service.characteristics:
                    cuuid = str(char.uuid).lower()
                    key = DIS_CHAR_MAP.get(cuuid)
                    props = {str(p).lower() for p in getattr(char, "properties", ())}
                    if key and "read" in props:
                        try:
                            raw = await self._read_dis_value(char.uuid, key)
                            val = sanitize_dis_string(bytes(raw))
                            info[key] = redact_serial(val) if key == "serial" else val
                        except Exception as exc:
                            info[f"{key}_error"] = type(exc).__name__
                        self._require_initialization_link(f"device_info:{key}:after")
            elif suuid == BATTERY_SERVICE:
                for char in service.characteristics:
                    cuuid = str(char.uuid).lower()
                    props = {str(p).lower() for p in getattr(char, "properties", ())}
                    if cuuid == BATTERY_LEVEL_UUID and "read" in props:
                        try:
                            raw = await self._read_dis_value(char.uuid, "battery")
                            if raw:
                                info["battery_pct"] = int(raw[0])
                        except Exception as exc:
                            info["battery_error"] = type(exc).__name__
                        self._require_initialization_link("device_info:battery:after")
        self.dis_info = info
        return info

    async def subscribe_channels(self) -> tuple[list[str], bool]:
        """Subscribe to fd4b0003/0004/0005/0007 and 2A37; return (subscribed, auth_blocked)."""
        subscribed: list[str] = []
        auth_blocked = False
        targets = [*ALL_NOTIFY_UUIDS, HR_MEASUREMENT_UUID]
        for uuid in targets:
            if uuid in self.subscribed_uuids:
                subscribed.append(uuid)
                continue
            try:
                await self.client.start_notify(uuid, self._make_handler(uuid))
                self.subscribed_uuids.append(uuid)
                subscribed.append(uuid)
                if uuid == HR_MEASUREMENT_UUID:
                    self.hr_2a37_subscribed_before_hello = True
            except Exception as exc:
                if uuid in PUFFIN_NOTIFY_UUIDS and is_auth_error(exc):
                    auth_blocked = True
                if self.verbose or uuid != HR_MEASUREMENT_UUID:
                    print(f"  subscribe {short_char_name(uuid)} failed: {type(exc).__name__}: {exc}")
        return subscribed, auth_blocked

    async def _renew_standard_hr_after_hello(self) -> None:
        """Re-arm 2A37 if it was opened pre-hello, matching BandLink.swift:2251."""
        if not self.hr_2a37_subscribed_before_hello:
            return
        with contextlib.suppress(Exception):
            await self.client.stop_notify(HR_MEASUREMENT_UUID)
            if HR_MEASUREMENT_UUID in self.subscribed_uuids:
                self.subscribed_uuids.remove(HR_MEASUREMENT_UUID)
        try:
            await self.client.start_notify(HR_MEASUREMENT_UUID, self._make_handler(HR_MEASUREMENT_UUID))
            self.subscribed_uuids.append(HR_MEASUREMENT_UUID)
        except Exception as exc:
            if self.verbose:
                print(f"  2A37 post-hello re-arm skipped: {type(exc).__name__}: {exc}")

    async def send_command_and_await_ack(
        self,
        opcode: int,
        body: bytes = b"",
        *,
        seq: int | None = None,
        force_response: bool = False,
        await_ack: bool = True,
    ) -> CommandAck | None:
        used_seq = self._next_seq() if seq is None else (seq & 0xFF)
        used_seq, _inner, frame = build_verified_command_frame(opcode, body=body, seq=used_seq)
        use_response = _select_write_response(self.client, GEN5.cmd_to, force_response=force_response)
        waiter = self.state.ack_tracker.expect(opcode, used_seq) if await_ack else None
        self.state.record_command_tx(opcode, used_seq, frame)
        if self.verbose:
            cmd_name = COMMAND_NAMES.get(opcode, f"0x{opcode:02X}")
            print(f"  -> {cmd_name} (0x{opcode:02X}) seq={used_seq} resp={use_response} {frame.hex()}")
        try:
            await self.client.write_gatt_char(GEN5.cmd_to, frame, response=use_response)
        except Exception as exc:
            if waiter is not None:
                self.state.ack_tracker.cancel(waiter)
            if is_auth_error(exc):
                raise AuthRequired(str(exc)) from exc
            raise
        await asyncio.sleep(self.command_spacing)
        if waiter is None:
            return None
        try:
            ack = await asyncio.wait_for(waiter, timeout=self.ack_timeout)
            if self.verbose:
                cmd_name = COMMAND_NAMES.get(ack.opcode, f"0x{ack.opcode:02X}")
                print(f"  <- ACK {cmd_name} origin_seq={ack.origin_seq} result={ack.result_name}")
            return ack
        except asyncio.TimeoutError:
            self.state.ack_tracker.cancel(waiter)
            return None

    async def initialize(self, *, hello_first: bool = False) -> CommandAck | None:
        """Default DIS-first; opt-in diagnostic may defer DIS until successful HELLO."""
        self._require_initialization_link("before_initialize")
        dis = {} if hello_first else await self.read_device_info()
        mtu = mtu_report(self.client)
        self._require_initialization_link("device_info_mtu")
        self.state.marker(
            "session_start",
            device_info_deferred=hello_first,
            firmware=dis.get("firmware_revision", "unknown"),
            hardware=dis.get("hardware_revision", "unknown"),
            model=dis.get("model", "unknown"),
            mtu=mtu["negotiated_mtu"],
            initial_mtu=mtu["initial_mtu"],
            negotiated_mtu=mtu["negotiated_mtu"],
        )
        if hello_first:
            print("=== Diagnostic: device information deferred until positive CLIENT_HELLO ===")
        else:
            print("=== Device Info ===")
            for key in ("manufacturer", "model", "firmware_revision", "hardware_revision", "serial", "battery_pct"):
                if key in dis:
                    print(f"  {key}: {dis[key]}")

        print("\n=== Step 1: Subscribe fd4b0003/0004/0005/0007 + 2A37 ===")
        subscribed, auth_blocked = await self.subscribe_channels()
        self._require_initialization_link("initial_subscriptions")
        print(f"  subscribed ({len(subscribed)}): {[short_char_name(u) for u in subscribed]}")

        if auth_blocked or GEN5.cmd_from not in self.subscribed_uuids:
            print("  unbonded link detected -> sending CLIENT_HELLO (0x91) to establish Just-Works bond")
            await self.send_command_and_await_ack(
                CMD_HELLO_GEN5,
                body=b"\x01",
                seq=self._next_seq(),
                force_response=True,
                await_ack=False,
            )
            await asyncio.sleep(0.8)
            subscribed, auth_blocked = await self.subscribe_channels()
            self._require_initialization_link("post_bond_subscriptions")
            print(f"  post-bond subscribed ({len(subscribed)}): {[short_char_name(u) for u in subscribed]}")
            if auth_blocked or GEN5.cmd_from not in self.subscribed_uuids:
                raise AuthRequired("fd4b0003 notify subscription failed; pair strap in Windows Settings and retry")

        print("\n=== Step 2: Send CLIENT_HELLO (0x91) & await ACK ===")
        ack = await self.send_command_and_await_ack(
            CMD_HELLO_GEN5,
            body=b"\x01",
            seq=self._next_seq(),
            force_response=True,
            await_ack=True,
        )
        if ack is None:
            print("  WARNING: timed out waiting for CLIENT_HELLO ACK on fd4b0003")
            return None
        print(f"  CLIENT_HELLO ACK: result={ack.result_name} (resp_seq={ack.resp_seq})")
        if ack.hello_info:
            hi = ack.hello_info
            print(
                f"  strap hello: fw={hi['firmware_version']} sigproc={hi['sigproc_version']} "
                f"wrist_on={hi['wrist_on']} charging={hi['charging']} "
                f"hr_broadcast={hi['hr_broadcast']} batt={hi['battery_pct']}%"
            )
        if hello_first and ack.is_success:
            self._require_initialization_link("after_hello")
            dis = await self.read_device_info()
            self._require_initialization_link("after_deferred_device_info")
            self.state.marker("device_info_after_hello", firmware=dis.get("firmware_revision", "unknown"), hardware=dis.get("hardware_revision", "unknown"), model=dis.get("model", "unknown"))
            print("=== Device Info (after HELLO) ===")
            for key in ("manufacturer", "model", "firmware_revision", "hardware_revision", "serial", "battery_pct"):
                if key in dis:
                    print(f"  {key}: {dis[key]}")
        await self._renew_standard_hr_after_hello()
        return ack

    async def probe_r22_readback(self) -> dict:
        """Explicitly requested reference-derived readback, no SET or mode changes."""
        readings = {}
        for key in R22_READBACK_KEYS:
            seq = self._next_seq()
            ack = await self.send_command_and_await_ack(
                CMD_GET_FEATURE_FLAG, body=build_r22_readback_body(key),
                seq=seq, await_ack=True,
            )
            readings[key] = decode_r22_readback(ack, key, seq)
            # A timeout or nonmatching response may indicate an unsupported
            # contract. Stop instead of probing the remaining keys blindly.
            if readings[key]["status"] not in ("readback", "firmware_refused"):
                break
        report = {
            "reference_firmware": "50.42.1.0",
            "effective_emission_verified": False,
            "readings": readings,
            "reference_policy": interpret_reference_r22_policy(readings),
        }
        self.state.marker("r22_readback", **report)
        return report

    async def probe_read_only_modes(self) -> None:
        """Issue verified read-only control-plane queries (GET_CLOCK 0x0B, GET_DATA_RANGE 0x22)."""
        print("\n=== Control Probe: GET_CLOCK (0x0B) & GET_DATA_RANGE (0x22) ===")
        self.state.marker("control_probe_start")
        clock_ack = await self.send_command_and_await_ack(CMD_GET_CLOCK, body=b"", await_ack=True)
        print(f"  GET_CLOCK(11) ACK: {clock_ack.result_name if clock_ack else 'timeout'}")
        if self.state.strap_clock_info:
            print(f"  strap clock: {self.state.strap_clock_info}")

        range_ack = await self.send_command_and_await_ack(
            CMD_GET_DATA_RANGE, body=b"", await_ack=True
        )
        print(f"  GET_DATA_RANGE(34) ACK: {range_ack.result_name if range_ack else 'timeout'}")
        if self.state.data_range_info:
            dr = self.state.data_range_info
            print(
                f"  data range: pages_behind={dr['pages_behind']} write={dr['write_page']} "
                f"trim={dr['trim_page']} used={dr['used_records']} newest_unix={dr['newest_unix']}"
            )
        self.state.marker("control_probe_end")

    async def run_bounded_history_peek(self, seconds: float) -> None:
        """Peek historical packet modes cleanly without trimming strap flash (no 0x17 ACK)."""
        if seconds <= 0:
            return
        print(f"\n=== Phase 3: Non-Destructive Historical Packet Peek ({seconds:.1f}s) ===")
        self.state.marker("history_peek_start", duration_s=seconds)
        ack = await self.send_command_and_await_ack(
            CMD_SEND_HISTORICAL, body=b"", await_ack=True
        )
        print(f"  SEND_HISTORICAL_DATA(22) ACK: {ack.result_name if ack else 'timeout'}")
        if ack is None or ack.is_success or ack.result == CommandResult.PENDING:
            await asyncio.sleep(seconds)
            abort_ack = await self.send_command_and_await_ack(
                CMD_ABORT_HISTORICAL, body=b"", await_ack=True
            )
            print(
                f"  ABORT_HISTORICAL_TRANSMITS(20) ACK: {abort_ack.result_name if abort_ack else 'timeout'}"
            )
        print(
            f"  [HIST] total_0x2F={self.state.historical_frames_total} "
            f"versions={dict(self.state.parsed_historical_versions)} "
            f"meta={self.state.historical_metadata_frames} type52={self.state.imu_type52_frames}"
        )
        self.state.marker("history_peek_end")

    async def run_bounded_hr(self, seconds: float) -> None:
        if seconds <= 0:
            return
        print(f"\n=== Phase 1: Bounded Live HR Capture ({seconds:.1f}s) ===")
        self.state.marker("hr_capture_start", duration_s=seconds)
        self.realtime_hr_armed = True
        ack = await self.send_command_and_await_ack(
            CMD_TOGGLE_REALTIME_HR, body=b"\x01", await_ack=True
        )
        if ack is None:
            print("  WARNING: TOGGLE_REALTIME_HR(1) ACK timed out (will still listen for window)")
        else:
            print(f"  TOGGLE_REALTIME_HR(1) ACK: {ack.result_name}")
            if not ack.is_success:
                self.realtime_hr_armed = False
                self.state.marker("hr_capture_end", diagnosis=self.state.diagnose_hr())
                return

        await self._wait_with_progress(seconds, mode="hr")

        off_ack = await self.send_command_and_await_ack(
            CMD_TOGGLE_REALTIME_HR, body=b"\x00", await_ack=True
        )
        self.realtime_hr_armed = False
        print(
            f"  TOGGLE_REALTIME_HR(0) ACK: {off_ack.result_name if off_ack else 'timeout'} "
            f"(diagnosis={self.state.diagnose_hr()})"
        )
        self.state.marker("hr_capture_end", diagnosis=self.state.diagnose_hr())

    async def run_bounded_imu(self, seconds: float) -> None:
        if seconds <= 0:
            return
        print(f"\n=== Phase 2: Bounded Raw IMU Capture ({seconds:.1f}s) ===")
        self.state.marker("imu_capture_start", duration_s=seconds)
        self.imu_armed = True
        start_ack = await self.send_command_and_await_ack(
            CMD_START_RAW_DATA, body=b"\x01", await_ack=True
        )
        print(f"  START_RAW_DATA(81) ACK: {start_ack.result_name if start_ack else 'timeout'}")
        if start_ack is not None and not start_ack.is_success:
            self.imu_armed = False
            print("  Aborting IMU capture because START_RAW_DATA was not accepted.")
            self.state.marker("imu_capture_end", diagnosis=self.state.diagnose_imu())
            return

        imu_ack = await self.send_command_and_await_ack(
            CMD_TOGGLE_IMU_MODE, body=b"\x01\x01", await_ack=True
        )
        print(f"  TOGGLE_IMU_MODE(106,[1,1]) ACK: {imu_ack.result_name if imu_ack else 'timeout'}")
        if imu_ack is not None and not imu_ack.is_success:
            await self.disarm_imu()
            self.state.marker("imu_capture_end", diagnosis=self.state.diagnose_imu())
            return

        await self._wait_with_progress(seconds, mode="imu")
        await self.disarm_imu()
        self.state.marker("imu_capture_end", diagnosis=self.state.diagnose_imu())

    async def _wait_with_progress(self, seconds: float, *, mode: str) -> None:
        deadline = time.monotonic() + seconds
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            if not getattr(self.client, "is_connected", True):
                print(f"  link disconnected during {mode} capture")
                break
            await asyncio.sleep(min(2.0, remaining))
            if mode == "hr":
                print(
                    f"  [HR] type40_valid={self.state.type40_valid_hr_packets} "
                    f"type40_zero={self.state.type40_zero_hr_packets} "
                    f"2a37={self.state.hr_2a37_packets} last_bpm={self.state.last_bpm} "
                    f"wrist_on={self.state.wrist_on}"
                )
            else:
                print(
                    f"  [IMU] raw43={self.state.imu_type43_raw_frames} "
                    f"decoded43={self.state.imu_type43_frames} "
                    f"rej43={self.state.imu_type43_rejected_frames} "
                    f"accel_only={self.state.imu_type43_accel_only_frames} "
                    f"(accel={self.state.imu_type43_samples}, gyro={self.state.imu_type43_gyro_samples}, "
                    f"negative_rail={self.state.imu_type43_gyro_rail_samples}, "
                    f"any_rail={self.state.imu_type43_gyro_any_rail_samples}, "
                    f"mismatches={self.state.imu_type43_raw_verify_mismatches}) "
                    f"type51={self.state.imu_type51_frames} type52={self.state.imu_type52_frames} "
                    f"v21_hist={self.state.imu_v21_hist_frames}"
                )

    async def disarm_imu(self) -> None:
        if not self.imu_armed:
            return
        self.imu_armed = False
        if not getattr(self.client, "is_connected", True):
            return
        with contextlib.suppress(Exception):
            stop_ack = await self.send_command_and_await_ack(
                CMD_STOP_RAW_DATA, body=b"\x01", await_ack=True
            )
            if self.verbose:
                print(f"  cleanup STOP_RAW_DATA(82): {stop_ack.result_name if stop_ack else 'timeout'}")
        with contextlib.suppress(Exception):
            mode_ack = await self.send_command_and_await_ack(
                CMD_TOGGLE_IMU_MODE, body=b"\x01\x00", await_ack=True
            )
            if self.verbose:
                print(f"  cleanup TOGGLE_IMU_MODE(106,[1,0]): {mode_ack.result_name if mode_ack else 'timeout'}")

    async def disarm_realtime_hr(self) -> None:
        if not self.realtime_hr_armed:
            return
        self.realtime_hr_armed = False
        if not getattr(self.client, "is_connected", True):
            return
        with contextlib.suppress(Exception):
            ack = await self.send_command_and_await_ack(
                CMD_TOGGLE_REALTIME_HR, body=b"\x00", await_ack=True
            )
            if self.verbose:
                print(f"  cleanup TOGGLE_REALTIME_HR(0): {ack.result_name if ack else 'timeout'}")

    async def cleanup(self) -> None:
        """Guaranteed teardown of active streams, GATT notifications, and JSONL."""
        self.state.marker("cleanup_start")
        await self.disarm_imu()
        await self.disarm_realtime_hr()
        for uuid in list(self.subscribed_uuids):
            with contextlib.suppress(Exception):
                await self.client.stop_notify(uuid)
        self.subscribed_uuids.clear()
        self.state.marker("session_end", counters=self.state.summary_dict())
        if self.state.writer is not None:
            self.state.writer.close()


async def run_windows_bridge(
    *,
    address: str | None = None,
    name_filter: str | None = None,
    scan_timeout: float = 15.0,
    hr_seconds: float = 20.0,
    imu_seconds: float = 15.0,
    ack_timeout: float = 5.0,
    out_path: str | Path = "whoop5_bridge_capture.jsonl",
    hello_only: bool = False,
    probe_modes: bool = False,
    r22_readback_only: bool = False,
    hello_first: bool = False,
    history_peek_seconds: float = 0.0,
    verbose: bool = False,
    connect_timeout: float = 45.0,
    connect_attempts: int = 3,
) -> dict[str, Any]:
    """Run the full bounded Windows WHOOP 5/MG BLE bridge session."""
    from bleak import BleakClient
    from bleak.exc import BleakError

    if hello_first and not r22_readback_only:
        raise ValueError("HELLO-first is restricted to R22 readback-only diagnostics")

    resolved_out = resolve_non_clobber_out_path(out_path)
    if resolved_out != Path(out_path):
        print(f"Existing capture preserved; writing live output to {resolved_out}")
    writer = PrivateJsonlWriter(resolved_out)
    state = BridgeState(writer=writer)
    exit_code = 0
    last_exc: Exception | None = None
    r22_report: dict | None = None

    try:
        for attempt in range(1, max(1, connect_attempts) + 1):
            target = await _find_whoop_target(scan_timeout, address=address, name_filter=name_filter)
            client = BleakClient(target, timeout=connect_timeout)
            try:
                await client.connect()
            except (TimeoutError, asyncio.TimeoutError, BleakError) as exc:
                last_exc = exc
                print(f"Connect attempt {attempt}/{connect_attempts} failed: {type(exc).__name__}: {exc}")
                with contextlib.suppress(Exception):
                    await client.disconnect()
                if attempt < connect_attempts:
                    await asyncio.sleep(2.0)
                    continue
                raise RuntimeError(
                    f"Could not connect after {connect_attempts} attempts"
                ) from last_exc

            try:
                _mtu = mtu_report(client)
                print(
                    f"Connected. MTU initial={_mtu['initial_mtu']} "
                    f"negotiated={_mtu['negotiated_mtu']}"
                )
                session = WhoopWindowsBridgeSession(
                    client, state, ack_timeout=ack_timeout, verbose=verbose
                )
                try:
                    hello_ack = await session.initialize(hello_first=hello_first)
                    if hello_ack is None or not hello_ack.is_success:
                        print(
                            "\nAborting capture: CLIENT_HELLO was not positively acknowledged on fd4b0003."
                        )
                        exit_code = 1
                    elif r22_readback_only:
                        r22_report = await session.probe_r22_readback()
                    elif not hello_only:
                        if probe_modes:
                            await session.probe_read_only_modes()
                        await session.run_bounded_hr(hr_seconds)
                        await session.run_bounded_imu(imu_seconds)
                        if history_peek_seconds > 0:
                            await session.run_bounded_history_peek(history_peek_seconds)
                finally:
                    await session.cleanup()
            finally:
                with contextlib.suppress(Exception):
                    await client.disconnect()
            break
    except AuthRequired as exc:
        print(f"\nBLOCKED (Authentication/Pairing required): {exc}")
        print("Pair the WHOOP strap in Windows Settings > Bluetooth & devices, keep phone BT OFF, and retry.")
        exit_code = 2
    finally:
        writer.close()

    summary = state.summary_dict()
    summary["out_path"] = str(resolved_out)
    summary["exit_code"] = exit_code
    if r22_report is not None:
        summary["r22_readback"] = r22_report
    print("\n=== Bridge Summary ===")
    print(json.dumps(summary, indent=2, sort_keys=True))
    return summary

"""Clean-room Gen5/MG BLE non-biometric & live packet decoders.

Covers all observed Gen5 packet types outside ``whoop/records.py`` and
``whoop/console.py``:
  - Type 40 (0x28): Live compact HR / RR / wearing / body-location packet
  - Command Responses (0x24 / 0x26): CLIENT_HELLO (0x91), GET_BATTERY_LEVEL (0x1A),
    GET_DATA_RANGE (0x22), GET_CLOCK (0x0B / 0x93), GET_BODY_LOCATION, alarms,
    GET_BATTERY_PACK_INFO (0x97)
  - Hardware Events (0x30): u16 event ID, Battery Level (3), Strap Condition
    Report (29), Extended Battery (63), Battery Pack Info (109), Haptics
    Terminated (100), Generic Firmware Event (123), and state events
  - Metadata (0x31): HISTORY_START (1), HISTORY_END (2), HISTORY_COMPLETE (3)
  - Puffin Battery Pack Events (0x36): sub-IDs 2, 19, 20
"""

from __future__ import annotations

from dataclasses import dataclass, field
import struct
from typing import Any

from .constants import Command, CommandResult, PacketType
from .data_range import DataRangeResponse, decode_data_range_response
from .binary_evidence_5810 import BinaryLabel, event_label

MIN_PLAUSIBLE_UNIX = 1_700_000_000
MAX_PLAUSIBLE_UNIX = 4_102_444_800
MIN_RR_MS = 200
MAX_RR_MS = 3000
VALID_TYPE40_REVISIONS = (1, 2)

EVENT_NAMES: dict[int, str] = {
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
    26: "TRIM_ALL_DATA",
    27: "TRIM_ALL_DATA_ENDED",
    28: "FLASH_INIT_COMPLETE",
    29: "STRAP_CONDITION_REPORT",
    31: "BLE_BONDED",
    33: "BLE_REALTIME_HR_ON",
    34: "BLE_REALTIME_HR_OFF",
    56: "STRAP_DRIVEN_ALARM_SET",
    57: "STRAP_DRIVEN_ALARM_EXECUTED",
    58: "APP_DRIVEN_ALARM_EXECUTED",
    59: "STRAP_DRIVEN_ALARM_DISABLED",
    60: "HAPTICS_FIRED",
    61: "BOOT_DEVICE_INFO",
    62: "BOOT_COUNTER",
    63: "EXTENDED_BATTERY_INFORMATION",
    96: "HIGH_FREQ_SYNC_PROMPT",
    97: "HIGH_FREQ_SYNC_ENABLED",
    98: "HIGH_FREQ_SYNC_DISABLED",
    100: "HAPTICS_TERMINATED",
    109: "BATTERY_PACK_INFO",
    110: "CHARGER_STATUS_REPORT",
    111: "TEMPERATURE_LEVEL",
    112: "REBOOT_REASON",
    117: "CHARGER_STATUS_CHANGED",
    120: "WEAR_DETECT_STATE",
    123: "GENERIC_FIRMWARE_EVENT",
    124: "RAW_SESSION_STATE",
}


def _plausible_unix(ts: int) -> bool:
    return MIN_PLAUSIBLE_UNIX <= ts <= MAX_PLAUSIBLE_UNIX


def _cstr_ascii(data: bytes) -> str:
    out: list[str] = []
    for b in data:
        if b == 0:
            break
        if b < 0x20 or b >= 0x7F:
            return ""
        out.append(chr(b))
    return "".join(out)


def _mac_colon(data: bytes) -> str:
    return ":".join(f"{b:02x}" for b in data)


@dataclass(frozen=True)
class Type40Reading:
    revision: int
    strap_unix: int | None
    subsec_q15: int | None
    hr_bpm: int
    rr_ms: tuple[int, ...]
    wearing: bool | None
    location_raw: int | None
    rr_declared_count: int = 0
    rr_slots_raw: tuple[int, ...] = ()
    rr_with_boundaries: tuple[int, ...] = ()
    rr_padding_valid: bool = True
    rr_rejection_reason: str | None = None

    @property
    def has_valid_hr(self) -> bool:
        return 25 <= self.hr_bpm <= 230

    @property
    def has_discontinuity(self) -> bool:
        return any(v == 0 for v in self.rr_with_boundaries)


def decode_type40(inner: bytes) -> Type40Reading | None:
    """Decode Gen5 Type-40 (0x28) live HR/RR packet (rev 1 and rev 2 only).

    RR intervals are direct milliseconds: verified across 8,691 same-second
    WHOOP MG rev-2 Type-40/R18 overlaps (8,690/8,691 exact tuple matches,
    10,707/10,708 exact beat matches, MAE 0.006 ms vs 19.999 ms if scaled as
    1/1024 s ticks).
    """
    if len(inner) <= 8 or inner[0] != PacketType.REALTIME_DATA:
        return None
    revision = inner[1]
    if revision not in VALID_TYPE40_REVISIONS:
        return None
    strap_unix = struct.unpack_from("<I", inner, 2)[0] if len(inner) >= 6 else None
    subsec_q15 = struct.unpack_from("<H", inner, 6)[0] if len(inner) >= 8 else None
    hr_bpm = inner[8]
    count = inner[9] if len(inner) > 9 else 0
    if len(inner) > 18:
        wearing: bool | None = (
            True if inner[18] == 1 else (False if inner[18] == 0 else None)
        )
    else:
        wearing = None
    location_raw = inner[19] if len(inner) > 19 else None

    rr: list[int] = []
    raw_slots: list[int] = []
    with_boundaries: list[int] = []
    padding_valid = True
    rejection_reason: str | None = None

    if wearing is False:
        rejection_reason = "off_wrist"
    elif len(inner) > 18 and wearing is None:
        rejection_reason = "unknown_wearing"
    elif count > 4:
        padding_valid = False
        rejection_reason = "count_too_large"
    elif len(inner) < 10 + 2 * count:
        padding_valid = False
        rejection_reason = "truncated_rr"
    else:
        unused_end = min(len(inner), 18)
        if any(inner[pos] != 0 for pos in range(10 + 2 * count, unused_end)):
            padding_valid = False
            rejection_reason = "nonzero_unused_padding"
        elif count > 0:
            for i in range(count):
                ms = struct.unpack_from("<H", inner, 10 + 2 * i)[0]
                raw_slots.append(ms)
                if MIN_RR_MS <= ms <= MAX_RR_MS:
                    rr.append(ms)
                    with_boundaries.append(ms)
                else:
                    with_boundaries.append(0)
            if not rr:
                with_boundaries = []
                rejection_reason = "no_valid_rr"
    return Type40Reading(
        revision=revision,
        strap_unix=strap_unix,
        subsec_q15=subsec_q15,
        hr_bpm=hr_bpm,
        rr_ms=tuple(rr),
        wearing=wearing,
        location_raw=location_raw,
        rr_declared_count=count,
        rr_slots_raw=tuple(raw_slots),
        rr_with_boundaries=tuple(with_boundaries),
        rr_padding_valid=padding_valid,
        rr_rejection_reason=rejection_reason,
    )


@dataclass(frozen=True)
class Gen5HelloInfo:
    hello_revision: int
    battery_pct: float | None
    charging: bool
    ts_seconds: int
    ts_subseconds: int
    serial: str
    commit_hex: str
    cpu_hex: str
    hardware_family: int
    pcba_revision: int
    optical_discriminator: int
    fw_major: int
    fw_minor: int
    fw_build: int
    fw_unreleased: int
    sigproc_major: int
    sigproc_minor: int
    sigproc_patch: int
    hr_broadcast: bool
    wrist_on: bool | None
    error_byte: int
    lock_flags: int | None = None
    cert_counter_s: int | None = None

    @property
    def is_data_locked(self) -> bool | None:
        """Return lock state for rev 3 HELLO, or None if unavailable/uninitialized (bit 0x80)."""
        if self.hello_revision != 3 or self.lock_flags is None or (self.lock_flags & 0x80):
            return None
        return bool(self.lock_flags & 0x40)

    @property
    def firmware_version(self) -> str:
        return f"{self.fw_major}.{self.fw_minor}.{self.fw_build}.{self.fw_unreleased}"

    @property
    def sigproc_version(self) -> str:
        return f"{self.sigproc_major}.{self.sigproc_minor}.{self.sigproc_patch}"

    @property
    def is_maverick(self) -> bool:
        return self.hello_revision == 1 and self.optical_discriminator < 38

    @property
    def is_whoop5(self) -> bool:
        return 48 <= self.optical_discriminator < 86


def decode_gen5_hello_body(body: bytes) -> Gen5HelloInfo | None:
    """Decode the 104-byte fixed body following [0x24/0x26][seq][0x91][reqSeq][status=1]."""
    if len(body) < 104:
        return None
    batt_raw = struct.unpack_from("<I", body, 1)[0]
    batt_pct = round(batt_raw / 10.0, 1) if batt_raw <= 1000 else None
    rev = body[0]
    if rev not in (1, 3):
        return None
    if rev == 3 and len(body) < 111:
        return None
    err = struct.unpack_from("<b", body, 103)[0]
    lock_flags = body[103] if rev == 3 else None
    cert_counter_s = struct.unpack_from("<I", body, 107)[0] if rev == 3 else None
    wrist_byte = body[102]
    wrist_on: bool | None = True if wrist_byte == 1 else (False if wrist_byte == 0 else None)
    return Gen5HelloInfo(
        hello_revision=rev,
        battery_pct=batt_pct,
        charging=(body[5] & 0x01) != 0,
        ts_seconds=struct.unpack_from("<I", body, 6)[0],
        ts_subseconds=struct.unpack_from("<I", body, 10)[0],
        serial=_cstr_ascii(body[14:25]),
        commit_hex=body[25:49].hex(),
        cpu_hex=body[49:79].hex(),
        hardware_family=struct.unpack_from("<I", body, 79)[0],
        pcba_revision=struct.unpack_from("<I", body, 83)[0],
        optical_discriminator=struct.unpack_from("<I", body, 87)[0],
        fw_major=body[91],
        fw_minor=body[92],
        fw_build=body[93],
        fw_unreleased=struct.unpack_from("<I", body, 94)[0],
        sigproc_major=body[98],
        sigproc_minor=body[99],
        sigproc_patch=body[100],
        hr_broadcast=body[101] != 0,
        wrist_on=wrist_on,
        error_byte=err,
        lock_flags=lock_flags,
        cert_counter_s=cert_counter_s,
    )


@dataclass(frozen=True)
class EventInfo:
    event_id: int
    name: str
    unix: int | None
    subsec_q15: int | None
    body: bytes
    decoded: dict[str, Any] = field(default_factory=dict)
    envelope_complete: bool = True
    declared_body_len: int | None = None
    rejection_reason: str | None = None
    sequence_raw: int | None = None
    # Live decoding permits padding/compact forms; shadow ordering requires exact extent.
    has_exact_framed_envelope: bool = False

    @property
    def static_binary_label(self) -> BinaryLabel | None:
        return event_label(self.event_id)


def _strict_bool_flag(raw: int) -> bool | None:
    if raw == 0:
        return False
    if raw == 1:
        return True
    return None


def decode_event(inner: bytes) -> EventInfo | None:
    """Decode Gen5 EVENT (0x30) inner frame.

    Incomplete headers (< 12 bytes) or truncated declared bodies (`len(inner) <
    12 + blen`) keep raw diagnostic bytes and clear live decoded mutations so
    partial notifications can never synthesize battery, charger, or wrist state.
    """
    if len(inner) < 4 or inner[0] != PacketType.EVENT:
        return None
    eid = struct.unpack_from("<H", inner, 2)[0]
    name = EVENT_NAMES.get(eid, f"EVENT_{eid}")
    unix = struct.unpack_from("<I", inner, 4)[0] if len(inner) >= 8 else None
    subsec = struct.unpack_from("<H", inner, 8)[0] if len(inner) >= 10 else None
    if len(inner) == 4:
        blen = 0
        body = b""
    elif len(inner) < 12:
        raw_tail = bytes(inner[8:]) if len(inner) > 8 else b""
        return EventInfo(
            event_id=eid,
            name=name,
            unix=unix,
            subsec_q15=subsec,
            body=raw_tail,
            decoded={},
            envelope_complete=False,
            declared_body_len=None,
            rejection_reason="incomplete_event_envelope",
            sequence_raw=inner[1],
        )
    else:
        blen = struct.unpack_from("<H", inner, 10)[0]
        if len(inner) < 12 + blen:
            return EventInfo(
                event_id=eid,
                name=name,
                unix=unix,
                subsec_q15=subsec,
                body=bytes(inner[12:]),
                decoded={},
                envelope_complete=False,
                declared_body_len=blen,
                rejection_reason="truncated_declared_body",
                sequence_raw=inner[1],
            )
        body = bytes(inner[12 : 12 + blen])

    dec: dict[str, Any] = {}
    if eid in (7, 8):
        dec["charging"] = eid == 7
    elif eid in (9, 10):
        dec["on_wrist"] = eid == 9
    elif eid in (21, 22):
        dec["pack_connected"] = eid == 21
    elif eid == 14:
        dec["double_tap"] = True
    elif eid in (33, 34):
        dec["realtime_hr_stream"] = eid == 33
    elif eid == 3 and len(body) >= 5 and body[0] == 2:
        soc_raw = struct.unpack_from("<I", body, 1)[0]
        if soc_raw <= 1000:
            dec["battery_pct"] = round(soc_raw / 10.0, 1)
            if len(body) >= 9:
                mv = struct.unpack_from("<I", body, 5)[0]
                if 2500 <= mv <= 4500:
                    dec["battery_mv"] = mv
            if len(body) >= 10:
                chg = _strict_bool_flag(body[9])
                if chg is not None:
                    dec["charging"] = chg
    elif eid == 29 and len(body) >= 4:
        dec["condition_pages_behind"] = struct.unpack_from("<I", body, 0)[0]
        if len(body) >= 6:
            dec["condition_backlog"] = round(struct.unpack_from("<H", body, 4)[0] / 10.0, 1)
        if len(body) >= 8:
            soc_raw = struct.unpack_from("<H", body, 6)[0]
            if soc_raw <= 1000:
                dec["condition_soc_pct"] = round(soc_raw / 10.0, 1)
        if len(body) >= 9:
            dec["condition_flash"] = body[8]
        if len(body) >= 10:
            chg = _strict_bool_flag(body[9])
            if chg is not None:
                dec["condition_charging"] = chg
        if len(body) >= 11:
            dec["condition_wrist_state"] = body[10]
    elif eid == 61 and len(body) == 40 and body[0] == 2:
        # Bytes 1-10 (serial) and 11-18 (chip id) are device identity and intentionally not decoded.
        dec["fw_version"] = f"{body[26]}.{body[27]}.{body[28]}.{body[29]}"
        dec["sigproc_version"] = f"{body[33]}.{body[34]}.{body[35]}"
    elif eid == 62 and len(body) == 28 and body[0] == 2:
        dec["boot_count"] = struct.unpack_from("<I", body, 20)[0]
    elif eid == 63 and len(body) == 12 and body[0] == 3:
        # Retain unsigned raw words for backward compatibility while fixing signed fuel-gauge currents.
        dec["extended_battery_words"] = struct.unpack_from("<5H", body, 1)
        cur_raw, avg_cur_raw = struct.unpack_from("<2h", body, 1)
        temp_a_raw, temp_b_raw, rem_raw = struct.unpack_from("<3H", body, 5)
        dec["current_ma"] = round(cur_raw * 0.01, 2)
        dec["average_current_ma"] = round(avg_cur_raw * 0.01, 2)
        # Note: ambient vs battery-cell sensor labeling comes from owner-supplied spec; keep neutral keys.
        dec["temp_a_c"] = round(temp_a_raw * 0.1, 1)
        dec["temp_b_c"] = round(temp_b_raw * 0.1, 1)
        dec["remaining_mah"] = round(rem_raw * 0.1, 1)
    elif eid == 100 and len(body) >= 2:
        dec["haptics_revision"] = body[0]
        dec["haptics_termination_code"] = body[1]
    elif eid == 109 and len(body) >= 27 and body[0] == 1:
        dec["pack_revision"] = body[0]
        dec["pack_address"] = _mac_colon(body[1:7])
        pack_name = _cstr_ascii(body[7:23])
        if pack_name:
            dec["pack_name"] = pack_name
        dec["pack_battery_raw"] = struct.unpack_from("<H", body, 23)[0]
        dec["pack_colorway"] = body[25]
        dec["pack_hardware_family"] = body[26]
    elif eid == 110 and len(body) == 8 and body[0] == 1:
        chg = _strict_bool_flag(body[2])
        if chg is not None:
            dec["charging"] = chg
        dec["charger_status"] = body[3]
    elif eid == 112 and len(body) == 20 and body[0] == 1:
        dec["pre_reboot_reason"] = struct.unpack_from("<H", body, 12)[0]
    elif eid == 117 and len(body) == 4 and body[0] == 1:
        dec["charger_status"] = body[1]
        # 0 = off, 1..3 = verified active charger states; 255/unknown must stay unset.
        if body[1] in (0, 1, 2, 3):
            dec["charging"] = body[1] != 0
    elif eid == 120 and len(body) == 32 and body[0] == 1:
        state_names = {0: "boot", 1: "onWristUnconfirmed", 2: "onWrist", 3: "offWrist"}
        sec = struct.unpack_from("<H", body, 4)[0]
        skin_above = body[28] * 0.125
        dec["from_code"] = body[1]
        dec["to_code"] = body[2]
        dec["from_state"] = state_names.get(body[1], "unknown")
        dec["to_state"] = state_names.get(body[2], "unknown")
        dec["reason"] = body[3]
        dec["seconds_in_state"] = sec
        dec["seconds_capped"] = sec == 0xFFFF
        dec["opt_ir_near"] = body[6] * 0.125
        dec["opt_ir_ratio"] = body[7] * 0.25
        dec["opt_ambient"] = body[8] * 0.0625
        dec["sleep_flag"] = body[9]
        dec["record_count"] = body[10]
        dec["range_stability"] = struct.unpack_from("<f", body, 11)[0]
        dec["orient_changes_60"] = body[16]
        dec["accel_x"] = body[19] * 0.015625
        dec["accel_y"] = body[20] * 0.015625
        dec["hr_window_count"] = body[22]
        dec["hr_peak"] = body[23] * 0.5
        dec["hr_peak_deviation"] = body[24] * 0.5
        dec["harmonic_share"] = body[25] * 0.0078125
        dec["skin_temp_c"] = None if body[28] == 0 else round(10.0 + skin_above, 3)
        dec["hr_count"] = body[30]
    elif eid == 123 and len(body) >= 3:
        dec["fw_event_revision"] = body[0]
        dec["fw_event_id"] = struct.unpack_from("<H", body, 1)[0]
    # Event 124 (RAW_SESSION_STATE) 12-byte payload intentionally kept opaque.

    return EventInfo(
        event_id=eid,
        name=name,
        unix=unix,
        subsec_q15=subsec,
        body=body,
        decoded=dec,
        envelope_complete=True,
        declared_body_len=blen,
        rejection_reason=None,
        sequence_raw=inner[1],
        has_exact_framed_envelope=len(inner) == 12 + blen,
    )


@dataclass(frozen=True)
class MetadataMarker:
    sub: int
    name: str
    strap_unix: int | None = None
    strap_subsec_q15: int | None = None
    expected_packet_count: int | None = None
    token: bytes | None = None
    wrap_count: int | None = None


_META_NAMES = {
    1: "HISTORY_START",
    2: "HISTORY_END",
    3: "HISTORY_COMPLETE",
}


def decode_metadata(inner: bytes) -> MetadataMarker | None:
    """Decode Gen5 METADATA (0x31) sync markers."""
    if len(inner) < 3 or inner[0] != PacketType.METADATA:
        return None
    sub = inner[2]
    name = _META_NAMES.get(sub, f"META_{sub}")
    strap_unix: int | None = None
    strap_subsec: int | None = None
    expected: int | None = None
    token: bytes | None = None
    wrap: int | None = None
    if sub == 2 and len(inner) >= 13:
        raw_clock = struct.unpack_from("<I", inner, 3)[0]
        if _plausible_unix(raw_clock):
            strap_unix = raw_clock
            strap_subsec = struct.unpack_from("<H", inner, 7)[0]
        expected = struct.unpack_from("<I", inner, 9)[0]
    if sub == 2 and len(inner) >= 21:
        token = bytes(inner[13:21])
        wrap = struct.unpack_from("<I", inner, 17)[0]
    return MetadataMarker(
        sub=sub,
        name=name,
        strap_unix=strap_unix,
        strap_subsec_q15=strap_subsec,
        expected_packet_count=expected,
        token=token,
        wrap_count=wrap,
    )


@dataclass(frozen=True)
class PuffinPackEvent:
    sub_event_id: int
    unix: int | None
    subsec_q15: int | None
    battery_pct: float | None
    serial: str | None
    bt_address: str | None
    body: bytes
    envelope_complete: bool = True


def decode_puffin_event(inner: bytes) -> PuffinPackEvent | None:
    """Decode PacketType 0x36 (54) Puffin battery-pack telemetry event."""
    if len(inner) < 12 or inner[0] != PacketType.PUFFIN_EVENTS:
        return None
    sub_id = struct.unpack_from("<H", inner, 2)[0]
    unix = struct.unpack_from("<I", inner, 4)[0]
    subsec = struct.unpack_from("<H", inner, 8)[0]
    blen = struct.unpack_from("<H", inner, 10)[0]
    if len(inner) < 12 + blen:
        return PuffinPackEvent(
            sub_event_id=sub_id,
            unix=unix,
            subsec_q15=subsec,
            battery_pct=None,
            serial=None,
            bt_address=None,
            body=bytes(inner[12:]),
            envelope_complete=False,
        )
    body = bytes(inner[12 : 12 + blen])

    pct: float | None = None
    serial: str | None = None
    bt_addr: str | None = None
    if sub_id == 2 and len(body) >= 4:
        tenths = struct.unpack_from("<H", body, 1)[0]
        if tenths <= 1000:
            pct = round(tenths / 10.0, 1)
    elif sub_id == 20 and len(body) >= 32:
        s = _cstr_ascii(body[2:18])
        if s:
            serial = s
        bt_addr = _mac_colon(body[18:24])
        tenths = struct.unpack_from("<H", body, 30)[0]
        if tenths <= 1000:
            pct = round(tenths / 10.0, 1)

    return PuffinPackEvent(
        sub_event_id=sub_id,
        unix=unix,
        subsec_q15=subsec,
        battery_pct=pct,
        serial=serial,
        bt_address=bt_addr,
        body=body,
        envelope_complete=True,
    )


@dataclass(frozen=True)
class CommandResponseInfo:
    response_type: int
    response_seq: int
    opcode: int
    req_seq: int | None
    status: int | None
    body: bytes
    hello: Gen5HelloInfo | None = None
    data_range: DataRangeResponse | None = None
    decoded: dict[str, Any] = field(default_factory=dict)


def decode_command_response(inner: bytes) -> CommandResponseInfo | None:
    """Decode Gen5 COMMAND_RESPONSE (0x24 / 0x26)."""
    if len(inner) < 3 or inner[0] not in (PacketType.COMMAND_RESPONSE, 0x26):
        return None
    op = inner[2]
    req_seq = inner[3] if len(inner) >= 4 else None
    status = inner[4] if len(inner) >= 5 else None
    body = bytes(inner[5:]) if len(inner) > 5 else b""
    ok = status == CommandResult.SUCCESS

    hello: Gen5HelloInfo | None = None
    data_range: DataRangeResponse | None = None
    dec: dict[str, Any] = {}

    if op == Command.HELLO_GEN5 and ok:
        hello = decode_gen5_hello_body(body)
    elif op == Command.GET_DATA_RANGE and ok and body:
        data_range = decode_data_range_response(body)
        if data_range is not None:
            dec["revision_supported"] = data_range.is_valid_revision
            dec["is_all_zero_failure"] = data_range.is_all_zero_failure
        if len(body) >= 33 and body[0] == 1:
            dec["total_pages"] = struct.unpack_from("<I", body, 21)[0]
            dec["used_records"] = struct.unpack_from("<I", body, 25)[0]
            dec["free_records"] = struct.unpack_from("<I", body, 29)[0]
    elif op == Command.GET_BATTERY_LEVEL and ok and len(body) >= 1:
        if body[0] <= 100:
            dec["battery_pct"] = float(body[0])
    elif op in (Command.GET_CLOCK, Command.GET_CLOCK_GEN5) and ok and len(body) >= 4:
        at = 1 if op == Command.GET_CLOCK_GEN5 else 0
        if (op != Command.GET_CLOCK_GEN5 or body[0] == 1) and len(body) >= at + 4:
            clk = struct.unpack_from("<I", body, at)[0]
            if _plausible_unix(clk):
                dec["clock_epoch"] = clk
    elif op == Command.GET_BODY_LOCATION_AND_STATUS and ok and len(body) >= 4:
        dec["revision"] = body[0]
        dec["revision_supported"] = body[0] == 1
        dec["location_raw"] = body[3]
        dec["on_body"] = (body[3] == 1) if (body[0] == 1 and body[3] in (0, 1)) else None
    elif op == Command.GET_BATTERY_PACK_INFO and ok and len(body) >= 28:
        dec["revision"] = body[0]
        dec["revision_supported"] = body[0] == 1
        if body[0] == 1:
            dec["attached"] = True if body[1] == 1 else (False if body[1] == 0 else None)
            dec["bt_address"] = _mac_colon(body[2:8])
            dec["pack_name"] = _cstr_ascii(body[8:24])
            # External spec (whoop-rs@5cd06bc2 responses.rs:219-245); pending live 0x97 capture.
            dec["charge_raw"] = struct.unpack_from("<H", body, 24)[0]
            dec["pack_type_raw"] = body[26]
            dec["status_raw"] = body[27]
            dec["status_known"] = body[27] in (0, 1)

    return CommandResponseInfo(
        response_type=inner[0],
        response_seq=inner[1],
        opcode=op,
        req_seq=req_seq,
        status=status,
        body=body,
        hello=hello,
        data_range=data_range,
        decoded=dec,
    )

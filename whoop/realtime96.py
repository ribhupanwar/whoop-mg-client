"""WHOOP 4 unframed 96-byte realtime sensor packet parser.

Clean-room Python parity port of OpenStrap/protocol `lib/src/realtime96.dart`
(AGPL-3.0). Exposes raw bytes and stream CRC-32 (`0xF43F44AC` xor-out) only;
never publishes uncalibrated clinical SpO2 or temperature estimates.
"""

from __future__ import annotations

from dataclasses import dataclass
import struct

REALTIME96_PACKET_SIZE = 96
REALTIME96_XOR_OUT = 0xF43F44AC


def _make_crc32_table() -> tuple[int, ...]:
    table = []
    for n in range(256):
        c = n
        for _ in range(8):
            c = (0xEDB88320 ^ (c >> 1)) if (c & 1) else (c >> 1)
        table.append(c)
    return tuple(table)


_CRC32_TABLE = _make_crc32_table()


def crc32_whoop_stream(data: bytes) -> int:
    """Reflected CRC-32 (poly 0x04C11DB7, init 0xFFFFFFFF, xorout 0xF43F44AC)."""
    crc = 0xFFFFFFFF
    for b in data:
        crc = _CRC32_TABLE[(crc ^ b) & 0xFF] ^ (crc >> 8)
    return (crc ^ REALTIME96_XOR_OUT) & 0xFFFFFFFF


@dataclass(frozen=True)
class Realtime96Packet:
    sequence: int
    hr_times_100: int
    rr_ms_raw: int
    spo2_raw: int
    skin_temp_raw: int
    crc_valid: bool


def parse_realtime96(data: bytes) -> Realtime96Packet | None:
    """Decode an exact 96-byte unframed WHOOP 4 realtime packet."""
    if len(data) != REALTIME96_PACKET_SIZE:
        return None
    sequence = data[0]
    hr_times_100, rr_ms_raw = struct.unpack_from("<HH", data, 1)
    spo2_raw = data[5]
    skin_temp_raw = data[6]
    crc_stored = struct.unpack_from("<I", data, 92)[0]
    crc_valid = crc32_whoop_stream(data[:92]) == crc_stored
    return Realtime96Packet(
        sequence=sequence,
        hr_times_100=hr_times_100,
        rr_ms_raw=rr_ms_raw,
        spo2_raw=spo2_raw,
        skin_temp_raw=skin_temp_raw,
        crc_valid=crc_valid,
    )

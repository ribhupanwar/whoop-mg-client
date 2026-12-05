"""Python decoder for WHOOP 5.0 Type 51/52 count-dependent IMU streaming frames.

WARNING: This decoder is EXPERIMENTAL and has NOT been verified against hardware
captures. It is based on the Swift Gen5Type51IMUDecoder implementation and
OpenStrap protocol analysis, but lacks real-world validation.

Key distinctions from other Gen5 IMU formats:
- V21 (Gen5IMUBuffer): Fixed 1232-byte format, inner[0] = 0x2B (live) or 0x2F (historical)
- 0x33 IMU stream: Variable small frames (84+ bytes), only 10 samples from offset 24
- Type 51/52: Variable length, inner[0] = 0x2B or 0x2F, revision 51/52

This decoder handles the Type 51/52 format which uses inner packet type 0x2B/0x2F
with revision 51/52, different from the standard V21 decoder.

Hardware validation required before production use.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass

PacketTypeRealtimeRaw = 0x2B
PacketTypeHistorical = 0x2F
REALTIME_IMU_STREAM = 0x33
HISTORICAL_IMU_STREAM = 0x34

REVISION_51 = 51
REVISION_52 = 52

MAX_SAMPLES = 100
MIN_INNER_LEN = 13

ACCEL_COUNT_OFFSET = 16
GYRO_COUNT_OFFSET = 622
ACCEL_X_OFFSET = 20
ACCEL_Y_OFFSET = 220
ACCEL_Z_OFFSET = 420
GYRO_X_OFFSET = 632
GYRO_Y_OFFSET = 832
GYRO_Z_OFFSET = 1032
AXES_PER_BLOCK = 3
BYTES_PER_SAMPLE = 2
BYTES_PER_AXIS = 200

ACCEL_G_PER_LSB = 1.0 / 4096.0
GYRO_DPS_PER_LSB = 2000.0 / 32768.0


@dataclass(frozen=True)
class IMUSample:
    """A single paired IMU sample at 100 Hz."""

    unix: int
    subsec_q15: int
    index: int
    accel_g: tuple[float, float, float]
    gyro_dps: tuple[float, float, float]

    @property
    def timestamp(self) -> float:
        return self.unix + self.subsec_q15 / 32768.0


@dataclass(frozen=True)
class Type5152Sample:
    """Decoded Type 51/52 IMU frame."""

    header_type: int
    revision: int
    unix: int
    subsec_q15: int
    record_index: int
    flags: int
    accel_count: int
    gyro_count: int
    samples: tuple[IMUSample, ...]
    raw_inner: bytes


class DecodeError(Exception):
    """Error raised when decoding fails."""

    def __init__(self, message: str):
        self.message = message
        super().__init__(message)


def _parse_u16(data: bytes, offset: int) -> int:
    if offset + 2 > len(data):
        raise DecodeError(f"truncated payload at offset {offset}")
    return struct.unpack_from("<H", data, offset)[0]


def _parse_i16(data: bytes, offset: int) -> int:
    if offset + 2 > len(data):
        raise DecodeError(f"truncated payload at offset {offset}")
    return struct.unpack_from("<h", data, offset)[0]


def decode_type51_52(frame: bytes) -> Type5152Sample | None:
    """Decode a Type 51 or 52 IMU frame.

    Parameters:
        frame: Complete CRC-validated transport frame including 8-byte header

    Returns:
        Decoded IMU samples, or None if frame is not valid Type 51/52
    """
    if not frame or len(frame) < 25:
        return None

    if frame[0] != 0xAA or frame[1] != 0x01:
        return None

    declared = _parse_u16(frame, 2)
    expected_length = 8 + declared
    if expected_length != len(frame):
        return None

    inner = frame[8 : len(frame) - 4]
    if len(inner) < MIN_INNER_LEN:
        return None

    if inner[0] not in (PacketTypeRealtimeRaw, PacketTypeHistorical):
        return None

    revision = inner[1]
    if revision not in (REVISION_51, REVISION_52):
        return None

    header_type = inner[0]
    flags = inner[2]
    record_index = struct.unpack_from("<I", inner, 3)[0]
    unix = struct.unpack_from("<I", inner, 7)[0]
    subsec_q15 = _parse_u16(inner, 11)

    accel_count = _parse_u16(inner, ACCEL_COUNT_OFFSET)
    gyro_count = _parse_u16(inner, GYRO_COUNT_OFFSET)

    if not (1 <= accel_count <= MAX_SAMPLES):
        return None
    if not (1 <= gyro_count <= MAX_SAMPLES):
        return None

    min_inner_len = MIN_INNER_LEN + 6 * max(accel_count, gyro_count)
    if len(inner) < min_inner_len:
        return None

    paired_count = min(accel_count, gyro_count)
    samples = []

    for index in range(paired_count):
        ax = _parse_i16(inner, ACCEL_X_OFFSET + 2 * index) * ACCEL_G_PER_LSB
        ay = _parse_i16(inner, ACCEL_Y_OFFSET + 2 * index) * ACCEL_G_PER_LSB
        az = _parse_i16(inner, ACCEL_Z_OFFSET + 2 * index) * ACCEL_G_PER_LSB
        gx = _parse_i16(inner, GYRO_X_OFFSET + 2 * index) * GYRO_DPS_PER_LSB
        gy = _parse_i16(inner, GYRO_Y_OFFSET + 2 * index) * GYRO_DPS_PER_LSB
        gz = _parse_i16(inner, GYRO_Z_OFFSET + 2 * index) * GYRO_DPS_PER_LSB

        sample = IMUSample(
            unix=unix,
            subsec_q15=subsec_q15,
            index=index,
            accel_g=(round(ax, 4), round(ay, 4), round(az, 4)),
            gyro_dps=(round(gx, 2), round(gy, 2), round(gz, 2)),
        )
        samples.append(sample)

    return Type5152Sample(
        header_type=header_type,
        revision=revision,
        unix=unix,
        subsec_q15=subsec_q15,
        record_index=record_index,
        flags=flags,
        accel_count=accel_count,
        gyro_count=gyro_count,
        samples=tuple(samples),
        raw_inner=bytes(inner),
    )


def decode_type51_frame(frame: bytes) -> Type5152Sample | None:
    """Decode a Type 51 live IMU frame (packet type 0x33, inner type 0x2B)."""
    result = decode_type51_52(frame)
    if result is None:
        return None
    if result.header_type != PacketTypeRealtimeRaw:
        return None
    if result.revision != REVISION_51:
        return None
    return result


def decode_type52_frame(frame: bytes) -> Type5152Sample | None:
    """Decode a Type 52 historical IMU frame (packet type 0x34, inner type 0x2F)."""
    result = decode_type51_52(frame)
    if result is None:
        return None
    if result.header_type != PacketTypeHistorical:
        return None
    if result.revision != REVISION_52:
        return None
    return result
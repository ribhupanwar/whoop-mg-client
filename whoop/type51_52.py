"""Experimental decoder for **revision-tagged** Gen5 IMU candidates.

This parser accepts only the research 0x2B/0x2F layout with byte-1
revision 51 or 52. Its offsets, 100 Hz timing, and physical scales are
unverified for those revisions. It is not the decoder for dedicated
packet types 0x33 (51) and 0x34 (52); for those use
`whoop.raw_pipeline_diagnostics.decode_dedicated_imu_frame`, which
preserves unsigned words without guessing units or timing.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass

from .framing import GEN5_PROFILE, parse_frame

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
    """Decoded experimental revision-51/52 IMU candidate."""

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


def decode_experimental_revision_51_52_frame(frame: bytes) -> Type5152Sample | None:
    """Return a research candidate or None for an invalid or unrelated frame."""
    inner = parse_frame(frame, GEN5_PROFILE)
    if inner is None or len(inner) < GYRO_COUNT_OFFSET + BYTES_PER_SAMPLE:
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

    # The signed axes occupy separate fixed-offset spans. Validate every
    # declared sample before pairing, not just the common prefix we emit.
    required_end = max(
        ACCEL_Z_OFFSET + BYTES_PER_SAMPLE * accel_count,
        GYRO_Z_OFFSET + BYTES_PER_SAMPLE * gyro_count,
    )
    if len(inner) < required_end:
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


def decode_type51_52(frame: bytes) -> Type5152Sample | None:
    """Compatibility name for the experimental revision decoder (not 0x33/0x34)."""
    return decode_experimental_revision_51_52_frame(frame)


def decode_type51_frame(frame: bytes) -> Type5152Sample | None:
    """Compatibility helper for experimental 0x2B revision 51 only."""
    result = decode_type51_52(frame)
    if result is None:
        return None
    if result.header_type != PacketTypeRealtimeRaw:
        return None
    if result.revision != REVISION_51:
        return None
    return result


def decode_type52_frame(frame: bytes) -> Type5152Sample | None:
    """Compatibility helper for experimental 0x2F revision 52 only."""
    result = decode_type51_52(frame)
    if result is None:
        return None
    if result.header_type != PacketTypeHistorical:
        return None
    if result.revision != REVISION_52:
        return None
    return result

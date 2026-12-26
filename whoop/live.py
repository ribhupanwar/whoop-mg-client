"""Live (foreground) WHOOP 5.0 / MG packet decoders.

This module decodes the *live* inner packet types that arrive while the band is
connected and streaming, as opposed to the archived ``0x2F`` historical records
decoded in :mod:`whoop.records`. It is a clean-room implementation written from
publicly documented wire offsets (packet type, byte offsets, integer widths and
physical scales). No third-party source was copied.

Inner packet layout (envelope already stripped by :class:`whoop.framing.FrameReassembler`):

    inner[0]  packet type
    inner[1]  record type / revision (meaning depends on packet type)

Covered packet types
--------------------
* ``0x28`` REALTIME_DATA   — compact live HR + up to four R-R intervals.
* ``0x2B`` REALTIME_RAW_DATA — record-typed live frames:
    - record ``0x0A`` (R10): 100 Hz accel + gyro arrays, live HR, motion.
    - record ``0x0B`` (R11): two raw int32 channels, signal meaning UNCONFIRMED.
* ``0x33`` REALTIME_IMU_STREAM  — ten accel samples (X/Y/Z) per frame.
* ``0x34`` HISTORICAL_IMU_STREAM — same ten-sample accel layout as ``0x33``.

Everything here is research/diagnostic only. Nothing in this module promotes a
value into HRV, RHR, RR filtering, Recovery, Sleep, Stress or the historical
step algorithms; those protected paths are untouched. Unknown fields are
returned as ``None`` / raw, never fabricated.

R-R interval plausibility window (200..2500 ms) and the per-form slot ceilings
(4 for ``0x28``) are protocol facts. A declared count larger than the form's
slot count means the offset is wrong, so the record contributes no beats.
"""

from __future__ import annotations

import math
import struct
from dataclasses import dataclass, field

PACKET_REALTIME_DATA = 0x28
PACKET_REALTIME_RAW = 0x2B
PACKET_HISTORICAL = 0x2F
PACKET_REALTIME_IMU_STREAM = 0x33
PACKET_HISTORICAL_IMU_STREAM = 0x34

REC_R10 = 0x0A
REC_R11 = 0x0B

MIN_RR_MS = 200
MAX_RR_MS = 2500
MAX_RR_0X28 = 4
VALID_TYPE40_REVISIONS = (1, 2)

ACCEL_SCALE_G = 1.0 / 4096.0
GYRO_SCALE_DPS = 2000.0 / 32768.0

R10_MIN_LENGTH = 685
R10_ACCEL_X = 85
R10_ACCEL_Y = 285
R10_ACCEL_Z = 485
R10_GYRO_X = 688
R10_GYRO_Y = 888
R10_GYRO_Z = 1088
R10_TS = 7
R10_HR = 17
R10_RR_COUNT = 18
R10_RR_START = 19
R10_SAMPLES = 100

R11_MIN_LENGTH = 436
R11_TS = 7
R11_CHANNEL_A = 36
R11_CHANNEL_B = 236
R11_SAMPLES = 50

IMU_STREAM_TS = 4
IMU_STREAM_INDEX = 14
IMU_STREAM_ACCEL = 24
IMU_STREAM_SAMPLES = 10


@dataclass(frozen=True)
class RealtimeRr:
    """R-R intervals decoded from a live frame."""

    unix: int
    rr_ms: tuple[int, ...]
    rr_slots_raw: tuple[int, ...] = ()
    rr_with_boundaries: tuple[int, ...] = ()
    declared_count: int = 0
    revision: int | None = None

    @property
    def has_discontinuity(self) -> bool:
        return any(v == 0 for v in self.rr_with_boundaries)


@dataclass(frozen=True)
class Type40Sample:
    """Live compact HR sample (``0x28`` REALTIME_DATA)."""

    unix: int
    heart_rate: int  # 0 means off-wrist / no reading, not bradycardia
    rr_ms: tuple[int, ...]
    wearing: bool | None
    revision: int = 0
    subsec_q15: int | None = None
    location_raw: int | None = None
    rr_declared_count: int = 0
    rr_slots_raw: tuple[int, ...] = ()
    rr_with_boundaries: tuple[int, ...] = ()
    rr_padding_valid: bool = True
    rr_rejection_reason: str | None = None

    @property
    def packet_type(self) -> int:
        return PACKET_REALTIME_DATA

    @property
    def has_discontinuity(self) -> bool:
        return any(v == 0 for v in self.rr_with_boundaries)


@dataclass(frozen=True)
class ImuStreamSample:
    """Ten-sample accelerometer frame from a ``0x33``/``0x34`` IMU stream."""

    unix: int
    index: int
    accel_x_lsb: tuple[int, ...]
    accel_y_lsb: tuple[int, ...]
    accel_z_lsb: tuple[int, ...]
    magnitude_g: tuple[float, ...]
    packet_type: int

    @property
    def sample_count(self) -> int:
        return len(self.magnitude_g)


@dataclass(frozen=True)
class R10Sample:
    """Live R10 IMU + HR frame (``0x2B`` record ``0x0A``)."""

    unix: int
    heart_rate: int
    accel_g: tuple[tuple[float, float, float], ...]
    gyro_dps: tuple[tuple[float, float, float], ...]
    activity: float | None  # stddev of |accel(g)| over the window; None = no IMU
    steps: int | None       # None = no IMU window; 0 = read, no gait found

    @property
    def packet_type(self) -> int:
        return PACKET_REALTIME_RAW

    @property
    def record_type(self) -> int:
        return REC_R10

    @property
    def sample_count(self) -> int:
        return len(self.accel_g)


@dataclass(frozen=True)
class R11Sample:
    """Live R11 raw two-channel frame (``0x2B`` record ``0x0B``).

    The signal meaning is UNCONFIRMED. ``channel_a`` / ``channel_b`` are raw
    int32 samples and MUST NOT be interpreted as accel, gyro or PPG.
    """

    unix: int
    channel_a: tuple[int, ...]
    channel_b: tuple[int, ...]

    @property
    def packet_type(self) -> int:
        return PACKET_REALTIME_RAW

    @property
    def record_type(self) -> int:
        return REC_R11


@dataclass(frozen=True)
class LiveDecode:
    """Tagged result of :func:`decode_live`."""

    kind: str  # "type40" | "r10" | "r11" | "imu_stream" | "realtime_rr"
    packet_type: int
    value: object


def _u16(inner: bytes, offset: int) -> int | None:
    if offset + 2 > len(inner):
        return None
    return struct.unpack_from("<H", inner, offset)[0]


def _u32(inner: bytes, offset: int) -> int | None:
    if offset + 4 > len(inner):
        return None
    return struct.unpack_from("<I", inner, offset)[0]


def _i16(inner: bytes, offset: int) -> int | None:
    if offset + 2 > len(inner):
        return None
    return struct.unpack_from("<h", inner, offset)[0]


def _is_r10_frame(packet_type: int, length: int) -> bool:
    """A live ``0x2B`` frame is R10 at any length; ``0x2F`` needs the floor.

    On every other packet type ``inner[1]`` is a sequence byte, not a record
    type, so a short frame whose sequence happened to be 10 must not decode as
    R10.
    """
    return packet_type == PACKET_REALTIME_RAW or (
        packet_type == PACKET_HISTORICAL and length >= R10_MIN_LENGTH
    )


def _decode_type40_rr_block(
    inner: bytes,
    *,
    wearing: bool | None,
) -> tuple[tuple[int, ...], tuple[int, ...], tuple[int, ...], int, bool, str | None]:
    """Validate and decode the 0x28 RR block without returning partial truncations."""
    if len(inner) <= 9:
        return (), (), (), 0, True, "no_rr_count"
    declared = inner[9]
    if wearing is False:
        return (), (), (), declared, True, "off_wrist"
    if len(inner) > 18 and wearing is None:
        return (), (), (), declared, True, "unknown_wearing"
    if declared > MAX_RR_0X28:
        return (), (), (), declared, False, "count_too_large"
    first = 10
    needed = first + 2 * declared
    if len(inner) < needed:
        return (), (), (), declared, False, "truncated_rr"
    unused_end = min(len(inner), first + 2 * MAX_RR_0X28)
    if any(inner[pos] != 0 for pos in range(needed, unused_end)):
        return (), (), (), declared, False, "nonzero_unused_padding"
    if declared == 0:
        return (), (), (), 0, True, None

    raw_slots: list[int] = []
    valid_beats: list[int] = []
    with_boundaries: list[int] = []
    for i in range(declared):
        ms = _u16(inner, first + 2 * i)
        assert ms is not None
        raw_slots.append(ms)
        if MIN_RR_MS <= ms <= MAX_RR_MS:
            valid_beats.append(ms)
            with_boundaries.append(ms)
        else:
            with_boundaries.append(0)
    if not valid_beats:
        return (), tuple(raw_slots), (), declared, True, "no_valid_rr"
    return (
        tuple(valid_beats),
        tuple(raw_slots),
        tuple(with_boundaries),
        declared,
        True,
        None,
    )


def realtime_rr(inner: bytes) -> RealtimeRr | None:
    """Decode R-R intervals from a live ``0x28`` compact frame or an R10 frame."""
    if len(inner) < 12:
        return None
    packet_type, rec = inner[0], inner[1]
    if packet_type == PACKET_REALTIME_DATA:
        if rec not in VALID_TYPE40_REVISIONS:
            return None
        unix = _u32(inner, 2)
        if not unix or unix <= 0:
            return None
        wearing: bool | None = None
        if len(inner) > 18:
            if inner[18] == 1:
                wearing = True
            elif inner[18] == 0:
                wearing = False
            else:
                return None
        beats, raw_slots, with_boundaries, declared, padding_ok, _ = _decode_type40_rr_block(
            inner, wearing=wearing
        )
        if not padding_ok or not beats or declared == 0:
            return None
        return RealtimeRr(
            unix,
            beats,
            rr_slots_raw=raw_slots,
            rr_with_boundaries=with_boundaries,
            declared_count=declared,
            revision=rec,
        )
    if rec == REC_R10 and _is_r10_frame(packet_type, len(inner)):
        ts_off, cnt_off, max_rr = R10_TS, R10_RR_COUNT, 8
    else:
        return None
    if cnt_off + 1 >= len(inner):
        return None
    unix = _u32(inner, ts_off)
    if not unix or unix <= 0:
        return None
    declared = inner[cnt_off]
    if declared == 0 or declared > max_rr:
        return None
    first = cnt_off + 1
    if len(inner) < first + 2 * declared:
        return None
    beats: list[int] = []
    raw_slots_r10: list[int] = []
    with_boundaries_r10: list[int] = []
    for i in range(declared):
        value = _i16(inner, first + 2 * i)
        if value is None:
            return None
        raw_slots_r10.append(value)
        if MIN_RR_MS <= value <= MAX_RR_MS:
            beats.append(value)
            with_boundaries_r10.append(value)
        else:
            with_boundaries_r10.append(0)
    return (
        RealtimeRr(
            unix,
            tuple(beats),
            rr_slots_raw=tuple(raw_slots_r10),
            rr_with_boundaries=tuple(with_boundaries_r10),
            declared_count=declared,
            revision=rec,
        )
        if beats
        else None
    )


def decode_type40(inner: bytes) -> Type40Sample | None:
    """Decode a ``0x28`` compact live HR frame (revisions 1 and 2 only)."""
    if len(inner) < 9 or inner[0] != PACKET_REALTIME_DATA:
        return None
    revision = inner[1]
    if revision not in VALID_TYPE40_REVISIONS:
        return None
    unix = _u32(inner, 2)
    if not unix:
        return None
    subsec_q15 = _u16(inner, 6)
    hr = inner[8]
    wearing: bool | None
    if len(inner) > 18:
        wearing = True if inner[18] == 1 else (False if inner[18] == 0 else None)
    else:
        wearing = None
    location_raw = inner[19] if len(inner) > 19 else None
    beats, raw_slots, with_boundaries, declared, padding_ok, reason = _decode_type40_rr_block(
        inner, wearing=wearing
    )
    return Type40Sample(
        unix=unix,
        heart_rate=hr,
        rr_ms=beats,
        wearing=wearing,
        revision=revision,
        subsec_q15=subsec_q15,
        location_raw=location_raw,
        rr_declared_count=declared,
        rr_slots_raw=raw_slots,
        rr_with_boundaries=with_boundaries,
        rr_padding_valid=padding_ok,
        rr_rejection_reason=reason,
    )


def decode_imu_stream(inner: bytes) -> ImuStreamSample | None:
    """Decode a ``0x33``/``0x34`` ten-sample accelerometer stream frame."""
    if not inner or inner[0] not in (PACKET_REALTIME_IMU_STREAM, PACKET_HISTORICAL_IMU_STREAM):
        return None
    if len(inner) < IMU_STREAM_ACCEL + 2 * 3 * IMU_STREAM_SAMPLES:
        return None
    unix = _u32(inner, IMU_STREAM_TS)
    if not unix:
        return None
    index = _u16(inner, IMU_STREAM_INDEX) or 0
    xs: list[int] = []
    ys: list[int] = []
    zs: list[int] = []
    mags: list[float] = []
    for i in range(IMU_STREAM_SAMPLES):
        x = _i16(inner, IMU_STREAM_ACCEL + 2 * i)
        y = _i16(inner, IMU_STREAM_ACCEL + 2 * (IMU_STREAM_SAMPLES + i))
        z = _i16(inner, IMU_STREAM_ACCEL + 2 * (2 * IMU_STREAM_SAMPLES + i))
        if x is None or y is None or z is None:
            return None
        xs.append(x)
        ys.append(y)
        zs.append(z)
        mags.append(math.sqrt(x * x + y * y + z * z) * ACCEL_SCALE_G)
    return ImuStreamSample(
        unix=unix,
        index=index,
        accel_x_lsb=tuple(xs),
        accel_y_lsb=tuple(ys),
        accel_z_lsb=tuple(zs),
        magnitude_g=tuple(mags),
        packet_type=inner[0],
    )


def _r10_activity(accel: list[tuple[float, float, float]]) -> float | None:
    """Stddev of per-sample |accel(g)| over the R10 window (research motion proxy)."""
    if not accel:
        return None
    mags = [math.sqrt(x * x + y * y + z * z) for x, y, z in accel]
    n = len(mags)
    mean = sum(mags) / n
    variance = sum((v - mean) ** 2 for v in mags) / n
    return round(math.sqrt(variance), 3)


def decode_r10(inner: bytes) -> R10Sample | None:
    """Decode a live R10 frame (``0x2B`` record ``0x0A``): HR + accel + gyro."""
    if len(inner) < R10_MIN_LENGTH or inner[0] not in (PACKET_REALTIME_RAW, PACKET_HISTORICAL):
        return None
    if inner[1] != REC_R10 or not _is_r10_frame(inner[0], len(inner)):
        return None
    unix = _u32(inner, R10_TS)
    if not unix:
        return None
    hr = inner[R10_HR]

    def axis(offset: int, scale: float) -> tuple[float, ...]:
        out: list[float] = []
        for i in range(R10_SAMPLES):
            raw = _i16(inner, offset + 2 * i)
            if raw is None:
                break
            out.append(round(raw * scale, 4))
        return tuple(out)

    ax = axis(R10_ACCEL_X, ACCEL_SCALE_G)
    ay = axis(R10_ACCEL_Y, ACCEL_SCALE_G)
    az = axis(R10_ACCEL_Z, ACCEL_SCALE_G)
    gx = axis(R10_GYRO_X, GYRO_SCALE_DPS)
    gy = axis(R10_GYRO_Y, GYRO_SCALE_DPS)
    gz = axis(R10_GYRO_Z, GYRO_SCALE_DPS)
    count = min(len(ax), len(ay), len(az), len(gx), len(gy), len(gz))
    if count == 0:
        return R10Sample(unix, hr, (), (), None, None)
    accel = tuple(
        (ax[i], ay[i], az[i]) for i in range(count)
    )
    gyro = tuple(
        (gx[i], gy[i], gz[i]) for i in range(count)
    )
    return R10Sample(
        unix=unix,
        heart_rate=hr,
        accel_g=accel,
        gyro_dps=gyro,
        activity=_r10_activity(list(accel)),
        steps=None,
    )


def decode_r11(inner: bytes) -> R11Sample | None:
    """Decode a live R11 raw two-channel frame (``0x2B`` record ``0x0B``).

    Signal meaning is UNCONFIRMED; channels are returned as raw int32 only.
    """
    if len(inner) < R11_MIN_LENGTH or inner[0] != PACKET_REALTIME_RAW or inner[1] != REC_R11:
        return None
    unix = _u32(inner, R11_TS)
    if not unix:
        return None

    def channel(offset: int) -> tuple[int, ...]:
        out: list[int] = []
        for i in range(R11_SAMPLES):
            if offset + 4 * i + 4 > len(inner):
                break
            out.append(struct.unpack_from("<i", inner, offset + 4 * i)[0])
        return tuple(out)

    a = channel(R11_CHANNEL_A)
    b = channel(R11_CHANNEL_B)
    if not a and not b:
        return None
    return R11Sample(unix=unix, channel_a=a, channel_b=b)


def decode_live(inner: bytes) -> LiveDecode | None:
    """Top-level live dispatch. Returns the first matching verified layout."""
    if not inner:
        return None
    packet_type = inner[0]
    if packet_type == PACKET_REALTIME_DATA:
        sample = decode_type40(inner)
        return LiveDecode("type40", packet_type, sample) if sample else None
    if packet_type in (PACKET_REALTIME_IMU_STREAM, PACKET_HISTORICAL_IMU_STREAM):
        sample = decode_imu_stream(inner)
        return LiveDecode("imu_stream", packet_type, sample) if sample else None
    if packet_type == PACKET_REALTIME_RAW:
        if len(inner) > 1 and inner[1] == REC_R10:
            sample = decode_r10(inner)
            return LiveDecode("r10", packet_type, sample) if sample else None
        if len(inner) > 1 and inner[1] == REC_R11:
            sample = decode_r11(inner)
            return LiveDecode("r11", packet_type, sample) if sample else None
    return None
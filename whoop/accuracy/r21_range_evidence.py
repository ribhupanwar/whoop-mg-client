"""Diagnostic reference conversion for R21; not a live decoder or calibration."""
from __future__ import annotations

from dataclasses import dataclass
import struct

from whoop.records import V21RawMetadata, diagnose_v21_rejection

# Wire lookup indices cross-checked against Android 5.483.0 and not
# the sensor's register encodings. See ANDROID_54830_R21_IMU_RANGE_AND_PREPROCESSING.
_ACCEL_REF_SCALE = {1: 2, 2: 4, 3: 8, 4: 16}
_GYRO_REF_SCALE = {1: 125, 2: 250, 3: 500, 4: 1000, 5: 2000}
Vector = tuple[int, int, int]
ReferenceVector = tuple[float, float, float]


@dataclass(frozen=True)
class R21ChannelReference:
    raw_vectors: tuple[Vector, ...]
    reference_values: tuple[ReferenceVector, ...] | None
    range_code: int
    reference_full_scale: int | None
    rate_code: int
    flags: int
    rail_vectors: int | None
    issues: tuple[str, ...]
    # A matching range code is not a claim of physical hardware calibration.
    nominal_range_code: bool


@dataclass(frozen=True)
class R21RangeEvidence:
    accel: R21ChannelReference
    gyro: R21ChannelReference


def _channel(
    inner: bytes, *, count: int, offsets: tuple[int, int, int], range_code: int,
    rate: int, flags: int, table: dict[int, int], nominal: int, valid_clock: bool,
) -> R21ChannelReference:
    fullscale = table.get(range_code)
    axes = [struct.unpack_from(f"<{count}h", inner, off) for off in offsets]
    raw = tuple(zip(*axes, strict=True))
    rail_count = sum(any(v in (-32768, 32767) for v in vector) for vector in raw) if count else None
    issues = tuple(reason for reason, asserted in (
        ("absent", not count),
        ("unknown_range", fullscale is None),
        ("non_nominal_rate", rate != 100),
        ("invalid_q15", not valid_clock),
        ("signed_rail", bool(rail_count)),
    ) if asserted)
    # No holding, padding, interpolation, second bias correction or fabricated zeros.
    scaled = None if issues or fullscale is None else tuple(
        (x * fullscale / 32768, y * fullscale / 32768, z * fullscale / 32768)
        for x, y, z in raw
    )
    return R21ChannelReference(
        raw, scaled, range_code, fullscale, rate, flags, rail_count, issues, range_code == nominal,
    )


def inspect_r21_range_evidence(inner: bytes) -> R21RangeEvidence | None:
    """Interpret only an already-retained inner record; raw route/CRC verified upstream.

    Values are an independently reproduced application-reference conversion, not
    physical calibration, and are not connected to live consumers. Flags are
    retained without using them to infer valid gyro samples or device mode.
    """
    if diagnose_v21_rejection(inner) is not None:
        return None
    meta = V21RawMetadata(inner[13:20], inner[620:632])
    valid_clock = int.from_bytes(inner[11:13], "little") < 32768
    return R21RangeEvidence(
        accel=_channel(
            inner, count=meta.accel_count_raw, offsets=(20, 220, 420),
            range_code=meta.accel_range_raw, rate=meta.accel_odr_raw,
            flags=meta.accel_flags_raw, table=_ACCEL_REF_SCALE,
            nominal=3, valid_clock=valid_clock,
        ),
        gyro=_channel(
            inner, count=meta.gyro_count_raw, offsets=(632, 832, 1032),
            range_code=meta.gyro_range_raw, rate=meta.gyro_odr_raw,
            flags=meta.gyro_flags_raw, table=_GYRO_REF_SCALE,
            nominal=5, valid_clock=valid_clock,
        ),
    )

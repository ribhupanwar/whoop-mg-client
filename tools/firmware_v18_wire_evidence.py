"""Opt-in evidence for the exact 50.41.1.0 V18 frame writer.

The caller must establish image/capture provenance and frame CRC separately.
These raw views do not change decoder acceptance, production metrics, or
freshness/validity decisions. No clinical SpO2 estimate is produced.
"""
from __future__ import annotations

import math
import struct
from dataclasses import dataclass

FIRMWARE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"


def _f32(bits: int) -> float:
    return struct.unpack("<f", struct.pack("<I", bits))[0]


SPO2_INTERCEPT_REFERENCE = _f32(0x42DD4A09)
SPO2_SLOPE_REFERENCE = _f32(0x4197322D)
SPO2_DIAGNOSTIC_MASK = 0xBC  # observed OR of 04,08,10,20,80


@dataclass(frozen=True)
class Spo2WireEvidence:
    raw: int
    kind: str
    flags_raw: tuple[int, ...] = ()


def _spo2_wire(raw: int) -> Spo2WireEvidence:
    if raw == 0:
        return Spo2WireEvidence(raw, "absent_or_default")
    if raw in (1, 2, 3):
        return Spo2WireEvidence(raw, ("below_range", "above_100_to_103", "at_least_104")[raw - 1])
    if raw == 98:
        return Spo2WireEvidence(raw, "estimate_or_zero_baseline_fallback")
    if 70 <= raw <= 100:
        return Spo2WireEvidence(raw, "band_estimate_code")
    if raw & ~SPO2_DIAGNOSTIC_MASK == 0:
        return Spo2WireEvidence(raw, "diagnostic_flags", tuple(b for b in (4, 8, 16, 32, 128) if raw & b))
    return Spo2WireEvidence(raw, "opaque")


@dataclass(frozen=True)
class V18WriterEvidence:
    status_word_raw: int
    second_status_word_raw: int
    state_byte_raw: int
    motion_word_bits: int
    counter_override_byte_raw: int
    signal_byte_raw: int
    quantized_optical_b_raw: int
    quantized_optical_a_raw: int
    psnr_b_raw: int
    psnr_a_raw: int
    spo2: Spo2WireEvidence
    raw_inner: bytes

    @property
    def internal_sleepflag_raw(self) -> int:
        return (self.status_word_raw >> 29) & 3

    @property
    def packed_sleepflag_raw(self) -> int:
        return (self.state_byte_raw >> 4) & 3

    @property
    def sleepflag_matches(self) -> bool:
        # The firmware can select a different state via its override path.
        return self.internal_sleepflag_raw == self.packed_sleepflag_raw

    @property
    def contact_bit_matches(self) -> bool:
        return ((self.status_word_raw >> 8) & 1) == (self.state_byte_raw & 1)

    @property
    def writer_zero_fill_conflicts(self) -> tuple[int, ...]:
        """Nonzero offsets in the pinned writer's explicit zero stores.

        Diagnostic only: a different firmware may populate these bytes.
        Retain the complete frame and never reject or overwrite these values.
        """
        offsets = (*range(75, 96), 102, 103, 104, 109, 110, 111)
        return tuple(i for i in offsets if self.raw_inner[i] != 0)

    @property
    def psnr_b_available(self) -> int | None:
        return None if self.psnr_b_raw == -128 else self.psnr_b_raw

    @property
    def psnr_a_available(self) -> int | None:
        return None if self.psnr_a_raw == -128 else self.psnr_a_raw


def inspect_v18_writer(inner: bytes, *, reference_image_sha256: str) -> V18WriterEvidence | None:
    """Interpret only the matching historical inner layout as reference evidence."""
    if reference_image_sha256 != FIRMWARE_SHA256 or len(inner) != 112 or inner[:2] != b"\x2f\x12":
        return None
    raw = bytes(inner)
    status, second_status = struct.unpack_from("<II", raw, 24)
    motion = struct.unpack_from("<I", raw, 33)[0]
    b, a = struct.unpack_from("<bb", raw, 100)
    return V18WriterEvidence(status, second_status, raw[73], motion, raw[56],
                             raw[97], raw[98], raw[99], b, a, _spo2_wire(raw[74]), raw)


def inspect_spo2_ratio_math(ratio: float, *, reference_image_sha256: str) -> float | None:
    """Unrounded double-precision arithmetic only, not a valid SpO2 estimate.

    The exact input ratio, native binary32 math, gating, peak/DC validity,
    cooldown and fallback path must be established independently.
    """
    if reference_image_sha256 != FIRMWARE_SHA256 or type(ratio) not in (int, float):
        return None
    try:
        r = float(ratio)
    except OverflowError:
        return None
    if not math.isfinite(r) or r < 0:
        return None
    result = SPO2_INTERCEPT_REFERENCE - SPO2_SLOPE_REFERENCE * r
    return result if math.isfinite(result) else None

"""Generation-isolated, CRC-validated legacy WHOOP 4 record decoding.

Byte-layout facts independently implemented from OpenStrap protocol
live.dart, records.dart and v25_samples.dart and the NOOP historical schema.
This module accepts full GEN4 frames only. It never promotes a legacy
record into a WHOOP 5/MG V18 row or the production scoring pipeline.
Unknown semantic fields remain raw codes or None.
"""
from dataclasses import dataclass
import math
import struct

from .framing import GEN4_PROFILE, parse_frame


@dataclass(frozen=True)
class LegacyRecord:
    packet_type: int
    revision: int
    flags_raw: int
    record_index: int
    unix: int
    subsecond_raw: int
    raw_inner: bytes
    heart_rate_raw: int | None = None
    rr_count_raw: int | None = None
    rr_intervals_ms: tuple[int, ...] | None = None
    gravity_g: tuple[float, ...] | None = None
    # Named by byte location rather than disputed sensor semantics.
    optical_words_raw: tuple[int, ...] | None = None
    accel_axes_raw: tuple[tuple[int, ...], ...] | None = None
    gyro_axes_raw: tuple[tuple[int, ...], ...] | None = None
    optical_channels_raw: tuple[tuple[int, ...], ...] | None = None
    optical_descriptor_raw: bytes | None = None
    optical_window_raw: tuple[int | None, ...] | None = None
    optical_deltas_raw: tuple[int, ...] | None = None

    @property
    def timestamp_seconds(self) -> float:
        return self.unix + self.subsecond_raw / 32768.0


def decode_legacy_frame(frame: bytes) -> LegacyRecord | None:
    """Decode known Gen4 fields only after CRC8/CRC32 and type checks.

    The V9 HR offset is corroborated, but its RR/optical layout is disputed.
    V12/V24 share a documented biometric map, with disputed optical meanings.
    V25 is an optical burst, NOT a motion vector or a one-Hz HR record.
    Full R10 live/archived and R11 live containers expose raw samples, not calibrated metrics.
    """
    inner = parse_frame(frame, GEN4_PROFILE)
    if inner is None or len(inner) < 13 or len(inner) % 4:
        return None
    pkt, rev, flags = inner[:3]
    index, unix, subsec = struct.unpack_from("<IIH", inner, 3)
    common = dict(packet_type=pkt, revision=rev, flags_raw=flags,
                  record_index=index, unix=unix, subsecond_raw=subsec,
                  raw_inner=inner)
    if pkt == 0x2F and rev == 9 and 20 <= len(inner) <= 256:
        return LegacyRecord(**common, heart_rate_raw=inner[17])
    if pkt == 0x2F and rev in (12, 24) and 72 <= len(inner) <= 256:
        count = inner[18]
        # Five 16-bit slots before optical word at byte 29. No speculative RR.
        rr = tuple(v for v in struct.unpack_from(f"<{count}h", inner, 19)
                   if 200 <= v <= 2500) if count <= 5 else ()
        g = struct.unpack_from("<3f", inner, 36)
        # Keep non-finite words raw in raw_inner; never invent stillness.
        gravity = g if all(math.isfinite(v) for v in g) else None
        offsets = (29, 31, 64, 66, 68, 70)
        optical = tuple(struct.unpack_from("<H", inner, o)[0] for o in offsets)
        return LegacyRecord(**common, heart_rate_raw=inner[17],
                            rr_count_raw=count, rr_intervals_ms=rr,
                            gravity_g=gravity, optical_words_raw=optical)
    if pkt == 0x2F and rev == 25 and len(inner) == 76:
        first = struct.unpack_from("<i", inner, 15)[0]
        deltas = struct.unpack_from("<24h", inner, 19)
        samples = [first]
        value = first
        ambiguous = False
        for delta in deltas:
            ambiguous = ambiguous or delta in (-32768, 32767)
            value += delta
            ambiguous = ambiguous or not -(1 << 31) <= value < (1 << 31)
            samples.append(None if ambiguous else value)
        return LegacyRecord(**common, optical_window_raw=tuple(samples),
                            optical_deltas_raw=deltas)
    # The long historical R10 snapshot shares the live map on Gen4;
    # never reinterpret a short historical version-10 record as motion.
    if pkt in (0x2B, 0x2F) and rev == 10 and len(inner) == 1920:
        a = tuple(struct.unpack_from("<100h", inner, o) for o in (85, 285, 485))
        g = tuple(struct.unpack_from("<100h", inner, o) for o in (688, 888, 1088))
        return LegacyRecord(**common, heart_rate_raw=inner[17],
                            accel_axes_raw=a, gyro_axes_raw=g)
    if pkt == 0x2B and rev == 11 and 440 <= len(inner) <= 4096:
        return LegacyRecord(**common,
                            optical_channels_raw=(struct.unpack_from("<50i", inner, 38),
                                                  struct.unpack_from("<50i", inner, 238)),
                            optical_descriptor_raw=inner[13:38])
    return None

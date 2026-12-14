"""Opt-in raw R22 static-layout candidates from pinned Maverick 50.41.1.0.

The caller supplies the independently established source image digest. This
is not proof that a captured record came from that image. No calibrated
signals or production metric inputs are emitted.
"""
from __future__ import annotations

from dataclasses import dataclass
import struct

PINNED_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"


@dataclass(frozen=True)
class StaticOpticalWindow:
    anchor_bits: int
    deltas_raw: tuple[int, ...]
    unassigned_word_raw: int


@dataclass(frozen=True)
class StaticTag3:
    windows: tuple[StaticOpticalWindow, StaticOpticalWindow]


@dataclass(frozen=True)
class StaticTag6:
    prefix_word_raw: int
    prefix_byte_raw: int
    axes_raw: tuple[tuple[int, ...], ...]
    axis_counter_bytes_raw: bytes
    suffix_byte_raw: int
    suffix_word_raw: int
    opaque_tail: bytes


def decode_static_r22(inner: bytes, *, firmware_sha256: str) -> StaticTag3 | StaticTag6 | None:
    """Expose only the matched subrecord shapes, with no production promotion."""
    if firmware_sha256 != PINNED_SHA256 or len(inner) != 176 or inner[:2] != b"\x2f\x16":
        return None
    body = inner[13:]
    if body[1] != 0:
        return None
    if body[0] == 3:
        def window(offset: int) -> StaticOpticalWindow:
            return StaticOpticalWindow(
                struct.unpack_from("<I", body, offset)[0],
                struct.unpack_from("<23h", body, offset + 4),
                struct.unpack_from("<H", body, offset + 50)[0],
            )
        return StaticTag3((window(2), window(54)))
    if body[0] == 6:
        return StaticTag6(
            struct.unpack_from("<H", body, 2)[0], body[4],
            tuple(struct.unpack_from("<25h", body, start) for start in (5, 55, 105)),
            body[155:158], body[158], struct.unpack_from("<H", body, 159)[0], body[161:163],
        )
    return None

"""Opt-in comparison with the pinned 50.41.1.0 R22 body writers.

Not a wire-acceptance rule, a freshness check, or a physiological estimate.
The caller must establish capture provenance separately. Preserve all raw bytes.
"""
from __future__ import annotations

import struct
from dataclasses import dataclass

PINNED_IMAGE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"


@dataclass(frozen=True)
class WriterWindow:
    anchor_bits: int
    written_deltas: tuple[int, ...]
    unwritten_slot: bytes

    @property
    def first_ambiguous_index(self) -> int | None:
        return next((i + 1 for i, d in enumerate(self.written_deltas)
                     if d in (-32768, 32767)), None)

    @property
    def unambiguous_prefix_bits(self) -> tuple[int, ...]:
        value = self.anchor_bits
        result = [value]
        for delta in self.written_deltas:
            if delta in (-32768, 32767):
                break
            value = (value + delta) & 0xFFFFFFFF
            result.append(value)
        return tuple(result)


@dataclass(frozen=True)
class WriterObservation:
    tag: int
    windows: tuple[WriterWindow, ...]
    status_word_raw: int
    raw_body: bytes

    @property
    def sleepflag_code_raw(self) -> int:
        """Internal status bits, not a fresh/valid sleep observation."""
        return (self.status_word_raw >> 29) & 3


def inspect_writer_layout(inner: bytes, *, reference_image_sha256: str) -> WriterObservation | None:
    """Compare a record with the exact pinned writer, not with all firmware."""
    if reference_image_sha256 != PINNED_IMAGE_SHA256:
        return None
    if len(inner) != 176 or inner[:2] != b"\x2f\x16":
        return None
    return compare_writer_body(inner[13:])


def compare_writer_body(body: bytes) -> WriterObservation | None:
    """Compare an already decoded R22 body, without claiming its firmware origin."""
    if len(body) != 163:
        return None
    body = bytes(body)
    tag, subversion = body[:2]
    if tag not in (1, 2, 3, 4) or subversion != 0:
        return None

    def window(start: int, count: int, gap: int = 0) -> WriterWindow:
        end = start + 4 + 2 * count
        return WriterWindow(struct.unpack_from("<I", body, start)[0],
                            struct.unpack_from(f"<{count}h", body, start + 4),
                            body[end:end + gap])

    if tag == 3:
        windows = (window(2, 23, 2), window(54, 23, 2))
        status_offset = 106
    else:
        windows = (window(2, 49),)
        status_offset = 104
    return WriterObservation(tag, windows,
                             struct.unpack_from("<I", body, status_offset)[0], body)

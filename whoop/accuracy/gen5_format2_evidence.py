"""Read-only format-2 envelope candidate, pinned to Maverick 50.41.1.0.

The caller must independently establish the source image digest. A matching
argument is not evidence of capture provenance. Never route this view into
production reassembly, command handling, history or physiological decoding.
"""
from __future__ import annotations

import binascii
from dataclasses import dataclass

from .gen5_frame_validation import crc16_modbus

PINNED_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
MAX_FRAME_BYTES = 65535


@dataclass(frozen=True)
class Format2Evidence:
    declared_length: int
    opaque_padded_inner: bytes

    @property
    def observed_caller_prefix(self) -> bool:
        """Structural marker only; does not classify or authenticate a message."""
        return self.opaque_padded_inner.startswith(b"\x40\x01")


def inspect_format2(frame: bytes, *, firmware_sha256: str) -> Format2Evidence | None:
    """Check one complete inbound envelope, without scanning or stripping padding."""
    if firmware_sha256 != PINNED_SHA256 or not 16 <= len(frame) <= MAX_FRAME_BYTES:
        return None
    if frame[:2] != b"\xaa\x02" or frame[4:6] != b"\x01\x00":
        return None
    declared = int.from_bytes(frame[2:4], "little")
    if declared < 8 or declared % 4 or declared + 8 != len(frame):
        return None
    if crc16_modbus(frame[:6]) != int.from_bytes(frame[6:8], "little"):
        return None
    inner = frame[8:-4]
    if binascii.crc32(inner) != int.from_bytes(frame[-4:], "little"):
        return None
    return Format2Evidence(declared, inner)

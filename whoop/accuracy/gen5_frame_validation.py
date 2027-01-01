"""Read-only WHOOP Gen5 envelope validation for captured frames.

Research reference: https://judes.club/writing/cracking-the-whoop-5-bluetooth-protocol/
No BLE writes, firmware changes, or production algorithm modifications.
"""
from __future__ import annotations
import binascii
from dataclasses import dataclass

# Match the production Swift Gen5Frame total-envelope bound, not just
# the range of the declared-length field (which excludes the header).
MAX_FRAME_BYTES = 65_535


@dataclass(frozen=True)
class Frame:
    field: int
    inner: bytes


def crc16_modbus(data: bytes) -> int:
    crc = 0xFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ (0xA001 if crc & 1 else 0)
    return crc


def decode_frame(data: bytes) -> Frame:
    if len(data) < 16 or data[0:2] != bytes((0xAA, 0x01)):
        raise ValueError("invalid Gen5 start/version or truncated envelope")
    length = int.from_bytes(data[2:4], "little")
    if length < 8 or length % 4 != 0 or len(data) != length + 8 or len(data) > MAX_FRAME_BYTES:
        raise ValueError("frame length mismatch")
    expected_header_crc = int.from_bytes(data[6:8], "little")
    if crc16_modbus(data[:6]) != expected_header_crc:
        raise ValueError("header CRC16 mismatch")
    inner = data[8:-4]
    if len(inner) < 4 or len(inner) % 4 != 0:
        raise ValueError("payload alignment mismatch")
    expected_crc32 = int.from_bytes(data[-4:], "little")
    if binascii.crc32(inner) != expected_crc32:
        raise ValueError("payload CRC32 mismatch")
    return Frame(field=int.from_bytes(data[4:6], "little"), inner=inner)


def encode_frame(frame: Frame) -> bytes:
    if not 0 <= frame.field <= 65535:
        raise ValueError("invalid field")
    if len(frame.inner) < 4 or len(frame.inner) % 4 != 0:
        raise ValueError("payload must be 4-byte aligned")
    length = len(frame.inner) + 4
    if length + 8 > MAX_FRAME_BYTES:
        raise ValueError("frame too large")
    prefix = bytes((0xAA, 0x01)) + length.to_bytes(2, "little") + frame.field.to_bytes(2, "little")
    return (prefix + crc16_modbus(prefix).to_bytes(2, "little") +
            frame.inner + binascii.crc32(frame.inner).to_bytes(4, "little"))


@dataclass(frozen=True)
class Format2EnvelopeObservation:
    """Structural evidence only; never a decoded sensor or accepted frame."""

    field: int
    declared_length: int
    padded_body_length: int
    header_crc_matches_format1: bool
    body_crc_matches_format1: bool


def inspect_format2_envelope(data: bytes) -> Format2EnvelopeObservation:
    """Inspect one complete, bounded AA/02 candidate without routing its body.

    Pinned Maverick 50.41.1.0 Thumb code writes an eight-byte header,
    word-aligned body, and four-byte trailer for both format selectors.
    Both builders call the same checksum routines, but the exact format-2
    runtime checksum behavior and body semantics lack physical validation.
    Consequently the checksum results are comparisons against known format-1
    algorithms, not an acceptance verdict. The body is never returned.
    """
    # Match the existing Swift reassembler's total-length bound. A structural
    # candidate may have no body; this does not imply a valid wire packet.
    if not 12 <= len(data) <= MAX_FRAME_BYTES or data[:2] != b"\xaa\x02":
        raise ValueError("invalid format-2 candidate or envelope size")
    declared = int.from_bytes(data[2:4], "little")
    if declared < 4 or declared % 4 or len(data) != declared + 8:
        raise ValueError("format-2 candidate length mismatch")
    return Format2EnvelopeObservation(
        field=int.from_bytes(data[4:6], "little"),
        declared_length=declared,
        padded_body_length=declared - 4,
        header_crc_matches_format1=(
            crc16_modbus(data[:6]) == int.from_bytes(data[6:8], "little")
        ),
        body_crc_matches_format1=(
            binascii.crc32(data[8:-4]) == int.from_bytes(data[-4:], "little")
        ),
    )


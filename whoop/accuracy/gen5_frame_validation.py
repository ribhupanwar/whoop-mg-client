"""Read-only WHOOP Gen5 envelope validation for captured frames.

Research reference: https://judes.club/writing/cracking-the-whoop-5-bluetooth-protocol/
No BLE writes, firmware changes, or production algorithm modifications.
"""
from __future__ import annotations
import binascii
from dataclasses import dataclass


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
    if length < 8 or length % 4 != 0 or len(data) != length + 8:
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
    if length > 65535:
        raise ValueError("frame too large")
    prefix = bytes((0xAA, 0x01)) + length.to_bytes(2, "little") + frame.field.to_bytes(2, "little")
    return (prefix + crc16_modbus(prefix).to_bytes(2, "little") +
            frame.inner + binascii.crc32(frame.inner).to_bytes(4, "little"))

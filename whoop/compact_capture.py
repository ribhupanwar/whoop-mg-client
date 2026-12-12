"""Streaming reader for STRAP's versioned, checksummed local capture."""

from __future__ import annotations

import struct
import zlib
from collections.abc import Iterator
from pathlib import Path

MAGIC = b"STRAPC01"
SUFFIX = ".strapcap"
PREFIX = struct.Struct("<2sBBIQ")
CRC = struct.Struct("<I")
SYNC = b"SC"
CHUNK, FRAME, MARKER = 1, 2, 3
MAX_PAYLOAD = 1_048_576
MAX_CHANNEL = 64


def encode_record(kind: int, channel: str, ticks: int, payload: bytes) -> bytes:
    channel_bytes = channel.encode("utf-8")
    if kind not in (CHUNK, FRAME, MARKER) or len(channel_bytes) > MAX_CHANNEL or len(payload) > MAX_PAYLOAD:
        raise ValueError("invalid compact capture envelope")
    record = PREFIX.pack(SYNC, kind, len(channel_bytes), len(payload), ticks) + channel_bytes + payload
    return record + CRC.pack(zlib.crc32(record))


def records(path: str | Path, *, strict: bool = False) -> Iterator[tuple[int, str, int, bytes]]:
    """Yield complete records. Ignore a torn final record unless strict is set."""
    with open(path, "rb") as stream:
        yield from records_from_stream(stream, strict=strict)


def records_from_stream(stream, *, strict: bool = False) -> Iterator[tuple[int, str, int, bytes]]:
    """Read an already opened binary capture stream without extracting it to disk."""
    if stream.read(len(MAGIC)) != MAGIC:
        raise ValueError("unrecognized STRAP compact capture header")
    buffer = bytearray()
    while True:
        block = stream.read(65536)
        buffer.extend(block)
        offset = 0
        while len(buffer) - offset >= PREFIX.size:
            marker, kind, channel_size, payload_size, ticks = PREFIX.unpack_from(buffer, offset)
            if (marker != SYNC or kind not in (CHUNK, FRAME, MARKER)
                    or channel_size > MAX_CHANNEL or payload_size > MAX_PAYLOAD):
                if strict:
                    raise ValueError("invalid compact capture record")
                offset += 1
                continue
            start = offset + PREFIX.size
            payload_start = start + channel_size
            end = payload_start + payload_size
            if end + CRC.size > len(buffer):
                if not block:
                    if strict:
                        raise ValueError("truncated compact capture record")
                    offset += 1
                    continue
                break
            if zlib.crc32(memoryview(buffer)[offset:end]) != CRC.unpack_from(buffer, end)[0]:
                if strict:
                    raise ValueError("compact capture checksum mismatch")
                offset += 1
                continue
            try:
                channel = bytes(buffer[start:payload_start]).decode("utf-8")
            except UnicodeDecodeError:
                if strict:
                    raise
                offset += 1
                continue
            yield kind, channel, ticks, bytes(buffer[payload_start:end])
            offset = end + CRC.size
        if offset:
            del buffer[:offset]
        if not block:
            if strict and buffer:
                raise ValueError("truncated compact capture record")
            return

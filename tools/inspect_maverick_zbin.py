"""Offline Maverick type-5/type-1 ZBIN integrity research; no trust or install decision."""
import argparse
import hashlib
import json
import struct
import zlib
from pathlib import Path

HEADER = 512
MAX_INPUT = 4 * 1024 * 1024
MAX_EXPANDED = 8 * 1024 * 1024


def envelope(data, expected_type):
    if len(data) <= HEADER:
        raise ValueError("truncated envelope")
    def word(offset):
        return struct.unpack_from("<I", data, offset)[0]
    if word(4) != len(data) - HEADER or word(12) != expected_type:
        raise ValueError("unexpected length or image type")
    header_crc = zlib.crc32(data[8:504])
    body_crc = zlib.crc32(data[HEADER:])
    if word(504) != header_crc or word(0) != body_crc or word(508) != body_crc:
        raise ValueError("envelope CRC mismatch")
    return {"bytes": len(data), "type": expected_type,
            "header_crc32": f"{header_crc:08x}", "payload_crc32": f"{body_crc:08x}"}


def inspect(data):
    if len(data) > MAX_INPUT:
        raise ValueError("input exceeds bound")
    outer = envelope(data, 5)
    if struct.unpack_from("<III", data, 0x114) != (len(data), len(data) - 2, HEADER):
        raise ValueError("unrecognized Maverick compressed layout")
    stream = zlib.decompressobj(31)
    inner = stream.decompress(data[HEADER:], MAX_EXPANDED + 1)
    if len(inner) > MAX_EXPANDED or not stream.eof or stream.unconsumed_tail:
        raise ValueError("incomplete or oversized gzip stream")
    if stream.unused_data != b"\x00\x00":
        raise ValueError("unexpected gzip trailing bytes")
    return {"sha256": hashlib.sha256(data).hexdigest(), "outer": outer,
            "inner": envelope(inner, 1), "gzip_integrity": True,
            "manufacturer_authenticity_verified": False, "installation_authorized": False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", type=Path)
    args = parser.parse_args()
    try:
        with args.image.open("rb") as file:
            report = inspect(file.read(MAX_INPUT + 1))
    except (OSError, ValueError, zlib.error) as exc:
        parser.exit(1, f"Integrity inspection failed: {exc}\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Read-only static mapping evidence for the pinned 50.41.1.0 expanded ZBIN.

This is not a loader, debugger, firmware updater or runtime-address verifier.
The entire input is hash-pinned before analysis. A candidate mapping must not
be used to flash firmware or to promote physiological fields.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import struct
from pathlib import Path

IMAGE_SIZE = 1_734_960
IMAGE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
VECTOR_OFFSET = 0x200
# Literal at file 0x2f5e4, reached by the Gregorian calendar conversion
# at file 0x2f4e0. Indexing uses 12 * isLeapYear + monthIndex.
MONTH_TABLE_POINTER = 0x10AEFC
MONTH_TABLE = bytes([31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31,
                     31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31])
# Absolute literal values recovered at 0x34690..0x346b0 and 0x28f60.
# These are candidate C-string arguments, not assumed verified strings.
LOG_POINTERS = (0x10D4B0, 0x10D4B7, 0x10D502, 0x10D50B,
                0x10D512, 0x10D537, 0xF8F11)
SENSOR_MARKERS = (b"SLEEPFLAG:", b"SIGPROC_PDAF:", b"motion_long",
                  b"pos_changed_long")
MAX_MATCHES = 64
Q15_CENTISECOND_GRID = frozenset(i * 32768 // 100 for i in range(100))


def timestamp_grid_status(q15: int) -> str:
    """Diagnostic only: do not reject valid off-grid timestamps."""
    if type(q15) is not int or not 0 <= q15 < 32768:
        return "invalid_q15"
    return "centisecond_grid" if q15 in Q15_CENTISECOND_GRID else "off_grid"


def offsets(data: bytes, needle: bytes, limit: int = MAX_MATCHES) -> list[int]:
    matches = []
    start = 0
    while len(matches) < limit:
        index = data.find(needle, start)
        if index == -1:
            break
        matches.append(index)
        start = index + 1
    return matches


def printable_c_string(data: bytes, offset: int) -> bool:
    if not 0 <= offset < len(data):
        return False
    end = data.find(b"\x00", offset, min(len(data), offset + 256))
    if end < 0 or end - offset < 3:
        return False
    return all(x in (9, 10, 13) or 32 <= x <= 126 for x in data[offset:end])


def vector_evidence(data: bytes, delta: int) -> list[dict]:
    vectors = struct.unpack_from("<16I", data, VECTOR_OFFSET)
    result = []
    for index, pointer in enumerate(vectors[1:], 1):
        if not pointer:
            continue
        translated = (pointer & ~1) - delta
        in_range = 0x400 <= translated <= len(data) - 16
        # Raw bytes only: even a nonempty range is not a valid instruction
        # boundary, exception handler or runtime address proof.
        prefix = data[translated:translated + 16] if in_range else b""
        result.append({
            "vector_index": index, "pointer": hex(pointer),
            "thumb_bit_set": bool(pointer & 1),
            "candidate_file_offset": hex(translated) if in_range else None,
            "nontrivial_prefix": bool(prefix and prefix != b"\0" * 16 and prefix != b"\xff" * 16),
            "prefix_hex": prefix.hex() if prefix else None,
        })
    return result


def sensor_marker_evidence(data: bytes, delta: int) -> list[dict]:
    """Locate printable marker strings and possible aligned literal references.

    Only string boundaries and raw little-endian pointer matches are reported;
    neither constitutes an executable xref. A suffix/interior marker is not
    treated as a pointer to the start of its containing string.
    """
    result = []
    for marker in SENSOR_MARKERS:
        hits = offsets(data, marker)
        seen = set()
        for hit in hits:
            lower = max(0, hit - 255)
            start = data.rfind(b"\0", lower, hit) + 1
            if start == 0 and lower != 0:
                continue
            if start in seen or not printable_c_string(data, start):
                continue
            seen.add(start)
            pointer = start + delta
            if not 0 <= pointer <= 0xFFFFFFFF:
                continue
            # Limit output, not scan semantics: matches remain raw candidates.
            raw = offsets(data, struct.pack("<I", pointer), MAX_MATCHES + 1)
            aligned = [hex(o) for o in raw[:MAX_MATCHES] if o % 4 == 0]
            result.append({
                "marker": marker.decode("ascii"),
                "string_file_offset": hex(start),
                "candidate_pointer": hex(pointer),
                "aligned_literal_candidates": aligned,
                "matches_truncated": len(raw) > MAX_MATCHES,
            })
    return result


def analyze_mapping(data: bytes) -> dict:
    if len(data) < VECTOR_OFFSET + 64:
        raise ValueError("image too short for vector table")
    matches = offsets(data, MONTH_TABLE, MAX_MATCHES + 1)
    candidates = []
    for table_offset in matches[:MAX_MATCHES]:
        delta = MONTH_TABLE_POINTER - table_offset
        string_hits = [hex(p) for p in LOG_POINTERS if printable_c_string(data, p - delta)]
        candidates.append({
            "calendar_table_file_offset": hex(table_offset),
            "candidate_runtime_minus_file": delta,
            "candidate_runtime_minus_file_hex": hex(delta),
            "printable_log_pointer_count": len(string_hits),
            "printable_log_pointers": string_hits,
            "vectors": vector_evidence(data, delta),
            "sensor_string_references": sensor_marker_evidence(data, delta),
        })
    # Deterministic ranking only. Multiple or absent candidates remain unresolved.
    candidates.sort(key=lambda c: (-c["printable_log_pointer_count"],
                                   c["candidate_runtime_minus_file"]))
    return {
        "status": "candidate_mappings" if candidates else "no_calendar_anchor",
        "month_table_matches_truncated": len(matches) > MAX_MATCHES,
        "candidates": candidates,
        "address_space": "file_offset_with_static_candidate_deltas",
        "runtime_mapping_verified": False,
        "manufacturer_authenticity_verified": False,
        "installation_authorized": False,
    }


def read_pinned_image(path: Path) -> bytes:
    if path.stat().st_size != IMAGE_SIZE:
        raise ValueError("expanded image size mismatch")
    with path.open("rb") as handle:
        image = handle.read(IMAGE_SIZE + 1)
    if len(image) != IMAGE_SIZE or hashlib.sha256(image).hexdigest() != IMAGE_SHA256:
        raise ValueError("expanded image digest mismatch")
    return image


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("image", type=Path, help="explicit local expanded pinned firmware image")
    args = parser.parse_args(argv)
    result = analyze_mapping(read_pinned_image(args.image))
    print(json.dumps({"sha256": IMAGE_SHA256, **result}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Read-only, hash-pinned static sensor evidence from the expanded firmware.

Raw Thumb encoding matches are candidates, not verified instructions or xrefs.
Never changes the band, bridge, Ghidra project, or decoder acceptance.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import struct
from datetime import datetime
from pathlib import Path

SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
SIZE = 1734960
BASE = 0x49000
COEFF_OFFSET = 0x10B330
FIELDS = frozenset(range(0x448, 0x44D))
POINTERS = frozenset((0x10091CE0, 0x154330))
LIMIT = 256
# Thumb-2 unsigned immediate12 forms, independently inspect their context.
MEMORY_OPS = {0xF880: "strb", 0xF890: "ldrb", 0xF990: "ldrsb",
              0xF8A0: "strh", 0xF8B0: "ldrh", 0xF9B0: "ldrsh",
              0xF8C0: "str", 0xF8D0: "ldr"}


def validate_image(data: bytes) -> None:
    if len(data) != SIZE or hashlib.sha256(data).hexdigest() != SHA256:
        raise ValueError("Expanded firmware length or SHA256 mismatch")


def coefficient_rows(data: bytes) -> list[dict]:
    if len(data) < COEFF_OFFSET + 96:
        raise ValueError("Incomplete coefficient table")
    rows = []
    for group in range(6):
        off = COEFF_OFFSET + 16 * group
        words = struct.unpack_from("<4I", data, off)
        floats = struct.unpack_from("<4f", data, off)
        rows.append({"group": group, "file_offset": hex(off),
                     "words": [f"{w:08x}" for w in words],
                     "values": [f if math.isfinite(f) else None for f in floats]})
    return rows


def scan_candidates(data: bytes) -> dict:
    """Only encoding-level candidates; do not assume instruction boundaries."""
    memory, literals, pointers = [], [], []
    counts = {"memory": 0, "literal": 0, "pointer": 0}

    def record(kind: str, target: list, item: dict) -> None:
        counts[kind] += 1
        if len(target) < LIMIT:
            target.append(item)

    half = struct.unpack_from(f"<{len(data) // 2}H", data)
    for i, first in enumerate(half):
        off = i * 2
        second = half[i + 1] if i + 1 < len(half) else None
        if second is not None:
            op = MEMORY_OPS.get(first & 0xFFF0)
            disp = second & 0xFFF
            if op and disp in FIELDS and (first & 15) not in (13, 15):
                record("memory", memory, {"file_offset": hex(off),
                    "static_address": hex(BASE + off), "op": op,
                    "base_register": first & 15, "value_register": second >> 12,
                    "displacement": hex(disp), "encoding": data[off:off + 4].hex()})
        # PC-relative LDR literal forms; base is four-byte aligned.
        pc = (off + 4) & ~3
        target = None
        if first & 0xF800 == 0x4800:
            target = pc + (first & 255) * 4
        elif second is not None and first in (0xF8DF, 0xF85F):
            disp = second & 0xFFF
            target = pc + disp if first == 0xF8DF else pc - disp
        if target is not None and 0 <= target <= len(data) - 4:
            value = struct.unpack_from("<I", data, target)[0]
            if value in POINTERS:
                record("literal", literals, {"file_offset": hex(off),
                    "static_address": hex(BASE + off), "literal_offset": hex(target),
                    "literal_value": hex(value)})
        if off % 4 == 0 and second is not None:
            value = first | second << 16
            if value in POINTERS:
                record("pointer", pointers, {"file_offset": hex(off), "value": hex(value)})
    return {"counts": counts, "limit_per_kind": LIMIT,
            "truncated": {k: v > LIMIT for k, v in counts.items()},
            "memory_candidates": memory, "literal_load_candidates": literals,
            "aligned_pointer_candidates": pointers}


def build_report(data: bytes) -> dict:
    validate_image(data)
    return {"status": "static_candidates_only", "sha256": SHA256,
            "size": SIZE, "static_mapped_base": hex(BASE),
            "runtime_mapping_verified": False, "manufacturer_authenticity_verified": False,
            "installation_authorized": False, "sensor_wire_mapping_verified": False,
            "coefficient_rows": coefficient_rows(data), "candidates": scan_candidates(data)}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", type=Path,
                        default=Path(r"C:\STRAP-MCP\firmware\maverick-50.41.1.0.bin"))
    parser.add_argument("--output-dir", type=Path, default=Path(r"C:\STRAP-MCP\diagnostics"))
    args = parser.parse_args()
    if not args.image.is_file() or args.image.stat().st_size != SIZE:
        raise SystemExit("Pinned expanded image not found or incorrect size")
    if not args.output_dir.is_dir():
        raise SystemExit("Existing output directory required")
    try:
        report = build_report(args.image.read_bytes())
    except ValueError as exc:
        raise SystemExit(str(exc)) from exc
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    result = args.output_dir / ("firmware-sensor-reference-probe-" + stamp + ".log")
    with result.open("x", encoding="utf-8") as handle:
        json.dump(report, handle, indent=2, allow_nan=False)
    print("Verified pinned image. No firmware, project or bridge changes.")
    print("Coefficient rows:", len(report["coefficient_rows"]))
    print("Raw candidate counts:", report["candidates"]["counts"])
    print("RESULT:", result)
    print("Candidates require executable-context verification.")


if __name__ == "__main__":
    main()

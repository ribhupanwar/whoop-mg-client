"""Pinned-image startup and configuration-reference audit, never runtime proof."""
from __future__ import annotations

import argparse
import hashlib
import json
import struct
from pathlib import Path

REFERENCE_SIZE = 1_734_960
REFERENCE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
STATIC_BASE = 0x49000
RESET_OFFSET = 0x14D8
# Exact reset instructions previously read through the pinned Thumb bridge.
RESET_PREFIX = bytes.fromhex(
    "114812490160d1f800d01148016841f470010160bff34f8fbff36f8f"
    "0d480e490e4a50f8043b41f8043b9142f9db0c480c494ff00002"
    "8842b8bf40f8042bfadb00f028f8"
)
TARGETS = (("encoder_scratch_a", 0x11102434, 384),
           ("encoder_scratch_b", 0x111025B4, 384),
           ("r22_ring_state", 0x100CECD8, 0x1324))
KEYS = ("enable_r22_packets", *(f"enable_r22_v{n}_packets" for n in (2, 3, 4, 5, 6, 8, 9)),
        "disable_pip_r26_packets")
MAX_MATCHES = 64


def _u32(image: bytes, offset: int) -> int:
    if not 0 <= offset <= len(image) - 4:
        raise ValueError("literal outside image")
    return struct.unpack_from("<I", image, offset)[0]


def _range(start: int, end: int, *, empty_ok: bool) -> tuple[int, int]:
    if start % 4 or end % 4 or end < start or (not empty_ok and end == start):
        raise ValueError("unsupported startup range")
    return start, end


def _intersection(a: int, b: int, c: int, d: int) -> tuple[int, int]:
    lo = max(a, c)
    return lo, max(lo, min(b, d))


def _target(image: bytes, name: str, address: int, size: int,
            copy_source: int, copy_start: int, copy_end: int,
            zero_start: int, zero_end: int) -> dict:
    # Only bytes provably assigned by the two inspected loops are counted.
    # Zero runs after copy and can override it. No physical RAM is read.
    known = bytearray(size)
    values = bytearray(size)
    lo, hi = _intersection(address, address + size, copy_start, copy_end)
    copied = hi - lo
    file_start = copy_source - STATIC_BASE + lo - copy_start
    copy_mapped = bool(copied and 0 <= file_start <= len(image) - copied)
    if copy_mapped:
        pos = lo - address
        known[pos:pos + copied] = b"\x01" * copied
        values[pos:pos + copied] = image[file_start:file_start + copied]
    lo, hi = _intersection(address, address + size, zero_start, zero_end)
    zeroed = hi - lo
    if zeroed:
        pos = lo - address
        known[pos:pos + zeroed] = b"\x01" * zeroed
        values[pos:pos + zeroed] = bytes(zeroed)
    count = sum(known)
    if count == size:
        status = "all_zero_after_shown_loops" if not any(values) else "known_nonzero_after_shown_loops"
    elif count:
        status = "partial_after_shown_loops"
    else:
        status = "not_established_by_shown_loops"
    return {"name": name, "address": hex(address), "bytes": size,
            "copy_overlap_bytes": copied, "copy_overlap_file_mapped": copy_mapped,
            "zero_overlap_bytes": zeroed, "known_bytes_after_shown_loops": count,
            "status": status, "value_digest_after_shown_loops":
                hashlib.sha256(values).hexdigest() if count == size else None,
            "initial_state_at_model_call_verified": False}


def _hits(image: bytes, needle: bytes) -> tuple[list[int], bool]:
    found = []
    start = 0
    while len(found) <= MAX_MATCHES:
        pos = image.find(needle, start)
        if pos < 0:
            break
        found.append(pos)
        start = pos + 1
    return found[:MAX_MATCHES], len(found) > MAX_MATCHES


def _literal_load_candidates(image: bytes, pool: int) -> list[int]:
    # Scan for the two Thumb literal-load encodings near an aligned word.
    # Without a function map these are candidates, not executable xrefs.
    if pool % 4:
        return []
    hits = []
    for pos in range(max(0, pool - 4100), min(len(image) - 1, pool + 4096), 2):
        h = struct.unpack_from("<H", image, pos)[0]
        pc = (pos + 4) & ~3
        if h & 0xF800 == 0x4800 and pc + (h & 0xFF) * 4 == pool:
            hits.append(pos)
        elif h in (0xF8DF, 0xF85F) and pos + 4 <= len(image):
            h2 = struct.unpack_from("<H", image, pos + 2)[0]
            if pc + (1 if h == 0xF8DF else -1) * (h2 & 0xFFF) == pool:
                hits.append(pos)
    return hits


def _pointer_report(image: bytes, pointer: int) -> dict:
    pools, truncated = _hits(image, struct.pack("<I", pointer))
    loads = sorted({pos for pool in pools for pos in _literal_load_candidates(image, pool)})
    return {"pointer": hex(pointer), "raw_pointer_offsets": [hex(p) for p in pools],
            "raw_pointer_matches_truncated": truncated,
            "literal_load_candidates": [hex(p) for p in loads[:MAX_MATCHES]],
            "literal_load_candidates_truncated": len(loads) > MAX_MATCHES,
            "executable_xrefs_verified": False}


def _key_report(image: bytes, key: str) -> dict:
    hits, truncated = _hits(image, key.encode("ascii") + b"\0")
    # Exclude obvious suffixes of a longer ASCII identifier.
    ident = b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
    hits = [p for p in hits if p == 0 or image[p - 1] not in ident]
    return {"key": key, "string_candidates": [
        {"file_offset": hex(p), **_pointer_report(image, STATIC_BASE + p)} for p in hits],
        "string_matches_truncated": truncated, "runtime_field_mapping_verified": False}


def _inspect(image: bytes) -> dict:
    """Pure parser for tests; callers must use the hash-gated public API."""
    if (_u32(image, 0x204) != STATIC_BASE + RESET_OFFSET + 1
            or image[RESET_OFFSET:RESET_OFFSET + len(RESET_PREFIX)] != RESET_PREFIX
            or _u32(image, 0x1520) != 0xE000ED08
            or _u32(image, 0x1524) != STATIC_BASE + 0x200):
        raise ValueError("pinned reset instruction or vector evidence mismatch")
    copy_source = _u32(image, 0x152C)
    copy_start, copy_end = _range(_u32(image, 0x1530), _u32(image, 0x1534), empty_ok=False)
    zero_start, zero_end = _range(_u32(image, 0x1538), _u32(image, 0x153C), empty_ok=True)
    if copy_source % 4 or copy_source + copy_end - copy_start > 1 << 32:
        raise ValueError("unsupported startup copy source")
    return {
        "reference_firmware": "50.41.1.0", "static_base": hex(STATIC_BASE),
        "shown_copy_loop": {"source": hex(copy_source), "destination_start": hex(copy_start),
                            "destination_end_exclusive": hex(copy_end)},
        "shown_zero_loop": {"start": hex(zero_start), "end_exclusive": hex(zero_end)},
        "targets": [_target(image, *t, copy_source, copy_start, copy_end, zero_start, zero_end)
                    for t in TARGETS],
        "target_pointer_candidates": [_pointer_report(image, a) for _, a, _ in TARGETS],
        "configuration_key_candidates": [_key_report(image, k) for k in KEYS],
        "later_initializers_or_writers_verified": False,
        "runtime_mapping_verified": False, "capture_firmware_equivalence_verified": False,
        "publication_gate_verified": False,
    }


def inspect_reference_startup(image: bytes) -> dict:
    if len(image) != REFERENCE_SIZE or hashlib.sha256(image).hexdigest() != REFERENCE_SHA256:
        raise ValueError("image is not the pinned expanded reference")
    return {"image_sha256": REFERENCE_SHA256, **_inspect(image)}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", type=Path, required=True)
    args = parser.parse_args()
    if args.image.stat().st_size != REFERENCE_SIZE:
        parser.error("expected the pinned expanded image size")
    print(json.dumps(inspect_reference_startup(args.image.read_bytes()), indent=2))


if __name__ == "__main__":
    main()

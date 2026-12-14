"""Read-only Cortex-M startup mapping check for the observed Maverick layout.

This is a narrow static evidence checker, not a generic firmware loader.
A successful result never authorizes firmware installation or asserts a
physical runtime map, authenticity, or compatibility with another version.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import struct

MAX_IMAGE_BYTES = 4 * 1024 * 1024
VTOR_REGISTER = 0xE000ED08
VECTOR_OFFSET = 0x200
# Observed Cortex-M exception wrapper: test EXC_RETURN, select MSP/PSP,
# save the context, and prepare arguments before a shared B.W target.
FAULT_PREFIX = bytes.fromhex("1ef0040f0cbfeff30883eff309832de9f84f68460149")


def _read(data: bytes, offset: int, size: int) -> bytes:
    if not 0 <= offset <= len(data) - size:
        raise ValueError("Address outside pinned image")
    return data[offset:offset + size]


def _u16(data: bytes, offset: int) -> int:
    return struct.unpack("<H", _read(data, offset, 2))[0]


def _u32(data: bytes, offset: int) -> int:
    return struct.unpack("<I", _read(data, offset, 4))[0]


def _literal(data: bytes, offset: int, register: int) -> int:
    instruction = _u16(data, offset)
    if instruction & 0xFF00 != 0x4800 | (register << 8):
        raise ValueError("Expected Thumb literal load")
    pool = ((offset + 4) & ~3) + (instruction & 0xFF) * 4
    return _u32(data, pool)


def _branch_target(data: bytes, offset: int) -> int:
    first, second = _u16(data, offset), _u16(data, offset + 2)
    if first & 0xF800 != 0xF000 or second & 0xD000 != 0x9000:
        raise ValueError("Expected unconditional Thumb-2 B.W")
    s = (first >> 10) & 1
    i1 = 1 ^ (((second >> 13) & 1) ^ s)
    i2 = 1 ^ (((second >> 11) & 1) ^ s)
    delta = (s << 24) | (i1 << 23) | (i2 << 22)
    delta |= (first & 0x3FF) << 12 | (second & 0x7FF) << 1
    if s:
        delta -= 1 << 25
    return offset + 4 + delta


def validate_static_mapping(image: bytes, *, base: int, expected_sha256: str) -> dict:
    if not 0 < len(image) <= MAX_IMAGE_BYTES:
        raise ValueError("Invalid image size")
    digest = hashlib.sha256(image).hexdigest()
    if digest != expected_sha256:
        raise ValueError("Pinned image digest mismatch")
    if type(base) is not int or base < 0 or base % 4 or base + len(image) > 1 << 32:
        raise ValueError("Invalid mapped base")
    table = base + VECTOR_OFFSET
    if table % 128:
        raise ValueError("Misaligned vector table")
    vectors = struct.unpack("<16I", _read(image, VECTOR_OFFSET, 64))
    if not vectors[0] or vectors[0] % 8:
        raise ValueError("Invalid initial stack pointer")

    def thumb_offset(pointer: int) -> int:
        if not pointer & 1:
            raise ValueError("Exception pointer is not Thumb")
        offset = (pointer & ~1) - base
        _read(image, offset, 2)
        return offset

    reset = thumb_offset(vectors[1])
    if _literal(image, reset, 0) != VTOR_REGISTER or _literal(image, reset + 2, 1) != table:
        raise ValueError("Reset does not load the mapped VTOR")
    # STR r1,[r0]; LDR.W sp,[r1]: write the table address, then reload MSP.
    if _read(image, reset + 4, 6) != bytes.fromhex("0160d1f800d0"):
        raise ValueError("Reset VTOR write or stack load missing")

    fault_offsets = [thumb_offset(p) for p in vectors[2:7]]
    if len(set(fault_offsets)) != 5:
        raise ValueError("Expected five independent exception wrappers")
    targets = set()
    for offset in fault_offsets:
        if _read(image, offset, len(FAULT_PREFIX)) != FAULT_PREFIX:
            raise ValueError("Exception context wrapper mismatch")
        targets.add(_branch_target(image, offset + len(FAULT_PREFIX)))
    if len(targets) != 1:
        raise ValueError("Exception wrappers do not converge")
    target = targets.pop()
    if target in fault_offsets or _u16(image, target) != 0xE92D:
        raise ValueError("Shared handler prologue missing")

    return {
        "sha256": digest,
        "address_space": "rebased_static_import",
        "static_mapping_verified": True,
        "mapped_base": base,
        "vector_table": table,
        "reset_file_offset": reset,
        "exception_file_offsets": fault_offsets,
        "common_exception_handler": base + target,
        "runtime_mapping_verified": False,
        "manufacturer_authenticity_verified": False,
        "installation_authorized": False,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", help="Locally authorized expanded firmware image")
    parser.add_argument("--base", required=True, type=lambda s: int(s, 0))
    parser.add_argument("--expected-sha256", required=True)
    args = parser.parse_args()
    try:
        with open(args.image, "rb") as handle:
            data = handle.read(MAX_IMAGE_BYTES + 1)
        result = validate_static_mapping(data, base=args.base, expected_sha256=args.expected_sha256)
    except (OSError, ValueError) as error:
        print(json.dumps({"static_mapping_verified": False, "error": str(error)}))
        return 1
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

"""Read-only candidate search for the pinned Maverick gait tuple producer.

This is a halfword-aligned encoding census, NOT executable disassembly or
data-flow analysis. Data/literal pools and unrelated structures may match.
No BLE, firmware installation, RAM access, or source-image modifications.
"""
import argparse
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import struct

IMAGE_SIZE = 1734960
IMAGE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
POINTER_SLOT = 0x1009213C
STATIC_BASE = 0x49000
TUPLE_START, TUPLE_END = 0xA12, 0xA16
CLASS_OFFSET = 0xA15
LIMIT = 256

# Thumb-2 unsigned immediate12 single-register accesses.
ACCESS = {
    0xF880: ("strb", 1, True), 0xF890: ("ldrb", 1, False),
    0xF8A0: ("strh", 2, True), 0xF8B0: ("ldrh", 2, False),
    0xF8C0: ("str", 4, True), 0xF8D0: ("ldr", 4, False),
    0xF990: ("ldrsb", 1, False), 0xF9B0: ("ldrsh", 2, False),
}
SUBOBJECT_OFFSETS = {0xA00, 0xA10, *range(0xA12, 0xA17)}
CONTEXT_OFFSETS = {0x1A00, 0x1A10, *range(0x1A12, 0x1A17)}
KNOWN_READERS = {0x4F354, 0x4F35C, 0x4F36E, 0x4F48A,
                 0x68B54, 0x68B5A, 0x68B62, 0x68B68}


def candidate(offset, data, width, **fields):
    return {"file_offset": hex(offset),
            "rebased_static_address": hex(STATIC_BASE + offset),
            "encoding": data[offset:offset + width].hex(), **fields}


def scan_candidates(data):
    """Enumerate bounded raw matches; no match proves an executable writer."""
    result = defaultdict(list)
    counts = defaultdict(int)
    adds = {}
    slot_locations = set()

    def emit(kind, row):
        counts[kind] += 1
        if len(result[kind]) < LIMIT:
            result[kind].append(row)

    # Recognize the exact ADD.W immediate encoding used by both known
    # serializers: add.w Rd, Rn, #0x1000. This is only a nearby base hint.
    for pos in range(0, len(data) - 3, 2):
        first, second = struct.unpack_from("<HH", data, pos)
        if first & 0xFFF0 == 0xF500 and second & 0xF0FF == 0x5080:
            adds[pos] = ((second >> 8) & 15, first & 15)
        if pos % 4 == 0 and first | (second << 16) == POINTER_SLOT:
            slot_locations.add(pos)
            emit("context_pointer_literals", candidate(pos, data, 4,
                 literal_value=hex(POINTER_SLOT)))

    for pos in range(0, len(data) - 1, 2):
        first = struct.unpack_from("<H", data, pos)[0]
        second = (struct.unpack_from("<H", data, pos + 2)[0]
                  if pos + 4 <= len(data) else None)
        pc = (pos + 4) & ~3
        literal = None
        if first & 0xF800 == 0x4800:
            literal = pc + (first & 255) * 4
            width, dest = 2, (first >> 8) & 7
        elif second is not None and first in (0xF8DF, 0xF85F):
            literal = pc + (1 if first == 0xF8DF else -1) * (second & 0xFFF)
            width, dest = 4, second >> 12
        if literal in slot_locations:
            emit("context_pointer_loads", candidate(pos, data, width,
                 literal_file_offset=hex(literal), destination_register=dest))
        if second is None:
            continue

        op = ACCESS.get(first & 0xFFF0)
        if op is not None:
            name, size, write = op
            base, reg, disp = first & 15, second >> 12, second & 0xFFF
            if base != 15 and disp <= TUPLE_END and disp + size - 1 >= TUPLE_START:
                hint = next((p for p in range(pos - 2, max(-1, pos - 130), -2)
                             if p in adds and adds[p][0] == base), None)
                covers_class = disp <= CLASS_OFFSET < disp + size
                key = ("class_store_candidates" if write and covers_class
                       else "tuple_store_candidates" if write
                       else "tuple_load_candidates")
                emit(key, candidate(pos, data, 4, op=name,
                     base_register=base, value_register=reg, displacement=hex(disp),
                     covers_class_byte=covers_class, known_serializer_reader=pos in KNOWN_READERS,
                     nearby_add_1000_file_offset=None if hint is None else hex(hint),
                     nearby_add_source_register=None if hint is None else adds[hint][1]))
        # Register-offset paths and structure subpointers can evade direct
        # immediate-access matching. Report candidate pointer arithmetic too.
        if second & 0x8000 == 0:
            imm12 = ((first >> 10) & 1) << 11 | ((second >> 12) & 7) << 8 | (second & 255)
            if first & 0xFBF0 == 0xF240:
                imm16 = ((first & 15) << 12) | imm12
                if imm16 in CONTEXT_OFFSETS | SUBOBJECT_OFFSETS:
                    emit("movw_offset_candidates", candidate(pos, data, 4,
                         immediate=hex(imm16), destination_register=(second >> 8) & 15))
            elif first & 0xFBF0 == 0xF200 and imm12 in SUBOBJECT_OFFSETS:
                emit("addw_subpointer_candidates", candidate(pos, data, 4,
                     immediate=hex(imm12), source_register=first & 15,
                     destination_register=(second >> 8) & 15))
    kinds = ("class_store_candidates", "tuple_store_candidates",
             "tuple_load_candidates", "context_pointer_literals",
             "context_pointer_loads", "movw_offset_candidates",
             "addw_subpointer_candidates")
    return {kind: {"total": counts[kind], "truncated": counts[kind] > LIMIT,
                   "candidates": result[kind]} for kind in kinds}


def audit(image):
    with Path(image).open("rb") as fp:
        data = fp.read(IMAGE_SIZE + 1)
    digest = hashlib.sha256(data).hexdigest()
    if len(data) != IMAGE_SIZE or digest != IMAGE_SHA256:
        raise ValueError("Not the pinned expanded 50.41.1.0 reference image")
    return {"status": "static_candidates_only", "image_sha256": digest,
            "runtime_mapping_verified": False, "producer_verified": False,
            "installed_firmware_equivalence_verified": False,
            "manufacturer_authenticity_verified": False,
            "installation_authorized": False, "candidate_limit_per_kind": LIMIT,
            "known_class_source_offset": "0x1a15",
            "pointer_slot_literal": hex(POINTER_SLOT),
            "scan": scan_candidates(data)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", required=True, type=Path)
    args = parser.parse_args()
    print(json.dumps(audit(args.image), indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

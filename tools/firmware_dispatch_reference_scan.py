"""Read-only discovery of dispatch references to known reference writers.

Halfword-aligned encoding and literal census, not executable data-flow proof.
Use the pinned expanded reference image only. No device operations.
"""
from collections import defaultdict
import argparse
import hashlib
import json
from pathlib import Path
import struct

from tools.firmware_revision_writer_scan import (
    IMAGE_SHA256, IMAGE_SIZE, STATIC_BASE, branch_target, immediate,
)
from whoop.reference_record_layout import LAYOUTS

LIMIT = 128
WINDOW = 32
TARGETS = {offset: f"r{rev}_{kind}"
           for rev, layout in LAYOUTS.items()
           for offset, kind in ((layout.wrapper_offset, "wrapper"),
                                (layout.writer_offset, "writer"))}
# Direct Thumb BLs independently observed inside the reference wrappers.
CALL_CONTROLS = {0x5022A: 0x4F9C8, 0x5033C: 0x4F83A, 0x4FC80: 0x4F294,
                 0x4FD98: 0x4F56C, 0x4FEB8: 0x4F694, 0x4FFD6: 0x4F7E0,
                 0x500FA: 0x4F79E}
KINDS = ("direct_branch", "thumb_pointer_word", "even_address_word",
         "literal_load", "materialized_address", "nearby_register_branch")


def short_branch(pos, first):
    if first & 0xF800 != 0xE000:
        return None
    delta = (first & 0x7FF) << 1
    if delta & 0x800:
        delta -= 0x1000
    return pos + 4 + delta, "b.n"


def literal_load(pos, first, second):
    pc = (pos + 4) & ~3
    if first & 0xF800 == 0x4800:
        return pc + (first & 255) * 4, (first >> 8) & 7, 2
    if second is not None and first in (0xF8DF, 0xF85F):
        displacement = second & 0xFFF
        return pc + (displacement if first == 0xF8DF else -displacement), second >> 12, 4
    return None


def mov_half(first, second):
    if second is None or second & 0x8000:
        return None
    op = first & 0xFBF0
    if op not in (0xF240, 0xF2C0):
        return None
    value = ((first & 15) << 12 | ((first >> 10) & 1) << 11 |
             ((second >> 12) & 7) << 8 | second & 255)
    return (second >> 8) & 15, value, op == 0xF2C0


def register_branch(first):
    shape = first & 0xFF87
    if shape not in (0x4700, 0x4780):
        return None
    return (first >> 3) & 15, "blx" if shape == 0x4780 else "bx"


def scan_dispatch(data, *, limit=LIMIT):
    if type(limit) is not int or not 1 <= limit <= LIMIT:
        raise ValueError("invalid candidate limit")
    # Only values in the separately established static mapped address space.
    # Even values may be addresses, not valid Thumb indirect call pointers.
    addresses = {STATIC_BASE + offset + bit: (offset, bool(bit))
                 for offset in TARGETS for bit in (0, 1)}
    rows = defaultdict(list)
    totals = defaultdict(int)
    controls = dict.fromkeys(CALL_CONTROLS, False)
    pending_low = {}
    recent_loads = {}

    def emit(target, group_kind, **record):
        key = (target, group_kind)
        totals[key] += 1
        if len(rows[key]) < limit:
            rows[key].append(record)

    for pos in range(0, len(data) - 1, 2):
        first = struct.unpack_from("<H", data, pos)[0]
        second = struct.unpack_from("<H", data, pos + 2)[0] if pos + 4 <= len(data) else None
        branch = branch_target(pos, first, second) or short_branch(pos, first)
        if branch and branch[0] in TARGETS:
            target, kind = branch
            if pos in controls and target == CALL_CONTROLS[pos] and kind == "bl":
                controls[pos] = True
            emit(target, "direct_branch", file_offset=hex(pos), kind=kind,
                 known_call_control=controls.get(pos, False))
        if second is not None:
            value = first | second << 16
            if value in addresses:
                target, thumb = addresses[value]
                emit(target, "thumb_pointer_word" if thumb else "even_address_word",
                     file_offset=hex(pos), value=hex(value), aligned_word=pos % 4 == 0)
        load = literal_load(pos, first, second)
        if load:
            literal, reg, size = load
            pending_low.pop(reg, None)
            recent_loads.pop(reg, None)
            if reg != 15 and 0 <= literal <= len(data) - 4 and literal % 4 == 0:
                value = struct.unpack_from("<I", data, literal)[0]
                if value in addresses:
                    target, thumb = addresses[value]
                    emit(target, "literal_load", file_offset=hex(pos), literal_offset=hex(literal),
                         register=reg, thumb_bit_set=thumb)
                    recent_loads[reg] = (pos, target, thumb, size, "literal_load")
        half = mov_half(first, second)
        # Known immediate redefinitions invalidate the paired-low hint. This
        # is still not complete clobber analysis or instruction decoding.
        imm = immediate(first, second)
        if imm:
            pending_low.pop(imm[0], None)
            recent_loads.pop(imm[0], None)
        if half:
            reg, value, high = half
            recent_loads.pop(reg, None)
            if not high:
                pending_low[reg] = (pos, value)
            else:
                low = pending_low.pop(reg, None)
                if low and 4 <= pos - low[0] <= WINDOW:
                    address = low[1] | value << 16
                    if address in addresses and reg != 15:
                        target, thumb = addresses[address]
                        emit(target, "materialized_address", movw_offset=hex(low[0]),
                             movt_offset=hex(pos), register=reg, thumb_bit_set=thumb)
                        recent_loads[reg] = (pos, target, thumb, 4, "movw_movt")
        indirect = register_branch(first)
        if indirect:
            reg, kind = indirect
            candidate = recent_loads.get(reg)
            if candidate and candidate[2] and candidate[3] <= pos - candidate[0] <= WINDOW:
                emit(candidate[1], "nearby_register_branch", file_offset=hex(pos),
                     source_offset=hex(candidate[0]), source_kind=candidate[4],
                     register=reg, kind=kind)

    return {"known_direct_call_controls": {hex(k): v for k, v in controls.items()},
            "all_known_direct_call_controls_hit": all(controls.values()),
            "candidate_limit_per_group": limit,
            "address_space": "pinned_static_base_0x49000",
            "groups": {name: {kind: {"total": totals[(target, kind)],
                                      "truncated": totals[(target, kind)] > limit,
                                      "candidates": rows[(target, kind)]}
                              for kind in KINDS}
                       for target, name in TARGETS.items()}}


def audit(image):
    with Path(image).open("rb") as stream:
        data = stream.read(IMAGE_SIZE + 1)
    if len(data) != IMAGE_SIZE or hashlib.sha256(data).hexdigest() != IMAGE_SHA256:
        raise ValueError("Not the pinned expanded 50.41.1.0 reference image")
    return {"status": "dispatch_candidates_only", "image_sha256": IMAGE_SHA256,
            "runtime_mapping_verified": False, "dispatch_table_verified": False,
            "complete_writer_inventory": False, "absence_proven": False,
            "scan": scan_dispatch(data)}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", required=True, type=Path)
    args = parser.parse_args(argv)
    print(json.dumps(audit(args.image), indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

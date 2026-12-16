"""Bounded, read-only Thumb encoding search for unresolved revision writers.

Matches are candidate locations, not instruction boundaries or proven data
flow. The reference image is never changed or emitted. No BLE operations.
"""
import argparse
from collections import defaultdict, deque
import hashlib
import json
from pathlib import Path
import struct

IMAGE_SIZE = 1734960
IMAGE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
STATIC_BASE = 0x49000
REVISIONS = (16, 17, 18, 19, 20, 21, 22, 24, 25, 26, 28)
CONTROLS = {16: (0x4F9C8, 0x4FA04), 17: (0x4F83A, 0x4F86A),
            18: (0x4F294, 0x4F330), 20: (0x4F56C, 0x4F5A6),
            21: (0x4F694, 0x4F6CC), 22: (0x4F7E0, 0x4F83A),
            26: (0x4F79E, 0x4F7E0)}
# Direct Thumb calls, not the incomplete Ghidra xref index.
METADATA_INITIALIZER = 0x4FBFC
METADATA_CALL_CONTROLS = {0x4FC62: 18, 0x4FD7C: 20, 0x4FE9C: 21,
                          0x4FFBC: 22, 0x500E2: 26, 0x50208: 16, 0x50322: 17}
BRANCH_TARGETS = {0x4A4EC: "format1_envelope", 0x4F294: "r18_writer",
                  0x4F79E: "r26_writer", 0x4F7E0: "r22_writer",
                  0x60314: "spectral_processing", 0x628E0: "spectral_combiner",
                  0x6B074: "spectral_result", METADATA_INITIALIZER: "record_metadata",
                  0x12694: "record_payload_checksum", 0x4F56C: "r20_writer",
                  0x4F694: "r21_writer", 0x4F9C8: "r16_writer",
                  0x4F83A: "r17_writer"}
LIMIT = 128
WINDOW = 64


def immediate(first, second):
    """Recognize MOVS imm8, unrotated MOV.W imm8 and MOVW imm16."""
    if first & 0xF800 == 0x2000:
        return (first >> 8) & 7, first & 255, 2
    if second is None:
        return None
    if first == 0xF04F and second & 0xF000 == 0:
        return (second >> 8) & 15, second & 255, 4
    if first & 0xFBF0 == 0xF240 and second & 0x8000 == 0:
        value = ((first & 15) << 12 | ((first >> 10) & 1) << 11
                 | ((second >> 12) & 7) << 8 | second & 255)
        return (second >> 8) & 15, value, 4
    return None


def store(first, second):
    """Return (width, source register, base register, offset, size)."""
    kind = first & 0xF800
    if kind in (0x7000, 0x8000):
        width = 1 if kind == 0x7000 else 2
        return width, first & 7, (first >> 3) & 7, ((first >> 6) & 31) * width, 2
    kind = first & 0xFFF0
    if second is not None and kind in (0xF880, 0xF8A0) and first & 15 != 15:
        return (1 if kind == 0xF880 else 2), second >> 12, first & 15, second & 0xFFF, 4
    return None


def branch_target(pos, first, second):
    """Decode only Thumb-2 BL / unconditional B.W immediate shapes."""
    if second is None or first & 0xF800 != 0xF000:
        return None
    kind = second & 0xD000
    if kind not in (0x9000, 0xD000):
        return None
    s = (first >> 10) & 1
    i1 = 1 ^ (((second >> 13) & 1) ^ s)
    i2 = 1 ^ (((second >> 11) & 1) ^ s)
    delta = s << 24 | i1 << 23 | i2 << 22 | (first & 0x3FF) << 12 | (second & 0x7FF) << 1
    if s:
        delta -= 1 << 25
    return pos + 4 + delta, "bl" if kind == 0xD000 else "b.w"


def scan_candidates(data, *, limit=LIMIT):
    if type(limit) is not int or not 1 <= limit <= LIMIT:
        raise ValueError("invalid candidate limit")
    recent = deque()
    rows = defaultdict(list)
    totals = defaultdict(int)
    controls = dict.fromkeys(CONTROLS, 0)
    metadata_controls = dict.fromkeys(METADATA_CALL_CONTROLS, False)

    def emit(key, record):
        totals[key] += 1
        if len(rows[key]) < limit:
            rows[key].append(record)

    for pos in range(0, len(data) - 1, 2):
        first = struct.unpack_from("<H", data, pos)[0]
        second = struct.unpack_from("<H", data, pos + 2)[0] if pos + 4 <= len(data) else None
        while recent and pos - recent[0][0] > WINDOW:
            recent.popleft()
        imm = immediate(first, second)
        if imm:
            reg, val, size = imm
            # Keep all nearby register definitions, not just matching values.
            recent.append((pos, reg, val, size))
        st = store(first, second)
        if st:
            width, reg, base, disp, size = st
            if (width == 1 and disp in (1, 9)) or (width == 2 and disp in (0, 8)):
                # Most recent recognized definition of this source register.
                # Other unrecognized instructions can still clobber it.
                definition = next((x for x in reversed(recent)
                                   if x[1] == reg and x[0] + x[3] <= pos), None)
                if definition:
                    origin, _, value, _ = definition
                    if width == 1 and value in REVISIONS:
                        rev, packed = value, False
                    elif width == 2 and value & 255 in (0x2B, 0x2F) and value >> 8 in REVISIONS:
                        rev, packed = value >> 8, True
                    else:
                        rev = None
                    if rev is not None:
                        frame_relative = disp in (8, 9)
                        control = CONTROLS.get(rev)
                        if frame_relative and control and control[0] <= pos < control[1]:
                            controls[rev] += 1
                        key = f"r{rev}_{'frame' if frame_relative else 'inner'}"
                        emit(key, {"store_file_offset": hex(pos),
                                   "static_address": hex(STATIC_BASE + pos),
                                   "constant_file_offset": hex(origin), "constant": hex(value),
                                   "store_encoding": data[pos:pos + size].hex(),
                                   "base_register": base, "value_register": reg,
                                   "displacement": disp, "packed_route_revision": packed})
        b = branch_target(pos, first, second)
        if b and b[0] in BRANCH_TARGETS:
            target, kind = b
            emit("branch_" + BRANCH_TARGETS[target], {"file_offset": hex(pos),
                 "static_address": hex(STATIC_BASE + pos), "kind": kind,
                 "target_file_offset": hex(target), "encoding": data[pos:pos + 4].hex()})
            if target == METADATA_INITIALIZER and kind == "bl":
                definition = next((x for x in reversed(recent)
                                   if x[1] == 1 and x[0] + x[3] <= pos), None)
                revision = definition[2] if definition else None
                if pos in metadata_controls:
                    metadata_controls[pos] = revision == METADATA_CALL_CONTROLS[pos]
                group = f"r{revision}_metadata_arg" if revision in REVISIONS else "unknown_metadata_arg"
                emit(group, {"call_file_offset": hex(pos), "revision_candidate": revision,
                             "constant_file_offset": hex(definition[0]) if definition else None,
                             "known_call_control": pos in metadata_controls})
    keys = [f"r{r}_{kind}" for r in REVISIONS for kind in ("frame", "inner")]
    keys += ["branch_" + name for name in BRANCH_TARGETS.values()]
    keys += [f"r{r}_metadata_arg" for r in REVISIONS] + ["unknown_metadata_arg"]
    return {"positive_control_candidate_counts": {str(k): v for k, v in controls.items()},
            "all_positive_controls_hit": all(controls.values()),
            "metadata_call_controls": {hex(k): v for k, v in metadata_controls.items()},
            "all_metadata_call_controls_hit": all(metadata_controls.values()),
            "candidate_limit_per_kind": limit,
            "groups": {k: {"total": totals[k], "truncated": totals[k] > limit,
                           "candidates": rows[k]} for k in keys}}


def audit(image):
    with Path(image).open("rb") as stream:
        data = stream.read(IMAGE_SIZE + 1)
    if len(data) != IMAGE_SIZE or hashlib.sha256(data).hexdigest() != IMAGE_SHA256:
        raise ValueError("Not the pinned expanded 50.41.1.0 reference image")
    return {"status": "encoding_candidates_only", "image_sha256": IMAGE_SHA256,
            "runtime_mapping_verified": False, "serializer_verified": False,
            "absence_proven": False, "installed_firmware_equivalence_verified": False,
            "scan": scan_candidates(data)}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", required=True, type=Path)
    args = parser.parse_args(argv)
    print(json.dumps(audit(args.image), indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

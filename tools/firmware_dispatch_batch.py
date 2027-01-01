"""Read-only, pinned-image batch for unresolved packet-writer discovery.

The output contains static encoding candidates, not a verified dispatch table.
No firmware, device, or repository mutation is performed.
"""
import argparse
import hashlib
import json
from pathlib import Path
import struct

IMAGE_SHA256 = '74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80'
IMAGE_SIZE = 1734960
CHECKSUM_TARGET = 0x12694
MAX_LIMIT = 128
# All 12 call sites confirmed by direct Thumb; Ghidra indexed only seven.
# Roles describe the inspected call sites, not every caller of the helper.
CHECKSUM_CONTROLS = {
    0x30A2E: ('storage_header_validation', 'e1f731fe'),
    0x33FB6: ('storage_header_writer', 'def76dfb'),
    0x345CC: ('event_family_0x30_0x32_0x36', 'def762f8'),
    0x4A540: ('format1_generic_envelope', 'c8f7a8f8'),
    0x4A5AC: ('format2_generic_envelope', 'c8f772f8'),
    0x4FC92: ('r18_wrapper', 'c2f7fffc'),
    0x4FDAC: ('r20_wrapper', 'c2f772fc'),
    0x4FECC: ('r21_wrapper', 'c2f7e2fb'),
    0x4FFE8: ('r22_wrapper', 'c2f754fb'),
    0x5010A: ('r26_wrapper', 'c2f7c3fa'),
    0x50240: ('r16_wrapper', 'c2f728fa'),
    0x5034E: ('r17_wrapper', 'c2f7a1f9'),
}


def checksum_call_census(data: bytes, *, limit: int = 32) -> dict:
    """Search halfword-aligned BL/B.W encodings, with exact known controls.

    A non-control match needs executable context verification. Embedded data,
    overlapping halfwords and unrecognized indirect calls remain limitations.
    Control verification and totals are independent of the retention limit.
    """
    if type(limit) is not int or not 1 <= limit <= MAX_LIMIT:
        raise ValueError('invalid candidate limit')
    known = {hex(pos): {'role': role, 'matched': False}
             for pos, (role, _) in CHECKSUM_CONTROLS.items()}
    candidates = []
    total = unknown = 0
    for pos in range(0, len(data) - 3, 2):
        first, second = struct.unpack_from('<HH', data, pos)
        kind = second & 0xD000
        if first & 0xF800 != 0xF000 or kind not in (0x9000, 0xD000):
            continue
        s = (first >> 10) & 1
        i1 = 1 ^ (((second >> 13) & 1) ^ s)
        i2 = 1 ^ (((second >> 11) & 1) ^ s)
        delta = s << 24 | i1 << 23 | i2 << 22 | (first & 0x3FF) << 12 | (second & 0x7FF) << 1
        if s:
            delta -= 1 << 25
        if pos + 4 + delta != CHECKSUM_TARGET:
            continue
        total += 1
        encoded = data[pos:pos + 4].hex()
        control = CHECKSUM_CONTROLS.get(pos)
        if control and encoded == control[1] and kind == 0xD000:
            known[hex(pos)]['matched'] = True
            continue
        unknown += 1
        if len(candidates) < limit:
            candidates.append({'file_offset': hex(pos), 'encoding': encoded,
                               'kind': 'bl' if kind == 0xD000 else 'b.w',
                               'at_control_offset_with_different_encoding': control is not None})
    return {'total_candidate_calls': total,
            'known_controls': known,
            'all_known_controls_matched': all(row['matched'] for row in known.values()),
            'unclassified_candidate_count': unknown,
            'unclassified_candidates_truncated': unknown > limit,
            'unclassified_candidates': candidates}


def load_pinned_image(image: Path) -> bytes:
    with image.open('rb') as stream:
        data = stream.read(IMAGE_SIZE + 1)
    if len(data) != IMAGE_SIZE or hashlib.sha256(data).hexdigest() != IMAGE_SHA256:
        raise ValueError('Not the pinned expanded 50.41.1.0 reference image')
    return data



# Narrow, independently disassembled reference-image candidate reviews.
# Do not suppress raw census matches: exact context is required and a
# rejected encoding candidate is not proof that a revision is absent.
REVISION_CONTEXT_REVIEWS = {
    ("r19_frame", 0x8FCC4): {
        "constant_offset": 0x8FCB6, "context_offset": 0x8FCB6,
        "context_hex": "13238df80030ab788df808306b788df80930",
        "status": "rejected_constant_flow",
        "reason": "r3 is overwritten by ldrb [r5,#1] before the candidate store",
    },
    ("r28_inner", 0x6489C): {
        "constant_offset": 0x6487E, "context_offset": 0x6487C,
        "context_hex": "d7f81c24f7ee000a2b460df25c611030fdf750fd0af224494ff4807229460df25c70",
        "status": "rejected_overlapping_halfword",
        "reason": "both apparent constant and store are second halfwords of aligned Thumb-2 instructions",
    },
    ("r24_inner", 0x9B5A2): {
        "constant_offset": 0x9B59C, "context_offset": 0x9B590,
        "context_hex": "4f4a50791a21002800f08880182011700021507051710121d170",
        # Same literal RAM structure initialized at 0x9b312 and read by
        # the per-position output loop. The candidate byte is decremented
        # until zero, independently of its neighbor. Require every fragment.
        "additional_contexts": (
            (0x9B312, "404bdfed406a1c7101225a719a717268dc71b2f900009c7007ee900ab8eee77a642127ee267a1970bdeec77a5970dc70"),
            (0x9B414, "30c01110"),
            (0x9B4C8, "814c"),
            (0x9B6D0, "30c01110"),
            (0x9B98A, "63780bb1013bdbb2637023780bb1013bdbb22370a3780bb1013bdbb2a370"),
        ),
        "status": "rejected_countdown_state",
        "reason": "same RAM byte initialized to 100, assigned 24 and decremented until zero; not a packet revision field",
    },
}
ADDITIONAL_CHECKSUM_CONTEXTS = {
    0x30378: ("e2f78cf9", "copied_buffer_checksum", "source object and downstream use unresolved"),
    0x3062C: ("e2f732f8", "fixed_16_byte_checksum", "observed halfword 0x002f at object+0x50; not an R28 assignment"),
    0x34938: ("ddf7acfe", "bounded_frame_update_checksum", "length minus four bounded to 64, CRC written after payload"),
    0x34A02: ("ddf747fe", "bounded_frame_validation_checksum", "length minus four bounded to 64, compares existing CRC"),
    0x34B7A: ("ddf78bfd", "type_0x32_frame_checksum", "inner type 0x32 set at 0x34b50"),
    0x4A474: ("c8f70ef9", "generic_frame_validation_checksum", "header CRC and payload CRC compared"),
    0x4C50A: ("c6f7c3f8", "type_0x28_fixed_record_checksum", "type/revision halfword 0x0228 written at object+0xc; exact role unresolved"),
}


def review_pinned_candidates(data, revision, checksum):
    """Annotate retained raw candidates only; never qualify a serializer.

    Called by run_batch after full-image identity verification. Exact short
    context checks keep annotations fail-closed even in fixture tests.
    Unknown or omitted candidates remain unreviewed.
    """
    revision_rows = []
    for group, result in revision["groups"].items():
        if not group.startswith(("r19_", "r24_", "r25_", "r28_")):
            continue
        for row in result.get("candidates", []):
            offset = row.get("store_file_offset")
            if offset is None:
                continue
            evidence = REVISION_CONTEXT_REVIEWS.get((group, int(offset, 16)))
            status = "unreviewed"
            reason = "no matching reviewed instruction context"
            if evidence is not None:
                start = evidence["context_offset"]
                expected = bytes.fromhex(evidence["context_hex"])
                if (row.get("constant_file_offset") == hex(evidence["constant_offset"])
                        and data[start:start+len(expected)] == expected
                        and all(data[pos:pos+len(bytes.fromhex(encoded))] == bytes.fromhex(encoded)
                                for pos, encoded in evidence.get("additional_contexts", ()))):

                    status, reason = evidence["status"], evidence["reason"]
            revision_rows.append({"group": group, "store_file_offset": offset,
                                  "status": status, "reason": reason})
    checksum_rows = []
    for row in checksum["unclassified_candidates"]:
        offset = int(row["file_offset"], 16)
        evidence = ADDITIONAL_CHECKSUM_CONTEXTS.get(offset)
        if evidence and row["encoding"] == evidence[0] and data[offset:offset+4].hex() == evidence[0]:
            checksum_rows.append({"file_offset": row["file_offset"],
                                  "status": "direct_call_reviewed", "role": evidence[1],
                                  "observation": evidence[2]})
        else:
            checksum_rows.append({"file_offset": row["file_offset"], "status": "unreviewed"})
    return {"revision_candidates": revision_rows, "checksum_candidates": checksum_rows,
            "rejected_revision_candidates": sum(r["status"].startswith("rejected_") for r in revision_rows),
            "reviewed_additional_checksum_calls": sum(r["status"] == "direct_call_reviewed" for r in checksum_rows),
            "serializer_verified": False, "absence_proven": False}


def run_batch(image: Path, *, limit: int = 32) -> dict:
    from tools.firmware_revision_writer_scan import scan_candidates
    from tools.firmware_dispatch_reference_scan import scan_dispatch

    data = load_pinned_image(image)
    checksum = checksum_call_census(data, limit=limit)
    revision = scan_candidates(data, limit=limit)
    dispatch = scan_dispatch(data, limit=limit)
    reviews = review_pinned_candidates(data, revision, checksum)
    # Return aggregate coverage of all groups and retain full candidates
    # for the four outstanding revisions and unknown metadata arguments.
    priority = tuple(f'r{r}_' for r in (19, 24, 25, 28))
    groups = revision['groups']
    revision['groups'] = {
        name: row if name.startswith(priority) or name == 'unknown_metadata_arg'
        else {k: v for k, v in row.items() if k != 'candidates'}
        for name, row in groups.items()
    }
    return {'status': 'static_candidates_only', 'image_sha256': IMAGE_SHA256,
            'image_bytes': IMAGE_SIZE, 'candidate_limit_per_group': limit,
            'runtime_mapping_verified': False, 'serializer_verified': False,
            'absence_proven': False, 'installed_firmware_equivalence_verified': False,
            'checksum_call_census': checksum, 'revision_scan': revision,
            'candidate_context_reviews': reviews,
            'dispatch_scan': dispatch}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--image', required=True, type=Path)
    parser.add_argument('--limit', type=int, default=32)
    args = parser.parse_args(argv)
    print(json.dumps(run_batch(args.image, limit=args.limit), indent=2))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

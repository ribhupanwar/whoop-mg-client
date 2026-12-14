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


def run_batch(image: Path, *, limit: int = 32) -> dict:
    from tools.firmware_revision_writer_scan import scan_candidates
    from tools.firmware_dispatch_reference_scan import scan_dispatch

    data = load_pinned_image(image)
    checksum = checksum_call_census(data, limit=limit)
    revision = scan_candidates(data, limit=limit)
    dispatch = scan_dispatch(data, limit=limit)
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

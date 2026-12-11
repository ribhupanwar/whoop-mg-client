#!/usr/bin/env python3
"""Attribute conflicting frame identities to the capture files that produced them.

A "conflicting identity" is two CRC-valid frames that share packet type,
revision, unix, subsecond and record index but carry different payload bytes.
This tool answers *why* rather than just counting them: it records which capture
file each variant came from, which byte offsets differ, and whether the
delivered record counts (accel/gyro) differ.

Usage:
    python tools/conflict_forensics.py --capture-root DIR [DIR...] [--recursive] \
        --revision 21 --limit-groups 8
"""

from __future__ import annotations

import argparse
import hashlib
import sys
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from whoop.revision_verification import CaptureReplay  # noqa: E402

IGNORE_TYPE = False


def u16(b, i):
    return b[i] | (b[i + 1] << 8)


def u32(b, i):
    return u16(b, i) | (u16(b, i + 2) << 16)


def digest(inner: bytes) -> bytes:
    return hashlib.blake2b(inner, digest_size=8).digest()


def discover(roots, recursive):
    files = []
    for root in roots:
        base = Path(root)
        if base.is_file():
            files.append(base)
            continue
        if not base.is_dir():
            continue
        files.extend(sorted(base.rglob("*.jsonl") if recursive else base.glob("*.jsonl")))
    return [f for f in files if f.is_file() and f.stat().st_size > 0]


def collect(roots, revision, recursive):
    """identity -> {digest -> (bytes, set(files))}"""
    index = defaultdict(dict)
    files = discover(roots, recursive)
    for path in files:
        replay = CaptureReplay()
        try:
            replay.ingest_file(path)
        except OSError:
            continue
        for frame in replay.frames:
            inner = frame.inner
            if len(inner) < 13 or inner[0] not in (0x2B, 0x2F) or inner[1] != revision:
                continue
            identity = ((inner[0] if not IGNORE_TYPE else -1), u32(inner, 7), u16(inner, 11), u32(inner, 3))
            entry = index[identity].setdefault(digest(inner), (inner, set()))
            entry[1].add(path.name)
    return index, files


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--capture-root", action="append", required=True)
    parser.add_argument("--revision", type=int, default=21)
    parser.add_argument("--recursive", action="store_true")
    parser.add_argument("--limit-groups", type=int, default=8)
    parser.add_argument("--ignore-packet-type", action="store_true",
                        help="reproduce the verification-harness identity, which omits "
                             "the packet type and therefore conflates live 0x2B and "
                             "historical 0x2F deliveries of the same record")
    args = parser.parse_args(argv)
    global IGNORE_TYPE
    IGNORE_TYPE = args.ignore_packet_type

    index, files = collect(args.capture_root, args.revision, args.recursive)
    conflicting = {k: v for k, v in index.items() if len(v) > 1}
    print(f"files={len(files)} revision={args.revision} identities={len(index)} "
          f"conflicting={len(conflicting)}")
    if not conflicting:
        return 0

    variant_hist = Counter(len(v) for v in conflicting.values())
    print(f"variants per conflicting identity: {dict(sorted(variant_hist.items()))}")

    offset_counter = Counter()
    type_counter = Counter()
    count_counter = Counter()
    file_pair = Counter()
    for _, variants in conflicting.items():
        keys = list(variants)
        first = variants[keys[0]][0]
        types = {f"0x{variants[k][0][0]:02X}" for k in keys}
        type_counter[tuple(sorted(types))] += 1
        counts = {(tuple(sorted({u16(variants[k][0], 16) for k in keys})),
                   tuple(sorted({u16(variants[k][0], 622) for k in keys})))} if False else None
        accel = tuple(sorted({u16(variants[k][0], 16) for k in keys}))
        gyro = tuple(sorted({u16(variants[k][0], 622) for k in keys}))
        count_counter[(accel, gyro)] += 1
        for other in keys[1:]:
            b = variants[other][0]
            for i in range(min(len(first), len(b))):
                if first[i] != b[i]:
                    offset_counter[i] += 1
        owners = tuple(sorted({f for k in keys for f in variants[k][1]}))
        if len(owners) == 2:
            file_pair[owners] += 1

    print(f"  packet types: {dict(type_counter)}")
    print(f"  (accelCounts, gyroCounts): {dict(count_counter)}")
    print(f"  top differing offsets: {offset_counter.most_common(20)}")
    print(f"  conflicting pairs by file: {[ (k, v) for k, v in file_pair.most_common(6) ]}")

    shown = 0
    for identity, variants in conflicting.items():
        shown += 1
        if shown > args.limit_groups:
            break
        keys = list(variants)
        first = variants[keys[0]][0]
        print(f"\n  identity type=0x{identity[0]:02X} unix={identity[1]} "
              f"subsec={identity[2]} seq={identity[3]} variants={len(keys)}")
        for k in keys[:3]:
            inner, owners = variants[k]
            print(f"    variant len={len(inner)} accel={u16(inner, 16)} gyro={u16(inner, 622)} "
                  f"files={sorted(owners)[:3]}")
            print(f"      head={inner[:24].hex()}")
        a = variants[keys[0]][0]
        for k in keys[1:3]:
            b = variants[k][0]
            diffs = [i for i in range(min(len(a), len(b))) if a[i] != b[i]]
            print(f"    diff vs first: count={len(diffs)} offsets={diffs[:24]}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

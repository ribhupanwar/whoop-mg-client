"""Offline, read-only MG capture qualification; never emits workout labels.

Run from repository root: python -m tools.benchmark_activity_mg_capture CAPTURE.jsonl
The caller keeps raw captures private. Output contains aggregate counts only.
"""
import argparse
from collections import Counter, defaultdict
import json
import math
import struct
import zlib

from whoop.accuracy.activity_hybrid import qualified_r21_features
from whoop.accuracy.r21_continuity import audit_live_r21_continuity

CHANNELS = {"fd4b0003_cmd", "fd4b0004_evt", "fd4b0005_data"}


def crc16(data):
    crc = 0xFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ (0xA001 if crc & 1 else 0)
    return crc


def reassemble(rows):
    """Strict inbound AA01 only; fail closed on missing, corrupt or opaque bytes."""
    pending = defaultdict(bytearray)
    frames = []
    logged = []
    for row in rows:
        if row.get("type") == "frame":
            f = row["frame"]
            if f["char"] in CHANNELS:
                logged.append((f["char"], bytes.fromhex(f["inner"])))
        if row.get("type") != "chunk" or row.get("char") not in CHANNELS:
            continue
        key = row["char"]
        chunk = bytes.fromhex(row["chunk"])
        if len(chunk) != row["len"]:
            raise ValueError("chunk length mismatch")
        b = pending[key]
        b.extend(chunk)
        while len(b) >= 8:
            declared = int.from_bytes(b[2:4], "little")
            if (b[:2] != b"\xaa\x01" or b[4:6] != b"\x01\x00"
                    or declared < 8 or declared % 4 or declared + 8 > 65535
                    or crc16(b[:6]) != int.from_bytes(b[6:8], "little")):
                raise ValueError("invalid or unsupported inbound envelope")
            total = declared + 8
            if len(b) < total:
                break
            inner = bytes(b[8:total-4])
            if zlib.crc32(inner) != int.from_bytes(b[total-4:total], "little"):
                raise ValueError("payload CRC mismatch")
            del b[:total]
            frames.append((key, inner))
    if any(pending.values()):
        raise ValueError("incomplete inbound tail")
    if frames != logged:
        raise ValueError("raw chunks and logged frames disagree")
    return frames


def report(rows):
    frames = reassemble(rows)
    blocks = [b for _, b in frames if b[:2] == b"\x2b\x15"]
    if any(len(b) != 1232 for b in blocks):
        raise ValueError("unexpected live R21 length")
    counts = [(struct.unpack_from("<H", b, 16)[0],
               struct.unpack_from("<H", b, 622)[0]) for b in blocks]
    if any(a > 100 or g > 100 or not (a or g) for a, g in counts):
        raise ValueError("invalid IMU sample counts")
    headers = [struct.unpack_from("<IIH", b, 3) for b in blocks]
    seconds = sum(y[1] == x[1]+1 and y[2] == x[2] for x, y in zip(headers, headers[1:]))
    sequential = sum(y[0] == (x[0]+1) % 2**32 for x, y in zip(headers, headers[1:]))
    rails = [0, 0]
    for b, (a, g) in zip(blocks, counts):
        for k, (n, offsets) in enumerate(((a, (20, 220, 420)), (g, (632, 832, 1032)))):
            axes = [struct.unpack_from(f"<{n}h", b, o) for o in offsets]
            rails[k] += sum(any(v in (-32768, 32767) for v in triple) for triple in zip(*axes))
    windows = []
    for i in range(max(0, len(blocks)-9)):
        f = qualified_r21_features(blocks[i:i+10])
        if f is not None:
            if len(f) != 32 or not all(map(math.isfinite, f)):
                raise ValueError("invalid hybrid descriptor")
            windows.append(i)
    # Count disjoint windows greedily; overlapping windows are not independent.
    disjoint = 0
    next_start = 0
    for i in windows:
        if i >= next_start:
            disjoint += 1
            next_start = i+10
    types = Counter(b[0] for _, b in frames)
    return {"crc_valid_frames": len(frames), "live_r21_frames": len(blocks),
            "strict_input_continuity": audit_live_r21_continuity(blocks),
            "historical_v18_frames": sum(b[:2] == b"\x2f\x12" for _, b in frames),
            "type51_frames": types[51], "type52_frames": types[52],
            "accel_vectors": sum(a for a, _ in counts), "gyro_vectors": sum(g for _, g in counts),
            "accel_rail_vectors": rails[0], "gyro_rail_vectors": rails[1],
            "full_six_axis_frames": counts.count((100, 100)),
            "contiguous_timestamp_pairs": seconds, "consecutive_index_pairs": sequential,
            "candidate_windows": max(0, len(blocks)-9), "qualified_windows": len(windows),
            "disjoint_qualified_windows": disjoint, "descriptor_size": 32,
            "classification": "not_run_no_validated_mg_domain_model", "workouts_persisted": 0}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture")
    args = parser.parse_args()
    with open(args.capture, encoding="utf-8") as f:
        print(json.dumps(report(json.loads(line) for line in f if line.strip()), indent=2))


if __name__ == "__main__":
    main()

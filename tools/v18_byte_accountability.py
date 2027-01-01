"""Exact byte-offset accountability for CRC-verified historical records.

Phase 2 of the byte-coverage audit. For every revision that appears in retained
physical captures, this reports - for each inner byte offset - whether any
decoder reads it, and what the observed value distribution is.

The point is to stop guessing: an offset that is constant across every capture
is padding or a fixed header, an offset that varies is carrying something, and a
4-byte group whose high byte lands in a plausible IEEE-754 exponent range is a
float candidate. Nothing here is promoted to a decoded field; it only produces
evidence to justify (or refuse) a decoder change.

Usage:
    python tools/v18_byte_accountability.py --json scratch/v18_bytes.json
"""

from __future__ import annotations

import argparse
import json
import os
import struct
import sys
from collections import Counter
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if REPO_ROOT not in sys.path:
    sys.path.insert(0, REPO_ROOT)

from tools.protocol_census import iter_file  # noqa: E402

# Which inner offsets the current Swift `V18Decoder` actually reads, and under
# what name. Mirrors ios/Strap/Protocol/V18Record.swift plus BandRecordHeader.
V18_DECODED: Dict[int, str] = {
    0: "packetType",
    1: "revision",
    2: "header.flags",
    3: "header.recordIndex[0]",
    4: "header.recordIndex[1]",
    5: "header.recordIndex[2]",
    6: "header.recordIndex[3]",
    7: "header.unix[0]",
    8: "header.unix[1]",
    9: "header.unix[2]",
    10: "header.unix[3]",
    11: "header.subsecQ15[0]",
    12: "header.subsecQ15[1]",
    14: "heartRate",
    15: "rrDeclaredCount",
    25: "cardiacFlags",
    28: "hrQualityFlags",
    29: "heartRateAlt",
    33: "dynamicAccelG[0]",
    34: "dynamicAccelG[1]",
    35: "dynamicAccelG[2]",
    36: "dynamicAccelG[3]",
    37: "gravityX[0]",
    38: "gravityX[1]",
    39: "gravityX[2]",
    40: "gravityX[3]",
    41: "gravityY[0]",
    42: "gravityY[1]",
    43: "gravityY[2]",
    44: "gravityY[3]",
    45: "gravityZ[0]",
    46: "gravityZ[1]",
    47: "gravityZ[2]",
    48: "gravityZ[3]",
    49: "stepCounter[0]",
    50: "stepCounter[1]",
    51: "stepCadence",
    55: "activityClass",
    61: "tempAux1C[0]",
    62: "tempAux1C[1]",
    63: "tempAux2C[0]",
    64: "tempAux2C[1]",
    65: "skinTempC[0]",
    66: "skinTempC[1]",
    67: "statusWord[0]",
    68: "statusWord[1]",
    69: "statusWord1[0]",
    70: "statusWord1[1]",
    71: "statusWord2[0]",
    72: "statusWord2[1]",
    73: "sleepStateByte",
    74: "spo2CandidateRaw",
    100: "psnrB",
    101: "psnrA",
    105: "signalQualityLogVariance[0]",
    106: "signalQualityLogVariance[1]",
    107: "signalQualityLogVariance[2]",
    108: "signalQualityLogVariance[3]",
}
# 16..23 are the RR word slots: decoded only up to the declared beat count.
V18_RR_SLOTS = {16, 17, 18, 19, 20, 21, 22, 23}


@dataclass
class OffsetStats:
    values: Counter = field(default_factory=Counter)
    as_i8_min: int = 0
    as_i8_max: int = 0
    as_u8_min: int = 255
    as_u8_max: int = 0

    def add(self, byte: int) -> None:
        self.values[byte] += 1
        signed = byte - 256 if byte >= 128 else byte
        self.as_i8_min = min(self.as_i8_min, signed)
        self.as_i8_max = max(self.as_i8_max, signed)
        self.as_u8_min = min(self.as_u8_min, byte)
        self.as_u8_max = max(self.as_u8_max, byte)


def collect(revision: int, length: int, packet_types=(0x2F, 0x2B)):
    stats: List[OffsetStats] = [OffsetStats() for _ in range(length)]
    frames = 0
    for name in sorted(os.listdir(REPO_ROOT)):
        if not name.endswith(".jsonl"):
            continue
        path = os.path.join(REPO_ROOT, name)
        if os.path.getsize(path) == 0:
            continue
        obs, _ = iter_file(path)
        for o in obs:
            inner = o.inner
            if len(inner) != length or inner[0] not in packet_types or inner[1] != revision:
                continue
            frames += 1
            for i, byte in enumerate(inner):
                stats[i].add(byte)
    return frames, stats


def float_groups(frames_pathless: List[bytes]) -> None:
    raise NotImplementedError


def describe(stats: OffsetStats, total: int) -> dict:
    distinct = len(stats.values)
    top = stats.values.most_common(4)
    return {
        "distinct": distinct,
        "constant": distinct == 1,
        "zeroFraction": round(stats.values.get(0, 0) / total, 6) if total else 0.0,
        "minU8": stats.as_u8_min,
        "maxU8": stats.as_u8_max,
        "minI8": stats.as_i8_min,
        "maxI8": stats.as_i8_max,
        "top": [{"v": v, "n": n} for v, n in top],
    }


def group_float_evidence(frames: List[bytes], start: int) -> Optional[dict]:
    """Test whether inner[start:start+4] behaves like a little-endian float32."""
    plausible = 0
    finite = 0
    sample: List[float] = []
    for inner in frames:
        if len(inner) < start + 4:
            continue
        raw = struct.unpack_from("<I", inner, start)[0]
        value = struct.unpack("<f", struct.pack("<I", raw))[0]
        if value != value or value in (float("inf"), float("-inf")):
            continue
        finite += 1
        exponent = (raw >> 23) & 0xFF
        if 0 < exponent < 255:
            plausible += 1
        if len(sample) < 8:
            sample.append(round(value, 6))
    if not finite:
        return None
    return {"offset": start, "finiteFraction": round(finite / len(frames), 6),
            "normalExponentFraction": round(plausible / finite, 6), "sample": sample}


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="V18 byte accountability")
    parser.add_argument("--revision", type=int, default=18)
    parser.add_argument("--length", type=int, default=112)
    parser.add_argument("--json", default=None)
    args = parser.parse_args(argv)

    frames = 0
    stats: List[OffsetStats] = [OffsetStats() for _ in range(args.length)]
    raw_frames: List[bytes] = []
    for name in sorted(os.listdir(REPO_ROOT)):
        if not name.endswith(".jsonl"):
            continue
        path = os.path.join(REPO_ROOT, name)
        if os.path.getsize(path) == 0:
            continue
        obs, _ = iter_file(path)
        for o in obs:
            inner = o.inner
            if len(inner) != args.length or inner[0] not in (0x2F, 0x2B) or inner[1] != args.revision:
                continue
            frames += 1
            for i, byte in enumerate(inner):
                stats[i].add(byte)
            if len(raw_frames) < 20000:
                raw_frames.append(inner)

    print(f"revision {args.revision}: {frames} CRC-verified frames, {args.length} bytes each\n")
    print(f"{'off':>3} {'name':<30} {'dist':>5} {'min':>4} {'max':>4} {'zero%':>7}  top values")
    rows = []
    for i, st in enumerate(stats):
        d = describe(st, frames)
        name = V18_DECODED.get(i) or ("rrSlot" if i in V18_RR_SLOTS else "----")
        top = " ".join(f"{t['v']}x{t['n']}" for t in d["top"][:3])
        print(f"{i:>3} {name:<30} {d['distinct']:>5} {d['minU8']:>4} {d['maxU8']:>4} "
              f"{d['zeroFraction']*100:>6.1f}%  {top}")
        rows.append({"offset": i, "name": name, **d})

    print("\nFloat32 window evidence (normal exponent fraction >= 0.99 means the 4 bytes")
    print("almost always decode as an ordinary float, which is strong layout evidence):")
    float_rows = []
    for start in range(0, args.length - 3):
        ev = group_float_evidence(raw_frames, start)
        if ev and ev["normalExponentFraction"] >= 0.99:
            print(f"  [{start}:{start+4}] normal={ev['normalExponentFraction']:.4f} sample={ev['sample']}")
            float_rows.append(ev)

    if args.json:
        os.makedirs(os.path.dirname(os.path.abspath(args.json)) or ".", exist_ok=True)
        with open(args.json, "w", encoding="utf-8") as handle:
            json.dump({"revision": args.revision, "frames": frames, "bytes": rows,
                       "floatWindows": float_rows}, handle, indent=2)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

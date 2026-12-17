"""Compare Swift R21 decode + hybrid descriptor with Python, offline.

Run from repo root: python -m tools.benchmark_activity_mg_native_parity PRIVATE.jsonl
Requires swiftc. No model is fitted. Only aggregate results leave the CLI.
"""
import argparse
import json
import math
from pathlib import Path
import struct
import subprocess
import tempfile

from tools.benchmark_activity_mg_capture import reassemble
from whoop.accuracy.activity_hybrid import qualified_r21_features

ROOT = Path(__file__).resolve().parents[1]
MAX_BLOCKS = 3000
TOLERANCE = 1e-10
MARKER = "/// Bounded, historical rhythm candidate."


def compile_native(root, directory):
    # Isolate the unchanged Gen5IMUBuffer declaration from other app-only
    # types in the same file; no IMU or descriptor stubs. Fail if boundary moves.
    source = (root / "ios/Strap/Protocol/Gen5IMUBuffer.swift").read_text(encoding="utf-8")
    if source.count(MARKER) != 1:
        raise ValueError("IMU source boundary changed; inspect before replay")
    decoder = Path(directory) / "Gen5IMUBuffer.swift"
    decoder.write_text(source.split(MARKER)[0], encoding="utf-8")
    analysis = root / "ios/Strap/Analysis"
    binary = Path(directory) / "mg_parity"
    subprocess.run(["swiftc", str(decoder),
                    *(str(analysis / f) for f in ("FirmwareActivityFamilyReference.swift",
                       "MotionDirectionalReference.swift", "MotionHybridReference.swift")),
                    str(root / "tools/activity_mg_native_parity.swift"), "-o", str(binary)],
                   check=True, timeout=120)
    return binary


def expected_frame(b):
    if len(b) != 1232 or b[0] not in (43, 47) or b[1] != 21:
        return None
    a, g = struct.unpack_from("<H", b, 16)[0], struct.unpack_from("<H", b, 622)[0]
    if a > 100 or g > 100 or not (a or g):
        return None
    idx, unix, sub = struct.unpack_from("<IIH", b, 3)
    def axes(n, offsets, scale):
        return [[v*scale for v in struct.unpack_from(f"<{n}h", b, o)] for o in offsets]
    return dict(index=idx, unix=unix, subsecond=sub,
                accel=axes(a, (20, 220, 420), 1/4096), gyro=axes(g, (632, 832, 1032), 2000/32768))


def compare(binary, blocks):
    if len(blocks) > MAX_BLOCKS:
        raise ValueError("capture exceeds offline replay limit")
    result = subprocess.run([str(binary)], input=json.dumps([list(b) for b in blocks]),
                            text=True, capture_output=True, check=True, timeout=120)
    native = json.loads(result.stdout)
    expected = [expected_frame(b) for b in blocks]
    if native["frames"] != expected:
        raise ValueError("native decoder mismatch")
    windows = [qualified_r21_features(blocks[i:i+10]) for i in range(max(0, len(blocks)-9))]
    if len(native["windows"]) != len(windows):
        raise ValueError("window count mismatch")
    matched = 0
    max_error = 0.0
    for a, b in zip(native["windows"], windows):
        if (a is None) != (b is None):
            raise ValueError("qualification mismatch")
        if a is None:
            continue
        if len(a) != 32 or len(b) != 32 or not all(map(math.isfinite, a+list(b))):
            raise ValueError("invalid descriptor")
        error = max(abs(x-y) for x, y in zip(a, b))
        if error > TOLERANCE:
            raise ValueError("descriptor mismatch")
        matched += 1
        max_error = max(max_error, error)
    return dict(frames=len(blocks), decoded=sum(b is not None for b in expected),
                scalar_samples=sum(sum(map(len, b["accel"]+b["gyro"])) for b in expected if b is not None),
                windows=len(windows), qualified=matched, rejected=len(windows)-matched,
                feature_values=32*matched, max_abs_error=max_error)


def self_test(binary):
    # Synthetic byte-level mutations, never edits to a user's capture.
    def block(i):
        b = bytearray(1232)
        b[:2] = b"\x2b\x15"
        struct.pack_into("<IIH", b, 3, i, 1000+i, 100)
        b[13:20] = bytes.fromhex("04640064000300")
        struct.pack_into("<HHBB", b, 620, 100, 100, 5, 2)
        for axis, offset in enumerate((20, 220, 420, 632, 832, 1032)):
            struct.pack_into("<100h", b, offset, *[(j*37+i*83+axis*19)%4000-2000 for j in range(100)])
        return bytes(b)
    base = [block(i) for i in range(10)]
    cases = [("valid", base, 1), ("empty", [], 0), ("gap", base[:5]+[block(i) for i in range(6,11)], 0),
             ("duplicate", base[:5]+base[4:9], 0)]
    for name, offset, value in (("wrong_revision", 1, 20), ("wrong_route", 0, 51),
                                ("gyro_partial", 622, 99), ("config", 624, 4), ("rate", 14, 50),
                                ("subsecond", 11, 101), ("rail", 633, 128)):
        mutated = bytearray(base[4])
        mutated[offset] = value
        if name == "rail":
            mutated[632] = 0
        cases.append((name, base[:4]+[bytes(mutated)]+base[5:], 0))
    for name, blocks, wanted in cases:
        if compare(binary, blocks)["qualified"] != wanted:
            raise ValueError("synthetic case failed: " + name)
    return len(cases)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("captures", nargs="*")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if not args.captures and not args.self_test:
        parser.error("supply private captures or --self-test")
    with tempfile.TemporaryDirectory(prefix="strap_mg_parity_") as d:
        binary = compile_native(ROOT, d)
        out = {"classification": "not_run_no_validated_mg_domain_model", "captures": []}
        if args.self_test:
            out["synthetic_cases_passed"] = self_test(binary)
        for path in args.captures:
            with open(path, encoding="utf-8") as f:
                frames = reassemble(json.loads(line) for line in f if line.strip())
            blocks = [b for _, b in frames if b[:2] == b"\x2b\x15"]
            out["captures"].append({"crc_valid_frames": len(frames), **compare(binary, blocks)})
        print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()

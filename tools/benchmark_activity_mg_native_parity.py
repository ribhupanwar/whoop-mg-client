"""Compare Swift R21/R18/R22 decode and the R21 hybrid descriptor with Python, offline.

Run from repo root: python -m tools.benchmark_activity_mg_native_parity PRIVATE.jsonl
Requires swiftc. No model is fitted. Default output is aggregate, with optional local private feature export.
"""
import argparse
import base64
from collections import Counter
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import tempfile

from tools.benchmark_activity_mg_capture import reassemble
from whoop.accuracy.activity_hybrid import R21_HYBRID_DOMAIN, qualified_r21_features
from whoop.framing import GEN5_PROFILE, FrameReassembler
from whoop.records import decode_v18, decode_v21, decode_v22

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
    protocol = root / "ios/Strap/Protocol"
    hardware = (root / "ios/Strap/Band/BandHardwareEventDecoder.swift").read_text(encoding="utf-8")
    boundary = "/// Decoded hardware event"
    if hardware.count(boundary) != 1:
        raise ValueError("WristContactState source boundary changed")
    wrist = Path(directory) / "WristContactState.swift"
    wrist.write_text(hardware.split(boundary)[0], encoding="utf-8")
    subprocess.run(["swiftc", "-module-cache-path", str(Path(directory) / "cache"), str(decoder), str(wrist),
                    *(str(protocol / f) for f in ("V18Record.swift", "Gen5V22Record.swift")),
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


def candidate(b):
    return len(b) >= 2 and b[0] in (43, 47) and b[1] == 21


def mixed_fields(b):
    def head(h):
        return dict(index=h.record_index, unix=h.unix, subsecond=h.subsec_q15)

    r18 = decode_v18(b)
    r22 = decode_v22(b)
    tag = r22.tag6_wire_fields if r22 else None
    r18_fields = (dict(**head(r18.header), acceleration=r18.dynamic_accel_g,
                       spectralBin=r18.spectral_peak_bin, spectralCPM=r18.spectral_peak_cpm,
                       cadencePeriodRaw=b[51] if len(b) > 51 else None) if r18 else None)
    r22_fields = (dict(**head(r22.header), axes=[list(a) for a in tag.acceleration_g],
                       countersRaw=list(tag.axis_activity_counters_raw),
                       magnitudeDeltaG=tag.dynamic_accel_peak_jerk_g,
                       cadenceWordRaw=tag.suffix_halfword_raw) if tag is not None else None)
    return r18_fields, r22_fields


def compare(binary, blocks, feature_sink=None):
    if len(blocks) > MAX_BLOCKS:
        raise ValueError("capture exceeds offline replay limit")
    result = subprocess.run([str(binary)], input=json.dumps([list(b) for b in blocks]),
                            text=True, capture_output=True, check=True, timeout=120)
    native = json.loads(result.stdout)
    expected = [expected_frame(b) for b in blocks]
    if native["frames"] != expected:
        raise ValueError("native decoder mismatch")
    for b, wire in zip(blocks, expected):
        rec = decode_v21(b, lossless=True)
        if (rec is None) != (wire is None):
            raise ValueError("Python R21 decoder qualification mismatch")
        if rec and (rec.header.record_index, rec.unix, rec.header.subsec_q15,
                    [list(a) for a in zip(*rec.accel_g)] or [[], [], []],
                    [list(a) for a in zip(*rec.gyro_dps)] or [[], [], []]) != (
                    wire["index"], wire["unix"], wire["subsecond"], wire["accel"], wire["gyro"]):
            raise ValueError("Python R21 decoder scaling or header mismatch")

    mixed = [mixed_fields(b) for b in blocks]
    for j, kind in enumerate(("r18", "r22")):
        if len(native[kind]) != len(mixed):
            raise ValueError("mixed row count mismatch")
        for row, pair in zip(native[kind], mixed):
            want = pair[j]
            if (row is None) != (want is None):
                raise ValueError(kind + " decoder qualification mismatch")
            if want is None:
                continue
            row = {k: row.get(k) for k in want}  # Codable omits nil.
            for k, w in want.items():
                value = row[k]
                if isinstance(w, float):
                    if value is None or not math.isclose(value, w, rel_tol=0, abs_tol=TOLERANCE):
                        raise ValueError(f"{kind} feature mismatch: {k}")
                elif value != w:
                    raise ValueError(f"{kind} wire mismatch: {k}")
    r21_blocks = [b for b in blocks if candidate(b)]
    spans = [r21_blocks[i:i+10] for i in range(max(0, len(r21_blocks)-9))]
    windows = [qualified_r21_features(span)
               if len({b[0] for b in span}) == 1 and all(len(b) == 1232 and b[624] == 5 for b in span)
               else None for span in spans]
    if len(native["windows"]) != len(windows):
        raise ValueError("window count mismatch")
    matched = 0
    max_error = 0.0
    for i, (a, b) in enumerate(zip(native["windows"], windows)):
        if (a is None) != (b is None):
            raise ValueError("qualification mismatch")
        if a is None:
            continue
        if len(a) != 32 or len(b) != 32 or not all(map(math.isfinite, a+list(b))):
            raise ValueError("invalid descriptor")
        error = max(abs(x-y) for x, y in zip(a, b))
        if error > TOLERANCE:
            raise ValueError("descriptor mismatch")
        if feature_sink is not None:
            _, unix, subsecond = struct.unpack_from("<IIH", r21_blocks[i], 3)
            feature_sink.append(dict(domain=R21_HYBRID_DOMAIN, startUnix=unix,
                                     subsecondQ15=subsecond, seconds=10,
                                     route="live" if r21_blocks[i][0] == 43 else "history", vector=a))
        matched += 1
        max_error = max(max_error, error)
    # For alignment diagnostics only: never convert second-level coincidence
    # or repeated timestamps into a feature-provider join.
    def keys(rows):
        return Counter((row["unix"], row["subsecond"], row["index"])
                       for row in rows if row is not None and row["subsecond"] < 32768)

    def unique_matches(a, b):
        return sum(n == 1 and b.get(key) == 1 for key, n in a.items())

    historical = keys(row for raw, row in zip(blocks, expected) if raw[:1] == b"\x2f")
    r18_keys = keys(row for row, _ in mixed)
    tag6_keys = keys(row for _, row in mixed)
    return dict(frames=len(blocks), decoded=sum(b is not None for b in expected),
                scalar_samples=sum(sum(map(len, b["accel"]+b["gyro"])) for b in expected if b is not None),
                r18=sum(x[0] is not None for x in mixed), r22_tag6=sum(x[1] is not None for x in mixed),
                unique_r18_history_r21_alignments=unique_matches(r18_keys, historical),
                unique_r18_tag6_alignments=unique_matches(r18_keys, tag6_keys),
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
    # A reconnect/interleaved history drain cannot form one live descriptor.
    cases.append(("mixed_route", base[:5]+[bytes([47])+b[1:] for b in base[5:]], 0))
    cases.append(("history_route", [bytes([47])+b[1:] for b in base], 1))
    cases.append(("unknown_constant_gyro_range", [b[:624]+bytes([4])+b[625:] for b in base], 0))
    r18 = bytearray(112)
    r18[:2] = bytes((47, 18))
    struct.pack_into("<IIH", r18, 3, 4, 1004, 100)
    r18[51], r18[97] = 100, 128
    r22 = bytearray(176)
    r22[:2] = bytes((47, 22))
    struct.pack_into("<IIH", r22, 3, 4, 1004, 100)
    r22[13:15] = bytes((6, 0))
    for offset, axis in zip((18, 68, 118), (2, 5, 11)):
        struct.pack_into("<25h", r22, offset, *(i * axis - 31 for i in range(25)))
    r22[168:171] = bytes((7, 11, 15))
    struct.pack_into("<H", r22, 172, 150)
    opaque = bytearray(r22)
    opaque[14] = 1
    for records, expected in (([bytes(r18), bytes(r22)], (1, 1)),
                              ([bytes(r18[:108]), bytes(opaque)], (0, 0))):
        result = compare(binary, records)
        if (result["r18"], result["r22_tag6"]) != expected:
            raise ValueError("mixed sensor fixture failed")
    exact = compare(binary, [bytes(r18), bytes(r22), bytes([47])+base[4][1:]])
    ambiguous = compare(binary, [bytes(r18), bytes(r22), bytes(r22)])
    if (exact["unique_r18_tag6_alignments"], exact["unique_r18_history_r21_alignments"],
            ambiguous["unique_r18_tag6_alignments"]) != (1, 1, 0):
        raise ValueError("mixed timestamp identity qualification failed")
    for name, blocks, wanted in cases:
        vectors = []
        if compare(binary, blocks, vectors)["qualified"] != wanted or len(vectors) != wanted:
            raise ValueError("synthetic case failed: " + name)
        if vectors and (vectors[0]["startUnix"], vectors[0]["subsecondQ15"],
                        len(vectors[0]["vector"])) != (1000, 100, 32):
            raise ValueError("private export altered window identity")
    return len(cases) + 3


def sanitized_gen5_fixture(binary):
    path = ROOT / "tests/fixtures/whoop5_type43_imu_sanitized.json"
    frames = []
    for entry in json.loads(path.read_text(encoding="utf-8"))["frames"]:
        parser = FrameReassembler(GEN5_PROFILE)
        records = parser.feed(base64.b64decode(entry["frame_base64"], validate=True))
        if len(records) != 1 or parser.bad_frames or parser.dropped_bytes:
            raise ValueError("sanitized fixture rejected")
        frames.extend(records)
    result = compare(binary, frames)
    recs = [decode_v21(b, lossless=True) for b in frames]
    if [rec.gyro_count for rec in recs] != [0, 99, 100]:
        raise ValueError("sanitized startup channel coverage changed")
    rounded = [decode_v21(b) for b in frames]
    accel_error = max(abs(x-y) for i, j in zip(recs, rounded) for a, b in zip(i.accel_g, j.accel_g)
                      for x, y in zip(a, b))
    gyro_error = max(abs(x-y) for i, j in zip(recs, rounded) for a, b in zip(i.gyro_dps, j.gyro_dps)
                     for x, y in zip(a, b))
    return dict(result, gyro_counts=[rec.gyro_count for rec in recs],
                previous_rounding_max_accel_g=accel_error, previous_rounding_max_gyro_dps=gyro_error)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("captures", nargs="*")
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--private-features", type=Path,
                        help="New local JSON file for model inputs, including private timestamps; never publish")
    args = parser.parse_args()
    if not args.captures and not args.self_test:
        parser.error("supply private captures or --self-test")
    if args.private_features is not None and len(args.captures) != 1:
        parser.error("--private-features requires exactly one private capture")
    features = [] if args.private_features is not None else None
    with tempfile.TemporaryDirectory(prefix="strap_mg_parity_") as d:
        binary = compile_native(ROOT, d)
        out = {"classification": "not_run_no_validated_mg_domain_model", "captures": []}
        if args.self_test:
            out["synthetic_cases_passed"] = self_test(binary)
            out["sanitized_whoop5_fixture"] = sanitized_gen5_fixture(binary)
        for path in args.captures:
            with open(path, encoding="utf-8") as f:
                frames = reassemble(json.loads(line) for line in f if line.strip())
            blocks = [b for _, b in frames if candidate(b) or b[:2] in (b"\x2f\x12", b"\x2f\x16")]
            out["captures"].append({"crc_valid_frames": len(frames), **compare(binary, blocks, features)})
        if features is not None:
            fd = os.open(args.private_features, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as output:
                json.dump(features, output, separators=(",", ":"), allow_nan=False)
        print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()

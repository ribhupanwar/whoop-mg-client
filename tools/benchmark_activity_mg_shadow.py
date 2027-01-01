"""Offline MG causal shadow check; private inputs, aggregate-only output.

Run from repo root: python -m tools.benchmark_activity_mg_shadow --self-test CAPTURE.jsonl
Requires swiftc. No fitted model or app caller is installed.
"""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

from tools.benchmark_activity_mg_capture import reassemble
from tools.benchmark_activity_mg_native_parity import ROOT, MARKER, MAX_BLOCKS


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("captures", nargs="*")
    p.add_argument("--self-test", action="store_true")
    args = p.parse_args()
    if not args.self_test and not args.captures:
        p.error("supply captures or --self-test")
    with tempfile.TemporaryDirectory(prefix="strap_mg_shadow_") as directory:
        work = Path(directory)
        source = (ROOT / "ios/Strap/Protocol/Gen5IMUBuffer.swift").read_text(encoding="utf-8")
        if source.count(MARKER) != 1:
            raise ValueError("decoder boundary changed")
        decoder = work / "Gen5IMUBuffer.swift"
        decoder.write_text(source.split(MARKER)[0], encoding="utf-8")
        analysis = ROOT / "ios/Strap/Analysis"
        binary = work / "shadow"
        files = ("FirmwareActivityFamilyReference.swift", "MotionDirectionalReference.swift",
                 "MotionHybridReference.swift", "MGActivityShadowReference.swift")
        subprocess.run(["swiftc", str(decoder), *(str(analysis / f) for f in files),
                        str(ROOT / "tools/activity_mg_shadow_check.swift"), "-o", str(binary)],
                       check=True, timeout=120)
        out = {"classification": "not_run_no_validated_mg_domain_model", "captures": []}
        if args.self_test:
            subprocess.run([str(binary), "--self-test"], capture_output=True, check=True, timeout=120)
            out["synthetic_self_test"] = "passed"
        for path in args.captures:
            with open(path, encoding="utf-8") as f:
                frames = reassemble(json.loads(line) for line in f if line.strip())
            blocks = [list(b) for _, b in frames if b[:2] == b"\x2b\x15"]
            if len(blocks) > MAX_BLOCKS:
                raise ValueError("capture exceeds offline replay limit")
            result = subprocess.run([str(binary)], input=json.dumps(blocks), text=True,
                                    capture_output=True, check=True, timeout=120)
            summary = json.loads(result.stdout)
            if summary["inferred"] or summary["events"]:
                raise ValueError("no-model shadow emitted inference or event")
            out["captures"].append({"crc_valid_frames": len(frames), **summary})
        print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()

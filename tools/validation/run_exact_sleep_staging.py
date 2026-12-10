#!/usr/bin/env python3
"""Test-only replay of the exact V18 Swift classifier; no private sensor data.

The Foundation-only staging core is copied verbatim. The final separate
multimodal-provider integration method is excluded; it is not called by
SleepStager.stage. Full-app and provider integration still require native iOS CI.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
A = ROOT / "ios/Strap/Analysis"
P = ROOT / "ios/Strap/Protocol"
B = ROOT / "ios/Strap/Band"

def prefix(path, marker):
    raw = path.read_text(encoding="utf-8")
    if raw.count(marker) != 1:
        raise RuntimeError(f"Expected one extraction boundary in {path}: {marker}")
    return raw.split(marker, 1)[0]

def main():
    subprocess.run(["swiftc", "--version"], check=True)
    files = [A/"SleepStager.swift", A/"SleepStagerReplay.swift", A/"AnalysisTypes.swift",
             P/"V18Record.swift", B/"BandHardwareEventDecoder.swift"]
    # Compare against the exact requested parent revision, not a reconstructed model.
    for path in files:
        expected = subprocess.check_output(["git","rev-parse",
            "04e84da6913fad02a5a324558749465d09c8a856:"+str(path.relative_to(ROOT))], cwd=ROOT, text=True).strip()
        actual = subprocess.check_output(["git","hash-object",str(path)], cwd=ROOT, text=True).strip()
        if expected != actual:
            raise RuntimeError(f"Source changed: {path.name}")
        print(path.name, actual, flush=True)
    with tempfile.TemporaryDirectory(prefix="strap-native-stage-") as d:
        target = Path(d)
        (target/"SleepStager.swift").write_text(
            prefix(A/"SleepStager.swift", "    static func evaluateMultimodalShadow(")+"}\n",
            encoding="utf-8")
        (target/"AnalysisTypes.swift").write_text(
            prefix(A/"AnalysisTypes.swift", "struct StressSplit:"),
            encoding="utf-8")
        (target/"WristContact.swift").write_text(
            prefix(B/"BandHardwareEventDecoder.swift", "/// Decoded hardware event"),
            encoding="utf-8")
        exe = target/"replay"
        subprocess.run(["swiftc", "-O", str(target/"SleepStager.swift"),
            str(target/"AnalysisTypes.swift"), str(target/"WristContact.swift"),
            str(P/"V18Record.swift"), str(A/"SleepStagerReplay.swift"),
            str(ROOT/"tools/validation/main.swift"), "-o",str(exe)], check=True)
        subprocess.run([str(exe)], check=True)

if __name__ == "__main__":
    main()

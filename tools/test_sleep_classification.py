#!/usr/bin/env python3
"""Compile exact production Swift sources in an isolated, disposable SwiftPM package.

This runs native Swift/XCTest on Linux or macOS without the iOS UI. It does not
replace the Xcode/iOS/watch/IPA gates. Source files are copied byte-for-byte;
only three Foundation-only type declarations and the AnalysisTypes prefix are
extracted, as in the existing replay shell script. All source hashes are logged.

--ref c9ebda... tests a git snapshot; --probe INPUT --output OUTPUT runs identical
raw samples through the native classifier, emitting Codable staging + full trace.
No synthetic input is hardware evidence. No patient data should be committed.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = [
    "ios/Strap/Protocol/V18Record.swift",
    "ios/Strap/Protocol/Gen5Frame.swift",
    "ios/Strap/Protocol/BandChecksums.swift",
    *[f"ios/Strap/Analysis/{name}.swift" for name in (
        "Hrv", "SleepStager", "SleepStagerReplay",
        "SleepStagerPersonalization", "SleepStagingDiagnosticsExport",
        "SleepStagingExportCleanup")],
]
TESTS = [f"ios/StrapTests/{name}.swift" for name in (
    "SleepStageTests", "SleepStagingV2Tests", "SleepStagingV2FeatureTests",
    "SleepStagingDiagnosticsExportTests", "SleepStagingExportCleanupTests",
    "SleepStagingStreamingExportTests", "SleepClassificationCorrectnessTests")]

PROBE = r'''
import Foundation
struct Input: Decodable { let cases: [Case] }
struct Case: Decodable {
    let name: String; let start: Int; let end: Int; let samples: [Sample]
    let variant: String?
}
struct Sample: Decodable {
    let unix: UInt32; let hr: Int; let rr: [Int]?
    let gravity: [Double]?; let accel: Double?; let state: Int?; let skinTemp: Double?
    let recordIndex: UInt32?; let subsec: Int?
    func decoded() -> V18Sample {
        let g = gravity?.count == 3 ? gravity : nil
        return V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
            recordIndex: recordIndex ?? unix, unix: unix, subsecQ15: subsec ?? 0),
            heartRate: hr, rrIntervalsMS: rr ?? [], dynamicAccelG: accel,
            gravityXG: g?[0], gravityYG: g?[1], gravityZG: g?[2],
            skinTempC: skinTemp, sleepState: state)
    }
}
struct OutputCase: Encodable {
    let name: String; let staging: SleepStaging
    let trace: [SleepStager.StageDecisionEvidence]
}
struct Output: Encodable { let cases: [OutputCase] }
do {
    let input = try JSONDecoder().decode(Input.self,
        from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
    let results = input.cases.map { item -> OutputCase in
        let period = SleepPeriod(startUnix: item.start, endUnix: item.end - 1,
            quietFraction: 0, meanHR: 0, wakeEvents: 0)
        let options: SleepStager.V2Options?
        if item.variant == "v2_defaults" { options = SleepStager.V2Options() }
        else if item.variant == "candidate" { options = .candidate }
        else { options = SleepStager.V2Options.ablations.first { $0.name == item.variant }?.options }
        var trace: [SleepStager.StageDecisionEvidence] = []
        let staging = SleepStager.stage(samples: item.samples.map { $0.decoded() },
            period: period, decisionSink: { trace = $0 },
            shadowV16: item.variant == "v16", v2: options)
        return OutputCase(name: item.name, staging: staging, trace: trace)
    }
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(Output(cases: results)).write(to:
        URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
} catch {
    FileHandle.standardError.write(Data("Native probe failed: \(error)\n".utf8)); exit(1)
}
'''


def read(path: str, ref: str | None) -> bytes:
    if ref:
        return subprocess.check_output(["git", "show", f"{ref}:{path}"], cwd=ROOT)
    return (ROOT / path).read_bytes()


def extract(declaration: str, path: str, ref: str | None) -> bytes:
    text = read(path, ref).decode()
    match = re.search(r"^" + re.escape(declaration) + r" \{.*?^\}", text, re.M | re.S)
    if not match:
        raise ValueError(f"Exact declaration not found in {path}: {declaration}")
    return match.group().encode() + b"\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ref", help="git source and test snapshot (default working tree)")
    parser.add_argument("--filter", help="XCTest filter passed unchanged to swift test")
    parser.add_argument("--probe", type=Path, help="JSON raw sample fixtures")
    parser.add_argument("--output", type=Path, help="native probe result JSON")
    parser.add_argument("--manifest", type=Path, help="write exact source SHA-256 manifest")
    parser.add_argument("--before-after-regressions", action="store_true",
                        help="run three current regression methods using APIs also present at the reference")
    args = parser.parse_args()
    swift = os.environ.get("SWIFT", "swift")
    swiftc = os.environ.get("SWIFTC", str(Path(swift).with_name("swiftc")))
    hashes = {}
    with tempfile.TemporaryDirectory(prefix="strap-sleep-native-") as directory:
        root = Path(directory)
        source = root / "Sources" / "Strap"
        source.mkdir(parents=True)
        for path in SOURCES:
            data = read(path, args.ref)
            (source / Path(path).name).write_bytes(data)
            hashes[path] = hashlib.sha256(data).hexdigest()
        path = "ios/Strap/Analysis/AnalysisTypes.swift"
        data = read(path, args.ref)
        marker = b"struct StressSplit:"
        if marker not in data:
            raise ValueError("AnalysisTypes extraction marker absent")
        (source / "AnalysisTypes.swift").write_bytes(data[:data.index(marker)])
        hashes[path] = hashlib.sha256(data).hexdigest()
        supporting = b"import Foundation\n"
        for declaration, path in [
            ("enum Sex: String, Codable, Equatable, CaseIterable, Identifiable", "ios/Shared/ActivityKind.swift"),
            ("struct LiveSample: Codable, Equatable, Identifiable", "ios/Strap/Band/BandLink.swift"),
            ("enum WristContactState: String, Equatable, Codable, CaseIterable", "ios/Strap/Band/BandHardwareEventDecoder.swift"),
        ]:
            supporting += extract(declaration, path, args.ref)
            hashes[path] = hashlib.sha256(read(path, args.ref)).hexdigest()
        (source / "SupportingTypes.swift").write_bytes(supporting)
        if args.manifest:
            args.manifest.parent.mkdir(parents=True, exist_ok=True)
            args.manifest.write_text(json.dumps({"ref": args.ref or "working_tree", "source_sha256": hashes}, indent=2) + "\n")
        if args.probe:
            if not args.output:
                parser.error("--probe requires --output")
            (root / "main.swift").write_text(PROBE)
            binary = root / "probe"
            subprocess.run([swiftc, "-O", "-swift-version", "5", *map(str, sorted(source.glob("*.swift"))),
                            str(root / "main.swift"), "-o", str(binary)], check=True)
            args.output.parent.mkdir(parents=True, exist_ok=True)
            return subprocess.run([str(binary), str(args.probe.resolve()), str(args.output.resolve())]).returncode
        tests = root / "Tests" / "StrapTests"
        tests.mkdir(parents=True)
        for path in ([] if args.before_after_regressions else TESTS):
            if args.ref:
                exists = subprocess.run(["git", "cat-file", "-e", f"{args.ref}:{path}"], cwd=ROOT,
                                        stderr=subprocess.DEVNULL).returncode == 0
            else:
                exists = (ROOT / path).exists()
            if exists:
                (tests / Path(path).name).write_bytes(read(path, args.ref))
        if args.before_after_regressions:
            # Use the SAME assertion bodies before and after. Do not transplant
            # new helper APIs into the old source just to make it compile.
            text = read("ios/StrapTests/SleepClassificationCorrectnessTests.swift", None).decode()
            prefix = text[:text.index("    func test")]
            methods = []
            for name in ["testFiniteExtremeCoefficientsCannotOverflowEmissions",
                         "testReplayDoesNotCountStageChangesAcrossUnclassifiedGaps",
                         "testInvalidPersonalBaselineCannotAlterRobustHRReference"]:
                start = text.index("    func " + name + "(")
                opening = text.index("{", start)
                depth = 1
                end = opening + 1
                while depth:
                    depth += (text[end] == "{") - (text[end] == "}")
                    end += 1
                methods.append(text[start:end])
            (tests / "BeforeAfterTests.swift").write_text(prefix + "\n\n".join(methods) + "\n}\n")
        (root / "Package.swift").write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "StrapSleepNative", targets: [
    .target(name: "Strap"), .testTarget(name: "StrapTests", dependencies: ["Strap"])
])
''')
        command = [swift, "test", "--package-path", str(root), "--jobs", "4"]
        if args.filter:
            command += ["--filter", args.filter]
        return subprocess.run(command).returncode


if __name__ == "__main__":
    raise SystemExit(main())

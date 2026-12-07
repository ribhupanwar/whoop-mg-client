#!/usr/bin/env python3
"""Native, deterministic probes of detector boundaries and respiration reasons.

Compile the current exact SleepDetect implementation, exact Respiration enum,
exact HRV/decoder dependencies and the exact HistoricalCaptureRecovery.merged
method in a disposable Foundation-only executable. No implementation is
transcribed and no production file is modified. Database replay, UI, BLE,
persistence and device behavior are not exercised by this harness.

Set SWIFTC to an installed compiler. Output is synthetic software evidence.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def exact_declaration(text: str, declaration: str) -> str:
    match = re.search(r"^" + re.escape(declaration) + r" \{.*?^\}", text, re.M | re.S)
    if match is None:
        raise ValueError(f"Declaration not found: {declaration}")
    return match.group() + "\n"


PROBE = r'''
import Foundation

func sample(_ unix: Int, hr: Int = 60, motion: Double = 0.007,
            state: Int = 2, rr: [Int] = [1000]) -> V18Sample {
    V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
        recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
        heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: motion,
        gravityXG: 0, gravityYG: 0, gravityZG: 1, sleepState: state)
}

let origin = 1_800_000_000
let respiratoryCases: [(String, [V18Sample])] = [
    ("constant_rr_300s", (0..<300).map { sample(origin + $0) }),
    ("constant_rr_1800s", (0..<1800).map { sample(origin + $0) }),
    ("no_rr_600s", (0..<600).map { sample(origin + $0, rr: []) }),
    ("modulation_15rpm_600s", (0..<600).map {
        sample(origin + $0, rr: [1000 + Int((50 * sin(2 * Double.pi * 0.25 * Double($0))).rounded())])
    })
]
let respiration: [[String: Any]] = respiratoryCases.map { name, rows in
    let result = Respiration.estimate(rows)
    let longest = Respiration.beatSegments(rows).map { ($0.last!.unix - $0.first!.unix + 1) }.max() ?? 0
    return ["name": name, "input_seconds": rows.count, "beats": result.beats,
        "windows": result.windows, "longest_segment_seconds": longest,
        "minimum_segment_seconds": Int(Respiration.windowS / 2),
        "breaths_per_minute": result.breathsPerMinute as Any? ?? NSNull(),
        "reason": result.reason as Any? ?? NSNull()]
}

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
func instant(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Int {
    Int(calendar.date(from: DateComponents(year: 2026, month: 12,
        day: day, hour: hour, minute: minute))!.timeIntervalSince1970)
}
func block(_ from: Int, _ through: Int, hr: Int, motion: Double, state: Int) -> [V18Sample] {
    (from..<through).map { sample($0, hr: hr, motion: motion, state: state) }
}
let firstStart = instant(5, 23)
let firstEnd = instant(5, 23, 50)
let secondStart = instant(6, 0)
let secondEnd = instant(6, 4)
let before = block(instant(5, 22, 30), firstStart, hr: 90, motion: 0.20, state: 0)
let short = block(firstStart, firstEnd, hr: 55, motion: 0.007, state: 2)
let interruption = block(firstEnd, secondStart, hr: 80, motion: 0.10, state: 3)
let longer = block(secondStart, secondEnd, hr: 55, motion: 0.007, state: 2)
let after = block(secondEnd, instant(6, 4, 30), hr: 90, motion: 0.20, state: 0)
let full = before + short + interruption + longer + after
var trace: [[String: Any]] = []
let detected = SleepDetect.detect(full, calendar: calendar, traceSink: { trace.append($0) })
let first = SleepPeriod(startUnix: firstStart, endUnix: firstEnd - 1,
    quietFraction: 1, meanHR: 55, wakeEvents: 0)
let second = SleepPeriod(startUnix: secondStart, endUnix: secondEnd - 1,
    quietFraction: 1, meanHR: 55, wakeEvents: 0)
let directlyMerged = SleepDetect.mergeNocturnalPeriods([first, second], samples: full, calendar: calendar)
let isolated = SleepDetect.detect(before + short + interruption, calendar: calendar)
func bounds(_ periods: [SleepPeriod]) -> [[String: Int]] {
    periods.map { ["start_unix": $0.startUnix, "end_exclusive_unix": $0.endUnix + 1,
        "duration_seconds": $0.durationS] }
}
let detector: [String: Any] = ["timezone": calendar.timeZone.identifier,
    "first_fragment_start": firstStart, "first_fragment_end_exclusive": firstEnd,
    "second_fragment_start": secondStart, "second_fragment_end_exclusive": secondEnd,
    "input_seconds": full.count, "detected": bounds(detected),
    "direct_helper_merge": bounds(directlyMerged), "isolated_short_detected": bounds(isolated),
    "trace": trace]
let output: [String: Any] = ["synthetic_only": true,
    "respiration": respiration, "detector": detector]
let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .prettyPrinted])
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
'''


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path,
                        default=ROOT / "tools/research/sleep_reliability_results.json")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--source-ref", help="read implementation from this git snapshot; tests stay current")
    source.add_argument("--source-dir", type=Path,
                        help="read exact implementation from an isolated source directory")
    parser.add_argument("--test-file", type=Path, help="run this new XCTest file instead of the probe")
    parser.add_argument("--filter", help="optional XCTest filter")
    args = parser.parse_args()
    hashes: dict[str, str] = {}
    source_root = args.source_dir.resolve() if args.source_dir else ROOT
    source_origin = args.source_ref or ("source_directory" if args.source_dir else "working_tree")

    def read(path: str) -> str:
        data = subprocess.check_output(["git", "show", f"{args.source_ref}:{path}"], cwd=ROOT) if args.source_ref else (source_root / path).read_bytes()
        hashes[path] = hashlib.sha256(data).hexdigest()
        return data.decode()

    with tempfile.TemporaryDirectory(prefix="strap-reliability-native-") as directory:
        package = Path(directory)
        for path in ["ios/Strap/Protocol/V18Record.swift", "ios/Strap/Protocol/Gen5Frame.swift",
                     "ios/Strap/Protocol/BandChecksums.swift", "ios/Strap/Analysis/Hrv.swift",
                     "ios/Strap/Analysis/SleepDetect.swift", "ios/Strap/Analysis/SleepStager.swift"]:
            (package / Path(path).name).write_text(read(path))
        analysis = read("ios/Strap/Analysis/AnalysisTypes.swift")
        (package / "AnalysisTypes.swift").write_text(analysis[:analysis.index("struct StressSplit:")])
        support = "import Foundation\n"
        for declaration, path in [
            ("enum Sex: String, Codable, Equatable, CaseIterable, Identifiable", "ios/Shared/ActivityKind.swift"),
            ("struct LiveSample: Codable, Equatable, Identifiable", "ios/Strap/Band/BandLink.swift"),
            ("enum WristContactState: String, Equatable, Codable, CaseIterable", "ios/Strap/Band/BandHardwareEventDecoder.swift"),
            ("struct RespRate: Codable, Equatable", "ios/Strap/Analysis/AnalysisTypes.swift"),
        ]:
            support += exact_declaration(read(path), declaration)
        historical = read("ios/Strap/Band/HistoricalCaptureRecovery.swift")
        support += historical[historical.index("enum HistoricalCaptureRecovery {"):historical.index("    static func decodeLine")].rstrip() + "\n}\n"
        (package / "SupportingTypes.swift").write_text(support)
        (package / "Respiration.swift").write_text("import Foundation\n" + exact_declaration(
            read("ios/Strap/Analysis/Respiration.swift"), "enum Respiration"))
        swiftc = os.environ.get("SWIFTC", "swiftc")
        compiler = subprocess.check_output([swiftc, "--version"], text=True).strip()
        if args.test_file:
            source = package / "Sources" / "Strap"
            source.mkdir(parents=True)
            for path in package.glob("*.swift"):
                path.rename(source / path.name)
            tests = package / "Tests" / "StrapTests"
            tests.mkdir(parents=True)
            (tests / args.test_file.name).write_bytes(args.test_file.read_bytes())
            (package / "Package.swift").write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "StrapReliabilityNative", targets: [
    .target(name: "Strap"), .testTarget(name: "StrapTests", dependencies: ["Strap"])
])
''')
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps({"compiler": compiler,
                "source_ref": source_origin, "source_sha256": hashes,
                "source_directory": str(source_root) if args.source_dir else None,
                "timezone_env": os.environ.get("TZ"),
                "test_file": str(args.test_file),
                "test_sha256": hashlib.sha256(args.test_file.read_bytes()).hexdigest()}, indent=2) + "\n")
            swift = str(Path(swiftc).with_name("swift")) if "/" in swiftc else "swift"
            command = [swift, "test", "--package-path", str(package), "--jobs", "4"]
            if args.filter:
                command += ["--filter", args.filter]
            return subprocess.run(command).returncode
        (package / "main.swift").write_text(PROBE)
        subprocess.run([swiftc, "-O", "-swift-version", "5", *map(str, sorted(package.glob("*.swift"))),
                        "-o", str(package / "probe")], check=True)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run([str(package / "probe"), str(args.output.resolve())], check=True)
    output = json.loads(args.output.read_text())
    output["compiler"] = compiler
    output["timezone_env"] = os.environ.get("TZ")
    output["source_sha256"] = hashes
    output["checkout_commit"] = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    output["source_ref"] = source_origin
    output["source_directory"] = str(source_root) if args.source_dir else None
    args.output.write_text(json.dumps(output, indent=2, sort_keys=True) + "\n")
    print(json.dumps({"output": str(args.output), "respiration": output["respiration"],
                      "detected": output["detector"]["detected"],
                      "direct_helper_merge": output["detector"]["direct_helper_merge"]}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

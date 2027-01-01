#!/usr/bin/env python3
"""Execute pinned, unchanged Swift availability functions with synthetic inputs.

No app code is modified. Select a git --ref, isolated --source-dir overrides, or
--working-tree source. Generated hashes and exact extraction ranges are saved.
HealthMonitor's input-only adapters
contain the fields the copied functions use; this is not a full AppStore, BLE,
SwiftUI, persistence, or SleepSession construction test.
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

ROOT = next((p for p in Path(__file__).resolve().parents if (p / ".git").exists()), Path.cwd())
DEFAULT_REF = "5ef3e32d442843d3a469af88110c03565fad90c8"

MAIN = r'''
import Foundation

func boxed(_ value: Double?) -> Any { value.map { $0 as Any } ?? NSNull() }
func sample(_ second: Int, rr: [Int], motion: Double? = 0.01, oxygen: Int = 0) -> V18Sample {
    let decoded = V18Decoder.spo2Candidate(raw: oxygen)
    return V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
        recordIndex: UInt32(second), unix: UInt32(1_800_000_000 + second), subsecQ15: 0),
        heartRate: 60, rrIntervalsMS: rr, dynamicAccelG: motion,
        gravityXG: 0, gravityYG: 0, gravityZG: 1,
        spo2CandidateRaw: oxygen, spo2CandidatePct: decoded.pct, spo2CandidateKind: decoded.kind)
}
func respiratory(_ name: String, _ rows: [V18Sample]) -> [String: Any] {
    let rate = Respiration.estimate(rows)
    let segments = Respiration.beatSegments(rows)
    let longest = segments.map { ($0.last?.unix ?? 0) - ($0.first?.unix ?? 0) + 1 }.max() ?? 0
    return ["name": name, "raw_rows": rows.count,
            "raw_rr_count": rows.reduce(0) { $0 + $1.rrIntervalsMS.count },
            "eligible_beats": rate.beats, "accepted_windows": rate.windows,
            "longest_segment_seconds": longest,
            "rpm": boxed(rate.breathsPerMinute), "reason": rate.reason as Any? ?? NSNull()]
}
let flat = (0..<900).map { sample($0, rr: [1000]) }
let clean = (0..<900).map { second in
    sample(second, rr: [1000 + Int(80 * sin(2 * .pi * 15 * Double(second) / 60))])
}
let noMotion = (0..<900).map { second in
    sample(second, rr: [1000 + Int(80 * sin(2 * .pi * 15 * Double(second) / 60))], motion: nil)
}
let interrupted = (0..<900).map { second in
    sample(second, rr: second % 60 == 0 ? [] : [1000])
}
let missingBeforeValid = zip(noMotion, clean).flatMap { [$0, $1] }
let validBeforeMissing = zip(clean, noMotion).flatMap { [$0, $1] }
let respirationResults = [
    respiratory("clean_synthetic_15rpm", clean),
    respiratory("flat_900_seconds", flat),
    respiratory("short_100_seconds", Array(flat.prefix(100))),
    respiratory("missing_motion_900_seconds", noMotion),
    respiratory("empty_rr_each_minute", interrupted),
    respiratory("duplicate_missing_motion_first", missingBeforeValid),
    respiratory("duplicate_valid_motion_first", validBeforeMissing)
]

var india = Calendar(identifier: .gregorian)
india.timeZone = TimeZone(identifier: "Asia/Kolkata")!
var losAngeles = india
losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!
let iso = ISO8601DateFormatter()
let start = Int(iso.date(from: "2026-12-06T17:00:00Z")!.timeIntervalSince1970)
let end = Int(iso.date(from: "2026-12-07T01:00:00Z")!.timeIntervalSince1970)
let staging = SleepStaging(segments: [SleepStageSegment(startUnix: start, endUnix: end, stage: .light)],
    deepMinutes: 0, lightMinutes: 480, remMinutes: 0, wakeMinutes: 0, epochs: 960, hrCoverage: 1, reason: nil)
let session = SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
    startUnix: start, endUnix: end, staging: staging, heartRate: [], movementBouts: 0,
    isEdited: false, timezoneIdentifier: "Asia/Kolkata")
let day = DayMetrics(dateKey: "2026-12-07", state: "sleep", restingHR: 55, lnRMSSD: log(45),
    hrvWindowSeconds: 300, sleepHours: 8, sleepStartUnix: start, sleepEndUnix: end - 1,
    strain: nil, steps: nil, sleepDurationReliable: true, respiratoryRate: 15,
    restingHRWindowSeconds: 300, respiratoryWindows: 3, oxygenCandidatePct: 96)
let localMonitor = HealthMonitor.make(days: [day], session: session, calendar: india)
let travelMonitor = HealthMonitor.make(days: [day], session: session, calendar: losAngeles)
let recordedCalendar = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: losAngeles)
let recordedMonitor = HealthMonitor.make(days: [day], session: session, calendar: recordedCalendar)
let oxygen = Recovery.spo2Summary((0..<10).map { sample($0, rr: [1000], oxygen: 96) })

// Exercise the AppStore projection after canonical-session selection. These
// adapters do not exercise Combine delivery, Bluetooth or disk persistence.
let currentKey = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(end - 1)))
var stale = DayMetrics(dateKey: currentKey, state: "sleep", restingHR: 55, lnRMSSD: log(45),
    hrvWindowSeconds: 300, sleepHours: 8, sleepStartUnix: start, sleepEndUnix: end - 1,
    strain: nil, steps: nil, respiratoryRate: nil, respiratoryWindows: 0)
var fresh = stale
fresh.respiratoryRate = 15
fresh.respiratoryWindows = 3
let projected = AppStore.healthMonitorSnapshot(days: [stale],
    summary: CaptureSummary(latestSleepPublicationPending: false, latestSleepSession: session),
    analyzing: false, immediateRecoveryDay: fresh)

let flatResult = Respiration.estimate(flat)
let output: [String: Any] = [
    "synthetic_only": true,
    "respiration": respirationResults,
    "flat_reason_contradiction_reproduced": flatResult.reason?.contains("900 s, short of 150 s") == true,
    "oxygen": ["raw_candidate_mean": boxed(oxygen.pct), "candidate_readings": oxygen.readings,
               "monitor_measured_value": boxed(localMonitor[.oxygen].value),
               "monitor_candidate": boxed(localMonitor[.oxygen].nightlyOxygenCandidate),
               "monitor_status": localMonitor[.oxygen].statusText],
    "timezone": ["saved_date_key": day.dateKey,
                 "recorded_zone": session.timezoneIdentifier!,
                 "travel_zone": losAngeles.timeZone.identifier,
                 "recorded_zone_rpm": boxed(localMonitor[.respiration].value),
                 "travel_fallback_rpm": boxed(travelMonitor[.respiration].value),
                 "explicit_recorded_calendar_rpm": boxed(recordedMonitor[.respiration].value),
                 "recovery_day_default_travel_match": DailyAnalysis.recoveryDay(for: session, in: [day], calendar: losAngeles) != nil,
                 "recovery_day_recorded_calendar_match": DailyAnalysis.recoveryDay(for: session, in: [day], calendar: recordedCalendar) != nil],
    "matched_saved_row_precedence": ["saved_rpm": boxed(stale.respiratoryRate),
                                     "immediate_rpm": boxed(fresh.respiratoryRate),
                                     "projected_rpm": boxed(projected[.respiration].value)],
    "baseline": ["prior_nights": localMonitor[.respiration].baselineDays,
                 "respiratory_value": boxed(localMonitor[.respiration].value),
                 "status": localMonitor[.respiration].statusText]
]
let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
FileHandle.standardOutput.write(data)
FileHandle.standardOutput.write(Data("\n".utf8))
'''


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=ROOT, help="repository containing pinned git objects and source")
    parser.add_argument("--ref", default=DEFAULT_REF)
    parser.add_argument("--swiftc", default=os.environ.get("SWIFTC", "swiftc"))
    parser.add_argument("--output-dir", type=Path, default=Path(__file__).resolve().parent / "evidence" / "current_run")
    input_mode = parser.add_mutually_exclusive_group()
    input_mode.add_argument("--source-dir", type=Path, help="isolated overrides; missing paths read from --ref")
    input_mode.add_argument("--working-tree", action="store_true", help="read all actual source bytes from --repo")
    parser.add_argument("--tests", action="store_true", help="run the bundled regression XCTest cases")
    parser.add_argument("--test-file", type=Path, action="append", default=[], help="run native XCTest instead of JSON probe")
    args = parser.parse_args()
    args.repo = args.repo.resolve()
    if args.tests:
        bundled_tests = sorted((Path(__file__).resolve().parent / "fixtures").glob("*Tests.swift"))
        if len(bundled_tests) != 2:
            parser.error("--tests requires both bundled regression fixture files")
        args.test_file += bundled_tests
    args.test_file = [p.resolve() if p.is_absolute() else (args.repo / p).resolve() for p in args.test_file]
    output = args.output_dir.resolve()
    output.mkdir(parents=True, exist_ok=True)
    sources: dict[str, bytes] = {}
    slices: list[dict] = []

    def read(path: str) -> str:
        if path not in sources:
            override = args.repo / path if args.working_tree else (args.source_dir / path if args.source_dir else None)
            if args.working_tree or (override and override.exists()):
                sources[path] = override.read_bytes()
            else:
                sources[path] = subprocess.check_output(["git", "show", f"{args.ref}:{path}"], cwd=args.repo)
        return sources[path].decode()

    def extract(path: str, declaration: str, *, method: bool = False) -> str:
        original = read(path)
        prefix = "    " if method else ""
        expression = r"^" + re.escape(prefix + declaration) + r".*?^" + prefix + r"\}"
        match = re.search(expression, original, re.M | re.S)
        if not match:
            raise ValueError(f"Missing exact declaration {declaration} in {path}")
        text = match.group() + "\n"
        slices.append({"path": path, "declaration": declaration,
                       "first_line": original[:match.start()].count("\n") + 1,
                       "last_line": original[:match.end()].count("\n") + 1,
                       "sha256": hashlib.sha256(text.encode()).hexdigest()})
        return text

    with tempfile.TemporaryDirectory(prefix="strap-vitals-") as temp:
        folder = Path(temp)
        for name in ["V18Record", "Gen5Frame", "BandChecksums"]:
            (folder / f"{name}.swift").write_text(read(f"ios/Strap/Protocol/{name}.swift"))
        (folder / "Respiration.swift").write_text("import Foundation\n" + extract(
            "ios/Strap/Analysis/Respiration.swift", "enum Respiration {"))
        (folder / "HealthMonitor.swift").write_text(read("ios/Strap/Analysis/HealthMonitor.swift"))
        declarations = ["enum Stats {", "struct NightSpan:", "enum SleepStage:",
                        "struct SleepStageSegment:", "struct SleepStaging:", "struct RespRate:",
                        "struct Spo2Summary:", "struct DayMetrics:"]
        (folder / "CoreTypes.swift").write_text("import Foundation\n" + "\n".join(
            extract("ios/Strap/Analysis/AnalysisTypes.swift", declaration) for declaration in declarations))
        (folder / "SleepHRPoint.swift").write_text("import Foundation\n" + extract(
            "ios/Strap/Analysis/SleepSession.swift", "struct SleepHRPoint:"))
        (folder / "ContactState.swift").write_text("import Foundation\n" + extract(
            "ios/Strap/Band/BandHardwareEventDecoder.swift", "enum WristContactState:"))
        wrapped = [
            ("Hrv", "ios/Strap/Analysis/Hrv.swift", "static func preferRetransmittedRR("),
            ("Recovery", "ios/Strap/Analysis/Recovery.swift", "static func spo2Summary("),
            ("JournalStore", "ios/Strap/JournalStore.swift", "static func dayKey("),
            ("SleepReliabilityV5", "ios/Strap/Analysis/SleepReliabilityV5.swift", "static func wakeDayCalendar("),
            ("DailyAnalysis", "ios/Strap/Analysis/CaptureAnalysis.swift", "static func recoveryDay("),
            ("AppStore", "ios/Strap/AppStoreHealthMonitorPipeline.swift", "static func healthMonitorSnapshot(")]
        for wrapper, path, declaration in wrapped:
            extra = extract(path, "static func mergeDay(", method=True) if wrapper == "DailyAnalysis" else ""
            (folder / f"{wrapper}.swift").write_text("import Foundation\nenum " + wrapper + " {\n" +
                extract(path, declaration, method=True) + extra + "}\n")
        (folder / "WhoopImportedDay.swift").write_text("import Foundation\n" + extract(
            "ios/Strap/Analysis/WhoopImportedHistory.swift", "struct WhoopImportedDay {"))
        temperature = re.search(r'^    static let source = .*$', read("ios/Strap/Analysis/NightTemperature.swift"), re.M).group()
        session = read("ios/Strap/Analysis/SleepSession.swift")
        session_members = session[session.index("    static let algorithmVersion"):session.index("    enum Classification")]
        (folder / "InputAdapters.swift").write_text('''import Foundation
// Input-only adapters: model construction, Combine and persistence are outside
// this probe. SleepSession's stored members are copied unchanged from source.
struct SleepSession {
''' + session_members + '''}
struct CaptureSummary {
    let latestSleepPublicationPending: Bool
    let latestSleepSession: SleepSession?
}
enum NightTemperature {
''' + temperature + "\n}\n")
        if not args.test_file:
            (folder / "main.swift").write_text(MAIN)
        compiler = subprocess.check_output([args.swiftc, "--version"], text=True)
        generated = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in folder.glob("*.swift")}
        for path, expected in sources.items():
            check_path = args.repo / path if args.working_tree else (args.source_dir / path if args.source_dir else None)
            if check_path and check_path.exists() and check_path.read_bytes() != expected:
                raise RuntimeError(f"Source changed during snapshot: {path}")
        manifest = {"reference_commit": args.ref, "compiler": compiler.strip(),
                    "script_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                    "source_mode": "working_tree" if args.working_tree else ("override_dir" if args.source_dir else "git_ref"),
                    "repository": str(args.repo),
                    "repository_head": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=args.repo, text=True).strip(),
                    "source_override_dir": str(args.source_dir) if args.source_dir else None,
                    "source_sha256": {p: hashlib.sha256(data).hexdigest() for p, data in sources.items()},
                    "extracted_declarations": slices, "generated_sha256": generated,
                    "scope": "Unchanged Swift functions; explicit input-only adapters. No BLE, UI rendering, disk persistence or real health data."}
        if args.test_file:
            package_sources = folder / "Sources" / "Strap"
            package_sources.mkdir(parents=True)
            for swift_file in folder.glob("*.swift"):
                shutil.move(str(swift_file), package_sources / swift_file.name)
            test_directory = folder / "Tests" / "StrapTests"
            test_directory.mkdir(parents=True)
            manifest["test_sha256"] = {}
            for test_file in args.test_file:
                test_data = test_file.read_bytes()
                (test_directory / test_file.name).write_bytes(test_data)
                manifest["test_sha256"][str(test_file)] = hashlib.sha256(test_data).hexdigest()
            (folder / "Package.swift").write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "StrapVitalsReview", targets: [
    .target(name: "Strap"), .testTarget(name: "StrapTests", dependencies: ["Strap"])
])
''')
            (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
            swift = str(Path(args.swiftc).with_name("swift"))
            tested = subprocess.run([swift, "test", "--jobs", "4", "--package-path", str(folder)],
                                    text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            (output / "build_test.log").write_text(tested.stdout)
            print(tested.stdout)
            return tested.returncode
        (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        command = [args.swiftc, "-swift-version", "5", "-O", *map(str, sorted(folder.glob("*.swift"))), "-o", str(folder / "probe")]
        compiled = subprocess.run(command, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        (output / "build.log").write_text(compiled.stdout)
        if compiled.returncode:
            print(compiled.stdout)
            return compiled.returncode
        result = subprocess.run([str(folder / "probe")], text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        (output / "runtime.log").write_text(result.stderr)
        (output / "observations.json").write_text(result.stdout)
        print(result.stdout)
        return result.returncode


if __name__ == "__main__":
    raise SystemExit(main())

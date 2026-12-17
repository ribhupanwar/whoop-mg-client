#!/usr/bin/env python3
"""Compile exact HealthMonitor + lookup methods with explicit fixture-only types.

This is native Swift execution of the named source subset, NOT an iOS app build
or native XCTest. Full integration regressions live in HealthMonitorSessionTimezoneTests.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[3]
FILES = ['ios/Strap/Analysis/HealthMonitor.swift', 'ios/Strap/Analysis/CaptureAnalysis.swift',
         'ios/Strap/Analysis/SleepReliabilityV5.swift']


def method(source, marker):
    start = source.index(marker)
    body = source.index('{', start)
    depth = 1
    end = body + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


FIXTURE_TYPES = r'''
import Foundation
struct SleepSession { let startUnix: Int; let endUnix: Int; let timezoneIdentifier: String? }
struct DayMetrics {
 let dateKey: String; let state: String; let sleepStartUnix: Int?; let sleepEndUnix: Int?
 let restingHR: Double?; let lnRMSSD: Double?; let hrvWindowSeconds: Int
 let restingHRWindowSeconds: Int?; let respiratoryWindows: Int?; let respiratoryRate: Double?
 let sleepDurationReliable: Bool?; let skinTemperatureSeconds: Int?; let skinTemperatureSource: String?
 let skinTemperatureC: Double?; let oxygenCandidatePct: Double?
}
enum JournalStore {
 static func dayKey(for date: Date, calendar: Calendar) -> String {
  let parts = calendar.dateComponents([.year,.month,.day], from: date)
  return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
 }
}
enum Stats { static func mean(_ values: [Double]) -> Double { values.reduce(0,+) / Double(values.count) } }
enum NightTemperature { static let source = "fixture_source" }
'''

MAIN = r'''
let wake = Int(ISO8601DateFormatter().date(from: "2026-12-06T20:30:00Z")!.timeIntervalSince1970)
let session = SleepSession(startUnix: wake - 3600, endUnix: wake + 1, timezoneIdentifier: "Asia/Kolkata")
func day(_ key: String, _ rate: Double = 16, _ offset: Int = 0) -> DayMetrics {
 DayMetrics(dateKey: key, state: "sleep", sleepStartUnix: session.startUnix + offset, sleepEndUnix: wake + offset,
 restingHR: 60, lnRMSSD: log(30), hrvWindowSeconds: 300, restingHRWindowSeconds: 300,
 respiratoryWindows: 3, respiratoryRate: rate, sleepDurationReliable: true, skinTemperatureSeconds: 300,
 skinTemperatureSource: NightTemperature.source, skinTemperatureC: 34, oxygenCandidatePct: 97)
}
var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
var india = utc; india.timeZone = TimeZone(identifier: "Asia/Kolkata")!
let recorded = day("2026-12-07")
let caller = day("2026-12-06", 20)
var checks: [[String: Any]] = []
func check(_ name: String, _ actual: Double?, _ expected: Double?) {
 checks.append(["name": name, "actual": actual.map { $0 as Any } ?? NSNull(),
                "expected": expected.map { $0 as Any } ?? NSNull(), "passed": actual == expected])
}
check("recorded_date_health_monitor", HealthMonitor.make(days: [recorded], session: session, calendar: utc)[.respiration].value, 16)
check("recorded_date_recovery_lookup", DailyAnalysis.recoveryDay(for: session, in: [recorded], calendar: utc)?.respiratoryRate, 16)
check("exact_bounds_caller_fallback", DailyAnalysis.recoveryDay(for: session, in: [caller], calendar: utc)?.respiratoryRate, 20)
check("recorded_date_preferred", DailyAnalysis.recoveryDay(for: session, in: [recorded, caller], calendar: utc)?.respiratoryRate, 16)
check("recorded_date_preferred_reverse", DailyAnalysis.recoveryDay(for: session, in: [caller, recorded], calendar: utc)?.respiratoryRate, 16)
check("duplicate_current_night_not_baseline", Double(HealthMonitor.make(days: [recorded, caller], session: session, calendar: utc)[.respiration].baselineDays), 0)
for zone: String? in [nil, "invalid/timezone"] {
 let legacy = SleepSession(startUnix: session.startUnix, endUnix: session.endUnix, timezoneIdentifier: zone)
 check(zone == nil ? "legacy_nil_zone" : "legacy_invalid_zone", HealthMonitor.make(days: [caller], session: legacy, calendar: utc)[.respiration].value, 20)
}
check("wrong_bounds_rejected", DailyAnalysis.recoveryDay(for: session, in: [day("2026-12-07", 16, 30), day("2026-12-06", 20, 30)], calendar: utc)?.respiratoryRate, nil)
let prior = (-7 ... -1).map { offset -> DayMetrics in
 let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(wake + offset * 86400)), calendar: india)
 return day(key, 16, offset * 86400)
}
let report = HealthMonitor.make(days: prior + [recorded, day("2026-12-08", 24, 86400)], session: session, calendar: utc)
check("seven_prior_nights", Double(report[.respiration].baselineDays), 7)
check("current_and_future_not_baseline", report[.respiration].reference?.upperBound, 16)
check("oxygen_never_promoted_to_measurement", report[.oxygen].value, nil)
check("oxygen_candidate_retained", report[.oxygen].nightlyOxygenCandidate, 97)
let data = try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys])
print(String(decoding: data, as: UTF8.self))
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--swiftc', default=shutil.which('swiftc'))
    source_group = parser.add_mutually_exclusive_group()
    source_group.add_argument('--source-ref', help='optional git revision, never modifies the checkout')
    source_group.add_argument('--source-dir', type=Path, help='read exact implementation from an isolated source directory')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if not args.swiftc:
        parser.error('Swift compiler unavailable; supply --swiftc or run native CI')
    source_root = args.source_dir.resolve() if args.source_dir else ROOT
    source = {p: (subprocess.check_output(['git', 'show', f'{args.source_ref}:{p}'], cwd=ROOT).decode()
                  if args.source_ref else (source_root / p).read_text()) for p in FILES}
    harness = FIXTURE_TYPES + '\n' + source[FILES[0]]
    harness += '\nenum DailyAnalysis {\n' + method(source[FILES[1]], '    static func recoveryDay(') + '\n}'
    harness += '\nenum SleepReliabilityV5 {\n' + method(source[FILES[2]], '    static func wakeDayCalendar(') + '\n}'
    harness += '\n' + MAIN
    with tempfile.TemporaryDirectory() as temporary:
        path = Path(temporary)
        (path / 'main.swift').write_text(harness)
        subprocess.run([args.swiftc, str(path / 'main.swift'), '-o', str(path / 'repro')], check=True)
        checks = json.loads(subprocess.check_output([str(path / 'repro')]))
    report = {'scope': 'native source-exact subset with fixture-only dependency types; not full iOS/XCTest',
              'source_ref': args.source_ref or ('source_directory' if args.source_dir else 'working_tree'),
              'source_directory': str(source_root) if args.source_dir else None,
              'source_sha256': {p: hashlib.sha256(s.encode()).hexdigest() for p, s in source.items()},
              'swift_version': subprocess.check_output([args.swiftc, '--version']).decode().strip(),
              'checks': checks, 'passed': sum(c['passed'] for c in checks), 'total': len(checks)}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, allow_nan=False) + '\n')
    print(f"{report['passed']}/{report['total']} expected behaviors; source={report['source_ref']}")
    raise SystemExit(0 if all(c['passed'] for c in checks) else 1)


if __name__ == '__main__':
    main()

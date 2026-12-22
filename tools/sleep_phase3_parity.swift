import CryptoKit
import Foundation
import XCTest
@testable import Strap

// This template is instantiated exclusively from synthetic fixture data by
// sleep_phase3_parity.py. It never accepts a device capture or saved app data.
final class SleepPhase3ParityTests: XCTestCase {
    private struct Segment: Decodable {
        let seconds: Int
        let hr: Int?
        let motionMg: Int?
        let state: Int?
        let rr: [Int]
        let padding: Bool

        enum CodingKeys: String, CodingKey {
            case seconds, hr, state, rr, padding
            case motionMg = "motion_mg"
        }
    }

    private struct Scenario: Decodable {
        let name: String
        let arm: String
        let expectedCount: Int
        let segments: [Segment]
        let duplicateOffsets: [Int]?

        enum CodingKeys: String, CodingKey {
            case name, arm, segments
            case expectedCount = "expected_count"
            case duplicateOffsets = "duplicate_offsets"
        }
    }

    private struct Snapshot: Decodable {
        let schema: Int
        let startUnix: UInt32
        let timezoneOffsetSeconds: Int
        let version: Int
        let flags: Int
        let subsecQ15: Int
        let cases: [Scenario]

        enum CodingKeys: String, CodingKey {
            case schema, version, flags, cases
            case startUnix = "start_unix"
            case timezoneOffsetSeconds = "timezone_offset_seconds"
            case subsecQ15 = "subsec_q15"
        }
    }

    private struct Window: Codable, Equatable {
        let start: Int
        let end: Int
        let duration: Int
        let wakeEvents: Int
    }

    private struct StageOutput: Codable {
        let start: Int
        let end: Int
        let wake: Double
        let light: Double
        let deep: Double
        let rem: Double
        let epochs: Int
    }

    private struct Reference: Decodable {
        let fixedStage: StageOutput?
        let input: [String: Int]
        let canonical: [String: Int]
        let windows: [Window]
    }

    private func rows(_ snapshot: Snapshot, _ scenario: Scenario) -> [V18Sample] {
        var index = 0
        var result: [V18Sample] = []
        let duplicates = Set(scenario.duplicateOffsets ?? [])
        for segment in scenario.segments {
            for _ in 0..<segment.seconds {
                index += 1
                guard let hr = segment.hr else { continue }
                let unix = snapshot.startUnix + UInt32(index - 1)
                let header = BandRecordHeader(version: snapshot.version, flags: snapshot.flags,
                                              recordIndex: UInt32(index), unix: unix,
                                              subsecQ15: snapshot.subsecQ15)
                result.append(V18Sample(header: header, heartRate: hr, rrIntervalsMS: segment.rr,
                                        dynamicAccelG: segment.motionMg.map { Double($0) / 1000 },
                                        gravityXG: 0, gravityYG: 0, gravityZG: 1, skinTempC: 32,
                                        sleepState: segment.state, rrPaddingValid: segment.padding))
                if duplicates.contains(index - 1) {
                    let repeatHeader = BandRecordHeader(version: snapshot.version, flags: snapshot.flags,
                                                        recordIndex: UInt32(index + 100000), unix: unix,
                                                        subsecQ15: snapshot.subsecQ15)
                    result.append(V18Sample(header: repeatHeader, heartRate: 0))
                }
            }
        }
        return result
    }

    private func observations(_ rows: [V18Sample]) -> [String: Int] {
        let keys = ["rows", "versions", "flags", "recordIndices", "seconds", "q15", "hr",
                    "presentMotion", "motionMilliG", "gravityZ", "skinDeciC", "state",
                    "rrCount", "rrMilliseconds", "invalidPadding", "worn"]
        var output = Dictionary(uniqueKeysWithValues: keys.map { ($0, 0) })
        for r in rows {
            let h = r.header
            let values: [Int] = [
                1, h.version, h.flags, Int(h.recordIndex), Int(h.unix), h.subsecQ15, r.heartRate,
                r.dynamicAccelG == nil ? 0 : 1,
                Int(((r.dynamicAccelG ?? 0) * 1000).rounded()),
                Int((r.gravityZG ?? 0).rounded()), Int(((r.skinTempC ?? 0) * 10).rounded()),
                r.sleepState ?? 0, r.rrIntervalsMS.count, r.rrIntervalsMS.reduce(0, +),
                r.rrPaddingValid ? 0 : 1, r.wearing ? 1 : 0
            ]
            for (key, value) in zip(keys, values) { output[key, default: 0] += value }
        }
        return output
    }

    func testPythonAndNativeUseSameSyntheticSnapshot() throws {
        let snapshot = Data(#"__SLEEP_PHASE3_SNAPSHOT__"#.utf8)
        let reference = Data(#"__SLEEP_PHASE3_REFERENCE__"#.utf8)
        let digest = "__SLEEP_PHASE3_SHA256__"
        XCTAssertEqual(SHA256.hash(data: snapshot).map { String(format: "%02x", $0) }.joined(), digest)
        let decoder = JSONDecoder()
        let input = try decoder.decode(Snapshot.self, from: snapshot)
        let expected = try decoder.decode([String: Reference].self, from: reference)
        XCTAssertEqual(input.schema, 1)
        XCTAssertEqual(input.cases.count, 5)
        XCTAssertEqual(Set(input.cases.map(\.name)), Set(expected.keys))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: input.timezoneOffsetSeconds))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        for scenario in input.cases {
            let ref = try XCTUnwrap(expected[scenario.name])
            let samples = rows(input, scenario)
            XCTAssertEqual(observations(samples), ref.input, "\(scenario.name) input mapping")
            let canonical = Array(HistoricalCaptureRecovery.merged(samples).values)
            XCTAssertEqual(observations(canonical), ref.canonical, "\(scenario.name) duplicate selection")
            var trace: [String] = []
            let periods = SleepDetect.detect(samples, calendar: calendar) { event in
                if let gate = event["gate"] as? String, let verdict = event["verdict"] as? String {
                    trace.append("\(gate):\(verdict)")
                }
            }
            let swift = periods.map { p in
                Window(start: p.startUnix, end: p.endUnix + 1, duration: p.durationS, wakeEvents: p.wakeEvents)
            }
            // Publication is a separate layer: intentionally no off-device cache,
            // edits or prior sessions. Do not compare it to detector-only Python.
            let published = SleepSession.makeAll(samples: samples, periods: periods,
                                                overrides: [:], calendar: calendar)
            let nativeOutput = String(decoding: try encoder.encode(swift), as: UTF8.self)
            let pythonOutput = String(decoding: try encoder.encode(ref.windows), as: UTF8.self)
            let appOutput = published.map { "[\($0.startUnix),\($0.endUnix)]" }.joined(separator: ",")
            print("SLEEP_PHASE3_PARITY \(scenario.name) \(scenario.arm) sha256=\(digest)" +
                  " swift=\(nativeOutput) python=\(pythonOutput) published=[\(appOutput)]" +
                  " nativeGates=\(trace.prefix(100).joined(separator: ","))")
            if let fixed = ref.fixedStage {
                // Compare staging only after pinning both implementations to
                // the same half-open boundary, independent of detector output.
                let period = SleepPeriod(startUnix: fixed.start, endUnix: fixed.end - 1,
                                         quietFraction: 0, meanHR: 0, wakeEvents: 0)
                let staged = SleepStager.stage(samples: samples, period: period)
                XCTAssertFalse(staged.segments.isEmpty, "expected native staging on the full synthetic night")
                let stage = StageOutput(start: fixed.start, end: fixed.end,
                                        wake: staged.wakeMinutes, light: staged.lightMinutes,
                                        deep: staged.deepMinutes, rem: staged.remMinutes,
                                        epochs: staged.epochs)
                let nativeStages = String(decoding: try encoder.encode(stage), as: UTF8.self)
                let pythonStages = String(decoding: try encoder.encode(fixed), as: UTF8.self)
                print("SLEEP_PHASE3_STAGE_OBSERVE swift=\(nativeStages) python=\(pythonStages)")
            }
            XCTAssertTrue(swift.allSatisfy { $0.start < $0.end && $0.duration == $0.end - $0.start })
            if scenario.arm == "exact" {
                XCTAssertEqual(swift.count, scenario.expectedCount)
                XCTAssertEqual(swift, ref.windows, "\(scenario.name) exact synthetic contract")
            } else {
                XCTAssertEqual(scenario.arm, "observe")
                XCTAssertFalse(swift.isEmpty, "\(scenario.name) should exercise a real native period")
            }
        }
    }
}

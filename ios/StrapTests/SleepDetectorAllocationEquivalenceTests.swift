import Foundation
import XCTest
#if canImport(Strap)
@testable import Strap
#endif

/// Small synthetic software-contract witnesses from the pinned #753 detector.
/// These assert unchanged whole-window selection and coverage, not physiological
/// accuracy or device memory pressure. The largest fixture is only 21,601 rows.
final class SleepDetectorAllocationEquivalenceTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return c
    }

    private var origin: Int {
        Int(calendar.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 0))!.timeIntervalSince1970)
    }

    private func row(_ offset: Int, hr: Int, motion: Double?, state: Int,
                     worn: Bool = true, rr: [Int] = []) -> V18Sample {
        let unix = UInt32(origin + offset)
        return V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
                recordIndex: unix, unix: unix, subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: rr,
            dynamicAccelG: worn ? motion : 0.001,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            skinTempC: worn ? nil : 20, sleepStateByte: state << 4, sleepState: state)
    }

    private func detect(_ rows: [V18Sample]) -> (periods: [SleepPeriod], trace: [[String: Any]]) {
        var trace: [[String: Any]] = []
        let periods = SleepDetect.detect(rows, calendar: calendar, traceSink: { trace.append($0) })
        return (periods, trace)
    }

    private func assertWakeReference(_ result: (periods: [SleepPeriod], trace: [[String: Any]]),
                                     expected: Double, file: StaticString = #filePath, line: UInt = #line) {
        let candidate = result.trace.first { $0["gate"] as? String == "actigraphy" }
        XCTAssertEqual(candidate?["awakeHR"] as? Double, expected, file: file, line: line)
    }

    func testGlobalCoverageBoundaryAndEvenMedianRemainExact() {
        let prefix = (0..<5400).map { row($0, hr: 55, motion: 0.004, state: 2) }
        let rates = [35, 220, 79, 80, 219, 36]
        let measured = (10000..<15400).map { row($0, hr: rates[$0 % rates.count], motion: 0.09, state: 0) }
        let absent = (20000..<30800).map { row($0, hr: 100, motion: nil, state: 0) }
        let expected = SleepPeriod(startUnix: origin, endUnix: origin + 5399,
            quietFraction: 1, meanHR: 55, wakeEvents: 0)
        let dense = detect(prefix + measured)
        XCTAssertEqual(dense.periods, [expected])
        assertWakeReference(dense, expected: 79.5)
        let half = detect(prefix + measured + absent)
        XCTAssertEqual(half.periods, [expected])
        assertWakeReference(half, expected: 79.5)
        XCTAssertFalse(half.trace.contains { $0["gate"] as? String == "sparseBridge" })
        let below = detect(prefix + measured + absent + [row(30800, hr: 100, motion: nil, state: 0)])
        XCTAssertTrue(below.periods.isEmpty)
        XCTAssertTrue(below.trace.contains {
            $0["gate"] as? String == "sparseBridge" && $0["verdict"] as? String == "sparse"
        })
    }

    func testOddMedianWithInvalidReplayAndOutOfOrderInputs() {
        let sleep = (0..<5400).map { row($0, hr: 55, motion: 0.004, state: 2) }
        let rates = [35, 220, 79, 80, 219, 36]
        let measured = (10000..<15400).map { row($0, hr: rates[$0 % rates.count], motion: 0.09, state: 0) }
        let last = row(15400, hr: 80, motion: 0.09, state: 0)
        let ordered = sleep + measured + [last]
        let original = detect(ordered)
        XCTAssertEqual(original.periods, [SleepPeriod(startUnix: origin, endUnix: origin + 5399,
            quietFraction: 1, meanHR: 55, wakeEvents: 0)])
        assertWakeReference(original, expected: 80)
        // Valid original wins zero-HR retransmission under the existing
        // whole-record rule. Neither retransmission nor order expands coverage.
        let invalid = row(15400, hr: 0, motion: 0.5, state: 0, rr: [800])
        let replay = [invalid, last] + Array(ordered.reversed())
        let replayed = detect(replay)
        XCTAssertEqual(replayed.periods, original.periods)
        assertWakeReference(replayed, expected: 80)
    }

    func testMissingAndOffWristUnionStillRejectsAtExactlyHalf() {
        let offsets = Array(stride(from: 0, to: 3600, by: 2)) + [3599]
        let active = (4200..<4800).map { row($0, hr: 90, motion: 0.20, state: 0) }
        let sleep = offsets.map { row($0, hr: 55, motion: 0.004, state: 2) }
        let admitted = detect(sleep + active)
        XCTAssertEqual(admitted.periods, [SleepPeriod(startUnix: origin, endUnix: origin + 3599,
            quietFraction: 1, meanHR: 55, wakeEvents: 0)])
        var interrupted = sleep
        // This positive HR row is nonetheless off-wrist under the actual
        // existing cold/still tabletop predicate, not a test-only contact flag.
        interrupted[100] = row(offsets[100], hr: 55, motion: 0.001, state: 2, worn: false)
        XCTAssertFalse(interrupted[100].wearing)
        let rejected = detect(interrupted + active)
        XCTAssertTrue(rejected.periods.isEmpty)
        let veto = rejected.trace.first { $0["gate"] as? String == "offWrist" }
        XCTAssertEqual(veto?["offWristFraction"] as? Double, 0.5)
        XCTAssertEqual(veto?["verdict"] as? String, "dropped")
    }
}

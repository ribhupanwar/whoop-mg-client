import Foundation
import XCTest
@testable import Strap

final class HRVAllocationPeriodCompatibilityTests: XCTestCase {
    private let epoch = 1_794_681_000

    private func row(_ delta: Int, motion: Double? = 0.006, rr: [Int]? = nil,
                     heartRate: Int = 62) -> V18Sample {
        let unix = UInt32(epoch + delta)
        return V18Sample(header: .init(version: 18, flags: 0x80, recordIndex: unix,
                                     unix: unix, subsecQ15: 0),
                         heartRate: heartRate, rrIntervalsMS: rr ?? [800 + 10 * (delta % 2)],
                         dynamicAccelG: motion)
    }

    private func restricted(_ samples: [V18Sample],
                            _ periods: [(startUnix: Int, endUnix: Int)]?) -> [V18Sample] {
        guard let periods, !periods.isEmpty else { return samples }
        return samples.filter { sample in
            periods.contains { $0.startUnix <= sample.unix && sample.unix <= $0.endUnix }
        }
    }

    private func compare(_ rows: [V18Sample], _ periods: [(startUnix: Int, endUnix: Int)]?,
                         requireRRDuration: Bool = false, window: Int = 60,
                         file: StaticString = #filePath, line: UInt = #line) {
        let expected = Hrv.restingHRV(restricted(rows, periods), minWindowS: window,
                                      requireRRDuration: requireRRDuration)
        let actual = Hrv.restingHRV(rows, minWindowS: window,
                                    requireRRDuration: requireRRDuration, inPeriods: periods)
        XCTAssertEqual(actual.result, expected.result, file: file, line: line)
        XCTAssertEqual(actual.windowSeconds, expected.windowSeconds, file: file, line: line)
    }

    func testOutsideQuietEvidenceCannotRescueUnorderedRestrictedWindow() {
        let rows = (0..<180).map { i in
            row(i, motion: i < 60 ? 0.2 : 0.006, rr: i < 60 ? [] : nil)
        }
        let period = [(startUnix: epoch, endUnix: epoch + 59)]
        XCTAssertNotNil(Hrv.restingHRV(rows).result.rmssdMS)
        // The same requested interval contains no verified quiet rows regardless
        // of arrival order or a duplicate record outside that interval.
        for input in [rows, Array(rows.reversed()), rows + [rows[170]]] {
            let result = Hrv.restingHRV(input, inPeriods: period)
            XCTAssertEqual(result.result, .empty)
            XCTAssertEqual(result.windowSeconds, 0)
        }
    }

    func testOverlappingAndDisjointBoundsMatchFilterBeforeSelection() {
        let rows = (0..<550).map { i in row(i, motion: i == 150 ? nil : 0.006) }
        let period = [(startUnix: epoch + 40, endUnix: epoch + 129),
                      (startUnix: epoch + 120, endUnix: epoch + 160),
                      (startUnix: epoch + 330, endUnix: epoch + 460),
                      (startUnix: epoch + 500, endUnix: epoch + 499)]
        // First eligible duplicate and original arrival ordering remain intact.
        let conflict = row(90, motion: 0.006, rr: [990, 1000])
        for input in [rows, Array(rows.reversed()), [conflict] + rows,
                      rows + [conflict]] {
            compare(input, period)
            compare(input, Array(period.reversed()))
            compare(input, period, requireRRDuration: true)
        }
    }

    func testNilAndEmptyPeriodsPreserveExistingWholeInputFallback() {
        let rows = (0..<180).map { row($0) }
        for input in [rows, Array(rows.reversed()), rows + [row(90, rr: [810, 820])]] {
            compare(input, nil)
            compare(input, [])
            compare(input, nil, requireRRDuration: true)
            compare(input, [], requireRRDuration: true)
        }
    }

    func testRRDurationGateAndGapStayScopedToRequestedInterval() {
        // Valid evidence outside the range cannot resurrect an overcounted
        // period. Keep both aligned clock and complete-run-prefix duration gates.
        let rows = (0..<790).compactMap { i -> V18Sample? in
            if i == 250 { return nil }
            return row(i, rr: i >= 100 && i < 420 ? [800, 810] : [800 + 10 * (i % 2)])
        }
        let period = [(startUnix: epoch + 101, endUnix: epoch + 419)]
        for input in [rows, Array(rows.reversed()), rows + [row(500)]] {
            compare(input, period, requireRRDuration: true, window: 60)
            let actual = Hrv.restingHRV(input, minWindowS: 60, requireRRDuration: true,
                                        inPeriods: period)
            XCTAssertEqual(actual.result, .empty)
            XCTAssertEqual(actual.windowSeconds, 0)
        }
    }

    func testDiagnosticUsesExactlyTheSameScopeForUnorderedInput() {
        let rows = (0..<180).map { i in row(i, motion: i < 60 ? 0.2 : 0.006) }
        let period = [(startUnix: epoch, endUnix: epoch + 59)]
        for input in [rows, Array(rows.reversed()), rows + [row(170)]] {
            let reason = Hrv.restingQualityReason(input, inPeriods: period)
            XCTAssertEqual(reason, Hrv.restingQualityReason(restricted(input, period)))
            XCTAssertEqual(reason, "No motion-verified quiet seconds")
        }
    }

    func testMissingSecondsAndFirstEligibleDuplicateRemainDeterministic() {
        let rows = (0..<360).compactMap { i -> V18Sample? in
            if i >= 140 && i < 152 { return nil }
            return row(i, rr: [800 + 10 * (i % 2)])
        }
        let period = [(startUnix: epoch + 40, endUnix: epoch + 270)]
        let conflict = row(60, rr: [750, 760])
        for input in [[conflict] + rows, rows + [conflict],
                      Array((rows + [conflict]).reversed())] {
            compare(input, period)
            compare(input, period, requireRRDuration: true)
        }
    }
}

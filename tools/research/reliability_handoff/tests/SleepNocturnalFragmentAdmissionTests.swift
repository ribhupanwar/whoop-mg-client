import XCTest
@testable import Strap

/// Synthetic full-detector regressions. The existing 45-minute fragment policy
/// must be reachable before merging; an unmerged fragment is still below the
/// final 60-minute default minimum. No physiological threshold is changed.
final class SleepNocturnalFragmentAdmissionTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return value
    }

    private func time(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Int {
        Int(calendar.date(from: DateComponents(year: 2026, month: 12, day: day,
                                               hour: hour, minute: minute))!.timeIntervalSince1970)
    }

    private func row(_ second: Int, hr: Int = 55, motion: Double = 0.007,
                     state: Int = 2) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
            recordIndex: UInt32(second), unix: UInt32(second), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: hr > 0 ? [60_000 / hr] : [],
            dynamicAccelG: motion, gravityXG: 0, gravityYG: 0, gravityZG: 1,
            sleepState: state)
    }

    private func block(_ start: Int, _ end: Int, hr: Int = 55,
                       motion: Double = 0.007, state: Int = 2) -> [V18Sample] {
        (start..<end).map { row($0, hr: hr, motion: motion, state: state) }
    }

    private func capture(start: Int, firstMinutes: Int = 50,
                         gapHR: Int = 80, gapMotion: Double = 0.10,
                         keepGap: (Int) -> Bool = { _ in true }) -> (rows: [V18Sample], resumed: Int, end: Int) {
        let firstEnd = start + firstMinutes * 60
        let resumed = firstEnd + 10 * 60
        let end = resumed + 4 * 3600
        var rows = block(start - 1800, start, hr: 90, motion: 0.20, state: 0)
        rows += block(start, firstEnd)
        rows += (firstEnd..<resumed).filter { keepGap($0 - firstEnd) }.map {
            row($0, hr: gapHR, motion: gapMotion, state: 3)
        }
        rows += block(resumed, end)
        rows += block(end, end + 1800, hr: 90, motion: 0.20, state: 0)
        return (rows, resumed, end)
    }

    func testFiftyMinuteNocturnalFragmentReachesExistingMergePolicy() throws {
        let start = time(5, 23)
        let fixture = capture(start: start)
        var trace: [[String: Any]] = []
        let periods = SleepDetect.detect(fixture.rows, calendar: calendar,
                                         traceSink: { trace.append($0) })
        XCTAssertEqual(periods.count, 1)
        let night = try XCTUnwrap(periods.first)
        XCTAssertEqual(night.startUnix, start,
            "The qualified first 50 minutes must reach merging; trace: \(trace)")
        XCTAssertEqual(night.endUnix, fixture.end - 1)
        XCTAssertEqual(night.durationS, 5 * 3600)
        XCTAssertGreaterThanOrEqual(night.wakeEvents, 1)
        XCTAssertFalse(trace.contains {
            ($0["gate"] as? String) == "preSplitMinSleep"
                && ($0["start"] as? Int) == start && ($0["verdict"] as? String) == "dropped"
        })
    }

    func testIsolatedFiftyMinuteNocturnalFragmentStillFailsFinalMinimum() {
        let start = time(5, 23)
        let end = start + 50 * 60
        var rows = block(start - 1800, start, hr: 90, motion: 0.20, state: 0)
        rows += block(start, end)
        rows += block(end, end + 1800, hr: 90, motion: 0.20, state: 0)
        XCTAssertTrue(SleepDetect.detect(rows, calendar: calendar).isEmpty)
    }

    func testFortyFourMinuteFragmentRemainsBelowExistingFragmentMinimum() throws {
        let fixture = capture(start: time(5, 23), firstMinutes: 44)
        let periods = SleepDetect.detect(fixture.rows, calendar: calendar)
        XCTAssertEqual(periods.count, 1)
        XCTAssertEqual(try XCTUnwrap(periods.first).startUnix, fixture.resumed)
    }

    func testDaytimeFiftyMinuteRestDoesNotGainNocturnalAdmission() throws {
        let fixture = capture(start: time(5, 13))
        let periods = SleepDetect.detect(fixture.rows, calendar: calendar)
        XCTAssertEqual(periods.count, 1)
        XCTAssertEqual(try XCTUnwrap(periods.first).startUnix, fixture.resumed)
    }

    func testOffWristInterruptionDoesNotBridgeShortFragment() throws {
        let fixture = capture(start: time(5, 23), gapHR: 0)
        let periods = SleepDetect.detect(fixture.rows, calendar: calendar)
        XCTAssertEqual(periods.count, 1)
        XCTAssertEqual(try XCTUnwrap(periods.first).startUnix, fixture.resumed)
    }

    func testActiveWorkoutInterruptionDoesNotBridgeShortFragment() throws {
        let fixture = capture(start: time(5, 23), gapHR: 100, gapMotion: 0.25)
        let periods = SleepDetect.detect(fixture.rows, calendar: calendar)
        XCTAssertEqual(periods.count, 1)
        XCTAssertEqual(try XCTUnwrap(periods.first).startUnix, fixture.resumed)
    }

    func testUnobservedInterruptionDoesNotBridgeShortFragment() throws {
        let fixture = capture(start: time(5, 23), keepGap: { _ in false })
        let periods = SleepDetect.detect(fixture.rows, calendar: calendar)
        XCTAssertEqual(periods.count, 1)
        XCTAssertEqual(try XCTUnwrap(periods.first).startUnix, fixture.resumed)
    }

    func testHalfCoveredInterruptionStillFailsSixtyPercentMergeCoverage() throws {
        let fixture = capture(start: time(5, 23), keepGap: { $0.isMultiple(of: 2) })
        let periods = SleepDetect.detect(fixture.rows, calendar: calendar)
        XCTAssertEqual(periods.count, 1)
        XCTAssertEqual(try XCTUnwrap(periods.first).startUnix, fixture.resumed)
    }

    func testOffWristFirstFragmentCannotEstablishEarlierOnset() throws {
        let start = time(5, 23)
        let fixture = capture(start: start)
        let rows = fixture.rows.map { value in
            start <= value.unix && value.unix < start + 50 * 60
                ? row(value.unix, hr: 0) : value
        }
        let periods = SleepDetect.detect(rows, calendar: calendar)
        XCTAssertEqual(periods.count, 1)
        XCTAssertEqual(try XCTUnwrap(periods.first).startUnix, fixture.resumed)
    }
}

import Foundation
import XCTest
// The portable runner supplies source-extracted app types. In StrapTests use:
// @testable import Strap

final class RecoveryNightBindingRegressionTests: XCTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: zone)!
        return value
    }
    private var india: Calendar { calendar("Asia/Kolkata") }
    private var travel: Calendar { calendar("America/Los_Angeles") }

    // Same physical-night fixture as HealthMonitorNightBindingRegressionTests.
    private func session(zone: String? = "Asia/Kolkata") -> SleepSession {
        let format = ISO8601DateFormatter()
        let start = Int(format.date(from: "2026-12-06T17:00:00Z")!.timeIntervalSince1970)
        let end = Int(format.date(from: "2026-12-07T01:00:00Z")!.timeIntervalSince1970)
        return SleepSession(startUnix: start, endUnix: end, timezoneIdentifier: zone)
    }

    private func day(_ key: String, night: SleepSession? = nil,
                     hrv: Double? = exp(4), rhr: Double? = 55) -> DayMetrics {
        DayMetrics(dateKey: key, state: "sleep", restingHR: rhr,
            lnRMSSD: hrv.map(log), hrvWindowSeconds: 300, sleepHours: 8,
            sleepStartUnix: night?.startUnix, sleepEndUnix: night.map { $0.endUnix - 1 },
            strain: nil, steps: nil, sleepDurationReliable: true,
            respiratoryRate: 15, sleepPerformancePct: 90,
            restingHRWindowSeconds: 300, respiratoryWindows: 3)
    }
    private func history(_ count: Int = 7) -> [DayMetrics] {
        (0..<count).map { day(String(format: "2026-11-%02d", 20 + $0)) }
    }
    private func assessment(_ night: SleepSession, _ rows: [DayMetrics],
                            immediate: DayMetrics? = nil, calendar: Calendar) -> DatedRecovery {
        // Root's proposed API; the runner's baseline adapter invokes the exact
        // current BandLink.recoveryAssessment body instead.
        DailyAnalysis.recoveryAssessment(for: night, in: rows, immediateDay: immediate,
            sleepNeedHours: 8, calendar: calendar)
    }

    func testExistingSuccessfulNightKeepsItsScore() {
        let night = session()
        let a = assessment(night, history() + [day("2026-12-07", night: night)], calendar: india)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertEqual(a.day?.dateKey, "2026-12-07")
        XCTAssertEqual(a.result.score, 62)
    }
    func testRecordedNightStillScoresAfterTravel() {
        let night = session()
        let rows = history() + [day("2026-12-07", night: night)]
        XCTAssertNotNil(DailyAnalysis.recoveryDay(for: night, in: rows, calendar: travel))
        let a = assessment(night, rows, calendar: travel)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertEqual(a.dateKey, "2026-12-07")
        XCTAssertEqual(a.day?.dateKey, "2026-12-07")
        XCTAssertEqual(a.result.score, 62)
    }
    func testLegacyCurrentCalendarRowRemainsAccepted() {
        let night = session()
        let a = assessment(night, history() + [day("2026-12-06", night: night)], calendar: travel)
        XCTAssertEqual(a.day?.dateKey, "2026-12-06")
        XCTAssertEqual(a.result.score, 62)
    }
    func testRecordedRowPreferredWhenLegacyAliasAlsoExists() {
        let night = session()
        let saved = day("2026-12-07", night: night)
        let alias = day("2026-12-06", night: night, hrv: 300, rhr: 200)
        for current in [[saved, alias], [alias, saved]] {
            let a = assessment(night, history() + current, calendar: travel)
            XCTAssertEqual(a.day, saved)
            XCTAssertEqual(a.baseline?.days, 7)
            XCTAssertEqual(a.result.score, 62)
        }
    }
    func testCurrentNightAliasCannotUnlockSixDayBaseline() {
        let night = session()
        let rows = history(6) + [day("2026-12-06", night: night), day("2026-12-07", night: night)]
        let a = assessment(night, rows, calendar: india)
        XCTAssertEqual(a.baseline?.days, 6)
        XCTAssertNil(a.result.score)
    }
    func testCurrentNightAliasCannotChangeReadyBaseline() {
        let night = session()
        let saved = day("2026-12-07", night: night)
        let clean = assessment(night, history() + [saved], calendar: india)
        let dirty = assessment(night, history() + [day("2026-12-06", night: night, hrv: 300, rhr: 200), saved], calendar: india)
        XCTAssertEqual(dirty.baseline, clean.baseline)
        XCTAssertEqual(dirty.result, clean.result)
    }
    func testMissingOrInvalidZonePreservesLegacyCalendar() {
        for zone in [nil, "invalid/zone"] as [String?] {
            let night = session(zone: zone)
            let a = assessment(night, history() + [day("2026-12-06", night: night)], calendar: travel)
            XCTAssertEqual(a.result.score, 62)
        }
    }
    func testDifferentNightBoundsCannotSupplyCurrentValues() {
        let night = session()
        let other = SleepSession(startUnix: night.startUnix - 60, endUnix: night.endUnix,
                                 timezoneIdentifier: night.timezoneIdentifier)
        let a = assessment(night, history() + [day("2026-12-07", night: other)], calendar: india)
        XCTAssertNil(a.day)
        XCTAssertNil(a.result.score)
    }
    func testImmediateExactNightUsesSameRecordedCalendar() {
        let night = session()
        let a = assessment(night, history(), immediate: day("2026-12-07", night: night), calendar: travel)
        XCTAssertEqual(a.day?.dateKey, "2026-12-07")
        XCTAssertEqual(a.result.score, 62)
    }
    func testOldPairedDaysSurviveRoundTripAndRecentMissingRows() throws {
        let night = session()
        let old = (1...7).map { day(String(format: "2026-10-%02d", $0)) }
        let recent = (1...30).map { day(String(format: "2026-11-%02d", $0), hrv: nil, rhr: nil) }
        let rows = old + recent + [day("2026-12-07", night: night)]
        let saved = try JSONDecoder().decode([DayMetrics].self, from: JSONEncoder().encode(rows))
        let a = assessment(night, saved, calendar: india)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertEqual(a.baselineDays.map(\.dateKey), old.map(\.dateKey))
        XCTAssertEqual(a.result.score, 62)
    }
    func testCurrentFutureAndDuplicateDatesDoNotUnlockBaseline() {
        let night = session()
        let sameDay = day("2026-12-07", hrv: 300, rhr: 200)
        let future = day("2026-12-08", hrv: 300, rhr: 200)
        let rows = history(6) + [history(6).last!, sameDay, future, day("2026-12-07", night: night)]
        let a = assessment(night, rows, calendar: india)
        XCTAssertEqual(a.baseline?.days, 6)
        XCTAssertNil(a.result.score)
    }
    func testMissingCurrentHRVCannotBeReplacedByHistoricalSuccess() {
        let night = session()
        let a = assessment(night, history() + [day("2026-12-07", night: night, hrv: nil)], calendar: india)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertNotNil(a.day)
        XCTAssertNil(a.result.score)
        XCTAssertEqual(a.result.reason, "needs HRV and resting HR from a rest/sleep window")
    }
}

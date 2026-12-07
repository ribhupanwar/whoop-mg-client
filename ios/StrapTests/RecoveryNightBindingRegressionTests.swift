import Foundation
import XCTest
@testable import Strap

/// Synthetic saved-night fixtures for exact-session Recovery selection.
/// No Recovery weights, physiological gates or baseline recipe are changed.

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
        return session(start: start, end: end, zone: zone)
    }

    private func session(start: Int, end: Int, zone: String?) -> SleepSession {
        let segment = SleepStageSegment(startUnix: start, endUnix: end, stage: .light)
        let staging = SleepStaging(segments: [segment], deepMinutes: 0,
            lightMinutes: Double(end - start) / 60, remMinutes: 0, wakeMinutes: 0,
            epochs: (end - start) / 30, hrCoverage: 1, reason: nil)
        return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: staging, heartRate: [],
            movementBouts: 0, isEdited: false, timezoneIdentifier: zone)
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
        let other = session(start: night.startUnix - 60, end: night.endUnix,
                            zone: night.timezoneIdentifier)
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

    func testExclusiveMidnightWakeUsesTheLastObservedDay() throws {
        let midnight = try XCTUnwrap(india.date(from: DateComponents(
            year: 2026, month: 12, day: 7, hour: 0, minute: 0)))
        let end = Int(midnight.timeIntervalSince1970)
        let night = session(start: end - 8 * 3600, end: end, zone: "Asia/Kolkata")
        let saved = day("2026-12-06", night: night)
        XCTAssertEqual(JournalStore.dayKey(for: midnight, calendar: india), "2026-12-07")
        let a = assessment(night, history() + [saved], calendar: india)
        XCTAssertEqual(a.dateKey, "2026-12-06")
        XCTAssertEqual(a.day, saved)
        XCTAssertEqual(a.result.score, 62)
    }

    func testSavedExactRowKeepsPrecedenceOverConflictingImmediateAlias() {
        let night = session()
        // In particular, a saved legacy key must still outrank a transient
        // recorded-key alias. Combining both arrays would reverse this priority.
        for (savedKey, immediateKey) in [("2026-12-06", "2026-12-07"),
                                         ("2026-12-07", "2026-12-06")] {
            let saved = day(savedKey, night: night)
            let immediate = day(immediateKey, night: night, hrv: 300, rhr: 200)
            let a = assessment(night, history() + [saved], immediate: immediate, calendar: travel)
            XCTAssertEqual(a.day, saved)
            XCTAssertEqual(a.dateKey, savedKey)
            XCTAssertEqual(a.baseline?.days, 7)
            XCTAssertEqual(a.result.score, 62)
        }
    }

    func testDirectEvaluationCurrentNightAliasCannotUnlockSixDayBaseline() {
        let night = session()
        let current = day("2026-12-07", night: night)
        let alias = day("2026-12-06", night: night)
        let prior = history(6)
        let a = DatedRecovery.evaluate(day: current, priorDays: prior + [alias, current],
            date: Date(timeIntervalSince1970: Double(night.endUnix - 1)),
            sleepNeedHours: 8, calendar: india)
        XCTAssertEqual(a.day, current)
        XCTAssertEqual(a.baselineDays.map(\.dateKey), prior.map(\.dateKey))
        XCTAssertEqual(a.baseline?.days, 6)
        XCTAssertNil(a.result.score)
    }

    func testDirectEvaluationCurrentNightAliasCannotChangeReadyBaseline() {
        let night = session()
        let current = day("2026-12-07", night: night)
        let alias = day("2026-12-06", night: night, hrv: 300, rhr: 200)
        let date = Date(timeIntervalSince1970: Double(night.endUnix - 1))
        let clean = DatedRecovery.evaluate(day: current, priorDays: history(),
            date: date, sleepNeedHours: 8, calendar: india)
        let dirty = DatedRecovery.evaluate(day: current, priorDays: history() + [alias, current],
            date: date, sleepNeedHours: 8, calendar: india)
        XCTAssertEqual(dirty.baselineDays.map(\.dateKey), clean.baselineDays.map(\.dateKey))
        XCTAssertEqual(dirty.baseline, clean.baseline)
        XCTAssertEqual(dirty.result, clean.result)
    }

    func testDirectEvaluationUnknownCurrentBoundsPreserveLegacyHistory() {
        let night = session()
        let prior = history()
        let date = Date(timeIntervalSince1970: Double(night.endUnix - 1))
        // Unknown or partially known bounds do not establish that two rows
        // describe the same physical night. Keep the existing legacy baseline.
        for (start, end) in [(nil, nil), (night.startUnix, nil),
                             (nil, night.endUnix - 1)] as [(Int?, Int?)] {
            let current = DayMetrics(dateKey: "2026-12-07", state: "sleep", restingHR: 55,
                lnRMSSD: 4, hrvWindowSeconds: 300, sleepHours: 8,
                sleepStartUnix: start, sleepEndUnix: end, strain: nil, steps: nil,
                sleepDurationReliable: true, respiratoryRate: 15, sleepPerformancePct: 90,
                restingHRWindowSeconds: 300, respiratoryWindows: 3)
            let a = DatedRecovery.evaluate(day: current, priorDays: prior,
                date: date, sleepNeedHours: 8, calendar: india)
            XCTAssertEqual(a.day, current)
            XCTAssertEqual(a.baselineDays.map(\.dateKey), prior.map(\.dateKey))
            XCTAssertEqual(a.baseline?.days, 7)
            XCTAssertEqual(a.result.score, 62)
        }
        let missing = DatedRecovery.evaluate(day: nil, priorDays: prior,
            date: date, sleepNeedHours: 8, calendar: india)
        XCTAssertEqual(missing.baselineDays.map(\.dateKey), prior.map(\.dateKey))
        XCTAssertEqual(missing.baseline?.days, 7)
        XCTAssertNil(missing.result.score)
    }

    func testNilSessionFirstEligibleDayCountsBeforeBaselineExists() {
        let date = Date(timeIntervalSince1970: Double(session().endUnix - 1))
        let prior = history(1)
        let a = DailyAnalysis.recoveryAssessment(for: nil, in: prior,
            sleepNeedHours: 8, date: date, calendar: india)
        XCTAssertEqual(a.dateKey, "2026-12-07")
        XCTAssertEqual(a.baselineDays.count, 1)
        XCTAssertEqual(a.baselineDays.map(\.dateKey), prior.map(\.dateKey))
        // Baseline statistics require two pairs; the readiness count must still
        // show the first eligible day rather than report zero progress.
        XCTAssertNil(a.baseline)
        XCTAssertNil(a.day)
        XCTAssertNil(a.result.score)
        XCTAssertEqual(a.result.reason, "needs at least 7 days of baseline")
    }

    func testNilSessionReadyHistoryReportsMissingCurrentValues() {
        let date = Date(timeIntervalSince1970: Double(session().endUnix - 1))
        let a = DailyAnalysis.recoveryAssessment(for: nil, in: history(),
            sleepNeedHours: 8, date: date, calendar: india)
        XCTAssertEqual(a.baselineDays.count, 7)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertNil(a.day)
        XCTAssertNil(a.result.score)
        XCTAssertEqual(a.result.reason, "needs HRV and resting HR from a rest/sleep window")
    }

    func testNilSessionRetainsOlderPairsBehindRecentMissingRows() {
        let date = Date(timeIntervalSince1970: Double(session().endUnix - 1))
        let old = (1...7).map { day(String(format: "2026-10-%02d", $0)) }
        let recent = (1...30).map { day(String(format: "2026-11-%02d", $0), hrv: nil, rhr: nil) }
        let a = DailyAnalysis.recoveryAssessment(for: nil, in: old + recent,
            sleepNeedHours: 8, date: date, calendar: india)
        XCTAssertEqual(a.baselineDays.map(\.dateKey), old.map(\.dateKey))
        XCTAssertEqual(a.baselineDays.count, 7)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertNil(a.day)
        XCTAssertNil(a.result.score)
        XCTAssertEqual(a.result.reason, "needs HRV and resting HR from a rest/sleep window")
    }

    func testNilSessionReadinessExcludesCurrentFutureDuplicateAndUnpairedRows() {
        let date = Date(timeIntervalSince1970: Double(session().endUnix - 1))
        let prior = history(6)
        let extra = [prior.last!, day("2026-12-07"), day("2026-12-08"),
                     day("2026-12-02", hrv: nil), day("2026-12-03", rhr: nil)]
        let a = DailyAnalysis.recoveryAssessment(for: nil, in: prior + extra,
            sleepNeedHours: 8, date: date, calendar: india)
        XCTAssertEqual(a.dateKey, "2026-12-07")
        XCTAssertEqual(a.baselineDays.map(\.dateKey), prior.map(\.dateKey))
        XCTAssertEqual(a.baselineDays.count, 6)
        XCTAssertEqual(a.baseline?.days, 6)
        XCTAssertNil(a.day)
        XCTAssertNil(a.result.score)
        XCTAssertEqual(a.result.reason, "needs at least 7 days of baseline")
    }
}

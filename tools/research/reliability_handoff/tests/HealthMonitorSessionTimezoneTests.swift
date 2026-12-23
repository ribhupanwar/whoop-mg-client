import Foundation
import XCTest
@testable import Strap

/// Same-window measurements must survive viewing a saved night in another zone.
/// No sensor or scoring inputs change in these fixtures.
final class HealthMonitorSessionTimezoneTests: XCTestCase {
    private func calendar(_ identifier: String) -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: identifier)!
        return result
    }

    private var utc: Calendar { calendar("UTC") }
    private var india: Calendar { calendar("Asia/Kolkata") }
    // Dec 6 UTC, Dec 7 in the session's recorded timezone.
    private var wake: Int {
        Int(ISO8601DateFormatter().date(from: "2026-12-06T20:30:00Z")!.timeIntervalSince1970)
    }

    private func session(offsetDays: Int = 0, zone: String? = "Asia/Kolkata") -> SleepSession {
        let end = wake + offsetDays * 86_400 + 1
        let start = end - 3600
        let staging = SleepStaging(segments: [SleepStageSegment(startUnix: start, endUnix: end, stage: .light)],
            deepMinutes: 0, lightMinutes: 60, remMinutes: 0, wakeMinutes: 0,
            epochs: 120, hrCoverage: 1, reason: nil)
        return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: staging, heartRate: [], movementBouts: 0,
            isEdited: false, sourceEndUnix: end, bandSleepConfirmed: true, timezoneIdentifier: zone)
    }

    private func day(for night: SleepSession, calendar: Calendar, rate: Double = 16) -> DayMetrics {
        DayMetrics(dateKey: JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(night.endUnix - 1)), calendar: calendar),
            state: "sleep", restingHR: 60, lnRMSSD: log(30), hrvWindowSeconds: 300,
            sleepHours: 1, sleepStartUnix: night.startUnix, sleepEndUnix: night.endUnix - 1,
            strain: nil, steps: nil, sleepDurationReliable: true, respiratoryRate: rate,
            restingHRWindowSeconds: 300, respiratoryWindows: 3, oxygenCandidatePct: 97)
    }

    func testRecordedWakeDateSurvivesDifferentViewerCalendar() {
        let night = session()
        let recorded = day(for: night, calendar: india)
        XCTAssertEqual(recorded.dateKey, "2026-12-07")
        XCTAssertEqual(JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(night.endUnix - 1)), calendar: utc), "2026-12-06")
        XCTAssertEqual(DailyAnalysis.recoveryDay(for: night, in: [recorded], calendar: utc)?.respiratoryRate, 16)
        let monitor = HealthMonitor.make(days: [recorded], session: night, calendar: utc)
        XCTAssertEqual(monitor[.respiration].value, 16)
        XCTAssertEqual(monitor[.rhr].value, 60)
        XCTAssertEqual(monitor[.oxygen].nightlyOxygenCandidate, 97)
        XCTAssertNil(monitor[.oxygen].value)
    }

    func testRecordedKeyPreferredToExactWindowCallerKeyRegardlessOfOrder() {
        let night = session()
        let recorded = day(for: night, calendar: india, rate: 16)
        let caller = day(for: night, calendar: utc, rate: 20)
        for rows in [[recorded, caller], [caller, recorded]] {
            XCTAssertEqual(DailyAnalysis.recoveryDay(for: night, in: rows, calendar: utc)?.respiratoryRate, 16)
            let report = HealthMonitor.make(days: rows, session: night, calendar: utc)
            XCTAssertEqual(report[.respiration].value, 16)
            XCTAssertEqual(report[.respiration].baselineDays, 0)
        }
    }

    func testExistingFullHistoryCallerKeyRemainsAvailableForExactBounds() {
        let night = session()
        let caller = day(for: night, calendar: utc, rate: 20)
        XCTAssertEqual(DailyAnalysis.recoveryDay(for: night, in: [caller], calendar: utc)?.respiratoryRate, 20)
        XCTAssertEqual(HealthMonitor.make(days: [caller], session: night, calendar: utc)[.respiration].value, 20)
    }

    func testLegacyAndInvalidSessionZonesUseExplicitCallerCalendar() {
        for zone: String? in [nil, "invalid/timezone"] {
            let night = session(zone: zone)
            let caller = day(for: night, calendar: utc)
            XCTAssertEqual(DailyAnalysis.recoveryDay(for: night, in: [caller], calendar: utc)?.respiratoryRate, 16)
            XCTAssertEqual(HealthMonitor.make(days: [caller], session: night, calendar: utc)[.respiration].value, 16)
        }
    }

    func testCalendarFallbackNeverAcceptsDifferentSleepBounds() {
        let night = session()
        let stale = night.applyingSavedBounds([String(night.sourceStartUnix): [night.startUnix + 30, night.endUnix]])
        let rows = [day(for: stale, calendar: india), day(for: stale, calendar: utc)]
        XCTAssertNil(DailyAnalysis.recoveryDay(for: night, in: rows, calendar: utc))
        XCTAssertNil(HealthMonitor.make(days: rows, session: night, calendar: utc)[.respiration].value)
        XCTAssertNil(HealthMonitor.make(days: rows, session: night, calendar: utc)[.oxygen].nightlyOxygenCandidate)
    }

    func testPersonalBaselineUsesTheMatchedRecordedDay() {
        let night = session()
        let prior = (-7 ... -1).map { day(for: session(offsetDays: $0), calendar: india) }
        let future = day(for: session(offsetDays: 1), calendar: india, rate: 24)
        let current = day(for: night, calendar: india)
        let report = HealthMonitor.make(days: prior + [current, future], session: night, calendar: utc)
        XCTAssertEqual(report[.respiration].baselineDays, 7)
        XCTAssertEqual(report[.respiration].reference, 16...16)
        XCTAssertEqual(report[.respiration].status, .withinRange)
        XCTAssertEqual(report[.rhr].baselineDays, 7)
    }
}

import Foundation
import XCTest
@testable import Strap

/// Date-key changes must not hide measurements from the exact same physical
/// sleep window or let aliases of that window enter its prior-night baseline.
final class HealthMonitorNightBindingRegressionTests: XCTestCase {
    private var india: Calendar { calendar("Asia/Kolkata") }
    private var travel: Calendar { calendar("America/Los_Angeles") }

    private func calendar(_ zone: String) -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: zone)!
        return result
    }

    private func session(zone: String? = "Asia/Kolkata") -> SleepSession {
        let format = ISO8601DateFormatter()
        let start = Int(format.date(from: "2026-12-06T17:00:00Z")!.timeIntervalSince1970)
        let end = Int(format.date(from: "2026-12-07T01:00:00Z")!.timeIntervalSince1970)
        let segment = SleepStageSegment(startUnix: start, endUnix: end, stage: .light)
        let staging = SleepStaging(segments: [segment], deepMinutes: 0, lightMinutes: 480,
            remMinutes: 0, wakeMinutes: 0, epochs: 960, hrCoverage: 1, reason: nil)
        return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: staging, heartRate: [],
            movementBouts: 0, isEdited: false, timezoneIdentifier: zone)
    }

    private func day(_ session: SleepSession, key: String, rpm: Double = 15,
                     offset: Int = 0) -> DayMetrics {
        DayMetrics(dateKey: key, state: "sleep", restingHR: 55, lnRMSSD: log(45),
            hrvWindowSeconds: 300, sleepHours: 8,
            sleepStartUnix: session.startUnix + offset, sleepEndUnix: session.endUnix - 1 + offset,
            strain: nil, steps: nil, sleepDurationReliable: true, respiratoryRate: rpm,
            restingHRWindowSeconds: 300, respiratoryWindows: 3, oxygenCandidatePct: 96,
            oxygenCandidateRecipe: OxygenHighSignalEvidence.recipe)
    }

    func testRecordedNightRemainsVisibleAfterTravelChangesCalendarDate() {
        let night = session()
        let saved = day(night, key: "2026-12-07")
        let beforeTravel = HealthMonitor.make(days: [saved], session: night, calendar: india)
        let afterTravel = HealthMonitor.make(days: [saved], session: night, calendar: travel)
        XCTAssertEqual(beforeTravel[.respiration].value, 15)
        XCTAssertEqual(afterTravel[.respiration].value, 15)
        XCTAssertEqual(afterTravel[.rhr].value, beforeTravel[.rhr].value)
        XCTAssertEqual(afterTravel[.hrv].value, beforeTravel[.hrv].value)
        XCTAssertEqual(DailyAnalysis.recoveryDay(for: night, in: [saved], calendar: travel), saved)
    }

    func testLegacyCurrentCalendarKeyIsAcceptedOnlyForExactBounds() {
        let night = session()
        let legacy = day(night, key: "2026-12-06")
        XCTAssertEqual(HealthMonitor.make(days: [legacy], session: night, calendar: travel)[.respiration].value, 15)
        XCTAssertEqual(DailyAnalysis.recoveryDay(for: night, in: [legacy], calendar: travel), legacy)
        let wrongBounds = day(night, key: "2026-12-06", offset: -60)
        XCTAssertNil(HealthMonitor.make(days: [wrongBounds], session: night, calendar: travel)[.respiration].value)
        XCTAssertNil(DailyAnalysis.recoveryDay(for: night, in: [wrongBounds], calendar: travel))
    }

    func testRecordedKeyWinsOverAliasAndAliasCannotEnterItsOwnBaseline() {
        let night = session()
        let recorded = day(night, key: "2026-12-07", rpm: 15)
        let alias = day(night, key: "2026-12-06", rpm: 20)
        for rows in [[alias, recorded], [recorded, alias]] {
            let monitor = HealthMonitor.make(days: rows, session: night, calendar: travel)
            XCTAssertEqual(monitor[.respiration].value, 15)
            XCTAssertEqual(monitor[.respiration].baselineDays, 0)
            XCTAssertEqual(DailyAnalysis.recoveryDay(for: night, in: rows, calendar: travel), recorded)
        }
        let aliasOnly = HealthMonitor.make(days: [alias], session: night, calendar: travel)
        XCTAssertEqual(aliasOnly[.respiration].baselineDays, 0)
    }

    func testHistoricalDateAliasCannotSupplySeventhPhysicalNight() {
        let night = session()
        let history = (1...6).map { day(night, key: "2026-12-0\(7 - $0)", offset: -86400 * $0) }
        let alias = day(night, key: "2026-11-30", offset: -6 * 86400)
        for rows in [history + [alias], [alias] + history] {
            let reading = HealthMonitor.make(days: rows + [day(night, key: "2026-12-07")],
                                             session: night, calendar: travel)[.respiration]
            XCTAssertEqual(reading.baselineDays, 6)
            XCTAssertNil(reading.reference)
            XCTAssertEqual(reading.status, .calibrating)
        }
    }

    func testAmbiguousHistoricalMeasurementIsExcludedPerVitalAndOrderIndependently() {
        let night = session()
        let original = day(night, key: "2026-12-06", offset: -86400)
        for aliasKey in ["2026-12-06", "2026-12-05"] {
            let conflict = day(night, key: aliasKey, rpm: 21, offset: -86400)
            for rows in [[original, conflict], [conflict, original]] {
                let monitor = HealthMonitor.make(days: rows, session: night, calendar: india)
                XCTAssertEqual(monitor[.respiration].baselineDays, 0)
                XCTAssertEqual(monitor[.rhr].baselineDays, 1)
            }
        }
    }

    func testEarlierKeyCannotImportOverlappingOrFutureSleepIntoBaseline() {
        let night = session()
        for offset in [-60, 86400] {
            let wrong = day(night, key: "2026-12-04", offset: offset)
            XCTAssertEqual(HealthMonitor.make(days: [wrong], session: night,
                                              calendar: india)[.respiration].baselineDays, 0)
        }
    }

    func testMissingOrInvalidRecordedZoneUsesProvidedCalendar() {
        for zone in [nil, "invalid/zone"] as [String?] {
            let night = session(zone: zone)
            let saved = day(night, key: "2026-12-06")
            XCTAssertEqual(HealthMonitor.make(days: [saved], session: night, calendar: travel)[.respiration].value, 15)
            XCTAssertEqual(DailyAnalysis.recoveryDay(for: night, in: [saved], calendar: travel), saved)
        }
    }

    func testTimezoneFallbackDoesNotRelaxMetricQualification() {
        let night = session()
        var missingWindows = day(night, key: "2026-12-07")
        missingWindows.respiratoryWindows = 0
        XCTAssertNil(HealthMonitor.make(days: [missingWindows], session: night, calendar: travel)[.respiration].value)
        var invalidRate = day(night, key: "2026-12-07")
        invalidRate.respiratoryRate = 40
        XCTAssertNil(HealthMonitor.make(days: [invalidRate], session: night, calendar: travel)[.respiration].value)
        let monitor = HealthMonitor.make(days: [day(night, key: "2026-12-07")], session: night, calendar: travel)
        XCTAssertNil(monitor[.oxygen].value)
        XCTAssertEqual(monitor[.oxygen].status, .candidate)
        XCTAssertEqual(monitor[.oxygen].nightlyOxygenCandidate, 96)
    }
}

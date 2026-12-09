import XCTest
@testable import Strap

/// One canonical daily snapshot must feed Home, the detail screens, Health
/// Monitor and the historical calendar. Synthetic data only; no UI is changed.
final class DailyCrossScreenMetricConsistencyTests: XCTestCase {
    private let nightStart = 1_799_964_000
    private let sleepNeedHours = 8.0

    private func session(start: Int, hours: Double) -> SleepSession {
        let end = start + Int(hours * 3600)
        let staging = SleepStaging(
            segments: [SleepStageSegment(startUnix: start, endUnix: end, stage: .light)],
            deepMinutes: 0, lightMinutes: Double(end - start) / 60, remMinutes: 0,
            wakeMinutes: 0, epochs: (end - start) / 30, hrCoverage: 1, reason: nil)
        return SleepSession(
            version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: staging, heartRate: [],
            movementBouts: 0, isEdited: false, sourceEndUnix: end,
            bandSleepConfirmed: true, timezoneIdentifier: "UTC")
    }

    private func day(
        for session: SleepSession, performance: Double, dateKey: String? = nil,
        rhr: Double = 56, hrvMS: Double = 47
    ) -> DayMetrics {
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        return DayMetrics(
            dateKey: dateKey ?? JournalStore.dayKey(for: wake), state: "sleep",
            restingHR: rhr, lnRMSSD: log(hrvMS), hrvWindowSeconds: 300,
            sleepHours: session.timeInBedHours,
            sleepStartUnix: session.startUnix, sleepEndUnix: session.endUnix - 1,
            strain: 11.4, steps: 7200, sleepDurationReliable: true,
            respiratoryRate: 15, sleepPerformancePct: performance,
            restingHRWindowSeconds: 300, respiratoryWindows: 3,
            skinTemperatureC: 34.2, skinTemperatureSeconds: 900,
            skinTemperatureSource: NightTemperature.source,
            oxygenCandidatePct: 97)
    }

    private func priorDays(before session: SleepSession, count: Int = 7) -> [DayMetrics] {
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        return (1...count).map { offset in
            let date = Calendar.current.date(byAdding: .day, value: -offset, to: wake)!
            return DayMetrics(
                dateKey: JournalStore.dayKey(for: date), state: "sleep",
                restingHR: 58, lnRMSSD: log(45), hrvWindowSeconds: 300,
                sleepHours: 8, sleepStartUnix: nil, sleepEndUnix: nil,
                strain: 6.0, steps: 6000, sleepDurationReliable: true,
                respiratoryRate: 15, sleepPerformancePct: 87,
                restingHRWindowSeconds: 300, respiratoryWindows: 3)
        }
    }

    func testEveryConsumerReadsTheSameCanonicalValues() throws {
        let night = session(start: nightStart, hours: 8)
        let analysis = try XCTUnwrap(SleepReport.analyze(
            samples: [], session: night, needHours: sleepNeedHours,
            nights: [], sleepBaseline: nil))
        let score = try XCTUnwrap(analysis.performancePct)

        let wake = Date(timeIntervalSince1970: Double(night.endUnix - 1))
        let canonical = day(for: night, performance: score)
        let days = priorDays(before: night) + [canonical]
        let ending = wake

        // Home dashboard (dated snapshot).
        let home = HomeDatedScores.make(HomeDatedScoreInput(
            date: ending, days: days, sleepNeedHours: sleepNeedHours,
            calendar: .current, previewToday: nil))
        XCTAssertEqual(home.dateKey, canonical.dateKey)
        XCTAssertEqual(home.sleepPercent, Int(score.rounded()))
        XCTAssertEqual(home.strain, 11.4)

        // Historical calendar and detail timelines.
        let points = MetricTimeline.make(
            days: days, live: [], manual: [], caloriesByDay: [:],
            ending: ending, count: 2, sleepNeedHours: sleepNeedHours)
        let current = try XCTUnwrap(points.last)
        XCTAssertEqual(current.key, canonical.dateKey)
        XCTAssertEqual(current.value(.sleepPerformance), score)
        XCTAssertEqual(current.value(.strain), 11.4)

        // Recovery detail and Home recovery are the same evaluation.
        let recovery = DatedRecovery.evaluate(
            day: canonical, priorDays: days, date: current.date,
            sleepNeedHours: sleepNeedHours)
        XCTAssertEqual(current.value(.recovery), recovery.result.score)
        XCTAssertNotNil(home.recovery)
        XCTAssertEqual(home.recovery, recovery.result.score)

        // Sleep detail score comes from the same complete session.
        XCTAssertEqual(analysis.hours, night.timeInBedHours, accuracy: 1.0 / 3600)

        // Health Monitor uses the exact canonical night, not another row.
        let monitor = HealthMonitor.make(days: days, session: night)
        XCTAssertEqual(monitor[.rhr].value, 56)
        XCTAssertEqual(try XCTUnwrap(monitor[.hrv].value), 47, accuracy: 0.0001)
        XCTAssertEqual(monitor[.respiration].value, 15)
        XCTAssertEqual(monitor[.oxygen].nightlyOxygenCandidate, 97)
        XCTAssertEqual(monitor[.temperature].nightlyTemperatureCandidate, 34.2)
        XCTAssertEqual(monitor.availableCount, 3)
    }

    func testStaleSupersededNightIsNotShownAnywhere() throws {
        let canonicalNight = session(start: nightStart, hours: 8)
        let supersededNight = session(start: nightStart - 1800, hours: 7)
        let current = day(for: canonicalNight, performance: 90)
        let stale = day(for: supersededNight, performance: 40, rhr: 70, hrvMS: 30)

        // Only the stale row is saved; the published session is the canonical night.
        let days = [stale]
        let ending = Date(timeIntervalSince1970: Double(canonicalNight.endUnix - 1))
        let points = MetricTimeline.make(
            days: days, live: [], manual: [], caloriesByDay: [:],
            ending: ending, count: 2, sleepNeedHours: sleepNeedHours)
        let currentPoint = try XCTUnwrap(points.last)
        XCTAssertNil(currentPoint.recorded)
        XCTAssertNil(currentPoint.value(.sleepPerformance))

        let home = HomeDatedScores.make(HomeDatedScoreInput(
            date: ending, days: days, sleepNeedHours: sleepNeedHours,
            calendar: .current, previewToday: nil))
        XCTAssertNil(home.sleepPercent)
        XCTAssertNil(home.recovery)

        let monitor = HealthMonitor.make(days: days, session: canonicalNight)
        XCTAssertNil(monitor[.rhr].value)
        XCTAssertNil(monitor[.hrv].value)
        XCTAssertNil(monitor[.oxygen].nightlyOxygenCandidate)
        XCTAssertEqual(monitor.availableCount, 0)

        // The current row must not be confused with the stale day's key.
        XCTAssertNotEqual(current.dateKey, stale.dateKey)
        XCTAssertEqual(current.sleepStartUnix, canonicalNight.startUnix)
    }

    func testMissingDataStaysMissingOnEveryScreen() throws {
        let night = session(start: nightStart, hours: 8)
        let wake = Date(timeIntervalSince1970: Double(night.endUnix - 1))
        let key = JournalStore.dayKey(for: wake)
        let empty = DayMetrics(
            dateKey: key, state: "sleep", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: nil, steps: nil, sleepDurationReliable: false)

        let points = MetricTimeline.make(
            days: [empty], live: [], manual: [], caloriesByDay: [:],
            ending: wake, count: 1, sleepNeedHours: sleepNeedHours)
        let point = try XCTUnwrap(points.last)
        XCTAssertNil(point.value(.sleepPerformance))
        XCTAssertNil(point.value(.recovery))
        XCTAssertNil(point.value(.strain))
        XCTAssertNil(point.value(.rhr))

        let home = HomeDatedScores.make(HomeDatedScoreInput(
            date: wake, days: [empty], sleepNeedHours: sleepNeedHours,
            calendar: .current, previewToday: nil))
        XCTAssertNil(home.sleepPercent)
        XCTAssertNil(home.recovery)
        XCTAssertNil(home.strain)

        let monitor = HealthMonitor.make(days: [empty], session: night)
        XCTAssertEqual(monitor.availableCount, 0)
        XCTAssertNil(monitor[.rhr].value)
        XCTAssertNil(monitor[.respiration].value)
        XCTAssertNil(monitor[.temperature].nightlyTemperatureCandidate)
        XCTAssertNil(monitor[.oxygen].nightlyOxygenCandidate)
    }
}

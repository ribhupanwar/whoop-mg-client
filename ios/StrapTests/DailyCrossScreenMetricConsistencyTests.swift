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
            oxygenCandidatePct: 97,
            oxygenCandidateRecipe: OxygenHighSignalEvidence.recipe)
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
        XCTAssertNil(monitor[.oxygen].value)
        XCTAssertEqual(monitor[.oxygen].status, .candidate)
        XCTAssertEqual(monitor[.temperature].nightlyTemperatureCandidate, 34.2)
        XCTAssertEqual(monitor.availableCount, 3)
    }

    func testPreviousDateIsNotSubstitutedForMissingCurrentNight() throws {
        let canonicalNight = session(start: nightStart, hours: 8)
        // Timeline and dated Home accept a date, not a SleepSession. Use an
        // actual previous date for their missing-date contract.
        let supersededNight = session(start: nightStart - 86_400, hours: 8)
        let current = day(for: canonicalNight, performance: 90)
        let stale = day(for: supersededNight, performance: 40, rhr: 70, hrvMS: 30)

        // Only yesterday's row is saved; the selected date has no record.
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

    func testSameDateSupersededNightRequiresExactBindingAndAuthoritativeReplacement() throws {
        let canonicalNight = session(start: nightStart, hours: 8)
        let supersededNight = session(start: nightStart - 1800, hours: 7)
        let stale = day(for: supersededNight, performance: 40, rhr: 70, hrvMS: 30)
        let current = day(for: canonicalNight, performance: 90)
        XCTAssertEqual(stale.dateKey, current.dateKey)
        XCTAssertNotEqual(stale.sleepStartUnix, current.sleepStartUnix)
        XCTAssertNotEqual(stale.sleepEndUnix, current.sleepEndUnix)

        // Before reconciliation, consumers that know the exact session
        // must reject a stale row even when its date is identical.
        let monitor = HealthMonitor.make(days: [stale], session: canonicalNight)
        XCTAssertNil(monitor[.rhr].value)
        XCTAssertNil(monitor[.hrv].value)
        XCTAssertNil(monitor[.respiration].value)
        XCTAssertNil(monitor[.oxygen].nightlyOxygenCandidate)
        XCTAssertNil(monitor[.temperature].nightlyTemperatureCandidate)
        XCTAssertEqual(monitor.availableCount, 0)
        XCTAssertNil(DailyAnalysis.recoveryDay(for: canonicalNight, in: [stale]))

        // An authoritative recalculation without qualifying evidence must
        // replace, not inherit, the old night's measurements. Date-only
        // consumers depend on this committed canonical row.
        let fresh = DayMetrics(dateKey: current.dateKey, state: "sleep",
            restingHR: nil, lnRMSSD: nil, hrvWindowSeconds: 0,
            sleepHours: 0, sleepStartUnix: canonicalNight.startUnix,
            sleepEndUnix: canonicalNight.endUnix - 1, strain: nil, steps: nil,
            sleepDurationReliable: false)
        let replace = DailyAnalysis.replacesSleep(previous: stale, fresh: fresh,
            coverageStart: min(stale.sleepStartUnix!, canonicalNight.startUnix),
            coverageEnd: canonicalNight.endUnix - 1, isEdited: true)
        XCTAssertTrue(replace)
        let committed = DailyAnalysis.mergeDay(previous: stale, fresh: fresh, replacesSleep: replace)
        XCTAssertEqual(committed.sleepStartUnix, canonicalNight.startUnix)
        XCTAssertEqual(committed.sleepEndUnix, canonicalNight.endUnix - 1)
        XCTAssertNil(committed.sleepPerformancePct)
        XCTAssertNil(committed.restingHR)
        XCTAssertNil(committed.lnRMSSD)
        XCTAssertNil(committed.respiratoryRate)
        XCTAssertNil(committed.oxygenCandidatePct)
        XCTAssertNil(committed.skinTemperatureC)
        XCTAssertEqual(committed.strain, stale.strain)
        XCTAssertEqual(committed.steps, stale.steps)

        let ending = Date(timeIntervalSince1970: Double(canonicalNight.endUnix - 1))
        let days = priorDays(before: canonicalNight) + [committed]
        let points = MetricTimeline.make(days: days, live: [], manual: [], caloriesByDay: [:],
            ending: ending, count: 1, sleepNeedHours: sleepNeedHours)
        let point = try XCTUnwrap(points.last)
        XCTAssertEqual(point.recorded, committed)
        XCTAssertNil(point.value(.sleepPerformance))
        XCTAssertNil(point.value(.recovery))
        XCTAssertNil(point.value(.rhr))
        XCTAssertNil(point.value(.hrv))
        XCTAssertNil(point.value(.respiration))
        XCTAssertEqual(point.value(.strain), stale.strain)
        let home = HomeDatedScores.make(HomeDatedScoreInput(date: ending, days: days,
            sleepNeedHours: sleepNeedHours, calendar: .current, previewToday: nil))
        XCTAssertNil(home.sleepPercent)
        XCTAssertNil(home.recovery)
        XCTAssertEqual(home.strain, stale.strain)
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

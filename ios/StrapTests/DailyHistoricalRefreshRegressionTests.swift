import XCTest
@testable import Strap

/// Daily historical refresh guard: pull-to-refresh, repeated sync, stale
/// recalculation and the midnight metric boundary. Synthetic data only.
final class DailyHistoricalRefreshRegressionTests: XCTestCase {
    private let nightStart = 1_799_964_000 // 22:00 UTC
    private let sleepNeedHours = 8.0

    private func session(
        start: Int, hours: Double, isComplete: Bool = true, edited: Bool = false
    ) -> SleepSession {
        let end = start + Int(hours * 3600)
        let staging: SleepStaging = isComplete
            ? SleepStaging(
                segments: [SleepStageSegment(startUnix: start, endUnix: end, stage: .light)],
                deepMinutes: 0, lightMinutes: Double(end - start) / 60, remMinutes: 0,
                wakeMinutes: 0, epochs: (end - start) / 30, hrCoverage: 1, reason: nil)
            : SleepStaging(
                segments: [], deepMinutes: 0, lightMinutes: 0, remMinutes: 0, wakeMinutes: 0,
                epochs: 0, hrCoverage: 0.2, reason: "only 20% of the window has HR")
        return SleepSession(
            version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: staging, heartRate: [],
            movementBouts: 0, isEdited: edited, sourceEndUnix: end,
            bandSleepConfirmed: true, timezoneIdentifier: "UTC")
    }

    private func sample(unix: Int, sleepState: Int? = 2) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix),
                                     unix: UInt32(unix), subsecQ15: 0),
            heartRate: 54, rrIntervalsMS: [1080], dynamicAccelG: 0.004,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: nil, stepCadence: nil, activityClass: 0,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: sleepState.map { ($0 & 0x03) << 4 },
            sleepState: sleepState, cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    private func rows(_ start: Int, _ endExclusive: Int) -> [V18Sample] {
        (start..<endExclusive).map { sample(unix: $0) }
    }

    private func day(_ session: SleepSession, performance: Double? = 90) -> DayMetrics {
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        return DayMetrics(
            dateKey: JournalStore.dayKey(for: wake), state: "sleep",
            restingHR: 56, lnRMSSD: log(47), hrvWindowSeconds: 300,
            sleepHours: session.timeInBedHours,
            sleepStartUnix: session.startUnix, sleepEndUnix: session.endUnix - 1,
            strain: 12.1, steps: 8000, sleepDurationReliable: true,
            respiratoryRate: 15, sleepPerformancePct: performance,
            restingHRWindowSeconds: 300, respiratoryWindows: 3)
    }

    // MARK: - Pull-to-refresh and repeated synchronization

    func testPullToRefreshDoesNotChangeAConfirmedAutomaticOnset() {
        let confirmed = session(start: nightStart, hours: 8)
        let shifted = session(start: nightStart + 900, hours: 8)

        let result = SleepSession.retainingUncovered(
            previous: [confirmed], fresh: [shifted],
            coverageStart: nightStart, coverageEnd: nightStart + 9 * 3600, samples: [])

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.startUnix, confirmed.startUnix)
        XCTAssertEqual(result.first?.endUnix, confirmed.endUnix)
    }

    func testRepeatedSynchronizationDoesNotDuplicateASleepSession() {
        let window = SleepPeriod(
            startUnix: nightStart, endUnix: nightStart + 8 * 3600 - 1,
            quietFraction: 0.97, meanHR: 55, wakeEvents: 0)
        let samples = rows(nightStart, nightStart + 8 * 3600)

        let once = SleepSession.makeAll(samples: samples, periods: [window], overrides: [:])
        let twice = SleepSession.makeAll(
            samples: samples, periods: [window, window], overrides: [:])

        XCTAssertEqual(once.count, 1)
        XCTAssertEqual(twice.count, 1)
        XCTAssertEqual(twice.first?.lifecycleID, once.first?.lifecycleID)
    }

    // MARK: - Stale recalculation

    func testStaleRecalculationKeepsValidatedSleepAndRecoveryInputs() {
        let night = session(start: nightStart, hours: 8)
        let validated = day(night, performance: 91)

        // A sparse late pass cannot measure RHR, HRV, respiration or a score.
        let stale = DayMetrics(
            dateKey: validated.dateKey, state: "sleep",
            restingHR: nil, lnRMSSD: nil, hrvWindowSeconds: 0,
            sleepHours: validated.sleepHours,
            sleepStartUnix: validated.sleepStartUnix, sleepEndUnix: validated.sleepEndUnix,
            strain: validated.strain, steps: validated.steps,
            sleepDurationReliable: true, respiratoryRate: nil,
            sleepPerformancePct: nil, restingHRWindowSeconds: nil,
            respiratoryWindows: nil)

        let merged = DailyAnalysis.mergeDay(previous: validated, fresh: stale, replacesSleep: false)
        XCTAssertEqual(merged.restingHR, 56)
        XCTAssertEqual(merged.lnRMSSD, log(47))
        XCTAssertEqual(merged.sleepPerformancePct, 91)
        XCTAssertEqual(merged.respiratoryRate, 15)
        XCTAssertEqual(merged.sleepStartUnix, night.startUnix)
        XCTAssertEqual(merged.sleepEndUnix, night.endUnix - 1)
    }

    func testLateCompleteSensorDataReplacesAnIncompleteCachedNight() {
        let incomplete = session(start: nightStart, hours: 8, isComplete: false)
        let complete = session(start: nightStart, hours: 8, isComplete: true)

        let retained = SleepSession.retainingUncovered(
            previous: [incomplete], fresh: [],
            coverageStart: nil, coverageEnd: nil, samples: [])
        XCTAssertEqual(retained.first?.asleepHours, nil)

        let refreshed = SleepSession.retainingUncovered(
            previous: [incomplete], fresh: [complete],
            coverageStart: nightStart, coverageEnd: nightStart + 9 * 3600, samples: [])
        XCTAssertEqual(refreshed.count, 1)
        XCTAssertEqual(refreshed.first?.asleepHours, complete.asleepHours)
    }

    // MARK: - Midnight boundary

    func testMidnightWakeDoesNotMoveMetricsToTheNextDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let midnight = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 11, day: 20, hour: 0, minute: 0)))
        let nightEnd = Int(midnight.timeIntervalSince1970) // exclusive wake at midnight
        let nightStart = nightEnd - 8 * 3600

        let wakeKey = JournalStore.dayKey(
            for: Date(timeIntervalSince1970: Double(nightEnd - 1)), calendar: calendar)
        XCTAssertEqual(wakeKey, "2026-11-19")

        let metrics = DayMetrics(
            dateKey: wakeKey, state: "sleep", restingHR: 54, lnRMSSD: log(50),
            hrvWindowSeconds: 300, sleepHours: 8,
            sleepStartUnix: nightStart, sleepEndUnix: nightEnd - 1,
            strain: nil, steps: nil, sleepDurationReliable: true,
            respiratoryRate: 14, sleepPerformancePct: 95,
            restingHRWindowSeconds: 300, respiratoryWindows: 3)

        let points = MetricTimeline.make(
            days: [metrics], live: [], manual: [], caloriesByDay: [:],
            ending: midnight, count: 2, sleepNeedHours: sleepNeedHours,
            calendar: calendar)

        XCTAssertEqual(points.count, 2)
        let boundaryPoint = try XCTUnwrap(points.first { $0.key == "2026-11-19" })
        XCTAssertEqual(boundaryPoint.value(.sleepPerformance), 95)
        XCTAssertEqual(boundaryPoint.value(.rhr), 54)
        let nextDayPoint = try XCTUnwrap(points.first { $0.key == "2026-11-20" })
        XCTAssertNil(nextDayPoint.recorded)
        XCTAssertNil(nextDayPoint.value(.sleepPerformance))
    }
}

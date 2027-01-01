import XCTest
@testable import Strap

/// Daily lifecycle guard: End Sleep, morning publication and Recovery.
/// All timestamps and samples are synthetic. No user health data is read.
final class DailyMorningSleepCompletionRegressionTests: XCTestCase {
    /// 23:00 UTC, so the window classifies as an overnight session.
    private let nightStart = 1_799_967_600
    private let sleepNeedHours = 8.0

    private func session(start: Int, hours: Double, edited: Bool = false) -> SleepSession {
        let end = start + Int(hours * 3600)
        let staging = SleepStaging(
            segments: [SleepStageSegment(startUnix: start, endUnix: end, stage: .light)],
            deepMinutes: 0, lightMinutes: Double(end - start) / 60, remMinutes: 0, wakeMinutes: 0,
            epochs: (end - start) / 30, hrCoverage: 1, reason: nil)
        return SleepSession(
            version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: staging, heartRate: [],
            movementBouts: 0, isEdited: edited, sourceEndUnix: end,
            bandSleepConfirmed: true, timezoneIdentifier: "UTC")
    }

    private func day(
        for session: SleepSession, dateKey: String? = nil,
        rhr: Double = 55, hrvMS: Double = 48, performance: Double? = 92
    ) -> DayMetrics {
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        return DayMetrics(
            dateKey: dateKey ?? JournalStore.dayKey(for: wake), state: "sleep",
            restingHR: rhr, lnRMSSD: log(hrvMS), hrvWindowSeconds: 300,
            sleepHours: session.timeInBedHours,
            sleepStartUnix: session.startUnix, sleepEndUnix: session.endUnix - 1,
            strain: nil, steps: nil, sleepDurationReliable: true,
            respiratoryRate: 15, sleepPerformancePct: performance,
            restingHRWindowSeconds: 300, respiratoryWindows: 3)
    }

    private func baselineDays(before session: SleepSession, count: Int = 7) -> [DayMetrics] {
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        return (1...count).map { offset in
            let date = Calendar.current.date(byAdding: .day, value: -offset, to: wake)!
            return DayMetrics(
                dateKey: JournalStore.dayKey(for: date), state: "sleep",
                restingHR: 58, lnRMSSD: log(45), hrvWindowSeconds: 300,
                sleepHours: 8, sleepStartUnix: nil, sleepEndUnix: nil,
                strain: nil, steps: nil, sleepDurationReliable: true,
                respiratoryRate: 15, sleepPerformancePct: 88,
                restingHRWindowSeconds: 300, respiratoryWindows: 3)
        }
    }

    // MARK: - Manual End Sleep

    func testManualEndSleepKeepsTheChosenWakeTimestamp() {
        var lifecycle = SleepLifecycleSnapshot()
        let wake = nightStart + 7 * 3600
        let id = "\(nightStart)-\(wake)"

        lifecycle.confirm(sessionID: id, startUnix: nightStart)
        lifecycle.observeProvisionalWake(sessionID: id)
        lifecycle.end(sessionID: id, at: wake)

        XCTAssertEqual(lifecycle.endedAtUnix, wake)
        XCTAssertEqual(lifecycle.phase, .processing)
        XCTAssertEqual(lifecycle.sessionID, id)

        lifecycle.finishProcessing(sessionID: id, hasJournalQuestions: false)
        XCTAssertEqual(lifecycle.phase, .completed)
        XCTAssertEqual(lifecycle.endedAtUnix, wake)
    }

    func testRepeatedEndSleepCallbacksKeepOneSessionAndOneWakeTime() {
        var lifecycle = SleepLifecycleSnapshot()
        let wake = nightStart + 7 * 3600
        let id = "\(nightStart)-\(wake)"

        lifecycle.confirm(sessionID: id, startUnix: nightStart)
        lifecycle.observeProvisionalWake(sessionID: id)
        lifecycle.end(sessionID: id, at: wake)
        // A second callback (replayed button press or queued intent) must be a no-op.
        lifecycle.end(sessionID: id, at: wake + 1800)
        lifecycle.end(sessionID: id, at: wake - 1800)

        XCTAssertEqual(lifecycle.endedAtUnix, wake)
        XCTAssertEqual(lifecycle.sessionID, id)
        XCTAssertEqual(lifecycle.phase, .processing)
    }

    func testManualEndEntryIsIdempotentWhenStartedFromIdle() {
        var lifecycle = SleepLifecycleSnapshot()
        let wake = nightStart + 6 * 3600
        let id = "\(nightStart)-\(wake)"

        lifecycle.beginManualEnd(sessionID: id, startUnix: nightStart, at: wake)
        lifecycle.beginManualEnd(sessionID: id, startUnix: nightStart, at: wake + 600)

        XCTAssertEqual(lifecycle.endedAtUnix, wake + 600)
        XCTAssertEqual(lifecycle.phase, .processing)
        lifecycle.end(sessionID: id, at: wake + 1200)
        XCTAssertEqual(lifecycle.endedAtUnix, wake + 600)
    }

    // MARK: - Score and Recovery publication

    func testSleepScorePublishesWhenACompleteSessionExists() throws {
        let night = session(start: nightStart, hours: 8)
        let analysis = try XCTUnwrap(SleepReport.analyze(
            samples: [], session: night, needHours: sleepNeedHours,
            nights: [], sleepBaseline: nil))

        XCTAssertEqual(analysis.hours, 8, accuracy: 1.0 / 3600)
        XCTAssertTrue(analysis.efficiencyPct.isFinite)
        let score = try XCTUnwrap(analysis.performancePct)
        XCTAssertTrue(score.isFinite)
        XCTAssertTrue((0...100).contains(score))
    }

    func testCaptureSummaryClearsPublicationPendingOnceBoundariesAreConfirmed() {
        let night = session(start: nightStart, hours: 8)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [night]

        XCTAssertTrue(summary.latestSleepWakePending)
        XCTAssertTrue(summary.latestSleepOnsetPending)
        XCTAssertTrue(summary.latestSleepPublicationPending)

        summary.confirmedWakeSessionID = night.lifecycleID
        summary.confirmedOnsetSessionID = night.lifecycleID

        XCTAssertFalse(summary.latestSleepWakePending)
        XCTAssertFalse(summary.latestSleepOnsetPending)
        XCTAssertFalse(summary.latestSleepPublicationPending)
        XCTAssertNil(summary.provisionalSleepSessionID)
    }

    func testRecoveryIsCalculatedWhenSevenDaysOfEvidenceExist() throws {
        let night = session(start: nightStart, hours: 8)
        let current = day(for: night)
        let wake = Date(timeIntervalSince1970: Double(night.endUnix - 1))

        let assessment = DatedRecovery.evaluate(
            day: current, priorDays: baselineDays(before: night),
            date: wake, sleepNeedHours: sleepNeedHours)

        XCTAssertEqual(assessment.baseline?.days, 7)
        XCTAssertNil(assessment.result.reason)
        let score = try XCTUnwrap(assessment.result.score)
        XCTAssertTrue((0...100).contains(score))
    }

    func testRecoveryStaysUnavailableWithoutABaseline() {
        let night = session(start: nightStart, hours: 8)
        let wake = Date(timeIntervalSince1970: Double(night.endUnix - 1))
        let assessment = DatedRecovery.evaluate(
            day: day(for: night), priorDays: [], date: wake, sleepNeedHours: sleepNeedHours)

        XCTAssertNil(assessment.result.score)
        XCTAssertNotNil(assessment.result.reason)
    }

    // MARK: - Delayed historical sync

    func testDelayedHistoricalSyncDoesNotReplacePublishedMorningMetrics() {
        let night = session(start: nightStart, hours: 8)
        let published = day(for: night, rhr: 55, hrvMS: 48, performance: 92)

        // A late sync recalculates the same night from older sparse data.
        let fresh = day(for: night, rhr: 70, hrvMS: 30, performance: 40)

        let merged = DailyAnalysis.mergeDay(previous: published, fresh: fresh, replacesSleep: false)
        XCTAssertEqual(merged.restingHR, published.restingHR)
        XCTAssertEqual(merged.lnRMSSD, published.lnRMSSD)
        XCTAssertEqual(merged.sleepPerformancePct, published.sleepPerformancePct)
        XCTAssertEqual(merged.sleepStartUnix, published.sleepStartUnix)
        XCTAssertEqual(merged.sleepEndUnix, published.sleepEndUnix)
    }
}

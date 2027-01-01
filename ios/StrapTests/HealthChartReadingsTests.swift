import XCTest
@testable import Strap

final class HealthChartReadingsTests: XCTestCase {
    func testInvalidReadingsCannotBecomePlottedHeartRate() {
        let values: [Double] = [Double.nan, -1, 0, 34, 35, 82, 220, 221, Double.infinity]
        XCTAssertEqual(HealthChartReadings.valid(values), [35, 82, 220])
    }

    func testUnavailableReadingsDoNotFabricateFlatTrace() {
        XCTAssertTrue(HealthChartReadings.valid([]).isEmpty)
        XCTAssertTrue(HealthChartReadings.valid([Double.nan, 0, 400]).isEmpty)
        XCTAssertEqual(HealthChartReadings.valid([77, 81, 79]), [77, 81, 79])
    }

    func testPlotScaleKeepsSmallChangesSubtleAndPreservesLargerChanges() {
        let baseline = HealthChartReadings.normalizedY(for: 80, relativeTo: 80)
        let smallChange = HealthChartReadings.normalizedY(for: 77, relativeTo: 80)
        let largerChange = HealthChartReadings.normalizedY(for: 120, relativeTo: 80)
        XCTAssertEqual(baseline, 0.60, accuracy: 0.001)
        XCTAssertGreaterThan(smallChange, baseline)
        XCTAssertLessThan(smallChange - baseline, 0.01)
        XCTAssertGreaterThan(baseline - largerChange, 0.06)
        XCTAssertEqual(HealthChartReadings.normalizedY(for: 147, relativeTo: 150),
                       smallChange, accuracy: 0.001)
    }

    func testTimedSegmentsRetainDropoutsAndDiscardOldSamples() {
        let samples = [(1, 78), (100, 79), (101, 80), (102, 0), (103, 82), (110, 86), (111, 85)]
            .map { LiveSample(unix: $0.0, heartRate: $0.1, rrIntervalsMS: []) }

        let runs = HealthChartReadings.segments(samples)
        XCTAssertEqual(runs.map { $0.map(\.unix) }, [[100, 101], [103], [110, 111]])
        XCTAssertEqual(runs.last?.last?.heartRate, 85)
    }
    func testLiveSegmentCannotReconnectToPriorConnectionOrMismatchedBPM() {
        let samples = [(100, 78), (102, 80), (104, 225)]
            .map { LiveSample(unix: $0.0, heartRate: $0.1, rrIntervalsMS: []) }
        let connection = Date(timeIntervalSince1970: 101.5)
        XCTAssertEqual(HealthChartReadings.liveSegments(samples, connection: connection, currentBPM: 225)
            .flatMap { $0 }.map(\.unix), [102, 104])
        XCTAssertTrue(HealthChartReadings.liveSegments(samples, connection: connection, currentBPM: 80).isEmpty)
    }
    func testBackwardClockAdjustmentKeepsFreshEndpointAndDropsOldTimeline() {
        let samples = [(200, 80), (190, 150), (191, 151)]
            .map { LiveSample(unix: $0.0, heartRate: $0.1, rrIntervalsMS: []) }
        let connection = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(HealthChartReadings.liveSegments(samples, connection: connection, currentBPM: 151)
            .flatMap { $0 }.map(\.unix), [190, 191])
    }

    func testFreshConnectionCanPlotAfterWallClockMovesBeforeHandshakeTime() {
        let fresh = LiveSample(unix: 98, heartRate: 150, rrIntervalsMS: [])
        let connection = Date(timeIntervalSince1970: 100.5)
        XCTAssertEqual(HealthChartReadings.liveSegments([fresh], connection: connection, currentBPM: 150), [[fresh]])
    }

}

final class HomeHistoryRefreshTests: XCTestCase {
    func testRefreshFollowsTransferThroughSavingAndAnalysis() {
        XCTAssertTrue(HomeHistoryRefresh.isActive(status: .authenticating, stage: .idle))
        XCTAssertTrue(HomeHistoryRefresh.isActive(status: .ready, stage: .preparing))
        XCTAssertTrue(HomeHistoryRefresh.isActive(status: .draining, stage: .receiving))
        XCTAssertTrue(HomeHistoryRefresh.isActive(status: .draining, stage: .validating))
        XCTAssertTrue(HomeHistoryRefresh.isActive(status: .ready, stage: .saving))
        XCTAssertTrue(HomeHistoryRefresh.isActive(status: .ready, stage: .analyzing))
        XCTAssertFalse(HomeHistoryRefresh.isActive(status: .ready, stage: .complete))
        XCTAssertFalse(HomeHistoryRefresh.isActive(status: .ready, stage: .awaitingSleepEvidence))
    }

    func testFailureStopsLoadingAndAllowsRetryWhenLinkIsReady() {
        XCTAssertFalse(HomeHistoryRefresh.isActive(status: .disconnected("Out of range"), stage: .failed))
        XCTAssertFalse(HomeHistoryRefresh.isActive(status: .draining, stage: .failed))
        XCTAssertTrue(HomeHistoryRefresh.canRequest(status: .ready, stage: .failed))
        XCTAssertFalse(HomeHistoryRefresh.canRequest(status: .draining, stage: .idle))
        XCTAssertFalse(HomeHistoryRefresh.canRequest(status: .authenticating, stage: .idle))
        XCTAssertFalse(HomeHistoryRefresh.canRequest(status: .scanning, stage: .idle))
        XCTAssertFalse(HomeHistoryRefresh.canRequest(status: .connecting("WHOOP"), stage: .idle))
        XCTAssertFalse(HomeHistoryRefresh.canRequest(status: .ready, stage: .preparing))
        XCTAssertFalse(HomeHistoryRefresh.canRequest(status: .ready, stage: .saving))
        XCTAssertFalse(HomeHistoryRefresh.canRequest(status: .ready, stage: .analyzing))
        XCTAssertFalse(HomeHistoryRefresh.canRequest(status: .ready, stage: .awaitingSleepEvidence))
        XCTAssertFalse(HomeHistoryRefresh.canRequest(status: .reconnecting(attempt: 1), stage: .idle))
    }

    func testRefreshIndicatorFitsTheMinimumTouchTarget() {
        XCTAssertLessThanOrEqual(HomeRefreshConstants.diameter, AppLayout.actionMinHeight)
        XCTAssertLessThan(HomeRefreshConstants.glyphSize, HomeRefreshConstants.diameter)
        XCTAssertGreaterThan(HomeRefreshConstants.arcTrimFraction, 0)
        XCTAssertLessThan(HomeRefreshConstants.arcTrimFraction, 1)
    }
}


extension HealthChartReadingsTests {
    func testExplicitPendingSleepDayDoesNotBorrowImportedNightlyValuesOrDebt() {
        let key = "2026-12-27"
        let date = Date(timeIntervalSince1970: 1_798_329_600)
        let pending = DayMetrics(dateKey: key, state: "sleep_pending", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: nil, steps: 1200, sleepDurationReliable: false)
        let imported = WhoopImportedDay(dateKey: key, recovery: 90, strain: 12, sleepHours: 7.5,
            performance: 93, hrvMS: 60, restingHR: 55, respiratoryRate: 15, onsetUnix: 1_798_303_600,
            wakeUnix: 1_798_330_600, timeInBedMinutes: 480)
        let overlay = imported.fillingDisplayGaps(in: pending)
        XCTAssertEqual(overlay.state, "sleep_pending")
        XCTAssertNil(overlay.reliableSleepHours); XCTAssertNil(overlay.lnRMSSD); XCTAssertNil(overlay.restingHR)
        XCTAssertNil(overlay.respiratoryRate); XCTAssertNil(overlay.sleepPerformancePct)
        XCTAssertEqual(overlay.steps, 1200); XCTAssertEqual(overlay.strain, 12)
        let point = MetricDay(date: date, key: key, recorded: pending, recovery: nil,
            zones: nil, calories: nil, strength: nil, imported: imported)
        for metric in [DetailMetric.recovery, .hrv, .rhr, .respiration, .sleepPerformance] {
            XCTAssertNil(point.value(metric)); XCTAssertFalse(point.usesWHOOP(metric))
        }
        XCTAssertEqual(point.value(.strain), 12)
        XCTAssertTrue(SleepCoach.recordedNights(days: [pending], sessions: [], imported: [key: imported],
            baselineHours: 8, corrections: [:]).isEmpty)
        let ordinary = MetricDay(date: date, key: key, recorded: nil, recovery: nil,
            zones: nil, calories: nil, strength: nil, imported: imported)
        XCTAssertEqual(ordinary.value(.recovery), 90)
        XCTAssertTrue(ordinary.usesWHOOP(.recovery))
        XCTAssertEqual(SleepCoach.recordedNights(days: [], sessions: [], imported: [key: imported],
            baselineHours: 8, corrections: [:]).first?.actualHours, 7.5)
        var newlyQualified = point
        newlyQualified.latestNight = LatestNightDisplay(dateKey: key, pending: false,
            recoveryScore: 81, sleepPerformance: 85, day: nil)
        XCTAssertNil(newlyQualified.value(.recovery), "Same date alone cannot authorize latest override")
        newlyQualified.qualifiedLatestMatchesPendingArchive = ProvisionalHeldWakeEvaluation.acceptsQualifiedLatestPublication(
            currentSessionID: "synthetic-exact", presentedSessionID: "synthetic-exact", currentDateKey: key,
            presentedDateKey: key, currentPending: false, presentedPending: false,
            sourceAndArchiveMatch: true, generationMatch: true)
        XCTAssertEqual(newlyQualified.value(.recovery), 81)
        XCTAssertEqual(newlyQualified.value(.sleepPerformance), 85)
        XCTAssertFalse(newlyQualified.usesWHOOP(.recovery))
        for exactID in [false, true] { for exactDate in [false, true] {
            for currentPending in [false, true] { for presentedPending in [false, true] {
                for sourceMatch in [false, true] { for generationMatch in [false, true] {
                    XCTAssertEqual(ProvisionalHeldWakeEvaluation.acceptsQualifiedLatestPublication(
                        currentSessionID: "A", presentedSessionID: exactID ? "A" : "B",
                        currentDateKey: key, presentedDateKey: exactDate ? key : "other",
                        currentPending: currentPending, presentedPending: presentedPending,
                        sourceAndArchiveMatch: sourceMatch, generationMatch: generationMatch),
                        exactID && exactDate && !currentPending && !presentedPending && sourceMatch && generationMatch)
                }}
            }}
        }}
    }
}

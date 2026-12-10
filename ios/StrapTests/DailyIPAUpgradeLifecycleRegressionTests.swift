import XCTest
@testable import Strap

/// Native half of the IPA upgrade integrity guard. The Python half lives in
/// tests/test_ipa_upgrade_integrity_guardian.py and reuses Guardian V1.1.
/// These tests exercise existing reconciliation types; they do not rewrite them.
final class DailyIPAUpgradeLifecycleRegressionTests: XCTestCase {
    private let nightStart = 1_799_964_000

    private func stamp(revision: String, algorithm: Int = SleepSession.algorithmVersion) -> SleepUpgradeReconciliation.BuildStamp {
        SleepUpgradeReconciliation.BuildStamp(
            buildRevision: revision, bundleVersion: "0.1.0-42",
            sleepAlgorithmVersion: algorithm,
            historyCacheRecipe: HistoryAnalysisCache.recipe)
    }

    private func session(
        start: Int, hours: Double, version: Int = SleepSession.algorithmVersion,
        complete: Bool = true, edited: Bool = false
    ) -> SleepSession {
        let end = start + Int(hours * 3600)
        let staging: SleepStaging = complete
            ? SleepStaging(
                segments: [SleepStageSegment(startUnix: start, endUnix: end, stage: .light)],
                deepMinutes: 0, lightMinutes: Double(end - start) / 60, remMinutes: 0,
                wakeMinutes: 0, epochs: (end - start) / 30, hrCoverage: 1, reason: nil)
            : .unavailable
        return SleepSession(
            version: version, sourceStartUnix: start, startUnix: start, endUnix: end,
            staging: staging, heartRate: [], movementBouts: 0, isEdited: edited,
            sourceEndUnix: end, bandSleepConfirmed: true, timezoneIdentifier: "UTC")
    }

    // MARK: - Launch consistency

    func testRepeatedLaunchesOnOneBuildStayUpToDate() {
        let night = session(start: nightStart, hours: 8)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [night]
        summary.confirmedWakeSessionID = night.lifecycleID
        summary.confirmedOnsetSessionID = night.lifecycleID
        let analysis = SleepReport.analyze(
            samples: [], session: night, needHours: 8, nights: [], sleepBaseline: nil)
        let current = stamp(revision: "build-42")
        let calendar = SleepReliabilityV5.wakeDayCalendar(for: night)
        let canonicalDay = DayMetrics(
            dateKey: JournalStore.dayKey(
                for: Date(timeIntervalSince1970: Double(night.endUnix - 1)),
                calendar: calendar),
            state: "sleep", restingHR: 54, lnRMSSD: 4, hrvWindowSeconds: 300,
            sleepHours: night.asleepHours ?? 8, sleepStartUnix: night.startUnix,
            sleepEndUnix: night.endUnix - 1, strain: nil, steps: nil,
            sleepDurationReliable: night.isComplete)

        // A missing canonical wake-day row must not settle, even on the same build.
        XCTAssertEqual(SleepUpgradeReconciliation.evaluateLaunch(
            previousStamp: current, currentStamp: current, savedSummary: summary,
            savedDays: [], savedSleepAnalysis: analysis,
            savedEstimatedPerformance: analysis?.performancePct),
            .reconcileNeeded(reason: "mismatched_saved_sleep_day"))

        var decision = SleepUpgradeReconciliation.evaluateLaunch(
            previousStamp: current, currentStamp: current, savedSummary: summary,
            savedDays: [canonicalDay], savedSleepAnalysis: analysis, savedEstimatedPerformance: analysis?.performancePct)
        for _ in 1...3 {
            let repeated = SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: current, currentStamp: current, savedSummary: summary,
                savedDays: [canonicalDay], savedSleepAnalysis: analysis, savedEstimatedPerformance: analysis?.performancePct)
            XCTAssertEqual(repeated, decision)
            decision = repeated
        }
        XCTAssertEqual(decision, .upToDate)
    }

    func testBuildChangeRequestsOneReconciliationAndSettlesAfterward() {
        let night = session(start: nightStart, hours: 8)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [night]
        summary.confirmedWakeSessionID = night.lifecycleID
        summary.confirmedOnsetSessionID = night.lifecycleID
        let analysis = SleepReport.analyze(
            samples: [], session: night, needHours: 8, nights: [], sleepBaseline: nil)

        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: stamp(revision: "build-41"), currentStamp: stamp(revision: "build-42"),
                savedSummary: summary, savedDays: [], savedSleepAnalysis: analysis,
                savedEstimatedPerformance: analysis?.performancePct),
            .reconcileNeeded(reason: "build_revision_changed"))
    }

    // MARK: - Boundary and correction preservation

    func testHistoricalSleepBoundsAndManualCorrectionsSurviveAnUpgrade() {
        let old = session(start: nightStart, hours: 8, version: 14)
        let corrected = [nightStart + 600, nightStart + 8 * 3600 - 600]
        let overrides = [String(old.sourceStartUnix): corrected]

        let retained = SleepSession.retainingUncovered(
            previous: [old], fresh: [], coverageStart: nil, coverageEnd: nil,
            overrides: overrides, upgradeReconcile: true)

        XCTAssertEqual(retained.count, 1)
        XCTAssertEqual(retained.first?.startUnix, corrected[0])
        XCTAssertEqual(retained.first?.endUnix, corrected[1])
        XCTAssertEqual(retained.first?.isEdited, true)
        XCTAssertEqual(SleepCorrectionStore.times(for: old.sourcePeriod, overrides: overrides), corrected)
    }

    func testNewAlgorithmVersionDoesNotExpandAConfirmedNightWithoutEvidence() {
        let confirmed = session(start: nightStart, hours: 8, version: 14, complete: true)
        let expanded = session(
            start: nightStart, hours: 8 + 3.0 / 60.0,
            version: SleepSession.algorithmVersion, complete: true)

        // Retained archive coverage stops at the confirmed wake. No samples
        // carry sleep evidence into the extra tail.
        let retained = SleepSession.retainingUncovered(
            previous: [confirmed], fresh: [expanded],
            coverageStart: nightStart, coverageEnd: confirmed.endUnix, samples: [],
            upgradeReconcile: true)

        XCTAssertEqual(retained.count, 1)
        XCTAssertEqual(retained.first?.startUnix, confirmed.startUnix)
        XCTAssertEqual(retained.first?.endUnix, confirmed.endUnix)
    }

    // MARK: - No fabricated results

    func testIncompleteArchiveReconciliationNeverPublishesAScore() {
        let incomplete = session(start: nightStart, hours: 8, complete: false)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [incomplete]
        let current = stamp(revision: "build-42")

        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: current, currentStamp: current, savedSummary: summary,
                savedDays: [], savedSleepAnalysis: nil, savedEstimatedPerformance: nil),
            .reconcileNeeded(reason: "incomplete_or_pending_latest_sleep"))

        XCTAssertFalse(SleepUpgradeReconciliation.shouldPersistReconciledStamp(
            summary: summary, days: [], samples: [], hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false))
        XCTAssertNil(SleepReport.analyze(
            samples: [], session: incomplete, needHours: 8, nights: [], sleepBaseline: nil))
    }

    func testPendingPublicationBlocksTheSettledUpgradeStamp() {
        let night = session(start: nightStart, hours: 8)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [night]
        summary.confirmedOnsetSessionID = night.lifecycleID
        // Wake is still unconfirmed.

        XCTAssertFalse(SleepUpgradeReconciliation.shouldPersistReconciledStamp(
            summary: summary, days: [], samples: [], hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false))
        XCTAssertFalse(SleepUpgradeReconciliation.shouldPersistReconciledStamp(
            summary: nil, days: [], samples: [], hasUnsavedArchiveRecords: true,
            hasIncompleteHistory: false))
        XCTAssertFalse(SleepUpgradeReconciliation.shouldPersistReconciledStamp(
            summary: nil, days: [], samples: [], hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: true))
    }
}

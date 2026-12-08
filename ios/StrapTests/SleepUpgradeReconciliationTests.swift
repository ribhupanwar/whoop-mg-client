import XCTest
@testable import Strap

final class SleepUpgradeReconciliationTests: XCTestCase {

    private let nightStart = 1_764_288_000 // 2025-11-28 00:00:00 UTC

    private func makeSample(
        _ unix: Int,
        hr: Int = 54,
        rr: [Int] = [1080],
        sleepState: Int? = 2,
        accel: Double? = 0.004,
        wearing: Bool = true
    ) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18,
                flags: wearing ? 0x80 : 0x00,
                recordIndex: UInt32(unix),
                unix: UInt32(unix),
                subsecQ15: 0
            ),
            heartRate: wearing ? hr : 0,
            rrIntervalsMS: rr,
            dynamicAccelG: accel,
            gravityXG: 0,
            gravityYG: 0,
            gravityZG: 1,
            stepCounter: nil,
            stepCadence: nil,
            activityClass: 0,
            skinTempC: nil,
            tempAux1C: nil,
            tempAux2C: nil,
            sleepStateByte: sleepState.map { ($0 & 0x03) << 4 },
            sleepState: sleepState,
            cardiacFlags: wearing ? 0x04 : 0x00,
            hrQualityFlags: nil,
            spo2CandidateRaw: nil,
            spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil,
            psnrB: nil,
            psnrA: nil
        )
    }

    private func makeRows(
        from start: Int,
        to endExclusive: Int,
        hr: Int = 54,
        sleepState: Int? = 2,
        accel: Double? = 0.003,
        wearing: Bool = true
    ) -> [V18Sample] {
        (start..<endExclusive).map { unix in
            let rr = (wearing && unix % 2 == 0) ? [1080] : []
            return makeSample(unix, hr: hr, rr: rr, sleepState: sleepState, accel: accel, wearing: wearing)
        }
    }

    func testBuildStampUpgradeDetectionAcrossLaunchScenarios() {
        let oldStamp = SleepUpgradeReconciliation.BuildStamp(
            buildRevision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            bundleVersion: "0.1.0-1",
            sleepAlgorithmVersion: 13,
            historyCacheRecipe: 4
        )
        let newStamp = SleepUpgradeReconciliation.BuildStamp(
            buildRevision: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            bundleVersion: "0.1.0-1",
            sleepAlgorithmVersion: SleepSession.algorithmVersion,
            historyCacheRecipe: HistoryAnalysisCache.recipe
        )

        let rows = makeRows(from: nightStart, to: nightStart + 6 * 3600)
        var summary = CaptureSummary.make(samples: rows, sex: .male, maxHR: 190)
        let completeSession = summary.latestSleepSession ?? SleepSession.make(
            samples: rows,
            period: SleepPeriod(
                startUnix: nightStart,
                endUnix: nightStart + 6 * 3600 - 1,
                quietFraction: 0.96,
                meanHR: 55,
                wakeEvents: 0
            )
        )
        summary.sleepSessions = [completeSession]
        summary.confirmedOnsetSessionID = completeSession.lifecycleID
        summary.confirmedWakeSessionID = completeSession.lifecycleID

        // 1. First upgrade onto build-stamped IPA with persisted metrics queues reconciliation.
        XCTAssertTrue(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: nil,
                currentStamp: newStamp,
                savedSummary: summary,
                savedDays: [],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: 78
            ).needsReconciliation
        )

        // 2. Updating from one IPA revision SHA to another triggers reconciliation even if versions match.
        let priorSHAStamp = SleepUpgradeReconciliation.BuildStamp(
            buildRevision: oldStamp.buildRevision,
            bundleVersion: newStamp.bundleVersion,
            sleepAlgorithmVersion: newStamp.sleepAlgorithmVersion,
            historyCacheRecipe: newStamp.historyCacheRecipe
        )
        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: priorSHAStamp,
                currentStamp: newStamp,
                savedSummary: summary,
                savedDays: [],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: 78
            ),
            .reconcileNeeded(reason: "build_revision_changed")
        )

        // 3. Matching stamp + complete current-version session + score stays up to date.
        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: newStamp,
                currentStamp: newStamp,
                savedSummary: summary,
                savedDays: [],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: 78
            ),
            .upToDate
        )

        // 4. Matching stamp with pending publication or missing sleep score triggers reconciliation.
        var pendingSummary = summary
        pendingSummary.confirmedWakeSessionID = nil
        pendingSummary.retainedPendingSleepIDs = [completeSession.lifecycleID]
        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: newStamp,
                currentStamp: newStamp,
                savedSummary: pendingSummary,
                savedDays: [],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: nil
            ),
            .reconcileNeeded(reason: "incomplete_or_pending_latest_sleep")
        )
    }

    func testUpgradePreservesSQLiteAndReplacesStaleWrongSleepWithoutManualAction() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("strap-upgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("history.sqlite")
        let database = try HistoryDatabase(url: dbURL)

        // Durable SQLite overnight archive: 90m active pre-sleep -> 7.0h sleep -> 90m active post-wake.
        let awakeLeadStart = nightStart - 5400
        let trueStart = nightStart
        let trueEnd = nightStart + 7 * 3600
        let postWakeEnd = trueEnd + 5400

        let samples =
            makeRows(from: awakeLeadStart, to: trueStart, hr: 76, sleepState: 0, accel: 0.16) +
            makeRows(from: trueStart, to: trueEnd, hr: 53, sleepState: 2, accel: 0.003) +
            makeRows(from: trueEnd, to: postWakeEnd, hr: 78, sleepState: 0, accel: 0.18)

        _ = try database.commitReportingProgress(samples, token: nil)

        // Stale pre-upgrade cached session: too-early onset, premature 4h wake, version 13,
        // and stale unbacked isEdited == true without any entry in SleepCorrectionStore.
        let wrongStart = nightStart - 1800
        let wrongEnd = nightStart + 4 * 3600
        let wrongPeriod = SleepPeriod(
            startUnix: wrongStart,
            endUnix: wrongEnd - 1,
            quietFraction: 0.9,
            meanHR: 58,
            wakeEvents: 1
        )
        let wrongStaged = SleepSession.make(
            samples: samples.filter { $0.unix >= wrongStart && $0.unix < wrongEnd },
            period: wrongPeriod
        )
        let staleCachedSession = SleepSession(
            version: SleepSession.algorithmVersion - 1,
            sourceStartUnix: wrongStaged.sourceStartUnix,
            startUnix: wrongStaged.startUnix,
            endUnix: wrongStaged.endUnix,
            staging: wrongStaged.staging,
            heartRate: wrongStaged.heartRate,
            movementBouts: wrongStaged.movementBouts,
            isEdited: true,
            sourceEndUnix: wrongEnd,
            timezoneIdentifier: "UTC"
        )
        let cal = SleepReliabilityV5.wakeDayCalendar(for: staleCachedSession)
        let staleDay = DayMetrics(
            dateKey: JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(wrongEnd - 1)), calendar: cal),
            state: "sleep",
            restingHR: 58,
            lnRMSSD: log(40),
            hrvWindowSeconds: 1800,
            sleepHours: 4.5,
            sleepStartUnix: wrongStart,
            sleepEndUnix: wrongEnd - 1,
            strain: 0,
            steps: 0,
            sleepDurationReliable: true
        )

        // 1. Raw SQLite history remains intact.
        let reloadedRows = try database.recentSamples(windowSeconds: 72 * 3600)
        XCTAssertEqual(reloadedRows.count, samples.count)

        // 2. Morning pass under upgrade reconciliation must NOT lock onto stale session >75m after wake.
        XCTAssertTrue(
            SleepReliabilityV5.shouldReDetectMorningSession(
                cached: staleCachedSession,
                rows: reloadedRows,
                nowUnix: postWakeEnd,
                lastEvaluatedTailUnix: postWakeEnd,
                upgradeReconciling: true,
                hasSavedCorrection: false
            )
        )

        // 3. Recompute fresh canonical sessions using HistoryAnalysisCache (recipe 5).
        let cache = try HistoryAnalysisCache(url: dbURL)
        let freshSummary = CaptureSummary.make(
            samples: reloadedRows,
            sex: .male,
            maxHR: 190,
            analysisCache: cache
        )
        let reconciled = SleepSession.retainingUncovered(
            previous: [staleCachedSession],
            fresh: freshSummary.sleepSessions ?? [],
            coverageStart: freshSummary.firstUnix,
            coverageEnd: freshSummary.lastUnix,
            samples: reloadedRows,
            overrides: [:],
            cache: cache,
            upgradeReconcile: true
        )

        let updatedSession = try XCTUnwrap(reconciled.last)
        XCTAssertTrue(updatedSession.isComplete)
        XCTAssertFalse(updatedSession.isEdited)
        XCTAssertEqual(updatedSession.version, SleepSession.algorithmVersion)
        XCTAssertGreaterThan(try XCTUnwrap(updatedSession.asleepHours), 6.0)
        XCTAssertLessThan(abs(updatedSession.startUnix - trueStart), 180)
        XCTAssertLessThan(abs(updatedSession.endUnix - trueEnd), 180)

        // 4. DayMetrics (Home My Day, Sleep Performance, Recovery) reconcile onto the exact same session.
        var summary = freshSummary
        summary.sleepSessions = reconciled
        summary.confirmedOnsetSessionID = updatedSession.lifecycleID
        summary.confirmedWakeSessionID = updatedSession.lifecycleID
        let freshDays = DailyAnalysis.metrics(
            from: reloadedRows,
            sex: .male,
            maxHR: 190,
            calendar: cal,
            analyzedSleepSessions: reconciled,
            analysisCache: cache
        )
        let freshSleepDay = try XCTUnwrap(freshDays.first(where: { $0.state == "sleep" }))
        XCTAssertTrue(
            DailyAnalysis.replacesSleep(
                previous: staleDay,
                fresh: freshSleepDay,
                coverageStart: reloadedRows.first?.unix,
                coverageEnd: reloadedRows.last?.unix,
                isEdited: false,
                previousIsEdited: false,
                upgradeReconcile: true
            )
        )
        let mergedDay = DailyAnalysis.mergeDay(previous: staleDay, fresh: freshSleepDay, replacesSleep: true)
        XCTAssertEqual(mergedDay.sleepStartUnix, updatedSession.startUnix)
        XCTAssertEqual(mergedDay.sleepEndUnix, updatedSession.endUnix - 1)
        XCTAssertNotNil(SleepReport.analyze(samples: reloadedRows, session: updatedSession, needHours: 8, nights: [], sleepBaseline: nil))
        XCTAssertEqual(
            DailyAnalysis.recoveryDay(for: updatedSession, in: [mergedDay])?.sleepStartUnix,
            updatedSession.startUnix
        )
        XCTAssertTrue(
            SleepUpgradeReconciliation.shouldPersistReconciledStamp(
                summary: summary,
                days: [mergedDay],
                samples: reloadedRows,
                hasUnsavedArchiveRecords: false,
                hasIncompleteHistory: false
            )
        )
    }

    func testUpgradePreservesExplicitSleepCorrectionStoreManualEdits() throws {
        let start = nightStart
        let end = start + 7 * 3600
        let manualTimes = [start + 900, end - 1800]
        let rows = makeRows(from: start, to: end)
        let source = SleepPeriod(startUnix: start, endUnix: end - 1, quietFraction: 0.96, meanHR: 55, wakeEvents: 0)
        let oldEdited = SleepSession.make(samples: rows, period: source, correctedTimes: manualTimes)
        let overrides = [String(source.startUnix): manualTimes]
        let automaticFresh = [SleepSession.make(samples: rows, period: source)]

        XCTAssertFalse(
            SleepReliabilityV5.shouldReDetectMorningSession(
                cached: oldEdited,
                rows: rows,
                nowUnix: end + 3600,
                lastEvaluatedTailUnix: start,
                upgradeReconciling: true,
                hasSavedCorrection: true
            )
        )

        let reconciled = SleepSession.retainingUncovered(
            previous: [oldEdited],
            fresh: automaticFresh,
            coverageStart: rows.first?.unix,
            coverageEnd: rows.last?.unix,
            samples: rows,
            overrides: overrides,
            upgradeReconcile: true
        )
        let kept = try XCTUnwrap(reconciled.first)
        XCTAssertEqual(kept.startUnix, manualTimes[0])
        XCTAssertEqual(kept.endUnix, manualTimes[1])
        XCTAssertTrue(kept.isEdited)
    }

    func testInsufficientSourceHistoryDemotesStaleCachedSessionAndReconcilesWhenDelayedDataArrives() throws {
        let start = nightStart
        let end = start + 6 * 3600
        let validRows = makeRows(from: start, to: end)
        let source = SleepPeriod(startUnix: start, endUnix: end - 1, quietFraction: 0.95, meanHR: 55, wakeEvents: 0)
        let complete = SleepSession.make(samples: validRows, period: source)
        let staleOld = SleepSession(
            version: SleepSession.algorithmVersion - 1,
            sourceStartUnix: complete.sourceStartUnix,
            startUnix: complete.startUnix,
            endUnix: complete.endUnix,
            staging: complete.staging,
            heartRate: complete.heartRate,
            movementBouts: complete.movementBouts,
            isEdited: false,
            sourceEndUnix: complete.endUnix
        )

        // Durable SQLite covers the window, yet HR/RR is invalid (0 bpm / off-wrist),
        // producing an incomplete candidate instead of valid sleep stages.
        let invalidRows = makeRows(from: start, to: end, hr: 0, sleepState: nil, accel: nil, wearing: false)
        let incompleteFresh = [SleepSession.make(samples: invalidRows, period: source)]
        let reconciledIncomplete = SleepSession.retainingUncovered(
            previous: [staleOld],
            fresh: incompleteFresh,
            coverageStart: invalidRows.first?.unix,
            coverageEnd: invalidRows.last?.unix,
            samples: invalidRows,
            overrides: [:],
            upgradeReconcile: true
        )
        let pendingSession = try XCTUnwrap(reconciledIncomplete.first)
        XCTAssertFalse(pendingSession.isComplete)
        XCTAssertNil(pendingSession.asleepHours, "Must never fabricate asleep duration from invalid source history")
        XCTAssertNil(pendingSession.displayAsleepDuration)
        XCTAssertNil(SleepReport.analyze(samples: invalidRows, session: pendingSession, needHours: 8, nights: [], sleepBaseline: nil))

        var pendingSummary = CaptureSummary.empty
        pendingSummary.sleepSessions = [pendingSession]
        XCTAssertFalse(
            SleepUpgradeReconciliation.shouldPersistReconciledStamp(
                summary: pendingSummary,
                days: [],
                samples: invalidRows,
                hasUnsavedArchiveRecords: false,
                hasIncompleteHistory: true
            ),
            "Force-close and relaunch must keep upgrade reconciliation armed until complete history lands"
        )

        // Simulate delayed history ingestion arriving later over BLE/sync.
        let completeFresh = [SleepSession.make(samples: validRows, period: source)]
        let recovered = SleepSession.retainingUncovered(
            previous: reconciledIncomplete,
            fresh: completeFresh,
            coverageStart: validRows.first?.unix,
            coverageEnd: validRows.last?.unix,
            samples: validRows,
            overrides: [:],
            upgradeReconcile: true
        )
        let finalSession = try XCTUnwrap(recovered.first)
        XCTAssertTrue(finalSession.isComplete)
        XCTAssertNotNil(finalSession.asleepHours)
        var finalSummary = CaptureSummary.empty
        finalSummary.sleepSessions = [finalSession]
        finalSummary.confirmedOnsetSessionID = finalSession.lifecycleID
        finalSummary.confirmedWakeSessionID = finalSession.lifecycleID
        XCTAssertTrue(
            SleepUpgradeReconciliation.shouldPersistReconciledStamp(
                summary: finalSummary,
                days: [],
                samples: validRows,
                hasUnsavedArchiveRecords: false,
                hasIncompleteHistory: false
            )
        )
    }

    func testStaleMorningPassCannotOverwriteReconciledCanonicalCommit() {
        XCTAssertFalse(
            SleepUpgradeReconciliation.shouldCommitMorningPass(
                capturedCanonicalGeneration: 1,
                currentCanonicalGeneration: 2,
                capturedCorrectionRevision: 0,
                currentCorrectionRevision: 0,
                capturedWakeRevision: 0,
                currentWakeRevision: 0,
                capturedUpgradePending: true,
                currentUpgradePending: false
            )
        )
        XCTAssertTrue(
            SleepUpgradeReconciliation.shouldCommitMorningPass(
                capturedCanonicalGeneration: 2,
                currentCanonicalGeneration: 2,
                capturedCorrectionRevision: 1,
                currentCorrectionRevision: 1,
                capturedWakeRevision: 1,
                currentWakeRevision: 1,
                capturedUpgradePending: false,
                currentUpgradePending: false
            )
        )
    }

    func testBuildRevisionResolutionUsesInjectedCIRevision() {
        let sha = "1234567890abcdef1234567890abcdef12345678"
        let stamp = SleepUpgradeReconciliation.BuildStamp.current(infoRevisionOverride: sha)
        XCTAssertEqual(stamp.buildRevision, sha)
        XCTAssertFalse(BuildInfo.revision.isEmpty)
        XCTAssertGreaterThanOrEqual(HistoryAnalysisCache.recipe, 6)
    }

    func testMorningSQLiteQueryLowerUnixPreservesPreOnsetContextAcrossCachedLateStartAndNextEvening() {
        let lateStart = nightStart - 19 * 60 // 22:41
        let wakeEnd = nightStart + 6 * 3600 + 13 * 60 // 05:13 next morning
        let rows = makeRows(from: lateStart, to: wakeEnd)
        let period = SleepPeriod(startUnix: lateStart, endUnix: wakeEnd - 1, quietFraction: 0.9, meanHR: 60, wakeEvents: 0)
        let cached = SleepSession.make(samples: rows, period: period)

        // When user opens STRAP next evening at 18:56 (13h43m after 05:13 wake),
        // query lower bound must still cover pre-21:37 baseline and earlier 21:37 onset.
        let nextEvening = wakeEnd + 13 * 3600 + 43 * 60
        let lower = SleepUpgradeReconciliation.morningSQLiteQueryLowerUnix(
            currentSession: cached,
            nowUnix: nextEvening
        )
        XCTAssertLessThanOrEqual(lower, lateStart - 6 * 3600)
        XCTAssertLessThanOrEqual(lower, wakeEnd - 20 * 3600)
    }

    func testEvaluateSettlementKeepsReconcilingAndWithholdsBuildStampUntilPendingWorkClears() {
        let start = nightStart
        let end = start + 6 * 3600
        let rows = makeRows(from: start, to: end)
        let period = SleepPeriod(startUnix: start, endUnix: end - 1, quietFraction: 0.95, meanHR: 55, wakeEvents: 0)
        let complete = SleepSession.make(samples: rows, period: period)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [complete]
        summary.confirmedOnsetSessionID = complete.lifecycleID
        summary.confirmedWakeSessionID = complete.lifecycleID

        let pendingWork = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: [],
            samples: rows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: true,
            fullHistoryReconciled: true
        )
        XCTAssertFalse(pendingWork.persistReconciledStamp)
        XCTAssertFalse(pendingWork.clearUpgradePending)
        XCTAssertFalse(pendingWork.clearReconcilingFlag, "isReconcilingSleepUpgrade must remain true until work settles")

        let boundedOnly = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: [],
            samples: rows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            fullHistoryReconciled: false
        )
        XCTAssertFalse(boundedOnly.persistReconciledStamp)
        XCTAssertFalse(boundedOnly.clearUpgradePending)
        XCTAssertFalse(boundedOnly.clearReconcilingFlag, "Bounded morning pass must never settle upgrade reconciliation")

        var unresolvedWakeSummary = summary
        unresolvedWakeSummary.confirmedWakeSessionID = nil
        let pendingWake = SleepUpgradeReconciliation.evaluateSettlement(
            summary: unresolvedWakeSummary,
            days: [],
            samples: rows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            fullHistoryReconciled: true
        )
        XCTAssertFalse(pendingWake.persistReconciledStamp)
        XCTAssertFalse(pendingWake.clearReconcilingFlag)

        let settled = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: [],
            samples: rows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            fullHistoryReconciled: true
        )
        XCTAssertTrue(settled.persistReconciledStamp)
        XCTAssertTrue(settled.clearUpgradePending)
        XCTAssertTrue(settled.clearReconcilingFlag)
    }

    func testShouldReDetectMorningSessionAllowsUnconfirmedProvisionalNightPastResumptionHorizon() {
        let start = nightStart
        let end = start + 7 * 3600
        let rows = makeRows(from: start, to: end)
        let period = SleepPeriod(startUnix: start, endUnix: end - 1, quietFraction: 0.95, meanHR: 55, wakeEvents: 0)
        let cached = SleepSession.make(samples: rows, period: period)
        XCTAssertTrue(cached.isComplete)

        let daytimeTail = end + 8 * 3600
        let extendedRows = rows + makeRows(from: end, to: daytimeTail, hr: 90, sleepState: 0, accel: 0.15)
        XCTAssertFalse(
            SleepReliabilityV5.shouldReDetectMorningSession(
                cached: cached,
                rows: extendedRows,
                nowUnix: daytimeTail,
                lastEvaluatedTailUnix: end,
                upgradeReconciling: false,
                publicationPending: false
            )
        )
        XCTAssertTrue(
            SleepReliabilityV5.shouldReDetectMorningSession(
                cached: cached,
                rows: extendedRows,
                nowUnix: daytimeTail,
                lastEvaluatedTailUnix: end,
                upgradeReconciling: false,
                publicationPending: true
            ),
            "Provisional unconfirmed sessions must remain eligible for re-detection when newer rows arrive"
        )
    }

    func testHasObservedFinalWakeToleratesBriefGapWhileRejectingUnobservedGapBeforeActivity() {
        let wake = nightStart + 6 * 3600
        let reference = makeRows(from: wake - 1200, to: wake, hr: 68, sleepState: 2, accel: 0.008)
        // Brief 61s telemetry gap in bucket 2 (wake+750 .. wake+811) with brisk waking around it
        let postWakeWithGap = makeRows(from: wake, to: wake + 750, hr: 98, sleepState: 3, accel: 0.15)
            + makeRows(from: wake + 811, to: wake + 2400, hr: 95, sleepState: 0, accel: 0.10)
        XCTAssertTrue(
            SleepDetect.hasObservedFinalWake(after: wake, samples: reference + postWakeWithGap),
            "Brief BLE packet gap inside otherwise continuous wake evidence must confirm wake"
        )

        // Multi-hour unobserved gap immediately after provisional frontier must stay rejected
        let laterActivity = makeRows(from: wake + 4 * 3600, to: wake + 4 * 3600 + 1800, hr: 95, sleepState: 3, accel: 0.2)
        XCTAssertFalse(
            SleepDetect.hasObservedFinalWake(after: wake, samples: reference + laterActivity),
            "An unobserved multi-hour gap immediately after wake must never confirm final wake"
        )
    }
}


extension SleepUpgradeReconciliationTests {
    func testUpgradeSettlementRejectsStaleWakeDayAfterBoundedRepair() throws {
        let start = nightStart
        let end = start + 6 * 3600
        let rows = makeRows(from: start, to: end)
        let session = SleepSession.make(samples: rows, period: SleepPeriod(
            startUnix: start, endUnix: end - 1, quietFraction: 1,
            meanHR: 54, wakeEvents: 0))
        XCTAssertTrue(session.isComplete)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [session]
        summary.confirmedOnsetSessionID = session.lifecycleID
        summary.confirmedWakeSessionID = session.lifecycleID
        let calendar = SleepReliabilityV5.wakeDayCalendar(for: session)
        let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(end - 1)),
                                      calendar: calendar)
        let stale = DayMetrics(dateKey: key, state: "sleep", restingHR: 64,
            lnRMSSD: 4, hrvWindowSeconds: 300, sleepHours: 7,
            sleepStartUnix: start - 3600, sleepEndUnix: end - 1,
            strain: nil, steps: nil, sleepDurationReliable: true)
        let correct = DayMetrics(dateKey: key, state: "sleep", restingHR: 54,
            lnRMSSD: 4, hrvWindowSeconds: 300, sleepHours: 6,
            sleepStartUnix: start, sleepEndUnix: end - 1,
            strain: nil, steps: nil, sleepDurationReliable: true)
        XCTAssertTrue(SleepUpgradeReconciliation.hasStaleCanonicalSleepDay(
            summary: summary, days: [stale], calendar: calendar))
        let blocked = SleepUpgradeReconciliation.evaluateSettlement(summary: summary,
            days: [stale], samples: rows, hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false, hasPendingLocalWork: false, fullHistoryReconciled: true)
        XCTAssertFalse(blocked.persistReconciledStamp)
        XCTAssertFalse(blocked.clearReconcilingFlag)
        XCTAssertFalse(SleepUpgradeReconciliation.hasStaleCanonicalSleepDay(
            summary: summary, days: [correct], calendar: calendar))
        let blockedBeforeFullHistory = SleepUpgradeReconciliation.evaluateSettlement(summary: summary,
            days: [correct], samples: rows, hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false, hasPendingLocalWork: false, fullHistoryReconciled: false)
        XCTAssertFalse(blockedBeforeFullHistory.persistReconciledStamp)
        XCTAssertFalse(blockedBeforeFullHistory.clearUpgradePending)
        XCTAssertFalse(blockedBeforeFullHistory.clearReconcilingFlag,
                       "Matching DayMetrics bounds from an older build must not settle until full history completes")
        let settled = SleepUpgradeReconciliation.evaluateSettlement(summary: summary,
            days: [correct], samples: rows, hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false, hasPendingLocalWork: false, fullHistoryReconciled: true)
        XCTAssertTrue(settled.persistReconciledStamp)
        XCTAssertTrue(settled.clearReconcilingFlag)
    }

    func testCleanInstallVsInPlaceUpgradeAndEmptyArchiveSettlement() throws {
        let current = SleepUpgradeReconciliation.BuildStamp(
            buildRevision: "newrev123",
            bundleVersion: "0.1.0-1",
            sleepAlgorithmVersion: SleepSession.algorithmVersion,
            historyCacheRecipe: HistoryAnalysisCache.recipe
        )
        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: nil,
                currentStamp: current,
                savedSummary: nil,
                savedDays: [],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: nil
            ),
            .upToDate,
            "Clean install with no prior data must not block in upgrade reconciliation"
        )

        let previousBuild = SleepUpgradeReconciliation.BuildStamp(
            buildRevision: "oldrev000",
            bundleVersion: "0.1.0-1",
            sleepAlgorithmVersion: SleepSession.algorithmVersion,
            historyCacheRecipe: HistoryAnalysisCache.recipe
        )
        XCTAssertTrue(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: previousBuild,
                currentStamp: current,
                savedSummary: nil,
                savedDays: [],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: nil
            ).needsReconciliation
        )

        let emptyArchivePending = SleepUpgradeReconciliation.evaluateSettlement(
            summary: nil,
            days: [],
            samples: [],
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            fullHistoryReconciled: false
        )
        XCTAssertFalse(emptyArchivePending.persistReconciledStamp)

        let emptyArchiveSettled = SleepUpgradeReconciliation.evaluateSettlement(
            summary: nil,
            days: [],
            samples: [],
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            fullHistoryReconciled: true
        )
        XCTAssertTrue(emptyArchiveSettled.persistReconciledStamp)
        XCTAssertTrue(emptyArchiveSettled.clearUpgradePending)
        XCTAssertTrue(emptyArchiveSettled.clearReconcilingFlag)
    }
}

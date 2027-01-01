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

    private func makeMatchingDay(for session: SleepSession) -> DayMetrics {
        let calendar = SleepReliabilityV5.wakeDayCalendar(for: session)
        let key = JournalStore.dayKey(
            for: Date(timeIntervalSince1970: Double(session.endUnix - 1)),
            calendar: calendar
        )
        return DayMetrics(
            dateKey: key,
            state: "sleep",
            restingHR: 54,
            lnRMSSD: 4,
            hrvWindowSeconds: 300,
            sleepHours: session.asleepHours ?? 6,
            sleepStartUnix: session.startUnix,
            sleepEndUnix: session.endUnix - 1,
            strain: nil,
            steps: nil,
            sleepDurationReliable: session.isComplete
        )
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

        // 3. Matching stamp + complete current-version session + coherent wake-day row + score stays up to date.
        let matchingDay = makeMatchingDay(for: completeSession)
        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: newStamp,
                currentStamp: newStamp,
                savedSummary: summary,
                savedDays: [matchingDay],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: 78
            ),
            .upToDate
        )

        // 3b. Missing wake-day row (empty or older-only savedDays) must trigger reconciliation on relaunch.
        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: newStamp,
                currentStamp: newStamp,
                savedSummary: summary,
                savedDays: [],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: 78
            ),
            .reconcileNeeded(reason: "mismatched_saved_sleep_day")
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
        XCTAssertFalse(
            SleepUpgradeReconciliation.shouldPersistReconciledStamp(
                summary: finalSummary,
                days: [],
                samples: validRows,
                hasUnsavedArchiveRecords: false,
                hasIncompleteHistory: false
            ),
            "Missing wake-day row in days must block reconciled stamp persistence"
        )
        XCTAssertTrue(
            SleepUpgradeReconciliation.shouldPersistReconciledStamp(
                summary: finalSummary,
                days: [makeMatchingDay(for: finalSession)],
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
            hasPendingLocalWork: true
        )
        XCTAssertFalse(pendingWork.persistReconciledStamp)
        XCTAssertFalse(pendingWork.clearUpgradePending)
        XCTAssertFalse(pendingWork.clearReconcilingFlag, "isReconcilingSleepUpgrade must remain true until work settles")

        var unresolvedWakeSummary = summary
        unresolvedWakeSummary.confirmedWakeSessionID = nil
        let pendingWake = SleepUpgradeReconciliation.evaluateSettlement(
            summary: unresolvedWakeSummary,
            days: [],
            samples: rows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false
        )
        XCTAssertFalse(pendingWake.persistReconciledStamp)
        XCTAssertFalse(pendingWake.clearReconcilingFlag)

        let matchingDay = makeMatchingDay(for: complete)
        let missingWakeDay = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: [],
            samples: rows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false
        )
        XCTAssertFalse(missingWakeDay.persistReconciledStamp)
        XCTAssertFalse(missingWakeDay.clearUpgradePending)

        let settled = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: [matchingDay],
            samples: rows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false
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
            hasIncompleteHistory: false, hasPendingLocalWork: false)
        XCTAssertFalse(blocked.persistReconciledStamp)
        XCTAssertFalse(blocked.clearReconcilingFlag)
        XCTAssertFalse(SleepUpgradeReconciliation.hasStaleCanonicalSleepDay(
            summary: summary, days: [correct], calendar: calendar))
        let settled = SleepUpgradeReconciliation.evaluateSettlement(summary: summary,
            days: [correct], samples: rows, hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false, hasPendingLocalWork: false)
        XCTAssertTrue(settled.persistReconciledStamp)
        XCTAssertTrue(settled.clearReconcilingFlag)
    }

    func testBoundedMorningPassNeverPrematurelySettlesUpgradeAndHandsOffToCanonicalHistory() {
        let start = nightStart
        let end = start + 6 * 3600
        let rows = makeRows(from: start, to: end)
        let session = SleepSession.make(samples: rows, period: SleepPeriod(
            startUnix: start, endUnix: end - 1, quietFraction: 1,
            meanHR: 54, wakeEvents: 0))
        var summary = CaptureSummary.empty
        summary.sleepSessions = [session]
        summary.confirmedOnsetSessionID = session.lifecycleID
        summary.confirmedWakeSessionID = session.lifecycleID
        let matchingDay = makeMatchingDay(for: session)

        // 1. Before any canonical full-history publication (nil canonicalPublicationGeneration),
        //    even if days appeared aligned, settlement must stay blocked and post-morning must hand off.
        XCTAssertFalse(
            SleepUpgradeReconciliation.canonicalPublicationIsCurrent(
                canonicalPublicationGeneration: nil,
                currentPublicationGeneration: 1
            )
        )
        XCTAssertEqual(
            SleepUpgradeReconciliation.postMorningUpgradeAction(
                upgradePending: true,
                morningPassPending: false,
                analyzingHistory: false,
                staleCanonicalSleepDay: false,
                canonicalPublicationCurrent: false
            ),
            .reconcileCanonicalHistory
        )
        let premature = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: [matchingDay],
            samples: rows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            canonicalPublicationCurrent: false
        )
        XCTAssertFalse(premature.persistReconciledStamp)
        XCTAssertFalse(premature.clearUpgradePending)
        XCTAssertFalse(premature.clearReconcilingFlag)

        // 2. When canonical full-history publishes at generation 3, it becomes current,
        //    unless a subsequent bounded/manual mutation advances sleepPublicationGeneration to 4.
        XCTAssertTrue(
            SleepUpgradeReconciliation.canonicalPublicationIsCurrent(
                canonicalPublicationGeneration: 3,
                currentPublicationGeneration: 3
            )
        )
        XCTAssertFalse(
            SleepUpgradeReconciliation.canonicalPublicationIsCurrent(
                canonicalPublicationGeneration: 3,
                currentPublicationGeneration: 4
            )
        )
        XCTAssertEqual(
            SleepUpgradeReconciliation.postMorningUpgradeAction(
                upgradePending: true,
                morningPassPending: false,
                analyzingHistory: false,
                staleCanonicalSleepDay: false,
                canonicalPublicationCurrent: true
            ),
            .attemptSettlement
        )
        let canonicalSettled = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: [matchingDay],
            samples: rows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            canonicalPublicationCurrent: true
        )
        XCTAssertTrue(canonicalSettled.persistReconciledStamp)
        XCTAssertTrue(canonicalSettled.clearUpgradePending)
        XCTAssertTrue(canonicalSettled.clearReconcilingFlag)
    }

    func testOlderOnlyWakeDaysCannotFalselySatisfySettlementOrRelaunch() {
        let priorStart = nightStart - 24 * 3600
        let priorEnd = priorStart + 6 * 3600
        let priorRows = makeRows(from: priorStart, to: priorEnd)
        let priorSession = SleepSession.make(samples: priorRows, period: SleepPeriod(
            startUnix: priorStart, endUnix: priorEnd - 1, quietFraction: 1,
            meanHR: 54, wakeEvents: 0))
        let priorDay = makeMatchingDay(for: priorSession)

        let todayStart = nightStart
        let todayEnd = todayStart + 7 * 3600
        let todayRows = makeRows(from: todayStart, to: todayEnd)
        let todaySession = SleepSession.make(samples: todayRows, period: SleepPeriod(
            startUnix: todayStart, endUnix: todayEnd - 1, quietFraction: 1,
            meanHR: 53, wakeEvents: 0))

        var summary = CaptureSummary.empty
        summary.sleepSessions = [priorSession, todaySession]
        summary.confirmedOnsetSessionID = todaySession.lifecycleID
        summary.confirmedWakeSessionID = todaySession.lifecycleID

        // Bounded morning updated summary with today's night, while days only has yesterday's row.
        XCTAssertTrue(
            SleepUpgradeReconciliation.hasStaleCanonicalSleepDay(
                summary: summary,
                days: [priorDay]
            ),
            "Older-only DayMetrics archive missing today's wake-day row must be flagged stale"
        )
        let blocked = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: [priorDay],
            samples: priorRows + todayRows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            canonicalPublicationCurrent: true
        )
        XCTAssertFalse(blocked.persistReconciledStamp)

        // Interrupted before canonical DayMetrics write: relaunch must resume reconciliation.
        let stamp = SleepUpgradeReconciliation.BuildStamp.current(infoRevisionOverride: "deadbeef")
        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: stamp,
                currentStamp: stamp,
                savedSummary: summary,
                savedDays: [priorDay],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: 85
            ),
            .reconcileNeeded(reason: "mismatched_saved_sleep_day")
        )

        // Conversely, if today's DayMetrics row matches todaySession, yet an earlier scored
        // session in summary (priorSession) has a stale mismatched row in days, settlement blocks.
        let todayDay = makeMatchingDay(for: todaySession)
        let stalePriorDay = DayMetrics(
            dateKey: priorDay.dateKey,
            state: "sleep",
            restingHR: 60,
            lnRMSSD: 3.9,
            hrvWindowSeconds: 300,
            sleepHours: 7.5,
            sleepStartUnix: priorStart - 3600,
            sleepEndUnix: priorEnd - 1,
            strain: nil,
            steps: nil,
            sleepDurationReliable: true
        )
        XCTAssertTrue(
            SleepUpgradeReconciliation.hasStaleCanonicalSleepDay(
                summary: summary,
                days: [stalePriorDay, todayDay]
            ),
            "Stale historical wake-day row for an earlier session in summary must block completion"
        )
        XCTAssertFalse(
            SleepUpgradeReconciliation.hasStaleCanonicalSleepDay(
                summary: summary,
                days: [priorDay, todayDay]
            )
        )
    }

    func testEmptyUpgradeRequiresSuccessfulCurrentSnapshotBeforeFinalization() {
        let eligible = SleepUpgradeReconciliation.evaluateSettlement(
            summary: nil, days: [], samples: [], hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false, hasPendingLocalWork: false,
            canonicalPublicationCurrent: true)
        let interrupted = SleepUpgradeReconciliation.evaluateSettlement(
            summary: nil, days: [], samples: [], hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false, hasPendingLocalWork: false,
            canonicalPublicationCurrent: false)
        XCTAssertTrue(eligible.persistReconciledStamp)
        XCTAssertFalse(SleepUpgradeReconciliation.canFinalizeSettlement(
            snapshotSaved: false, initial: eligible, final: eligible))
        XCTAssertFalse(SleepUpgradeReconciliation.canFinalizeSettlement(
            snapshotSaved: true, initial: eligible, final: interrupted))
        XCTAssertFalse(SleepUpgradeReconciliation.canFinalizeSettlement(
            snapshotSaved: true, initial: interrupted, final: eligible))
        XCTAssertTrue(SleepUpgradeReconciliation.canFinalizeSettlement(
            snapshotSaved: true, initial: eligible, final: eligible))
    }

    func testMissingUncachedDaysHydrateAndUnchangedExtendedReadsAreReused() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("strap-upgrade-missing-days-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = dir.appendingPathComponent("history.json")
        let writer = HistoricalArchiveWriter(url: archive)
        let tail = nightStart + 14 * 24 * 3600
        let missing = tail - 6 * 24 * 3600
        let outside = nightStart - 1
        let seed = [makeSample(outside), makeSample(nightStart),
                    makeSample(missing), makeSample(tail)]
        let external = try HistoryDatabase(url: writer.databaseURL)
        _ = try external.commitReportingProgress(seed, token: nil)
        let recentDay = DayMetrics(dateKey: JournalStore.dayKey(
            for: Date(timeIntervalSince1970: Double(tail))),
            state: "sleep", restingHR: 54, lnRMSSD: 4, hrvWindowSeconds: 300,
            sleepHours: 6, sleepStartUnix: tail - 6 * 3600,
            sleepEndUnix: tail, strain: nil, steps: nil, sleepDurationReliable: true)
        let window = SleepUpgradeReconciliation.hydrationWindowSeconds(
            upgradePending: true, summary: nil, days: [recentDay], referenceUnix: tail)
        XCTAssertEqual(window, SleepUpgradeReconciliation.maxUpgradeHydrationWindowSeconds)

        func hydrate(_ seconds: Int) throws -> [V18Sample] {
            let done = expectation(description: "hydrate \(seconds)")
            var outcome: Result<[V18Sample], Error>?
            writer.mergeReportingProgress([], windowSeconds: seconds) { result in
                outcome = result.map { $0.samples }
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
            return try XCTUnwrap(outcome).get()
        }
        XCTAssertEqual(try hydrate(window).map(\.unix), [nightStart, missing, tail])
        XCTAssertEqual(writer.hydrationCount, 1)
        XCTAssertEqual(try hydrate(window).map(\.unix), [nightStart, missing, tail])
        XCTAssertEqual(writer.hydrationCount, 1, "Unchanged archive must not decode again")

        // External raw replay invalidates the cache even if the tail is unchanged.
        _ = try external.commitReportingProgress([makeSample(missing + 1)], token: nil)
        XCTAssertEqual(try hydrate(window).map(\.unix), [nightStart, missing, missing + 1, tail])
        XCTAssertEqual(writer.hydrationCount, 2)

        // The writer's own commits do not change PRAGMA data_version.
        let saved = expectation(description: "persist a newly arrived historical row")
        writer.persistRecordsReportingProgress([makeSample(missing + 2)]) { result in
            if case .failure(let error) = result { XCTFail("\(error)") }
            saved.fulfill()
        }
        wait(for: [saved], timeout: 5)
        XCTAssertEqual(try hydrate(window).map(\.unix),
                       [nightStart, missing, missing + 1, missing + 2, tail])
        XCTAssertEqual(writer.hydrationCount, 3)

        writer.discardExtendedHydration()
        let steady = SleepUpgradeReconciliation.hydrationWindowSeconds(
            upgradePending: false, summary: nil, days: [recentDay], referenceUnix: tail)
        XCTAssertEqual(steady, 72 * 3600)
        XCTAssertEqual(try hydrate(steady).map(\.unix), [tail])
        XCTAssertEqual(try external.samples(from: outside, through: tail).map(\.unix),
                       [outside, nightStart, missing, missing + 1, missing + 2, tail])
    }

    func testMultiDayHistoricalArchiveHydrationAndDayMetricsPersistenceBeyond72Hours() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("strap-multiday-upgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let archiveURL = dir.appendingPathComponent("history.json")
        let writer = HistoricalArchiveWriter(url: archiveURL)

        // Night 1 is 5 days (120 hours) before the latest sample — well outside the 72h steady window.
        let oldNightStart = nightStart
        let oldNightEnd = oldNightStart + 6 * 3600
        let recentNightStart = nightStart + 5 * 24 * 3600
        let recentNightEnd = recentNightStart + 7 * 3600
        let postWakeTail = recentNightEnd + 3600

        let allSamples =
            makeRows(from: oldNightStart - 3600, to: oldNightStart, hr: 78, sleepState: 0, accel: 0.16) +
            makeRows(from: oldNightStart, to: oldNightEnd, hr: 54, sleepState: 2, accel: 0.003) +
            makeRows(from: oldNightEnd, to: oldNightEnd + 3600, hr: 80, sleepState: 0, accel: 0.18) +
            makeRows(from: recentNightStart - 3600, to: recentNightStart, hr: 76, sleepState: 0, accel: 0.15) +
            makeRows(from: recentNightStart, to: recentNightEnd, hr: 52, sleepState: 2, accel: 0.003) +
            makeRows(from: recentNightEnd, to: postWakeTail, hr: 79, sleepState: 0, accel: 0.17)

        let db = try HistoryDatabase(url: writer.databaseURL)
        _ = try db.commitReportingProgress(allSamples, token: nil)

        let staleOldDay = DayMetrics(
            dateKey: JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(oldNightEnd - 1))),
            state: "sleep",
            restingHR: 63,
            lnRMSSD: 3.7,
            hrvWindowSeconds: 300,
            sleepHours: 7.2,
            sleepStartUnix: oldNightStart - 2700,
            sleepEndUnix: oldNightEnd - 1,
            strain: nil,
            steps: nil,
            sleepDurationReliable: true
        )

        // 1. Steady-state hydration stays strictly bounded at 72h.
        XCTAssertEqual(
            SleepUpgradeReconciliation.hydrationWindowSeconds(
                upgradePending: false,
                summary: nil,
                days: [staleOldDay],
                referenceUnix: postWakeTail
            ),
            SleepUpgradeReconciliation.steadyHydrationWindowSeconds
        )

        // 2. Upgrade hydration expands to cover the 5-day-old DayMetrics sleepStartUnix + pre-onset padding.
        let upgradeWindow = SleepUpgradeReconciliation.hydrationWindowSeconds(
            upgradePending: true,
            summary: nil,
            days: [staleOldDay],
            referenceUnix: postWakeTail
        )
        XCTAssertGreaterThan(upgradeWindow, 5 * 24 * 3600)
        XCTAssertLessThanOrEqual(upgradeWindow, SleepUpgradeReconciliation.maxUpgradeHydrationWindowSeconds)

        let hydratedExpectation = expectation(description: "hydrate extended upgrade window")
        var hydratedRows: [V18Sample] = []
        writer.mergeReportingProgress([], windowSeconds: upgradeWindow) { result in
            if case .success(let merged) = result {
                hydratedRows = merged.samples
            }
            hydratedExpectation.fulfill()
        }
        wait(for: [hydratedExpectation], timeout: 5.0)
        XCTAssertEqual(hydratedRows.count, allSamples.count, "Extended upgrade hydration must include the 5-day-old night")

        // 3. Recomputing canonical summary + DayMetrics reconciles BOTH the 5-day-old night and today's night,
        //    and persists cleanly across simulated restart (`SavedBandMetrics` round-trip + `evaluateLaunch == .upToDate`).
        let rebuilt = CaptureSummary.make(samples: hydratedRows, sex: .male, maxHR: 190)
        let freshDays = DailyAnalysis.metrics(
            from: hydratedRows,
            sex: .male,
            maxHR: 190,
            analyzedSleepSessions: rebuilt.sleepSessions
        )
        let reconciledOldDay = try XCTUnwrap(freshDays.first { $0.dateKey == staleOldDay.dateKey })
        XCTAssertTrue(
            DailyAnalysis.replacesSleep(
                previous: staleOldDay,
                fresh: reconciledOldDay,
                coverageStart: hydratedRows.first?.unix,
                coverageEnd: hydratedRows.last?.unix,
                upgradeReconcile: true
            )
        )
        let mergedOldDay = DailyAnalysis.mergeDay(previous: staleOldDay, fresh: reconciledOldDay, replacesSleep: true)
        XCTAssertNotEqual(mergedOldDay.sleepStartUnix, staleOldDay.sleepStartUnix)

        var finalDays = freshDays.filter { $0.dateKey != mergedOldDay.dateKey }
        finalDays.append(mergedOldDay)
        finalDays.sort { $0.dateKey < $1.dateKey }

        var finalSummary = rebuilt
        if let latest = finalSummary.latestSleepSession {
            finalSummary.confirmedOnsetSessionID = latest.lifecycleID
            finalSummary.confirmedWakeSessionID = latest.lifecycleID
        }

        let snapshot = SavedBandMetrics(
            days: finalDays,
            summary: finalSummary,
            sleepAnalysis: nil,
            estimatedSleepPerformance: 84
        )
        let encoded = try JSONEncoder().encode(snapshot)
        let reloaded = try JSONDecoder().decode(SavedBandMetrics.self, from: encoded)

        let stamp = SleepUpgradeReconciliation.BuildStamp.current(infoRevisionOverride: "cafe1234")
        let settlement = SleepUpgradeReconciliation.evaluateSettlement(
            summary: reloaded.summary,
            days: reloaded.days,
            samples: hydratedRows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            canonicalPublicationCurrent: true
        )
        XCTAssertTrue(settlement.persistReconciledStamp)
        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: stamp,
                currentStamp: stamp,
                savedSummary: reloaded.summary,
                savedDays: reloaded.days,
                savedSleepAnalysis: reloaded.sleepAnalysis,
                savedEstimatedPerformance: reloaded.estimatedSleepPerformance
            ),
            .upToDate
        )
    }

    func testFullHistoryCompletionInvalidatedBySubsequentSleepMutationOrAsyncHistoryArrival() {
        let start = nightStart
        let end = start + 6 * 3600
        let rows = makeRows(from: start, to: end)
        let session = SleepSession.make(samples: rows, period: SleepPeriod(
            startUnix: start, endUnix: end - 1, quietFraction: 1,
            meanHR: 54, wakeEvents: 0))
        var summary = CaptureSummary.empty
        summary.sleepSessions = [session]
        summary.confirmedOnsetSessionID = session.lifecycleID
        summary.confirmedWakeSessionID = session.lifecycleID
        let matchingDay = makeMatchingDay(for: session)

        // 1. Canonical full-history reconciliation completes at exact tuple:
        //    sleepGen=2, correctionRev=1, wakeRev=1, historyRev=4, bounds=[start, end-1].
        let stamp = SleepUpgradeReconciliation.CanonicalReconciliationStamp(
            sleepPublicationGeneration: 2,
            sleepCorrectionRevision: 1,
            manualWakeRevision: 1,
            retainedHistoryRevision: 4,
            analyzedFirstUnix: rows.first?.unix,
            analyzedLastUnix: rows.last?.unix
        )
        XCTAssertTrue(
            SleepUpgradeReconciliation.isCanonicalReconciliationCurrent(
                stamp: stamp,
                currentSleepGeneration: 2,
                currentCorrectionRevision: 1,
                currentWakeRevision: 1,
                currentHistoryRevision: 4,
                retainedFirstUnix: rows.first?.unix,
                retainedLastUnix: rows.last?.unix
            )
        )

        // 2. Any subsequent sleep mutation (morning score/summary generation bump, sleep edit/reset,
        //    or End Sleep manual wake bump) invalidates the completed canonical reconciliation
        //    immediately — preventing a sticky boolean from settling stale historical state.
        XCTAssertFalse(
            SleepUpgradeReconciliation.isCanonicalReconciliationCurrent(
                stamp: stamp,
                currentSleepGeneration: 3,
                currentCorrectionRevision: 1,
                currentWakeRevision: 1,
                currentHistoryRevision: 4,
                retainedFirstUnix: rows.first?.unix,
                retainedLastUnix: rows.last?.unix
            )
        )
        XCTAssertFalse(
            SleepUpgradeReconciliation.isCanonicalReconciliationCurrent(
                stamp: stamp,
                currentSleepGeneration: 2,
                currentCorrectionRevision: 2,
                currentWakeRevision: 1,
                currentHistoryRevision: 4,
                retainedFirstUnix: rows.first?.unix,
                retainedLastUnix: rows.last?.unix
            )
        )
        XCTAssertFalse(
            SleepUpgradeReconciliation.isCanonicalReconciliationCurrent(
                stamp: stamp,
                currentSleepGeneration: 2,
                currentCorrectionRevision: 1,
                currentWakeRevision: 2,
                currentHistoryRevision: 4,
                retainedFirstUnix: rows.first?.unix,
                retainedLastUnix: rows.last?.unix
            )
        )

        // 3. New history arriving during asynchronous persistence (advancing retainedHistoryRevision
        //    or retainedLastUnix before the async writer callback runs) invalidates settlement.
        let newHistoryCurrent = SleepUpgradeReconciliation.isCanonicalReconciliationCurrent(
            stamp: stamp,
            currentSleepGeneration: 2,
            currentCorrectionRevision: 1,
            currentWakeRevision: 1,
            currentHistoryRevision: 5,
            retainedFirstUnix: rows.first?.unix,
            retainedLastUnix: (rows.last?.unix ?? 0) + 60
        )
        XCTAssertFalse(newHistoryCurrent)
        let rejectedCallbackSettlement = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: [matchingDay],
            samples: rows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            canonicalPublicationCurrent: newHistoryCurrent
        )
        XCTAssertFalse(rejectedCallbackSettlement.persistReconciledStamp)
        XCTAssertFalse(rejectedCallbackSettlement.clearUpgradePending)
    }

    func testImmediateSleepAndRecoveryPublicationSeparatedFromHistoricalReconciliationAndDurableSettlement() throws {
        // 1. Normal ongoing sleep launch reason never masks provisional display or End Sleep.
        XCTAssertFalse(
            SleepUpgradeReconciliation.shouldWithholdScoresDuringReconciliation(
                reason: "incomplete_or_pending_latest_sleep"
            )
        )
        XCTAssertTrue(
            SleepUpgradeReconciliation.shouldWithholdScoresDuringReconciliation(
                reason: "build_revision_changed"
            )
        )

        // Build 7 prior baseline days plus an unreconciled pre-upgrade historical session (5 days ago)
        // so historical reconciliation is genuinely incomplete while End Sleep finishes today's night.
        var priorBaselineDays: [DayMetrics] = []
        for offset in 1...7 {
            let dayStart = nightStart - offset * 24 * 3600
            let dayEnd = dayStart + 7 * 3600
            let cal = Calendar.current
            let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(dayEnd - 1)), calendar: cal)
            priorBaselineDays.append(
                DayMetrics(
                    dateKey: key,
                    state: "sleep",
                    restingHR: 55 + Double(offset % 2),
                    lnRMSSD: 4.0 + Double(offset % 3) * 0.05,
                    hrvWindowSeconds: 300,
                    sleepHours: 7.0,
                    sleepStartUnix: dayStart,
                    sleepEndUnix: dayEnd - 1,
                    strain: nil,
                    steps: nil,
                    sleepDurationReliable: true,
                    sleepPerformancePct: 85
                )
            )
        }
        priorBaselineDays.sort { $0.dateKey < $1.dateKey }

        let oldStart = nightStart - 5 * 24 * 3600
        let oldEnd = oldStart + 6 * 3600
        let oldRows = makeRows(from: oldStart, to: oldEnd)
        let oldStaged = SleepSession.make(samples: oldRows, period: SleepPeriod(
            startUnix: oldStart, endUnix: oldEnd - 1, quietFraction: 1,
            meanHR: 56, wakeEvents: 0))
        let unreconciledHistoricalSession = SleepSession(
            version: SleepSession.algorithmVersion - 1,
            sourceStartUnix: oldStaged.sourceStartUnix,
            startUnix: oldStaged.startUnix,
            endUnix: oldStaged.endUnix,
            staging: oldStaged.staging,
            heartRate: oldStaged.heartRate,
            movementBouts: oldStaged.movementBouts,
            isEdited: false,
            sourceEndUnix: oldStaged.endUnix
        )

        let todayStart = nightStart
        let todayEnd = todayStart + 7 * 3600
        let todayRows = makeRows(from: todayStart, to: todayEnd)
        let todaySession = SleepSession.make(samples: todayRows, period: SleepPeriod(
            startUnix: todayStart, endUnix: todayEnd - 1, quietFraction: 1,
            meanHR: 53, wakeEvents: 0))

        // 2. Immediately on upgrade launch (before current-runtime validation):
        //    Even with cached summary/score, currentRuntimeValidatedGeneration is nil -> current night withheld.
        var summary = CaptureSummary.empty
        summary.sleepSessions = [unreconciledHistoricalSession, todaySession]
        summary.confirmedOnsetSessionID = todaySession.lifecycleID
        summary.confirmedWakeSessionID = todaySession.lifecycleID
        var immediateDay = makeMatchingDay(for: todaySession)
        immediateDay.sleepPerformancePct = 88

        let validAtLaunch = SleepUpgradeReconciliation.hasValidatedCurrentNightPublication(
            summary: summary,
            days: priorBaselineDays,
            immediateRecoveryDay: immediateDay,
            sleepAnalysis: nil,
            estimatedSleepPerformance: 88,
            currentRuntimeValidatedGeneration: nil,
            currentSleepGeneration: 0
        )
        XCTAssertFalse(validAtLaunch)
        XCTAssertTrue(
            SleepUpgradeReconciliation.shouldWithholdCurrentNightScores(
                upgradePending: true,
                withholdArmedAtLaunch: true,
                hasValidatedCurrentNight: validAtLaunch
            )
        )

        // 3. End Sleep (or bounded morning pass) validates today's v18 session + immediateRecoveryDay at generation 1,
        //    EVEN WHILE `summary.sleepSessions` still contains `unreconciledHistoricalSession` (v17)
        //    and `days` is still missing today's canonical wake-day row!
        let validAfterMorningPublish = SleepUpgradeReconciliation.hasValidatedCurrentNightPublication(
            summary: summary,
            days: priorBaselineDays,
            immediateRecoveryDay: immediateDay,
            sleepAnalysis: nil,
            estimatedSleepPerformance: 88,
            currentRuntimeValidatedGeneration: 1,
            currentSleepGeneration: 1
        )
        XCTAssertTrue(validAfterMorningPublish)
        XCTAssertFalse(
            SleepUpgradeReconciliation.shouldWithholdCurrentNightScores(
                upgradePending: true,
                withholdArmedAtLaunch: true,
                hasValidatedCurrentNight: validAfterMorningPublish
            ),
            "Valid current-generation Sleep and Recovery must be visible immediately while historical reconciliation continues"
        )

        // Verify actual Recovery scoring produces a finite valid 0...100 score from immediateRecoveryDay + prior baseline,
        // and rejects any overlapping pre-upgrade bounds alias of today's physical night from contaminating priorDays.
        let staleOverlappingAlias = DayMetrics(
            dateKey: JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(todayStart))),
            state: "sleep",
            restingHR: 95,
            lnRMSSD: 1.5,
            hrvWindowSeconds: 300,
            sleepHours: 8,
            sleepStartUnix: todayStart - 1800,
            sleepEndUnix: todayEnd - 1,
            strain: nil,
            steps: nil,
            sleepDurationReliable: true
        )
        let cleanAssessment = DailyAnalysis.recoveryAssessment(
            for: todaySession,
            in: priorBaselineDays,
            immediateDay: immediateDay,
            sleepNeedHours: 8
        )
        let aliasedAssessment = DailyAnalysis.recoveryAssessment(
            for: todaySession,
            in: priorBaselineDays + [staleOverlappingAlias],
            immediateDay: immediateDay,
            sleepNeedHours: 8
        )
        let recoveryScore = try XCTUnwrap(cleanAssessment.result.score)
        XCTAssertTrue(recoveryScore.isFinite && (0...100).contains(recoveryScore))
        XCTAssertEqual(aliasedAssessment.result.score, cleanAssessment.result.score,
                       "Overlapping pre-upgrade alias of current physical night must never enter prior baseline")

        // 4. Meanwhile, durable upgrade settlement MUST remain blocked (both missing today's row in canonical `days`
        //    and covered pre-upgrade `unreconciledHistoricalSession` in `summary`).
        let stillUnsettled = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: priorBaselineDays,
            samples: oldRows + todayRows,
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            canonicalPublicationCurrent: false
        )
        XCTAssertFalse(stillUnsettled.persistReconciledStamp)
        XCTAssertFalse(stillUnsettled.clearUpgradePending)

        // 5. Stale mismatched or pre-upgrade current-night session must NEVER pass validation.
        let mismatchedImmediate = DayMetrics(
            dateKey: immediateDay.dateKey,
            state: immediateDay.state,
            restingHR: immediateDay.restingHR,
            lnRMSSD: immediateDay.lnRMSSD,
            hrvWindowSeconds: immediateDay.hrvWindowSeconds,
            sleepHours: immediateDay.sleepHours,
            sleepStartUnix: todayStart - 1800,
            sleepEndUnix: immediateDay.sleepEndUnix,
            strain: immediateDay.strain,
            steps: immediateDay.steps,
            sleepDurationReliable: immediateDay.sleepDurationReliable,
            sleepPerformancePct: immediateDay.sleepPerformancePct
        )
        XCTAssertFalse(
            SleepUpgradeReconciliation.hasValidatedCurrentNightPublication(
                summary: summary,
                days: priorBaselineDays,
                immediateRecoveryDay: mismatchedImmediate,
                sleepAnalysis: nil,
                estimatedSleepPerformance: 88,
                currentRuntimeValidatedGeneration: 1,
                currentSleepGeneration: 1
            ),
            "Mismatched DayMetrics bounds must never expose current-night scores"
        )

        var staleCurrentSummary = CaptureSummary.empty
        staleCurrentSummary.sleepSessions = [unreconciledHistoricalSession]
        staleCurrentSummary.confirmedOnsetSessionID = unreconciledHistoricalSession.lifecycleID
        staleCurrentSummary.confirmedWakeSessionID = unreconciledHistoricalSession.lifecycleID
        XCTAssertFalse(
            SleepUpgradeReconciliation.hasValidatedCurrentNightPublication(
                summary: staleCurrentSummary,
                days: [makeMatchingDay(for: unreconciledHistoricalSession)],
                immediateRecoveryDay: nil,
                sleepAnalysis: nil,
                estimatedSleepPerformance: 88,
                currentRuntimeValidatedGeneration: 1,
                currentSleepGeneration: 1
            ),
            "Pre-upgrade algorithm version session must never expose unvalidated scores"
        )

        // 6. If a subsequent sleep mutation advances currentSleepGeneration to 2 before re-validation,
        //    current-night withholding re-arms so invalidated scores are not left exposed.
        let afterInvalidatingEdit = SleepUpgradeReconciliation.hasValidatedCurrentNightPublication(
            summary: summary,
            days: priorBaselineDays,
            immediateRecoveryDay: nil,
            sleepAnalysis: nil,
            estimatedSleepPerformance: nil,
            currentRuntimeValidatedGeneration: 1,
            currentSleepGeneration: 2
        )
        XCTAssertFalse(afterInvalidatingEdit)
        XCTAssertTrue(
            SleepUpgradeReconciliation.shouldWithholdCurrentNightScores(
                upgradePending: true,
                withholdArmedAtLaunch: true,
                hasValidatedCurrentNight: afterInvalidatingEdit
            )
        )
    }

    func testStaleCanonicalCalculationAfterNewerMorningAndRepeatedEndSleepAndCleanInstallLifecycle() {
        let start = nightStart
        let end = start + 6 * 3600
        let rows = makeRows(from: start, to: end)
        let session = SleepSession.make(samples: rows, period: SleepPeriod(
            startUnix: start, endUnix: end - 1, quietFraction: 1,
            meanHR: 54, wakeEvents: 0))

        // 1. Stale canonical calculation completing after a newer morning calculation (same tail or newer tail)
        //    is rejected by SleepPublicationGuard.fullResultDecision and boundedly capped without infinite retries.
        XCTAssertEqual(
            SleepPublicationGuard.fullResultDecision(
                sleepGenerationChanged: true,
                tailStale: false,
                retainedAdvanced: false,
                retryAttempts: 0
            ),
            .retryFromFreshSnapshot
        )
        XCTAssertEqual(
            SleepPublicationGuard.fullResultDecision(
                sleepGenerationChanged: true,
                tailStale: true,
                retainedAdvanced: false,
                retryAttempts: 0
            ),
            .deferToNextTrigger
        )
        XCTAssertEqual(
            SleepPublicationGuard.fullResultDecision(
                sleepGenerationChanged: true,
                tailStale: false,
                retainedAdvanced: true,
                retryAttempts: SleepPublicationGuard.maxFullRecalcRetries
            ),
            .deferToNextTrigger,
            "Full-history retries must terminate strictly at maxFullRecalcRetries without infinite loops"
        )

        // 2. Repeated End Sleep confirmation preserves original wake boundary and suppresses duplicate BLE pulls.
        let tapUnix = end + 120
        XCTAssertTrue(session.matchesManualWake(sessionID: session.lifecycleID, confirmedAtUnix: tapUnix))
        let now = Date(timeIntervalSince1970: Double(end + 300))
        XCTAssertTrue(
            HistorySyncPolicy.shouldRefreshForManualSleepEnd(
                now: now,
                latestRetainedUnix: end,
                lastAttempt: nil,
                alreadyAcknowledged: false
            )
        )
        XCTAssertFalse(
            HistorySyncPolicy.shouldRefreshForManualSleepEnd(
                now: now,
                latestRetainedUnix: end,
                lastAttempt: nil,
                alreadyAcknowledged: true
            ),
            "Repeated End Sleep taps must not trigger duplicate BLE history pulls"
        )

        // 3. Clean installation returns .upToDate without reconciliation loop; once stamped at install,
        //    recording Night 1 with coherent DayMetrics and relaunching stays .upToDate.
        let currentStamp = SleepUpgradeReconciliation.BuildStamp.current(infoRevisionOverride: "cleaninstall01")
        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: nil,
                currentStamp: currentStamp,
                savedSummary: nil,
                savedDays: [],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: nil
            ),
            .upToDate
        )
        let emptySettled = SleepUpgradeReconciliation.evaluateSettlement(
            summary: nil,
            days: [],
            samples: [],
            hasUnsavedArchiveRecords: false,
            hasIncompleteHistory: false,
            hasPendingLocalWork: false,
            canonicalPublicationCurrent: true
        )
        XCTAssertTrue(emptySettled.persistReconciledStamp)

        var night1Summary = CaptureSummary.empty
        night1Summary.sleepSessions = [session]
        night1Summary.confirmedOnsetSessionID = session.lifecycleID
        night1Summary.confirmedWakeSessionID = session.lifecycleID

        // Force-close mid-reconciliation (before DayMetrics row is written): relaunch resumes reconciliation.
        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: currentStamp,
                currentStamp: currentStamp,
                savedSummary: night1Summary,
                savedDays: [],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: 82
            ),
            .reconcileNeeded(reason: "mismatched_saved_sleep_day")
        )

        // After canonical DayMetrics persists, relaunch is .upToDate with zero unnecessary recalculation.
        XCTAssertEqual(
            SleepUpgradeReconciliation.evaluateLaunch(
                previousStamp: currentStamp,
                currentStamp: currentStamp,
                savedSummary: night1Summary,
                savedDays: [makeMatchingDay(for: session)],
                savedSleepAnalysis: nil,
                savedEstimatedPerformance: 82
            ),
            .upToDate
        )
    }
}

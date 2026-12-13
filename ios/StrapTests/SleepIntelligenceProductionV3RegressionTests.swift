import XCTest
@testable import Strap

/// Synthetic regression coverage for the V3 production reliability fixes:
/// confirmed-onset grid-jitter stability, missing-day upgrade hydration,
/// non-blocking reconciliation presentation, unstageable-night settlement and
/// multimodal 30-second grid alignment. Synthetic records only.
final class SleepIntelligenceProductionV3RegressionTests: XCTestCase {
    private let base = 1_764_280_800 // 2025-11-27 22:00:00 UTC

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func row(_ unix: Int, hr: Int = 60, accel: Double = 0.007, state: Int? = 1) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix),
                                     unix: UInt32(unix), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: [60_000 / hr], dynamicAccelG: accel,
            gravityXG: 0, gravityYG: 0, gravityZG: 1, stepCounter: nil, stepCadence: nil,
            activityClass: 0, skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: state.map { $0 << 4 }, sleepState: state, cardiacFlags: nil,
            hrQualityFlags: nil, spo2CandidateRaw: nil, spo2CandidatePct: nil,
            spo2CandidateKind: .absent, signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    private func confirmedSession(start: Int, end: Int) -> SleepSession {
        SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end,
            staging: SleepStaging(segments: [SleepStageSegment(startUnix: start, endUnix: end, stage: .light)],
                deepMinutes: 0, lightMinutes: Double(end - start) / 60, remMinutes: 0,
                wakeMinutes: 0, epochs: (end - start) / 30, hrCoverage: 1, reason: nil),
            heartRate: [], movementBouts: 0, isEdited: false, sourceEndUnix: end,
            bandSleepConfirmed: true, timezoneIdentifier: "UTC")
    }

    // MARK: - Confirmed onset stability

    func testConfirmedOnsetSurvivesSubThreeMinuteSettlingJitterAndWakeContractions() {
        let onset = base + 6_096           // non-multiple of 30, like 23:51:36
        let wake = onset + 6 * 3600 + 42
        let old = confirmedSession(start: onset, end: wake)
        XCTAssertTrue(old.isComplete)
        let rows = ((onset - 600)..<onset).map { row($0, state: 1) }
            + (onset..<wake).map { row($0, hr: 56, accel: 0.004, state: 2) }
        for startDelta in [-60, -30, -20, -18, -2, -1, 1, 2, 18, 30, 60] {
            for endDelta in [-60, -30, -18, -2, -1, 0, 1, 2, 18, 30, 60] {
                let period = SleepPeriod(startUnix: onset + startDelta, endUnix: wake - 1 + endDelta,
                                         quietFraction: 1, meanHR: 56, wakeEvents: 0)
                let protected = SleepSession.protectingObservedOnset(period, previous: [old], samples: rows)
                XCTAssertEqual(protected.startUnix, onset, "start \(startDelta) end \(endDelta)")
                XCTAssertEqual(protected.endUnix, period.endUnix, "Wake boundary follows observed evidence")
            }
        }
    }

    func testOnsetJitterProtectionRejectsIndependentSleepAndEditsAndLargeShifts() {
        let onset = base + 6_096
        let wake = onset + 6 * 3600
        let old = confirmedSession(start: onset, end: wake)
        let earlier = onset - 120
        let period = SleepPeriod(startUnix: earlier, endUnix: wake - 1, quietFraction: 1, meanHR: 56, wakeEvents: 0)
        // Independent firmware sleep before the saved onset is new evidence.
        let sleepRows = (earlier..<wake).map { row($0, hr: 56, accel: 0.004, state: 2) }
        XCTAssertEqual(SleepSession.protectingObservedOnset(period, previous: [old], samples: sleepRows).startUnix, earlier)
        // Explicitly edited nights are governed by SleepCorrectionStore, never this guard.
        var edited = old
        edited = SleepSession(version: edited.version, sourceStartUnix: edited.sourceStartUnix,
            startUnix: edited.startUnix, endUnix: edited.endUnix, staging: edited.staging,
            heartRate: [], movementBouts: 0, isEdited: true, sourceEndUnix: edited.endUnix,
            bandSleepConfirmed: true, timezoneIdentifier: "UTC")
        let stillRows = ((onset - 600)..<onset).map { row($0, state: 1) }
            + (onset..<wake).map { row($0, hr: 56, accel: 0.004, state: 2) }
        XCTAssertEqual(SleepSession.protectingObservedOnset(period, previous: [edited], samples: stillRows).startUnix, earlier)
        // Shifts beyond 180 s without a wake-dominated prefix are not jitter.
        let far = SleepPeriod(startUnix: onset - 600, endUnix: wake - 1, quietFraction: 1, meanHR: 56, wakeEvents: 0)
        XCTAssertEqual(SleepSession.protectingObservedOnset(far, previous: [old], samples: stillRows).startUnix, onset - 600)
    }

    // MARK: - Upgrade hydration and settlement

    func testUpgradeHydrationCoversMissingAndUnreliableDaysWithinFourteenDays() {
        let reference = base + 14 * 3600
        let calendar = utc
        let tenDaysAgo = calendar.date(byAdding: .day, value: -10, to: Date(timeIntervalSince1970: Double(reference)))!
        let key = JournalStore.dayKey(for: tenDaysAgo, calendar: calendar)
        let missing = DayMetrics(dateKey: key, state: "awake", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: nil, steps: nil, sleepDurationReliable: false)
        let window = SleepUpgradeReconciliation.hydrationWindowSeconds(
            upgradePending: true, summary: nil, days: [missing], referenceUnix: reference, calendar: calendar)
        XCTAssertGreaterThanOrEqual(window, 10 * 24 * 3600)
        XCTAssertLessThanOrEqual(window, SleepUpgradeReconciliation.maxUpgradeHydrationWindowSeconds)
        XCTAssertEqual(SleepUpgradeReconciliation.hydrationWindowSeconds(
            upgradePending: false, summary: nil, days: [missing], referenceUnix: reference, calendar: calendar),
            SleepUpgradeReconciliation.steadyHydrationWindowSeconds)
    }

    func testUnstageableFinalizedNightSettlesOnlyWithCompleteArchive() {
        let start = base
        let end = start + 6 * 3600
        let rows = (start - 600..<end + 600).map { row($0, state: 2) }
        let unstageable = SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: .unavailable, heartRate: [], movementBouts: 0,
            isEdited: false, sourceEndUnix: end, timezoneIdentifier: "UTC")
        XCTAssertFalse(unstageable.isComplete)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [unstageable]
        summary.confirmedOnsetSessionID = unstageable.lifecycleID
        summary.confirmedWakeSessionID = unstageable.lifecycleID
        XCTAssertFalse(summary.latestSleepPublicationPending)
        XCTAssertTrue(SleepUpgradeReconciliation.shouldPersistReconciledStamp(
            summary: summary, days: [], samples: rows,
            hasUnsavedArchiveRecords: false, hasIncompleteHistory: false))
        XCTAssertFalse(SleepUpgradeReconciliation.shouldPersistReconciledStamp(
            summary: summary, days: [], samples: rows,
            hasUnsavedArchiveRecords: false, hasIncompleteHistory: true),
            "Missing BLE history must never be marked reconciled")
        XCTAssertFalse(SleepUpgradeReconciliation.shouldPersistReconciledStamp(
            summary: summary, days: [], samples: Array(rows.prefix(1200)),
            hasUnsavedArchiveRecords: false, hasIncompleteHistory: false),
            "A retained window that does not cover the night is not reconciled")
    }

    func testPresentationClearsAfterLocalCanonicalPassEvenWhenDurableSettlementWaits() {
        XCTAssertTrue(SleepUpgradeReconciliation.shouldWithholdHistoricalScores(
            upgradePending: true, withholdArmedAtLaunch: true, canonicalReconciliationSettledLocally: false))
        XCTAssertFalse(SleepUpgradeReconciliation.shouldWithholdHistoricalScores(
            upgradePending: true, withholdArmedAtLaunch: true, canonicalReconciliationSettledLocally: true))
        XCTAssertTrue(SleepUpgradeReconciliation.shouldWithholdCurrentNightScores(
            upgradePending: true, withholdArmedAtLaunch: true, hasValidatedCurrentNight: false))
        XCTAssertFalse(SleepUpgradeReconciliation.shouldWithholdCurrentNightScores(
            upgradePending: true, withholdArmedAtLaunch: true, hasValidatedCurrentNight: false,
            canonicalReconciliationSettledLocally: true))
        XCTAssertFalse(SleepUpgradeReconciliation.shouldWithholdCurrentNightScores(
            upgradePending: true, withholdArmedAtLaunch: true, hasValidatedCurrentNight: true))
    }

    // MARK: - Multimodal shadow alignment

    func testMultimodalShadowUsesStagerGridAndV18QuiescenceWithoutV21() throws {
        let night = 1_769_648_400 // 01:00 UTC
        let start = night + 6
        let end = night + 126
        let samples = (night..<(night + 150)).map { unix in
            V18Sample(header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix - night + 1),
                                               unix: UInt32(unix), subsecQ15: 0),
                      heartRate: 55, rrIntervalsMS: [1090], dynamicAccelG: 0.004)
        }
        let provider = PhysiologicalFeatureProvider.build(deviceID: "BAND-V3", archiveRevision: 1,
            hydrationGeneration: 1, samples: samples, deepFrames: [])
        let session = SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: .unavailable, heartRate: [], movementBouts: 0,
            isEdited: false, timezoneIdentifier: "UTC")
        let report = try XCTUnwrap(SleepStager.evaluateMultimodalShadow(
            provider: provider, deviceID: "BAND-V3", session: session))
        XCTAssertEqual(report.epochs.map(\.startUnix), [start, night + 30, night + 60, night + 90, night + 120])
        XCTAssertEqual(report.epochs.last?.endUnixExclusive, end)
        XCTAssertEqual(report.epochsWithV21IMU, 0)
        XCTAssertEqual(report.quiescentEpochCount, 5, "Quiet V18 motion must count when V21/V22 are absent")
        XCTAssertNil(SleepStager.evaluateMultimodalShadow(provider: provider, deviceID: "OTHER", session: session))
    }

    func testV3CandidateIsShadowOnlyAndDefaultsStillEqualV1() {
        let names = SleepStager.V2Options.ablations.map(\.name)
        XCTAssertEqual(names.first, "v2_defaults_equal_v1")
        XCTAssertTrue(names.contains("candidate_v3"))
        XCTAssertTrue(names.contains("quiet_wake_corroborated"))
        XCTAssertFalse(SleepStager.V2Options().quietWakeCorroborated)
        XCTAssertNil(SleepStager.V2Options().multimodalEpochsByStart)
        let v3 = SleepStager.V2Options.candidateV3
        XCTAssertTrue(v3.quietWakeCorroborated && v3.midrankFlatnessRank && v3.strictRRContinuity)
        let start = base
        let end = start + 3 * 3600
        let rows = (start..<end).map { row($0, hr: 56 + ($0 / 900) % 5, accel: 0.004, state: 2) }
        let period = SleepPeriod(startUnix: start, endUnix: end - 1, quietFraction: 1, meanHR: 57, wakeEvents: 0)
        XCTAssertEqual(SleepStager.stage(samples: rows, period: period),
                       SleepStager.stage(samples: rows, period: period, decisionSink: nil, v2: SleepStager.V2Options()))
        let shadow = SleepStager.stage(samples: rows, period: period, decisionSink: nil, v2: v3)
        XCTAssertTrue(SleepStagerReplay.conservationHolds(shadow, period: period))
    }
}

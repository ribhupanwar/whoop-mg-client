import XCTest
@testable import Strap

/// P3 deterministic replay & state-machine regression suite for Sleep Intelligence V5.
/// Exercises real-world morning latency, End Sleep, manual save, bathroom
/// interruptions, incomplete RR/staging, timezone crossings, and lifecycle recovery
/// without modifying protected biomedical algorithms.
final class SleepIntelligenceV5RegressionTests: XCTestCase {
    private func sample(
        _ unix: Int,
        hr: Int = 58,
        rr: [Int] = [1000],
        accel: Double = 0.006,
        state: Int? = 2,
        wearing: Bool = true
    ) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18,
                flags: wearing ? 0x80 : 0x00,
                recordIndex: UInt32(max(0, unix)),
                unix: UInt32(max(0, unix)),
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
            sleepStateByte: state.map { $0 << 4 },
            sleepState: state,
            cardiacFlags: nil,
            hrQualityFlags: nil,
            spo2CandidateRaw: nil,
            spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil,
            psnrB: nil,
            psnrA: nil
        )
    }

    private func midnightUnix(year: Int = 2026, month: Int = 11, day: Int = 20, timeZoneID: String = "UTC") throws -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: timeZoneID))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 0, minute: 0)))
        return Int(date.timeIntervalSince1970)
    }

    // 1. Short bathroom awakenings (4 minutes)
    func testShortBathroomAwakeningMergesPreservingAwakeTime() throws {
        let midnight = try midnightUnix()
        let t0 = midnight - 30 * 60 // 23:30 UTC
        var rows: [V18Sample] = []
        // Pre-bed active wake (15m)
        rows += (0..<900).map { sample(t0 - 900 + $0, hr: 88, rr: [680], accel: 0.25, state: 0) }
        // Block 1 sleep (90m)
        rows += (0..<5400).map { sample(t0 + $0, hr: 56, rr: [1070], accel: 0.005, state: 2) }
        // 4-minute bathroom trip (moving + elevated HR, still worn)
        let tripStart = t0 + 5400
        rows += (0..<240).map { sample(tripStart + $0, hr: 86, rr: [700], accel: 0.22, state: 3) }
        // Resumed sleep (180m)
        let resumeStart = tripStart + 240
        rows += (0..<10800).map { sample(resumeStart + $0, hr: 55, rr: [1090], accel: 0.005, state: 2) }
        // Morning wake (50m)
        let wakeStart = resumeStart + 10800
        rows += (0..<3000).map { sample(wakeStart + $0, hr: 90, rr: [660], accel: 0.28, state: 0) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let periods = SleepDetect.detect(rows, calendar: cal)
        XCTAssertEqual(periods.count, 1, "Short 4-minute bathroom trip must remain one overnight session")
        let p = try XCTUnwrap(periods.first)
        XCTAssertGreaterThan(p.endUnix, tripStart + 240)
        XCTAssertLessThanOrEqual(abs(p.endUnix - (wakeStart - 1)), 2)
    }

    // 2. 12-minute interruptions
    func testTwelveMinuteInterruptionRejoinsSameNight() throws {
        let midnight = try midnightUnix()
        let t0 = midnight + 30 * 60 // 00:30 UTC
        var rows: [V18Sample] = []
        rows += (0..<900).map { sample(t0 - 900 + $0, hr: 88, rr: [680], accel: 0.25, state: 0) }
        rows += (0..<7200).map { sample(t0 + $0, hr: 56, rr: [1070], accel: 0.005, state: 2) }
        let tripStart = t0 + 7200
        // 12-minute interruption (moderate walking + HR elevation)
        rows += (0..<720).map { sample(tripStart + $0, hr: 82, rr: [730], accel: 0.12, state: 3) }
        let resumeStart = tripStart + 720
        rows += (0..<7200).map { sample(resumeStart + $0, hr: 55, rr: [1090], accel: 0.005, state: 2) }
        rows += (0..<3000).map { sample(resumeStart + 7200 + $0, hr: 90, rr: [660], accel: 0.25, state: 0) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let periods = SleepDetect.detect(rows, calendar: cal)
        XCTAssertEqual(periods.count, 1, "12-minute nocturnal interruption should merge into one canonical night")
        let p = try XCTUnwrap(periods.first)
        XCTAssertLessThanOrEqual(p.startUnix, t0 + 120)
        XCTAssertGreaterThanOrEqual(p.endUnix, resumeStart + 7190)
    }

    // 3. Awake in bed prefix before falling asleep
    func testAwakeInBedPrefixExcludedFromAsleepWindow() throws {
        let midnight = try midnightUnix()
        let base = midnight - 3600 // 23:00 UTC
        var rows: [V18Sample] = []
        // Active walking (10m)
        rows += (0..<600).map { sample(base + $0, hr: 90, rr: [660], accel: 0.30, state: 0) }
        // Lying quietly awake in bed scrolling phone (40m, stillness + waking HR 84)
        rows += (600..<3000).map { sample(base + $0, hr: 84, rr: [714], accel: 0.01, state: 1) }
        // Actual sleep onset + 2h sleep
        rows += (3000..<10200).map { sample(base + $0, hr: 57, rr: [1050], accel: 0.005, state: 2) }
        rows += (10200..<13200).map { sample(base + $0, hr: 90, rr: [660], accel: 0.28, state: 0) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let periods = SleepDetect.detect(rows, calendar: cal)
        XCTAssertEqual(periods.count, 1)
        let p = try XCTUnwrap(periods.first)
        XCTAssertGreaterThanOrEqual(p.startUnix, base + 2940, "Awake-in-bed high-HR prefix must not inflate sleep onset")
    }

    // 4. Manual Save during background processing stays responsive & authoritative
    func testManualSaveDuringActiveAnalysisPreservesDraftAndBounds() throws {
        let start = 1_795_200_000
        let period = SleepPeriod(startUnix: start, endUnix: start + 7 * 3600 - 1, quietFraction: 0.96, meanHR: 58, wakeEvents: 1)
        let rows = (0..<(7 * 3600)).map { sample(start + $0, hr: 58, rr: [1034], accel: 0.005, state: 2) }
        let original = SleepSession.make(samples: rows, period: period)

        // User opens editor before background analysis finishes; current snapshot stays matched.
        let snapshotWhileAnalyzing = SleepCorrectionStore.EditorSnapshot(period: period, displayed: [original.startUnix, original.endUnix])
        let proposed = [start + 900, start + 6 * 3600]
        XCTAssertTrue(snapshotWhileAnalyzing.canSave(proposed, current: snapshotWhileAnalyzing))

        let overrides = SleepCorrectionStore.saving(proposed, for: period, overrides: [:])
        let immediatelyEdited = original.applyingSavedBounds(overrides)
        XCTAssertTrue(immediatelyEdited.isEdited)
        XCTAssertEqual(immediatelyEdited.startUnix, proposed[0])
        XCTAssertEqual(immediatelyEdited.endUnix, proposed[1])
        XCTAssertNil(immediatelyEdited.asleepHours, "Previous stages must be cleared until edited window is restaged")

        let restaged = SleepSession.make(samples: rows, period: period, correctedTimes: proposed)
        XCTAssertTrue(restaged.isComplete)
        XCTAssertEqual(restaged.startUnix, proposed[0])
        XCTAssertEqual(restaged.endUnix, proposed[1])
    }

    // 5. Reconnect during sleep after premature End Sleep / suspended processing
    func testReconnectAndExtendedSleepRecoversFromStrandedProcessingState() {
        let start = 1_795_200_000
        let earlyEnd = start + 2 * 3600
        let resumedEnd = start + 7 * 3600
        let earlyID = "\(start)-\(earlyEnd)"
        let resumedID = "\(start)-\(resumedEnd)"

        var lifecycle = SleepLifecycleSnapshot()
        lifecycle.confirm(sessionID: earlyID, startUnix: start)
        lifecycle.observeProvisionalWake(sessionID: earlyID)
        lifecycle.end(sessionID: earlyID, at: earlyEnd)
        XCTAssertEqual(lifecycle.phase, .processing)

        // Strap reconnects and delivers new sleep extending past earlyEnd while wake is still open.
        lifecycle.reopenIfWakePending(sessionID: resumedID, startUnix: start, isOngoing: true)
        XCTAssertEqual(lifecycle.phase, .detected)
        XCTAssertEqual(lifecycle.sessionID, resumedID)
        XCTAssertNil(lifecycle.endedAtUnix)
        XCTAssertEqual(
            SleepReliabilityV5.observationStage(
                phase: lifecycle.phase,
                session: SleepSession.make(samples: [], period: SleepPeriod(startUnix: start, endUnix: resumedEnd - 1, quietFraction: 1, meanHR: 58, wakeEvents: 0)),
                wakePending: true,
                onsetPending: false,
                isAnalyzing: false
            ),
            .candidate
        )
    }

    // 6. Incomplete RR data & minor gaps allow morning HRV/RHR/respiration without fabricating full sleep score
    func testIncompleteRRAllowsMorningBiometricsWhileWithholdingIncompleteScore() {
        let start = 1_795_200_000
        let period = SleepPeriod(startUnix: start, endUnix: start + 7200 - 1, quietFraction: 0.95, meanHR: 58, wakeEvents: 0)
        // Missing 15 minutes in the middle -> hrCoverage < 99% -> !isComplete, >300s valid worn HR -> bounded vitals allowed!
        var rows: [V18Sample] = []
        rows += (0..<3000).map { sample(start + $0, hr: 58, rr: $0 % 5 == 0 ? [] : [1030], accel: 0.005, state: 2) }
        rows += (3900..<7200).map { sample(start + $0, hr: 58, rr: [1030], accel: 0.005, state: 2) }

        let session = SleepSession.make(samples: rows, period: period)
        XCTAssertFalse(session.isComplete)
        XCTAssertTrue(session.staging.stageable)
        XCTAssertGreaterThanOrEqual(session.staging.hrCoverage, 0.80)
        XCTAssertNil(session.asleepHours)
        XCTAssertNil(SleepReport.analyze(samples: rows, session: session, needHours: 8, nights: [], sleepBaseline: nil))

        // Sparse 300s wear out of a multi-hour night must NEVER masquerade as full-night recovery.
        XCTAssertFalse(
            SleepReliabilityV5.canPublishBoundedDayMetrics(
                session: session,
                sameDaySessionCount: 1,
                validNightWornSeconds: 300
            )
        )

        XCTAssertTrue(
            SleepReliabilityV5.canPublishBoundedDayMetrics(
                session: session,
                sameDaySessionCount: 1,
                validNightWornSeconds: 6300
            ),
            "Validated morning HRV/RHR/respiration should publish on bounded lane when >=80% covered & >=30m worn"
        )

        // Ensure DayMetrics without reliable sleep duration keeps reliableSleepHours == nil.
        let unverifiedDay = DayMetrics(
            dateKey: "2026-11-20", state: "sleep", restingHR: 58, lnRMSSD: log(42.0),
            hrvWindowSeconds: 300, sleepHours: 0, sleepStartUnix: period.startUnix,
            sleepEndUnix: period.endUnix, strain: nil, steps: nil, sleepDurationReliable: false
        )
        XCTAssertNil(unverifiedDay.reliableSleepHours)
    }

    // 7. Late-arriving historical records trigger re-detection rather than locking onto stale truncated prefix
    func testLateArrivingHistoryTriggersMorningReDetection() {
        let start = 1_795_200_000
        let truncatedEnd = start + 3 * 3600
        let truncatedPeriod = SleepPeriod(startUnix: start, endUnix: truncatedEnd - 1, quietFraction: 1, meanHR: 58, wakeEvents: 0)
        let prefixRows = (0..<(3 * 3600)).map { sample(start + $0, hr: 58, rr: [1030], accel: 0.005, state: 2) }
        let cachedCompletePrefix = SleepSession.make(samples: prefixRows, period: truncatedPeriod)
        XCTAssertTrue(cachedCompletePrefix.isComplete)

        // Late historical packet arrives inside the 75m morning resumption horizon
        let extendedRows = prefixRows + (0..<1800).map { sample(truncatedEnd + $0, hr: 57, rr: [1050], accel: 0.005, state: 2) }
        XCTAssertTrue(
            SleepReliabilityV5.shouldReDetectMorningSession(
                cached: cachedCompletePrefix,
                rows: extendedRows,
                nowUnix: truncatedEnd + 2000
            ),
            "Complete cached prefix must re-detect when late SQLite rows land inside resumption horizon"
        )
        XCTAssertFalse(
            SleepReliabilityV5.shouldReDetectMorningSession(
                cached: cachedCompletePrefix,
                rows: extendedRows,
                nowUnix: truncatedEnd + 2000,
                lastEvaluatedTailUnix: extendedRows.last?.unix
            ),
            "Unchanged SQLite tail must skip redundant re-detection on 5s urgent passes"
        )
        let afternoonRows = extendedRows + [sample(truncatedEnd + 4 * 3600, hr: 85, rr: [700], accel: 0.25, state: 0)]
        XCTAssertFalse(
            SleepReliabilityV5.shouldReDetectMorningSession(
                cached: cachedCompletePrefix,
                rows: afternoonRows,
                nowUnix: truncatedEnd + 4 * 3600
            ),
            "Daytime records hours past wake must not trigger repeated full sleep re-detection"
        )

        // Verified manual edit remains pinned even when later rows arrive.
        let editedRows = Array(prefixRows.dropLast(60))
        let editedFull = SleepSession.make(samples: editedRows, period: truncatedPeriod, correctedTimes: [start, truncatedEnd - 60])
        XCTAssertTrue(editedFull.isComplete)
        XCTAssertFalse(
            SleepReliabilityV5.shouldReDetectMorningSession(
                cached: editedFull,
                rows: extendedRows,
                nowUnix: truncatedEnd + 2000
            )
        )
    }

    // 8. End Sleep during active processing / mismatch gives explicit verdict instead of silent no-op
    func testManualEndValidationAndBeginManualEndFromIdleOrCompleted() {
        let start = 1_795_200_000
        let end = start + 6 * 3600
        let period = SleepPeriod(startUnix: start, endUnix: end - 1, quietFraction: 1, meanHR: 58, wakeEvents: 0)
        let session = SleepSession.make(samples: [], period: period)

        XCTAssertEqual(SleepReliabilityV5.validateManualEnd(expectedSessionID: nil, latestSession: nil), .noActiveSession)
        XCTAssertNotNil(SleepReliabilityV5.ManualEndVerdict.noActiveSession.userFeedback)

        XCTAssertEqual(SleepReliabilityV5.validateManualEnd(expectedSessionID: session.lifecycleID, latestSession: session), .accepted(sessionID: session.lifecycleID))
        XCTAssertEqual(SleepReliabilityV5.validateManualEnd(expectedSessionID: "\(start - 100000)-\(start - 80000)", latestSession: session), .sessionChanged(currentID: session.lifecycleID))

        var lifecycle = SleepLifecycleSnapshot()
        lifecycle.beginManualEnd(sessionID: session.lifecycleID, startUnix: start, at: end)
        XCTAssertEqual(lifecycle.phase, .processing)
        XCTAssertEqual(lifecycle.endedAtUnix, end)

        let edited = SleepSession.make(samples: [], period: period, correctedTimes: [start, end - 300])
        XCTAssertEqual(SleepReliabilityV5.validateManualEnd(expectedSessionID: edited.lifecycleID, latestSession: edited), .alreadyEdited)
    }

    // 9. OBSERVING -> CANDIDATE -> CONFIRMED -> PROCESSING -> FINALIZED & 5s morning cooldown
    func testFiveStageObservationStateMachineAndMorningPassCadence() {
        let start = 1_795_200_000
        let end = start + 7 * 3600
        let session = SleepSession.make(samples: [], period: SleepPeriod(startUnix: start, endUnix: end - 1, quietFraction: 1, meanHR: 58, wakeEvents: 0))

        XCTAssertEqual(
            SleepReliabilityV5.observationStage(phase: .idle, session: nil, wakePending: true, onsetPending: true, isAnalyzing: false),
            .observing
        )
        XCTAssertEqual(
            SleepReliabilityV5.observationStage(phase: .detected, session: session, wakePending: true, onsetPending: false, isAnalyzing: false),
            .candidate
        )
        XCTAssertEqual(
            SleepReliabilityV5.observationStage(phase: .provisionalWake, session: session, wakePending: false, onsetPending: false, isAnalyzing: false),
            .confirmed
        )
        XCTAssertEqual(
            SleepReliabilityV5.observationStage(phase: .processing, session: session, wakePending: false, onsetPending: false, isAnalyzing: true),
            .processing
        )
        XCTAssertEqual(
            SleepReliabilityV5.observationStage(phase: .completed, session: session, wakePending: false, onsetPending: false, isAnalyzing: false),
            .finalized
        )

        let t0 = Date(timeIntervalSince1970: 1_795_225_200)
        // Urgent durable_chunk bypasses 15s throttle after 5s when morning score/recovery still pending
        XCTAssertFalse(
            SleepReliabilityV5.shouldRunBoundedMorningPass(
                reason: "durable_chunk", force: false, now: t0.addingTimeInterval(3),
                lastPassAt: t0, cachedToday: false, publicationPending: true,
                hasSleepAnalysis: false, hasRecoveryNight: false
            )
        )
        XCTAssertTrue(
            SleepReliabilityV5.shouldRunBoundedMorningPass(
                reason: "durable_chunk", force: false, now: t0.addingTimeInterval(6),
                lastPassAt: t0, cachedToday: false, publicationPending: true,
                hasSleepAnalysis: false, hasRecoveryNight: false
            )
        )
        XCTAssertEqual(SleepReliabilityV5.prioritizedMorningReason(existing: "manual_end", incoming: "durable_chunk"), "manual_end")
    }

    // 10. Timezone changes and midnight boundaries preserve session grouping
    func testTimezoneChangeAndMidnightBoundaryCalendarResolution() throws {
        // Wake at 23:45 UTC == 05:15 next calendar day in Asia/Kolkata (+05:30)
        let utcMidnight = try midnightUnix(year: 2026, month: 11, day: 21, timeZoneID: "UTC")
        let start = utcMidnight - 7 * 3600
        let end = utcMidnight - 15 * 60 // 23:45 UTC == Nov 21 05:15 IST

        let istSession = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: start,
            startUnix: start,
            endUnix: end,
            staging: .unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            timezoneIdentifier: "Asia/Kolkata"
        )
        let cal = SleepReliabilityV5.wakeDayCalendar(for: istSession)
        XCTAssertEqual(cal.timeZone.identifier, "Asia/Kolkata")
        XCTAssertEqual(
            JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(istSession.endUnix - 1)), calendar: cal),
            "2026-11-21"
        )

        var summary = CaptureSummary.empty
        summary.sleepSessions = [istSession]
        XCTAssertEqual(summary.latestSleepSession?.lifecycleID, istSession.lifecycleID)
    }

    func testMorningSnapshotRejectsUnrelatedNewOrCorrectedSessions() {
        let start = 1_795_200_000
        func session(_ offset: Int, hours: Int = 6) -> SleepSession {
            let s = start + offset
            return SleepSession.make(samples: [], period: SleepPeriod(startUnix: s,
                endUnix: s + hours * 3600 - 1, quietFraction: 1, meanHR: 58, wakeEvents: 0))
        }
        let a = session(0), b = session(86400), c = session(172800)
        var captured = CaptureSummary.empty
        captured.sleepSessions = [a, b]
        var updated = captured
        XCTAssertTrue(SleepReliabilityV5.morningSnapshotMatches(captured: captured, current: updated))
        updated.sleepSessions = [session(0, hours: 7), b]
        XCTAssertFalse(SleepReliabilityV5.morningSnapshotMatches(captured: captured, current: updated))
        updated.sleepSessions = [a, b, c]
        XCTAssertFalse(SleepReliabilityV5.morningSnapshotMatches(captured: captured, current: updated))
        updated = captured
        updated.confirmedWakeSessionID = b.lifecycleID
        XCTAssertFalse(SleepReliabilityV5.morningSnapshotMatches(captured: captured, current: updated))
    }

    func testBoundedMorningPublicationUsesVerifiedWindowLimit() {
        let start = 1_795_200_000
        func session(_ hours: Int) -> SleepSession {
            SleepSession.make(samples: [], period: SleepPeriod(startUnix: start,
                endUnix: start + hours * 3600 - 1, quietFraction: 1, meanHR: 58, wakeEvents: 0))
        }
        XCTAssertTrue(SleepReliabilityV5.canPublishMorningWindow(session(13)))
        XCTAssertTrue(SleepReliabilityV5.canPublishMorningWindow(session(24)))
        XCTAssertFalse(SleepReliabilityV5.canPublishMorningWindow(session(25)))
    }


    func testRestagingPreservesKnownZoneAndLegacyUnknown() throws {
        let start = try midnightUnix(year: 2026, month: 11, day: 20, timeZoneID: "Asia/Kolkata") - 30 * 60
        let period = SleepPeriod(startUnix: start, endUnix: start + 7 * 3600 - 1,
            quietFraction: 1, meanHR: 58, wakeEvents: 0)
        let old = SleepSession.make(samples: [], period: period, timezoneIdentifier: "Asia/Kolkata")
        var travel = Calendar(identifier: .gregorian)
        travel.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let refreshed = try XCTUnwrap(SleepSession.makeAll(samples: [], periods: [period],
            overrides: [:], previous: [old], calendar: travel).first)
        XCTAssertEqual(refreshed.timezoneIdentifier, old.timezoneIdentifier)
        XCTAssertEqual(refreshed.classification, .overnight)
        var legacy = old
        legacy.timezoneIdentifier = nil
        let unknown = try XCTUnwrap(SleepSession.makeAll(samples: [], periods: [period],
            overrides: [:], previous: [legacy], calendar: travel).first)
        XCTAssertNil(unknown.timezoneIdentifier)
    }

}

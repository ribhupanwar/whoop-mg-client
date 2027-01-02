import XCTest
@testable import Strap

final class SleepSessionTests: XCTestCase {

    /// Two actual legacy nights exchange overnight/nap qualification when
    /// the fallback zone changes. Workers must use the captured context for
    /// selected night, pending masks, held authority and prior nap credit.
    func testCapturedCalendarKeepsCanonicalAndMorningSleepContextCoherent() throws {
        func calendar(_ id: String) throws -> Calendar {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = try XCTUnwrap(TimeZone(identifier: id))
            return cal
        }
        let india = try calendar("Asia/Kolkata")
        let california = try calendar("America/Los_Angeles")
        let utc = try calendar("UTC")
        let start = 1_798_329_600 // Dec 27, 00:00 UTC
        func night(_ from: Int, _ hours: Int, zone: String? = nil, complete: Bool = true) -> SleepSession {
            let end = from + hours * 3600
            let staged: SleepStaging = complete
                ? SleepStaging(segments: [SleepStageSegment(startUnix: from, endUnix: end, stage: .light)],
                    deepMinutes: 0, lightMinutes: Double(hours * 60), remMinutes: 0, wakeMinutes: 0,
                    epochs: hours * 120, hrCoverage: 1, reason: nil)
                : .unavailable
            return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: from,
                startUnix: from, endUnix: end, staging: staged, heartRate: [], movementBouts: 0,
                isEdited: false, sourceEndUnix: end, bandSleepConfirmed: true, timezoneIdentifier: zone)
        }
        func day(_ session: SleepSession) -> DayMetrics {
            DayMetrics(dateKey: JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(session.endUnix - 1)),
                    calendar: utc), state: "sleep", restingHR: 55, lnRMSSD: 4, hrvWindowSeconds: 300,
                sleepHours: session.asleepHours ?? 0, sleepStartUnix: session.startUnix,
                sleepEndUnix: session.endUnix - 1, strain: nil, steps: nil, sleepDurationReliable: true)
        }
        let a = night(start + 4 * 3600, 4)
        let b = night(start + 16 * 3600, 6)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [a, b]
        summary.confirmedWakeSessionID = b.lifecycleID
        summary.confirmedOnsetSessionID = b.lifecycleID
        XCTAssertEqual(summary.latestSleepSession(calendar: india), b)
        XCTAssertEqual(summary.latestSleepSession(calendar: california), a)
        XCTAssertFalse(summary.latestSleepPublicationPending(calendar: india))
        XCTAssertTrue(summary.latestSleepPublicationPending(calendar: california))
        XCTAssertTrue(summary.unscoredSleepSessionIDs(calendar: india).isEmpty)
        XCTAssertEqual(summary.unscoredSleepSessionIDs(calendar: california), [a.lifecycleID])
        // Forecasting the competing context does not mutate a selected
        // worker's primary or pending state. All operations below use India.
        XCTAssertEqual(summary.latestSleepSession(calendar: india), b)
        summary.refreshLatestSleepBoundaryEvidence(samples: [], calendar: india)
        XCTAssertEqual(summary.confirmedOnsetSessionID, b.lifecycleID)
        // Empty input is not final-wake evidence in either calendar.
        XCTAssertNil(summary.confirmedWakeSessionID)
        summary.retainPendingSleepHistory(from: [a.lifecycleID, b.lifecycleID], samples: [], calendar: india)
        XCTAssertEqual(summary.retainedPendingSleepIDs, [a.lifecycleID])

        let authority = night(start, 4, zone: "UTC")
        let held = night(start, 4, zone: "UTC", complete: false)
        let legacy = night(start + 5 * 3600, 6)
        var original = CaptureSummary.empty
        original.sleepSessions = [authority, legacy]
        original.confirmedWakeSessionID = authority.lifecycleID
        original.confirmedOnsetSessionID = authority.lifecycleID
        var fresh = original
        fresh.sleepSessions = [held, legacy]
        fresh.reconcileHeldWakeEvaluations(previous: original, sourceToken: "synthetic",
            authority: authority, held: held, requiresPending: true, freshlyEvaluated: [held],
            priorDays: [day(authority)], samples: [], calendar: india)
        XCTAssertEqual(fresh.latestSleepSession(calendar: india), held)
        XCTAssertEqual(fresh.latestSleepSession(calendar: california), legacy)
        XCTAssertTrue(fresh.latestSleepPublicationPending(calendar: india))
        XCTAssertEqual(fresh.unscoredSleepSessionIDs(calendar: india), [held.lifecycleID])
        XCTAssertEqual(fresh.heldWakeAuthoritySubject(sourceToken: "synthetic", calendar: india)?.validated, authority)
        XCTAssertNil(fresh.heldWakeAuthoritySubject(sourceToken: "synthetic", calendar: california))
        XCTAssertEqual(fresh.latestValidatedHeldWakeEvaluation(sourceToken: "synthetic", calendar: india)?.lastValidatedDay, day(authority))
        let heldKey = day(authority).dateKey
        XCTAssertTrue(fresh.provisionalHeldWakeDayKeys(calendar: utc, classificationCalendar: india).contains(heldKey))
        XCTAssertFalse(fresh.provisionalHeldWakeDayKeys(calendar: utc, classificationCalendar: california).contains(heldKey))
        XCTAssertEqual(fresh.provisionalHeldWakeBoundSessions(calendar: india), [held, authority])

        let target = night(start + 24 * 3600, 7, zone: "UTC")
        let nap = night(start + 4 * 3600, 2)
        let priorDays = (1...3).map { day(night(start - $0 * 86_400, 7, zone: "UTC")) }
        let firstNeed = SleepCoach.scoredNightNeed(baseNeedHours: 8, days: priorDays, sessions: [target, nap],
            imported: [:], corrections: [:], session: target, calendar: utc, classificationCalendar: india)
        let otherNeed = SleepCoach.scoredNightNeed(baseNeedHours: 8, days: priorDays, sessions: [target, nap],
            imported: [:], corrections: [:], session: target, calendar: utc, classificationCalendar: california)
        XCTAssertEqual(firstNeed.appliedDebtHours, 1)
        XCTAssertEqual(otherNeed.appliedDebtHours, 2)
        XCTAssertEqual(SleepCoach.scoredNightNeed(baseNeedHours: 8, days: priorDays, sessions: [target, nap],
            imported: [:], corrections: [:], session: target, calendar: utc, classificationCalendar: india), firstNeed)
        let recordedNap = night(start + 9 * 3600, 2, zone: "UTC")
        XCTAssertEqual(recordedNap.classification(in: india), recordedNap.classification(in: california))

        let old = night(start + 11 * 3600, 3)
        let candidate = night(start + 16 * 3600, 2)
        XCTAssertTrue(SleepUpgradeReconciliation.shouldReplaceCachedSessionDuringUpgrade(old: old, savedEdit: nil,
            fresh: [candidate], coverageStart: old.startUnix, coverageEnd: candidate.endUnix, classificationCalendar: india))
        XCTAssertFalse(SleepUpgradeReconciliation.shouldReplaceCachedSessionDuringUpgrade(old: old, savedEdit: nil,
            fresh: [candidate], coverageStart: old.startUnix, coverageEnd: candidate.endUnix, classificationCalendar: california))
    }

    func testNearCompleteSleepShowsClassifiedDurationAndEstimatedScore() {
        // Synthetic aggregate fixture: 7:08:52 window, 72 unknown seconds.
        let start = 1_800_000_000
        let staging = SleepStaging(segments: [
            SleepStageSegment(startUnix: start, endUnix: start + 12576, stage: .light),
            SleepStageSegment(startUnix: start + 12576, endUnix: start + 18431, stage: .deep),
            SleepStageSegment(startUnix: start + 18431, endUnix: start + 23320, stage: .rem),
            SleepStageSegment(startUnix: start + 23320, endUnix: start + 25660, stage: .wake)
        ], deepMinutes: 5855.0 / 60, lightMinutes: 12576.0 / 60,
           remMinutes: 4889.0 / 60, wakeMinutes: 2340.0 / 60,
           epochs: 857, hrCoverage: 0.997, reason: nil)
        let session = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: start + 25732,
            staging: staging, heartRate: [], movementBouts: 0, isEdited: false)
        XCTAssertEqual(session.displayAsleepDuration, "~6:29")
        XCTAssertNil(session.asleepHours)
        XCTAssertNil(session.efficiencyPct)
        XCTAssertNil(SleepReport.analyze(samples: [], session: session,
            needHours: 8, nights: [], sleepBaseline: nil))
        let estimate = SleepReport.analyze(samples: [], session: session,
            needHours: 8, nights: [], sleepBaseline: nil, allowNearCompleteEstimate: true)
        XCTAssertEqual(estimate?.hours, session.classifiedAsleepHours)
        XCTAssertNotNil(estimate?.performancePct)
        XCTAssertNil(estimate?.experimentalPerformancePct)
        let complete = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: start + 25660,
            staging: staging, heartRate: [], movementBouts: 0, isEdited: false)
        XCTAssertEqual(complete.displayAsleepDuration, "6:29")
        let incomplete = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: start + 26000,
            staging: staging, heartRate: [], movementBouts: 0, isEdited: false)
        XCTAssertNil(incomplete.displayAsleepDuration)
        XCTAssertNil(SleepReport.analyze(samples: [], session: incomplete,
            needHours: 8, nights: [], sleepBaseline: nil, allowNearCompleteEstimate: true))
        XCTAssertNil(session.resettingCorrection().displayAsleepDuration)
    }

    func testNovember22DetectedWindowEndsBeforeAwakeArchiveFrontier() {
        let start = 1_795_288_513
        let end = 1_795_309_557
        func session(edited: Bool) -> SleepSession {
            SleepSession(version: 6, sourceStartUnix: start, startUnix: start, endUnix: end,
                         staging: .unavailable, heartRate: [], movementBouts: 0, isEdited: edited)
        }
        let lastAwake = 1_795_310_187
        XCTAssertFalse(session(edited: false).canEndNow(lastObservedUnix: lastAwake, nowUnix: lastAwake + 1))
        XCTAssertTrue(session(edited: false).canEndNow(lastObservedUnix: end - 1, nowUnix: end + 60))
        XCTAssertFalse(session(edited: false).canEndNow(lastObservedUnix: end - 1, nowUnix: end + 901))
        XCTAssertFalse(session(edited: true).canEndNow(lastObservedUnix: end - 1, nowUnix: end + 60))
        XCTAssertFalse(session(edited: false).canEndNow(lastObservedUnix: nil, nowUnix: end + 60))
    }

    func testCorruptedExtremeCorrectionKeysCannotCrashAliasResolution() {
        let night = period(3600)
        let edit = [start + 120, start + 3300]
        let overrides = [String(Int.min): edit, String(Int.max): edit]
        XCTAssertNil(SleepCorrectionStore.times(for: night, overrides: overrides))
        let saved = SleepCorrectionStore.saving(edit, for: night, overrides: overrides)
        XCTAssertEqual(saved[String(night.startUnix)], edit)
        XCTAssertEqual(saved[String(Int.min)], edit, "Do not destroy unrelated historical overrides")
        XCTAssertEqual(saved[String(Int.max)], edit)
    }

    func testMakeAllIgnoresExtremeLegacyKeysWithoutCrashing() {
        let night = period(3600)
        let edit = [start + 120, start + 3300]
        let overrides = [String(Int.min): edit, String(Int.max): edit]
        let result = SleepSession.makeAll(samples: [], periods: [night], overrides: overrides)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].startUnix, night.startUnix)
        XCTAssertEqual(result[0].endUnix, night.endUnix + 1)
        XCTAssertFalse(result[0].isEdited)
    }

    func testSavedBoundsSurviveColdReloadWithoutStaleStagesOrScores() throws {
        let rows = (0..<3600).map { sample(start + $0) }
        let old = SleepSession.make(samples: rows, period: period(3600))
        let times = [start + 300, start + 3300]
        let overrides = [String(start): times]
        let immediate = old.applyingSavedBounds(overrides)
        XCTAssertEqual(immediate.startUnix, times[0])
        XCTAssertEqual(immediate.endUnix, times[1])
        XCTAssertTrue(immediate.isEdited)
        XCTAssertNil(immediate.asleepHours, "Old stages do not describe newly edited bounds")
        let reopened = try JSONDecoder().decode(SleepSession.self, from: JSONEncoder().encode(immediate))
        XCTAssertEqual(reopened.applyingSavedBounds(overrides), immediate)
        let fresh = SleepSession.makeAll(samples: rows, periods: [period(3600)], overrides: overrides)
        let retained = SleepSession.retainingUncovered(previous: [reopened], fresh: fresh,
            coverageStart: start, coverageEnd: start + 3599, samples: rows, overrides: overrides)
        let corrected = try XCTUnwrap(retained.first)
        XCTAssertEqual(corrected.startUnix, times[0])
        XCTAssertEqual(corrected.endUnix, times[1])
        let report = try XCTUnwrap(SleepReport.analyze(samples: rows, session: corrected, needHours: 8,
                                                      nights: [], sleepBaseline: nil))
        XCTAssertEqual(report.hours, try XCTUnwrap(corrected.asleepHours), accuracy: 1e-9)
        XCTAssertLessThan(report.hours, try XCTUnwrap(old.asleepHours))
        XCTAssertEqual(report.hoursVsNeededPct, report.hours / 8 * 100, accuracy: 1e-9)
        let baseline = Baseline.fromDaily(lnRMSSD: Array(repeating: log(28.0), count: 7), rhr: Array(repeating: 60, count: 7))
        let recovery = Recovery.score(lnRMSSD: log(28), rhr: 60, sleepHours: corrected.asleepHours,
                                      sleepNeedHours: 8, baseline: baseline)
        XCTAssertEqual(try XCTUnwrap(recovery.sleepComponent), Stats.rounded(report.hoursVsNeededPct, 1))
    }


    func testOfflineWakeEditPersistsButCannotReuseOldRecoveryOrSleepScore() throws {
        let rows = (0..<3600).map { sample(start + $0) }
        let old = SleepSession.make(samples: rows, period: period(3600))
        XCTAssertTrue(old.isComplete)
        let editedBounds = [start + 300, start + 3300]
        let overrides = [String(start): editedBounds]
        let offline = SleepSession.retainingUncovered(
            previous: [old], fresh: [], coverageStart: nil, coverageEnd: nil,
            samples: [], overrides: overrides
        )
        let corrected = try XCTUnwrap(offline.first)
        XCTAssertEqual(offline.count, 1)
        XCTAssertEqual(corrected.startUnix, editedBounds[0])
        XCTAssertEqual(corrected.endUnix, editedBounds[1])
        XCTAssertTrue(corrected.isEdited)
        XCTAssertNil(corrected.asleepHours,
                     "No recovered sensor coverage means no defensible sleep duration")
        XCTAssertNil(SleepReport.analyze(samples: [], session: corrected,
                                         needHours: 8, nights: [], sleepBaseline: nil))
        let reopened = try JSONDecoder().decode([SleepSession].self,
                                                 from: JSONEncoder().encode(offline))
        XCTAssertEqual(reopened, offline)
        XCTAssertEqual(SleepSession.retainingUncovered(
            previous: reopened, fresh: [], coverageStart: nil, coverageEnd: nil,
            samples: [], overrides: overrides
        ), reopened, "Repeated offline replay must not move saved wake time")
    }

    func testAuthoritativeNightMergeClearsObsoleteBiometricsButKeepsRecordedSteps() {
        let old = DayMetrics(dateKey: "2026-11-17", state: "sleep", restingHR: 63, lnRMSSD: log(28),
            hrvWindowSeconds: 600, sleepHours: 7, sleepStartUnix: start, sleepEndUnix: start + 8 * 3600,
            strain: 4, steps: 9000, sleepDurationReliable: true)
        let edited = DayMetrics(dateKey: old.dateKey, state: "sleep", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: start + 300, sleepEndUnix: start + 3600,
            strain: nil, steps: nil, sleepDurationReliable: false)
        let merged = DailyAnalysis.mergeDay(previous: old, fresh: edited, replacesSleep: true)
        XCTAssertNil(merged.restingHR)
        XCTAssertNil(merged.lnRMSSD)
        XCTAssertEqual(merged.hrvWindowSeconds, 0)
        XCTAssertEqual(merged.sleepStartUnix, edited.sleepStartUnix)
        XCTAssertEqual(merged.steps, 9000)
        let partial = DailyAnalysis.mergeDay(previous: old, fresh: edited, replacesSleep: false)
        XCTAssertEqual(partial.restingHR, 63)
        XCTAssertEqual(partial.lnRMSSD, old.lnRMSSD)
        XCTAssertEqual(partial.sleepStartUnix, old.sleepStartUnix)
    }

    func testRecoveryUsesOnlyDailyMetricsForTheCanonicalWindow() {
        let session = SleepSession.make(samples: [], period: period(8 * 3600))
        let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(session.endUnix - 1)))
        let stale = DayMetrics(dateKey: key, state: "sleep", restingHR: 64, lnRMSSD: log(27),
            hrvWindowSeconds: 300, sleepHours: 1, sleepStartUnix: session.startUnix,
            sleepEndUnix: session.startUnix + 3599, strain: nil, steps: nil, sleepDurationReliable: true)
        let canonical = DayMetrics(dateKey: key, state: "sleep", restingHR: 61, lnRMSSD: log(45),
            hrvWindowSeconds: 300, sleepHours: 7, sleepStartUnix: session.startUnix,
            sleepEndUnix: session.endUnix - 1, strain: nil, steps: nil, sleepDurationReliable: true)
        XCTAssertNil(DailyAnalysis.recoveryDay(for: session, in: [stale]))
        XCTAssertEqual(DailyAnalysis.recoveryDay(for: session, in: [canonical, stale]), canonical)
    }

    func testHomeAndDailyBiometricsSelectTheSamePrimaryNight() throws {
        let midnight = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        let main = SleepPeriod(startUnix: midnight - 2 * 3600, endUnix: midnight + 4 * 3600 - 1,
                               quietFraction: 0.98, meanHR: 60, wakeEvents: 0)
        let tail = SleepPeriod(startUnix: midnight + 5 * 3600, endUnix: midnight + 6 * 3600 - 1,
                               quietFraction: 0.98, meanHR: 60, wakeEvents: 0)
        let sessions = SleepSession.makeAll(samples: [], periods: [main, tail], overrides: [:])
        var summary = CaptureSummary.empty
        summary.sleepSessions = sessions
        XCTAssertEqual(try XCTUnwrap(summary.latestSleepSession).startUnix, main.startUnix)
        XCTAssertEqual(summary.latestSleepSession, DailyAnalysis.primaryNight(sessions))
    }

    private let start = 1_800_000_000

    private func sample(_ unix: Int, hr: Int = 55, accel: Double = 0.01, stepCounter: Int? = nil) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: [], dynamicAccelG: accel,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: stepCounter, stepCadence: nil, activityClass: 0,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: nil, cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
        )
    }
    private func confirmedSleepSample(_ unix: Int) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
            heartRate: 62, rrIntervalsMS: [], dynamicAccelG: 0.01,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: nil, stepCadence: nil, activityClass: 0,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 2, cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
        )
    }

    func testDelayedHistoryExtendsUnownedEditedBoundaryButPreservesExplicitCorrection() {
        let oldEnd = start + 6 * 3600
        let newEnd = oldEnd + 28 * 60
        let old = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: oldEnd,
            staging: .unavailable, heartRate: [], movementBouts: 0,
            isEdited: true, sourceEndUnix: oldEnd, bandSleepConfirmed: true)
        let fresh = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: newEnd,
            staging: .unavailable, heartRate: [], movementBouts: 0,
            isEdited: false, sourceEndUnix: newEnd, bandSleepConfirmed: true)
        let late = (oldEnd..<newEnd).map { confirmedSleepSample($0) }
        let repaired = SleepSession.retainingUncovered(previous: [old], fresh: [fresh],
            coverageStart: start, coverageEnd: newEnd - 1, samples: late)
        XCTAssertEqual(repaired.map(\.endUnix), [newEnd])
        let protected = SleepSession.retainingUncovered(previous: [old], fresh: [fresh],
            coverageStart: start, coverageEnd: newEnd - 1, samples: late,
            overrides: [String(start): [start, oldEnd]])
        XCTAssertEqual(protected.map(\.endUnix), [oldEnd])
        let insufficient = SleepSession.retainingUncovered(previous: [old], fresh: [fresh],
            coverageStart: start, coverageEnd: newEnd - 1, samples: Array(late.prefix(299)))
        XCTAssertEqual(insufficient.map(\.endUnix), [oldEnd])
    }

    func testOrphanedEditedSnapshotCanReconcileWhenAutomaticOnsetMovesLater() throws {
        let oldEnd = start + 68 * 60
        let newStart = oldEnd - 10 * 60
        let newEnd = newStart + 4 * 3600
        let stale = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: oldEnd,
            staging: .unavailable, heartRate: [], movementBouts: 0,
            isEdited: true, sourceEndUnix: oldEnd, bandSleepConfirmed: false)
        let restored = try JSONDecoder().decode(SleepSession.self, from: JSONEncoder().encode(stale))
        let rows = (start..<newEnd).map { confirmedSleepSample($0) }
        let period = SleepPeriod(startUnix: newStart, endUnix: newEnd - 1,
                                 quietFraction: 1, meanHR: 55, wakeEvents: 0)
        let fresh = SleepSession.make(samples: rows, period: period)
        let repaired = SleepSession.retainingUncovered(previous: [restored], fresh: [fresh],
            coverageStart: rows.first?.unix, coverageEnd: rows.last?.unix, samples: rows)
        XCTAssertEqual(repaired, [fresh])
        let duplicate = SleepSession.retainingUncovered(previous: repaired, fresh: [fresh],
            coverageStart: rows.first?.unix, coverageEnd: rows.last?.unix, samples: rows)
        XCTAssertEqual(duplicate, repaired)
        let protected = SleepSession.retainingUncovered(previous: [restored], fresh: [fresh],
            coverageStart: rows.first?.unix, coverageEnd: rows.last?.unix, samples: rows,
            overrides: [String(start): [start, oldEnd]])
        XCTAssertEqual(protected.map(\.endUnix), [oldEnd])
        XCTAssertEqual(protected.map(\.isEdited), [true])
    }

    func testUnchangedAutomaticWindowDoesNotCreateManualWakeLock() {
        let provisional = period(68 * 60)
        let bounds = [provisional.startUnix, provisional.endUnix + 1]
        XCTAssertTrue(SleepCorrectionStore.saving(bounds, for: provisional, overrides: [:]).isEmpty)
        let manual = [bounds[0], bounds[1] - 60]
        let explicit = SleepCorrectionStore.saving(manual, for: provisional, overrides: [:])
        XCTAssertEqual(explicit[String(provisional.startUnix)], manual)
        XCTAssertEqual(SleepCorrectionStore.saving(manual, for: provisional, overrides: explicit), explicit)
        let changed = [bounds[0], bounds[1] + 60]
        XCTAssertEqual(SleepCorrectionStore.saving(changed, for: provisional, overrides: [:])[String(bounds[0])], changed)
    }

    func testOpenEditorCannotSaveStaleWakeAfterArchiveReconciliation() {
        let partial = period(68 * 60)
        let full = period(8 * 3600)
        let initial = SleepCorrectionStore.EditorSnapshot(period: partial,
            displayed: [partial.startUnix, partial.endUnix + 1])
        let refreshed = SleepCorrectionStore.EditorSnapshot(period: full,
            displayed: [full.startUnix, full.endUnix + 1])
        XCTAssertFalse(initial.canSave(initial.displayed, current: refreshed))
        XCTAssertFalse(initial.canSave([full.startUnix, full.endUnix], current: refreshed))
        XCTAssertFalse(refreshed.canSave(refreshed.displayed, current: refreshed))
        XCTAssertTrue(refreshed.canSave([full.startUnix, full.endUnix], current: refreshed))
    }

    func testResetSavedWakeCorrectionAllowsAutomaticExtension() {
        let oldEnd = start + 68 * 60
        let newEnd = oldEnd + 3 * 3600
        let old = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: oldEnd,
            staging: .unavailable, heartRate: [], movementBouts: 0,
            isEdited: true, sourceEndUnix: oldEnd, bandSleepConfirmed: true)
        let fresh = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: newEnd,
            staging: .unavailable, heartRate: [], movementBouts: 0,
            isEdited: false, sourceEndUnix: newEnd, bandSleepConfirmed: true)
        let otherStart = start - 86400
        let overrides = [String(start): [start, oldEnd],
                         String(start + 60): [start + 60, oldEnd],
                         String(otherStart): [otherStart, otherStart + 3600]]
        let cleared = SleepCorrectionStore.removing(for: old.sourcePeriod, overrides: overrides)
        XCTAssertEqual(cleared, [String(otherStart): [otherStart, otherStart + 3600]])
        let reset = old.resettingCorrection()
        XCTAssertFalse(reset.isEdited)
        XCTAssertFalse(reset.isComplete)
        XCTAssertEqual(reset.startUnix, start)
        XCTAssertEqual(reset.endUnix, oldEnd)
        let late = (oldEnd..<newEnd).map { confirmedSleepSample($0) }
        let repaired = SleepSession.retainingUncovered(previous: [reset], fresh: [fresh],
            coverageStart: start, coverageEnd: newEnd - 1, samples: late, overrides: cleared)
        XCTAssertEqual(repaired.map(\.endUnix), [newEnd])
        XCTAssertFalse(repaired.first?.isEdited ?? true)
    }

    private func period(_ seconds: Int, quiet: Double = 0.2) -> SleepPeriod {
        SleepPeriod(startUnix: start, endUnix: start + seconds - 1, quietFraction: quiet, meanHR: 55, wakeEvents: 1436)
    }
    private func knownNight() -> SleepSession {
        let wakeEnd = start + 27 * 60
        let end = start + 492 * 60
        let staging = SleepStaging(
            segments: [
                SleepStageSegment(startUnix: start, endUnix: wakeEnd, stage: .wake),
                SleepStageSegment(startUnix: wakeEnd, endUnix: end, stage: .light)
            ],
            deepMinutes: 0, lightMinutes: 465, remMinutes: 0, wakeMinutes: 27,
            epochs: 984, hrCoverage: 1, reason: nil
        )
        return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
                            startUnix: start, endUnix: end, staging: staging,
                            heartRate: [], movementBouts: 29, isEdited: true, sourceEndUnix: end)
    }
    func testAlgorithmUpgradeRetainsOlderNightAndManualBoundsWithPartialCoverage() {
        let current = knownNight()
        for edited in [false, true] {
            let legacy = SleepSession(version: 1, sourceStartUnix: current.sourceStartUnix,
                startUnix: current.startUnix, endUnix: current.endUnix, staging: current.staging,
                heartRate: current.heartRate, movementBouts: current.movementBouts,
                isEdited: edited, sourceEndUnix: current.sourceEndUnix)
            let kept = SleepSession.retainingUncovered(previous: [legacy], fresh: [],
                coverageStart: legacy.startUnix + 3600, coverageEnd: legacy.endUnix - 1)
            XCTAssertEqual(kept, [legacy], "A recipe upgrade must not delete a retained night")
        }
    }

    func testAlgorithmUpgradeRecalculatesOlderEditedNightOnlyWithCompleteCoverage() {
        let rows = (0..<600).map { sample(start + $0) }
        let current = SleepSession.make(samples: rows, period: period(600),
                                       correctedTimes: [start, start + 600])
        let legacy = SleepSession(version: 1, sourceStartUnix: current.sourceStartUnix,
            startUnix: current.startUnix, endUnix: current.endUnix, staging: current.staging,
            heartRate: current.heartRate, movementBouts: current.movementBouts,
            isEdited: true, sourceEndUnix: current.sourceEndUnix)
        let refreshed = SleepSession.retainingUncovered(previous: [legacy], fresh: [],
            coverageStart: start, coverageEnd: start + 599, samples: rows)
        XCTAssertEqual(refreshed.count, 1)
        XCTAssertEqual(refreshed.first?.version, SleepSession.algorithmVersion)
        XCTAssertEqual(refreshed.first?.startUnix, legacy.startUnix)
        XCTAssertEqual(refreshed.first?.endUnix, legacy.endUnix)
        XCTAssertEqual(refreshed.first?.isEdited, true)
        XCTAssertTrue(refreshed.first?.isComplete == true)
    }

    func testDiagnosticCSVUsesEditedBoundsAndDoesNotFillMissingSeconds() throws {
        let rows = [1700, 1800, 1801, 2000, 3000].map {
            sample(start + $0, stepCounter: $0 == 1801 ? 123 : nil)
        }
        let edited = SleepSession.make(samples: rows, period: period(3600),
                                       correctedTimes: [start + 1800, start + 3000])
        let csv = try SleepDiagnostics.csv(samples: rows, session: edited)
        let lines = csv.split(separator: "\n")
        XCTAssertEqual(lines.count, 4, "Header plus only three observed in-window samples")
        let values = lines.dropFirst().map { $0.split(separator: ",", omittingEmptySubsequences: false) }
        let header = lines[0].split(separator: ",", omittingEmptySubsequences: false)
        XCTAssertEqual(header.count, 26)
        XCTAssertTrue(values.allSatisfy { $0.count == header.count })
        let stepIndex = try XCTUnwrap(header.firstIndex(of: "step_motion_counter"))
        XCTAssertEqual(values.map { String($0[stepIndex]) }, ["", "123", ""])
        let tempIndex = try XCTUnwrap(header.firstIndex(of: "skin_temp_c"))
        let oxygenIndex = try XCTUnwrap(header.firstIndex(of: "spo2_candidate_pct"))
        XCTAssertTrue(values.allSatisfy { $0[tempIndex].isEmpty && $0[oxygenIndex].isEmpty })
        XCTAssertEqual(values.map { Int($0[3])! }, [start + 1800, start + 1801, start + 2000])
        XCTAssertTrue(values.allSatisfy { $0[7].isEmpty }, "Missing R-R stays empty")
        XCTAssertThrowsError(try SleepDiagnostics.csv(samples: [], session: edited))
    }

    func testDiagnosticPreSleepExportIncludesOnlyAvailableEarlierSamples() throws {
        let rows = [-1900, -1800, -900, -1, 0, 1, 60].map { sample(start + $0) }
        let session = SleepSession.make(samples: rows, period: period(60))
        let csv = try SleepDiagnostics.csv(samples: rows, session: session, preSleepSeconds: 1800)
        let lines = csv.split(separator: "\n").dropFirst()
        let timestamps = lines.compactMap { Int($0.split(separator: ",", omittingEmptySubsequences: false)[3]) }
        XCTAssertEqual(timestamps, [start - 1800, start - 900, start - 1, start, start + 1])
        XCTAssertFalse(timestamps.contains(start - 1900))
        XCTAssertFalse(timestamps.contains(start + 60))
        XCTAssertEqual(try SleepDiagnostics.csv(samples: rows, session: session),
                       try SleepDiagnostics.csv(samples: rows, session: session, preSleepSeconds: 0))
    }

    func testDiagnosticPostSleepContextPreservesSavedBoundsAndMissingSeconds() throws {
        let rows = [-1, 0, 59, 60, 61, 119, 120].map { sample(start + $0) }
        let session = SleepSession.make(samples: rows, period: period(60))
        let csv = try SleepDiagnostics.csv(samples: rows, session: session,
                                           preSleepSeconds: 1, postSleepSeconds: 60)
        let lines = csv.split(separator: "\n").dropFirst().map {
            $0.split(separator: ",", omittingEmptySubsequences: false)
        }
        XCTAssertEqual(lines.compactMap { Int($0[3]) },
                       [-1, 0, 59, 60, 61, 119].map { start + $0 })
        XCTAssertTrue(lines.allSatisfy { Int($0[0]) == session.startUnix && Int($0[1]) == session.endUnix })
        XCTAssertTrue(lines.filter { (Int($0[3]) ?? 0) >= session.endUnix }.allSatisfy { $0[14].isEmpty })
        XCTAssertEqual(SleepDiagnostics.contextEnd(start, postSleepSeconds: -1), start)
        XCTAssertEqual(SleepDiagnostics.contextEnd(start, postSleepSeconds: Int.max), start + 10800)
        XCTAssertEqual(SleepDiagnostics.contextEnd(Int.max - 1, postSleepSeconds: 60), Int.max)
    }

    func testDiagnosticExportWritesAReadableLocalCSV() throws {
        let rows = (0..<60).map { sample(start + $0) }
        let session = SleepSession.make(samples: rows, period: period(60))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try SleepDiagnostics.write(samples: rows, session: session, directory: directory)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8),
                       try SleepDiagnostics.csv(samples: rows, session: session))
        XCTAssertEqual(url.pathExtension, "csv")
    }

    func testOneTotalDrivesAsleepEfficiencyAndReportWithoutDoubleSubtraction() throws {
        let session = knownNight()
        XCTAssertEqual(try XCTUnwrap(session.asleepHours), 7.75, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(session.awakeHours), 0.45, accuracy: 1e-9)
        XCTAssertEqual(session.timeInBedHours, 8.2, accuracy: 1e-9)
        XCTAssertEqual(session.unclassifiedHours, 0, accuracy: 1e-9)
        let report = try XCTUnwrap(SleepReport.analyze(
            samples: [], session: session, needHours: 8, nights: [], sleepBaseline: nil
        ))
        XCTAssertEqual(report.hours, 7.75, accuracy: 1e-9)
        XCTAssertEqual(report.hoursVsNeededPct, 96.875, accuracy: 1e-9)
        XCTAssertEqual(report.efficiencyPct, 100 * 465.0 / 492, accuracy: 1e-9)
        XCTAssertEqual(report.wakeEvents, 29)
        XCTAssertEqual(CoachFormat.duration(report.hours), "7:45")
    }
    func testEditingRecomputesExactBoundsNotOldQuietFraction() {
        let samples = (0..<7200).map { sample(start + $0) }
        let times = [start + 1800, start + 5400]
        let a = SleepSession.make(samples: samples, period: period(7200, quiet: 0.2), correctedTimes: times)
        let b = SleepSession.make(samples: samples, period: period(7200, quiet: 0.9), correctedTimes: times)
        XCTAssertEqual(a, b, "An obsolete detector fraction must not change sleep duration")
        XCTAssertEqual(a.startUnix, times[0])
        XCTAssertEqual(a.endUnix, times[1])
        XCTAssertEqual(a.timeInBedHours, 1, accuracy: 1e-9)
        XCTAssertEqual(a.staging.totalMinutes, 60, accuracy: 1e-9)
        XCTAssertTrue(a.isComplete)
        XCTAssertTrue(a.heartRate.allSatisfy { times[0] <= $0.unix && $0.unix < times[1] })
        XCTAssertEqual(a.movementBouts, 0, "Do not copy the old 1436-event counter")
    }
    func testRepeatedBuildAndReloadPreserveSameResult() throws {
        let samples = (0..<3600).map { sample(start + $0) }
        let first = SleepSession.make(samples: samples, period: period(3600))
        let repeated = SleepSession.make(samples: samples, period: period(3600))
        XCTAssertEqual(first, repeated)
        let decoded = try JSONDecoder().decode(SleepSession.self, from: JSONEncoder().encode(first))
        XCTAssertEqual(decoded, first)
    }
    func testLowCoverageIsNotHoursOfAwakeOrDebt() {
        let samples = (0..<900).map { sample(start + $0) }
        let session = SleepSession.make(samples: samples, period: period(3600))
        XCTAssertNil(session.asleepHours)
        XCTAssertNil(session.awakeHours)
        XCTAssertEqual(session.classifiedAwakeHours, 0)
        XCTAssertEqual(session.unclassifiedHours, 1, accuracy: 1e-9)
        XCTAssertNil(SleepReport.analyze(samples: samples, session: session, needHours: 8, nights: [], sleepBaseline: nil))
    }
    func testPartialStagesCannotProduceFullNightScore() {
        let samples = (0..<3600).filter { !(1200..<1500).contains($0) }.map { sample(start + $0) }
        let session = SleepSession.make(samples: samples, period: period(3600))
        XCTAssertTrue(session.staging.stageable)
        XCTAssertFalse(session.isComplete)
        XCTAssertNil(session.asleepHours)
        XCTAssertNil(session.awakeHours)
        XCTAssertEqual(session.unclassifiedHours, 300.0 / 3600, accuracy: 1e-9)
        XCTAssertNil(SleepReport.analyze(samples: samples, session: session, needHours: 8, nights: [], sleepBaseline: nil))
    }
    func testHRBucketsPreserveLongGapAndEditedScope() {
        let samples = [sample(start), sample(start + 1), sample(start + 600)]
        let session = SleepSession.make(samples: samples, period: period(1800))
        XCTAssertEqual(session.heartRate.count, 2)
        XCTAssertEqual(session.heartRate[1].unix - session.heartRate[0].unix, 600)
    }
    func testCorrectionsRejectMalformedOrOverlongWindows() {
        XCTAssertNil(SleepCorrectionStore.validated([start]))
        XCTAssertNil(SleepCorrectionStore.validated([start + 1, start]))
        XCTAssertNil(SleepCorrectionStore.validated([start, start + 24 * 3600 + 1]))
        XCTAssertNil(SleepCorrectionStore.validated([0, 3600]))
    }
    func testCorrectionSurvivesSmallOnsetShiftButNotAnotherNight() {
        let times = [start + 1800, start + 7200]
        XCTAssertEqual(SleepCorrectionStore.times(for: period(9000), overrides: [String(start - 300): times]), times)
        XCTAssertNil(SleepCorrectionStore.times(for: period(9000), overrides: [String(start - 86400): times]))
    }
    func testOneEditReplacesOverlappingFragmentsWithoutDoubleCounting() {
        let samples = (0..<7200).map { sample(start + $0) }
        let fragments = [
            SleepPeriod(startUnix: start, endUnix: start + 3599, quietFraction: 0.9, meanHR: 55, wakeEvents: 0),
            SleepPeriod(startUnix: start + 3900, endUnix: start + 7199, quietFraction: 0.9, meanHR: 55, wakeEvents: 0)
        ]
        let sessions = SleepSession.makeAll(
            samples: samples, periods: fragments,
            overrides: [String(start): [start, start + 7200]]
        )
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.reduce(0.0) { $0 + $1.timeInBedHours }, 2, accuracy: 1e-9)
    }

    func testMissingArchiveCoverageRetainsOldNightAndAddsNonOverlappingNewNight() {
        let old = knownNight()
        let next = SleepSession.make(samples: [], period: SleepPeriod(
            startUnix: old.endUnix + 3600, endUnix: old.endUnix + 7200 - 1,
            quietFraction: 0, meanHR: 0, wakeEvents: 0
        ))
        let merged = SleepSession.retainingUncovered(
            previous: [old], fresh: [next], coverageStart: nil, coverageEnd: nil
        )
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0], old)
        XCTAssertEqual(merged[1], next)
    }

    func testRollingPartialArchivePreservesPreviousNight() {
        let previous = DayMetrics(
            dateKey: "2026-11-12", state: "sleep", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 7.75, sleepStartUnix: start,
            sleepEndUnix: start + 8 * 3600 - 1, strain: nil, steps: nil,
            sleepDurationReliable: true
        )
        let emptyDay = DayMetrics(
            dateKey: previous.dateKey, state: "awake", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil,
            sleepEndUnix: nil, strain: nil, steps: nil, sleepDurationReliable: false
        )
        XCTAssertFalse(DailyAnalysis.replacesSleep(previous: previous, fresh: emptyDay,
                                                  coverageStart: start + 12 * 3600, coverageEnd: start + 24 * 3600))
        XCTAssertTrue(DailyAnalysis.replacesSleep(previous: previous, fresh: emptyDay,
                                                 coverageStart: start, coverageEnd: start + 24 * 3600))
        XCTAssertNil(emptyDay.reliableSleepHours)
        XCTAssertEqual(previous.reliableSleepHours, 7.75)
        XCTAssertEqual(previous.night?.endUnix, start + 8 * 3600)
    }

    func testDifferingOverlappingCorrectionsNeverCreateTwoNights() {
        let fragments = [
            period(3600),
            SleepPeriod(startUnix: start + 3900, endUnix: start + 7199,
                        quietFraction: 0.9, meanHR: 55, wakeEvents: 0)
        ]
        let overrides = [
            String(start): [start, start + 7200],
            String(start + 3900): [start, start + 6900]
        ]
        let sessions = SleepSession.makeAll(samples: [], periods: fragments, overrides: overrides)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.endUnix, start + 6900)
        XCTAssertEqual(SleepSession.makeAll(samples: [], periods: fragments, overrides: overrides), sessions)
    }

    func testSavingRecoveredCorrectionRemovesOldAliasesButKeepsAnotherNight() {
        let shifted = SleepPeriod(startUnix: start + 300, endUnix: start + 7199,
                                  quietFraction: 0.9, meanHR: 55, wakeEvents: 0)
        let nextKey = String(start + 86400)
        let overrides = [
            String(start): [start, start + 7200],
            String(start + 3900): [start, start + 6900],
            nextKey: [start + 86400, start + 93600]
        ]
        let times = [start, start + 6600]
        let saved = SleepCorrectionStore.saving(times, for: shifted, overrides: overrides)
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(saved[String(shifted.startUnix)], times)
        XCTAssertNil(saved[String(start)])
        XCTAssertNil(saved[String(start + 3900)])
        XCTAssertEqual(saved[nextKey], overrides[nextKey])
        XCTAssertEqual(SleepCorrectionStore.saving(times, for: shifted, overrides: saved), saved)
    }

    func testResetRemovesAlternateAliasThatMatchesOriginalSourceBounds() {
        let source = period(8 * 3600)
        let exact = [start + 7200, start + 14400]
        let olderAlias = [start, start + 9000]
        let otherNight = String(start + 86400)
        let overrides = [String(start): exact, String(start + 60): olderAlias,
                         otherNight: [start + 86400, start + 93600]]
        let cleared = SleepCorrectionStore.removing(for: source, overrides: overrides)
        XCTAssertNil(SleepCorrectionStore.times(for: source, overrides: cleared))
        XCTAssertEqual(cleared, [otherNight: overrides[otherNight]!])
    }

    func testResetPreservesCorrectionOwnedByDifferentDetectorPeriod() {
        let evening = period(2 * 3600)
        let overnightStart = start + 3 * 3600
        let overnight = SleepPeriod(startUnix: overnightStart, endUnix: overnightStart + 8 * 3600 - 1,
                                    quietFraction: 0.9, meanHR: 55, wakeEvents: 0)
        let eveningEdit = [start + 90 * 60, start + 270 * 60]
        let nightEdit = [start + 5 * 3600, overnight.endUnix + 1]
        let olderAlias = [overnightStart + 60, start + 4 * 3600]
        let overrides = [String(start): eveningEdit, String(overnightStart): nightEdit,
                         String(overnightStart + 60): olderAlias]
        let remaining = SleepCorrectionStore.removing(for: overnight, overrides: overrides,
                                                       competingPeriods: [evening, overnight])
        XCTAssertEqual(remaining, [String(start): eveningEdit])
    }

    func testResetClearsAliasAtShiftedDetectorStartForTheSameNight() {
        let older = period(8 * 3600)
        let shifted = SleepPeriod(startUnix: start + 300, endUnix: older.endUnix,
                                   quietFraction: 0.9, meanHR: 55, wakeEvents: 0)
        let edited = [start + 120, start + 4 * 3600]
        let overrides = [String(start): edited, String(shifted.startUnix): edited]
        let cleared = SleepCorrectionStore.removing(for: older, overrides: overrides,
                                                     competingPeriods: [older, shifted])
        XCTAssertTrue(cleared.isEmpty)
        XCTAssertNil(SleepCorrectionStore.times(for: shifted, overrides: cleared))
    }

    func testResetRequiresSourceCoverageInsteadOfOnlyTheEditedTail() {
        let source = period(3600)
        let rows = (source.startUnix...source.endUnix).map { sample($0) }
        XCTAssertTrue(SleepCorrectionStore.coversSourceWindow(source, with: rows))
        XCTAssertFalse(SleepCorrectionStore.coversSourceWindow(source, with: Array(rows.suffix(2000))))
        let sparseWithReplays = [rows[0]] + Array(repeating: rows[10], count: 3600) + [rows.last!]
        XCTAssertFalse(SleepCorrectionStore.coversSourceWindow(source, with: sparseWithReplays))
    }

    func testMissingRawCoverageRetainsEditedCanonicalNight() {
        let old = knownNight()
        XCTAssertEqual(SleepSession.retainingUncovered(
            previous: [old], fresh: [], coverageStart: nil, coverageEnd: nil
        ), [old])
        XCTAssertEqual(SleepSession.retainingUncovered(
            previous: [old], fresh: [], coverageStart: start, coverageEnd: nil
        ), [old])
        XCTAssertEqual(SleepSession.retainingUncovered(
            previous: [], fresh: [old], coverageStart: nil, coverageEnd: nil
        ), [old])
    }

    func testCompleteRetainedTailDoesNotReplaceSavedCanonicalNight() throws {
        let old = knownNight()
        let tailStart = start + 5 * 3600
        let tailPeriod = SleepPeriod(startUnix: tailStart, endUnix: old.endUnix - 1,
                                     quietFraction: 0.9, meanHR: 55, wakeEvents: 0)
        let samples = (tailStart..<old.endUnix).map { sample($0) }
        let tail = SleepSession.make(samples: samples, period: tailPeriod)
        XCTAssertTrue(tail.isComplete, "The tail can have full HR coverage without being a full night")
        let retained = SleepSession.retainingUncovered(
            previous: [old], fresh: [tail], coverageStart: tailStart, coverageEnd: old.endUnix - 1
        )
        XCTAssertEqual(retained, [old])
        XCTAssertEqual(try XCTUnwrap(retained.last?.asleepHours), 7.75, accuracy: 1e-9)
        let decoded = try JSONDecoder().decode([SleepSession].self, from: JSONEncoder().encode(retained))
        XCTAssertEqual(decoded, retained)
        XCTAssertEqual(SleepSession.retainingUncovered(
            previous: [old], fresh: [tail], coverageStart: start, coverageEnd: old.endUnix - 1
        ), [old], "Full archive replay must preserve a manually edited canonical night")
        let edited = SleepSession.make(samples: samples, period: tailPeriod,
                                       correctedTimes: [tailStart, old.endUnix])
        XCTAssertEqual(SleepSession.retainingUncovered(
            previous: [old], fresh: [edited], coverageStart: tailStart, coverageEnd: old.endUnix - 1
        ), [edited], "An intentional new window must not be replaced by an old saved window")
    }

    func testEditedNightRefreshesWhenCompleteHistoryArrives() throws {
        let source = period(7200)
        let times = [start + 600, start + 4200]
        let old = SleepSession.make(samples: [], period: source, correctedTimes: times)
        XCTAssertNil(old.asleepHours)
        let rows = (times[0]..<times[1]).map { sample($0) }
        // Detector drift must neither move the edit nor prevent its refresh.
        let shifted = SleepPeriod(startUnix: start + 900, endUnix: start + 4199,
                                  quietFraction: 0.9, meanHR: 55, wakeEvents: 0)
        let fresh = SleepSession.make(samples: rows, period: shifted)
        let result = SleepSession.retainingUncovered(
            previous: [old], fresh: [fresh], coverageStart: times[0], coverageEnd: times[1] - 1,
            samples: rows, overrides: [String(source.startUnix): times]
        )
        let updated = try XCTUnwrap(result.first)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(updated.startUnix, times[0])
        XCTAssertEqual(updated.endUnix, times[1])
        XCTAssertEqual(updated.sourcePeriod, old.sourcePeriod)
        XCTAssertTrue(updated.isEdited)
        XCTAssertTrue(updated.isComplete)
        XCTAssertNotNil(updated.asleepHours)
        XCTAssertFalse(updated.heartRate.isEmpty)
        XCTAssertNotNil(SleepReport.analyze(samples: rows, session: updated, needHours: 8,
                                           nights: [], sleepBaseline: nil))
        XCTAssertEqual(SleepSession.retainingUncovered(
            previous: result, fresh: [fresh], coverageStart: times[0], coverageEnd: times[1] - 1,
            samples: rows, overrides: [String(source.startUnix): times]
        ), result, "Replaying the same history must be stable")
    }

    func testEditedNightRefreshesPreviouslyCompleteMeasurements() throws {
        let source = period(3600)
        let times = [start, start + 3600]
        let originalRows = (start..<(start + 3600)).map { sample($0) }
        let old = SleepSession.make(samples: originalRows, period: source, correctedTimes: times)
        XCTAssertTrue(old.isComplete)
        // Recovered packets replace the original constant HR with actual values.
        let rows = (start..<(start + 3600)).map { sample($0, hr: 65) }
        let expected = SleepSession.make(samples: rows, period: source, correctedTimes: times)
        let result = SleepSession.retainingUncovered(
            previous: [old], fresh: [], coverageStart: start, coverageEnd: start + 3599,
            samples: rows
        )
        XCTAssertEqual(result, [expected])
        XCTAssertNotEqual(result.first?.heartRate, old.heartRate)
    }

    func testGappedReplayCannotEraseCompleteEditedNight() {
        let old = knownNight()
        // Archive endpoints alone do not prove that the interior was recovered.
        let rows = [sample(old.startUnix), sample(old.endUnix - 1)]
        XCTAssertEqual(SleepSession.retainingUncovered(
            previous: [old], fresh: [], coverageStart: old.startUnix,
            coverageEnd: old.endUnix - 1, samples: rows
        ), [old])
    }

    func testShortenedEditedNightDoesNotRegainExcludedTailAfterTrimming() throws {
        let source = period(8 * 3600)
        let old = SleepSession.make(samples: (0..<7200).map { sample(start + $0) },
                                    period: source, correctedTimes: [start, start + 7200])
        XCTAssertTrue(old.isComplete)
        XCTAssertEqual(old.sourcePeriod.startUnix, source.startUnix)
        XCTAssertEqual(old.sourcePeriod.endUnix, source.endUnix, "Keep the original bounds for re-editing")
        let tailStart = start + 5 * 3600
        let samples = (tailStart..<(start + 8 * 3600)).map { sample($0) }
        let tailPeriod = SleepPeriod(startUnix: tailStart, endUnix: source.endUnix,
                                     quietFraction: 0.9, meanHR: 55, wakeEvents: 0)
        let tail = SleepSession.make(samples: samples, period: tailPeriod)
        let saved = [String(start): [start, start + 7200]]
        let retained = SleepSession.retainingUncovered(
            previous: [old], fresh: [tail], coverageStart: tailStart, coverageEnd: source.endUnix,
            samples: samples, overrides: saved
        )
        XCTAssertEqual(retained, [old], "03:00–06:00 must not be re-added after an explicit 02:00 wake edit")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let daily = DailyAnalysis.metrics(from: samples, sex: .male, maxHR: nil,
                                          calendar: calendar, analyzedSleepSessions: retained)
        XCTAssertEqual(daily.reduce(0.0) { $0 + $1.sleepHours }, try XCTUnwrap(old.asleepHours), accuracy: 1e-9)

        let changed = SleepCorrectionStore.saving([start, start + 3600], for: old.sourcePeriod, overrides: saved)
        let updated = SleepSession.retainingUncovered(
            previous: retained, fresh: [tail], coverageStart: tailStart, coverageEnd: source.endUnix,
            samples: samples, overrides: changed
        )
        XCTAssertEqual(updated.count, 1)
        XCTAssertEqual(updated.first?.endUnix, start + 3600)
        XCTAssertEqual(updated.first?.sourceEndUnix, source.endUnix + 1)
        XCTAssertNil(updated.first?.asleepHours, "New out-of-archive bounds are unknown, not the stale old total")
        XCTAssertEqual(updated.first?.sourcePeriod.startUnix, old.sourceStartUnix)
        let expiredDay = JournalStore.dayKey(for: Date(timeIntervalSince1970: TimeInterval(start)), calendar: calendar)
        let laterDaily = DailyAnalysis.metrics(from: [sample(start + 3 * 86400)], sex: .male, maxHR: nil,
                                               calendar: calendar, analyzedSleepSessions: updated)
        let correctedDay = try XCTUnwrap(laterDaily.first { $0.dateKey == expiredDay })
        XCTAssertEqual(correctedDay.sleepEndUnix, start + 3600 - 1)
        XCTAssertFalse(correctedDay.sleepDurationReliable ?? true)
        XCTAssertNil(correctedDay.reliableSleepHours, "An edited expired night must not keep stale dashboard/debt hours")
    }

    func testOvercountedStagesCannotBecomeCompleteSleep() {
        let old = knownNight()
        let invalid = SleepStaging(
            segments: old.staging.segments,
            deepMinutes: 60, lightMinutes: 465, remMinutes: 0,
            wakeMinutes: 27, epochs: 984, hrCoverage: 1, reason: nil
        )
        let session = SleepSession(
            version: old.version, sourceStartUnix: old.sourceStartUnix,
            startUnix: old.startUnix, endUnix: old.endUnix,
            staging: invalid, heartRate: old.heartRate,
            movementBouts: old.movementBouts, isEdited: old.isEdited,
            sourceEndUnix: old.sourceEndUnix
        )
        XCTAssertFalse(session.isComplete)
        XCTAssertNil(session.asleepHours)
        XCTAssertNil(session.efficiencyPct)
    }

    func testManualSleepCorrectionPersistsWithoutArchiveCoverage() {
        let old = knownNight()
        let correctedEnd = old.endUnix - 1800
        let result = SleepSession.retainingUncovered(
            previous: [old], fresh: [], coverageStart: nil, coverageEnd: nil,
            overrides: [String(old.sourceStartUnix): [old.startUnix, correctedEnd]]
        )
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.endUnix, correctedEnd)
        XCTAssertTrue(result.first?.isEdited == true)
        XCTAssertNil(result.first?.asleepHours,
                     "Without archive samples the corrected window cannot invent sleep stages")
    }

    func testRecoveredCorrectionAppliesWhenDetectorOnsetKeyChanges() {
        let old = knownNight()
        let shiftedSource = old.sourceStartUnix + 300
        let shifted = SleepSession(version: old.version, sourceStartUnix: shiftedSource,
                                   startUnix: old.startUnix, endUnix: old.endUnix,
                                   staging: old.staging, heartRate: old.heartRate,
                                   movementBouts: old.movementBouts, isEdited: true,
                                   sourceEndUnix: old.sourceEndUnix)
        let editedEnd = old.endUnix - 1800
        let overrides = [String(old.sourceStartUnix): [old.startUnix, editedEnd]]
        let retained = SleepSession.retainingUncovered(
            previous: [shifted], fresh: [], coverageStart: old.startUnix,
            coverageEnd: old.endUnix - 1, overrides: overrides
        )
        XCTAssertEqual(retained.count, 1)
        XCTAssertEqual(retained.first?.endUnix, editedEnd,
                       "A correction saved under the earlier detector onset must still apply")
    }

    func testMissingLegacySourceEndDecodesSafely() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(knownNight())) as? [String: Any])
        object.removeValue(forKey: "sourceEndUnix")
        let decoded = try JSONDecoder().decode(SleepSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.sourceEndUnix)
        XCTAssertEqual(decoded.sourcePeriod.endUnix, decoded.endUnix - 1)
    }

    func testDetectedNonemptyTailCannotOverwriteVerifiedDailyDuration() {
        let previous = DayMetrics(
            dateKey: "2026-11-12", state: "sleep", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 7.75, sleepStartUnix: start,
            sleepEndUnix: start + 8 * 3600 - 1, strain: nil, steps: nil,
            sleepDurationReliable: true
        )
        let tail = DayMetrics(
            dateKey: previous.dateKey, state: "sleep", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 3, sleepStartUnix: start + 5 * 3600,
            sleepEndUnix: previous.sleepEndUnix, strain: nil, steps: nil,
            sleepDurationReliable: true
        )
        XCTAssertFalse(DailyAnalysis.replacesSleep(previous: previous, fresh: tail,
                                                  coverageStart: tail.sleepStartUnix, coverageEnd: tail.sleepEndUnix))
        XCTAssertTrue(DailyAnalysis.replacesSleep(previous: previous, fresh: tail,
                                                 coverageStart: start, coverageEnd: tail.sleepEndUnix))
        XCTAssertTrue(DailyAnalysis.replacesSleep(previous: previous, fresh: tail,
                                                 coverageStart: tail.sleepStartUnix, coverageEnd: tail.sleepEndUnix,
                                                 isEdited: true))
    }

    func testTerminalUpFollowedByUnknownStateTrimsSleepEnd() {
        // Regression for 2026-11-14 archive: sleep(2), sustained up(3),
        // then terminal state 0. The trailing zero must not hide the up run.
        let base = start
        var rows: [V18Sample] = []
        rows.reserveCapacity(8 * 3600)
        for second in 0..<(8 * 3600) {
            let unix = base + second
            let state: Int = second < 6 * 3600 ? 2 : (second < 7 * 3600 ? 3 : 0)
            let isQuiet = second < 6 * 3600
            rows.append(V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
                heartRate: isQuiet ? 55 : 90, rrIntervalsMS: [],
                dynamicAccelG: isQuiet ? 0.01 : 0.12,
                gravityXG: 0, gravityYG: 0, gravityZG: 1,
                stepCounter: nil, stepCadence: nil, activityClass: 0,
                skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
                sleepStateByte: nil, sleepState: state, cardiacFlags: nil, hrQualityFlags: nil,
                spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
                signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
            ))
        }
        let periods = SleepDetect.detect(rows, gapToleranceS: 7200)
        XCTAssertTrue(periods.contains { $0.endUnix <= base + 6 * 3600 },
                      "Terminal state 0 must not conceal sustained up(3) wake")
    }

    func testLegacySleepReportRejectsNonfiniteNeedAndInvalidPeriods() {
        for need in [0.0, -1.0, .infinity, .nan] {
            XCTAssertNil(SleepReport.analyze(samples: [], periods: [period(3600)],
                                            needHours: need, nights: [], sleepBaseline: nil))
        }
        XCTAssertNil(SleepReport.analyze(samples: [], periods: [],
                                        needHours: 8, nights: [], sleepBaseline: nil))
    }

    func testEqualDistanceSleepCorrectionAliasesAreDeterministic() {
        let night = SleepPeriod(startUnix: start, endUnix: start + 8 * 3600 - 1,
                                quietFraction: 0.8, meanHR: 55, wakeEvents: 0)
        let earlier = [start + 60, start + 7 * 3600]
        let later = [start + 120, start + 7 * 3600 + 60]
        let a = [String(start - 60): later, String(start + 60): earlier]
        let b = [String(start + 60): earlier, String(start - 60): later]
        XCTAssertEqual(SleepCorrectionStore.times(for: night, overrides: a), earlier)
        XCTAssertEqual(SleepCorrectionStore.times(for: night, overrides: b), earlier)
    }

    func testZeroOrNonfiniteNeedRefusesScore() {
        for need in [0.0, -1.0, .infinity, .nan] {
            XCTAssertNil(SleepReport.analyze(samples: [], session: knownNight(), needHours: need, nights: [], sleepBaseline: nil))
        }
    }

    func testRestDiagnosticsShowMeasuredCounts() {
        let short = (0..<10).map { sample(start + $0) }
        XCTAssertEqual(Hrv.restingQualityReason(short),
                       "Longest continuous quiet run: 10s; need 60s")
        let noBeats = (0..<60).map { sample(start + $0) }
        XCTAssertEqual(Hrv.restingQualityReason(noBeats),
                       "Quiet run found; R-R: 0 beats in 0s, but insufficient clean consecutive pairs")
    }
}

extension SleepSessionTests {
    func testDaytimeLegacyCandidateCannotReplaceRecordedOvernightSleep() {
        let night = knownNight()
        // Use the source timezone so traveling does not reclassify a saved nap.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let noon = Int(utc.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 13, minute: 9))!.timeIntervalSince1970)
        let candidate = SleepSession(version: 4, sourceStartUnix: noon, startUnix: noon,
            endUnix: noon + 7200, staging: night.staging, heartRate: [], movementBouts: 0,
            isEdited: false, timezoneIdentifier: "UTC")
        XCTAssertEqual(candidate.classification, .pendingCandidate)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [candidate]
        XCTAssertNil(summary.latestSleepSession)
        let nap = SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: noon,
            startUnix: noon, endUnix: noon + 7200, staging: night.staging, heartRate: [], movementBouts: 0,
            isEdited: false, bandSleepConfirmed: true, timezoneIdentifier: "UTC")
        XCTAssertEqual(nap.classification, .nap)
        summary.sleepSessions = [nap]
        XCTAssertNil(summary.latestSleepSession, "Confirmed naps cannot become the night's Sleep/Recovery source")
    }
}

extension SleepSessionTests {
    func testBackgroundQuietTailCannotDriftSavedWakeBoundary() {
        let old = knownNight()
        let unedited = SleepSession(version: old.version, sourceStartUnix: old.sourceStartUnix,
            startUnix: old.startUnix, endUnix: old.endUnix, staging: old.staging,
            heartRate: [], movementBouts: 0, isEdited: false, sourceEndUnix: old.endUnix)
        let drifted = SleepSession(version: old.version, sourceStartUnix: old.sourceStartUnix,
            startUnix: old.startUnix, endUnix: old.endUnix + 3600, staging: old.staging,
            heartRate: [], movementBouts: 0, isEdited: false, sourceEndUnix: old.endUnix + 3600)
        let retained = SleepSession.retainingUncovered(previous: [unedited], fresh: [drifted],
            coverageStart: old.startUnix, coverageEnd: drifted.endUnix, samples: [])
        XCTAssertEqual(retained, [unedited])
    }
}

extension SleepSessionTests {
    func testUpgradeRestagesLaterAutomaticOnsetWhileKeepingSavedWake() throws {
        let rows = (0..<(3 * 3600 + 30)).map { sample(start + $0) }
        let source = period(3 * 3600)
        let original = SleepSession.make(samples: rows, period: source)
        let old = SleepSession(version: SleepSession.algorithmVersion - 1,
            sourceStartUnix: original.sourceStartUnix, startUnix: original.startUnix,
            endUnix: original.endUnix, staging: original.staging, heartRate: [],
            movementBouts: 0, isEdited: false, sourceEndUnix: original.endUnix)
        let shifted = SleepPeriod(startUnix: start + 30 * 60, endUnix: source.endUnix + 30,
                                  quietFraction: 1, meanHR: 60, wakeEvents: 0)
        let candidate = SleepSession.make(samples: rows, period: shifted)
        let fresh = SleepSession.retainingUncovered(previous: [old], fresh: [candidate],
            coverageStart: rows.first?.unix, coverageEnd: rows.last?.unix, samples: rows)
        let rebuilt = try XCTUnwrap(fresh.first)
        XCTAssertEqual(fresh.count, 1)
        XCTAssertEqual(rebuilt.startUnix, shifted.startUnix)
        XCTAssertEqual(rebuilt.endUnix, old.endUnix)
        XCTAssertEqual(rebuilt.version, SleepSession.algorithmVersion)
        XCTAssertTrue(rebuilt.isComplete)
        XCTAssertEqual(SleepSession.retainingUncovered(previous: fresh, fresh: [candidate],
            coverageStart: rows.first?.unix, coverageEnd: rows.last?.unix, samples: rows), fresh)
    }

    func testEmptyReanalysisCannotEraseCompleteCachedNightDespiteArchiveEndpoints() {
        let current = knownNight()
        let stored = SleepSession(version: 1, sourceStartUnix: current.sourceStartUnix,
            startUnix: current.startUnix, endUnix: current.endUnix, staging: current.staging,
            heartRate: [], movementBouts: current.movementBouts, isEdited: false,
            sourceEndUnix: current.endUnix)
        // Two distant packets span the night but supply no usable overnight
        // evidence. A new recipe cannot treat these endpoints as full coverage.
        let rows = [sample(stored.startUnix - 10), sample(stored.endUnix + 10)]
        let retained = SleepSession.retainingUncovered(previous: [stored], fresh: [],
            coverageStart: rows.first?.unix, coverageEnd: rows.last?.unix, samples: rows)
        XCTAssertEqual(retained, [stored])
    }
}


extension SleepSessionTests {
    func testDiagnosticExportDoesNotAssignStageAcrossUnclassifiedGap() throws {
        let staging = SleepStaging(
            segments: [
                SleepStageSegment(startUnix: start, endUnix: start + 10, stage: .wake),
                SleepStageSegment(startUnix: start + 20, endUnix: start + 30, stage: .light)
            ],
            deepMinutes: 0, lightMinutes: 0, remMinutes: 0, wakeMinutes: 0,
            epochs: 0, hrCoverage: 1, reason: nil
        )
        let session = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: start + 30,
            staging: staging, heartRate: [], movementBouts: 0, isEdited: true,
            sourceEndUnix: start + 30)
        let csv = try SleepDiagnostics.csv(
            samples: [sample(start + 9), sample(start + 10), sample(start + 15),
                      sample(start + 20), sample(start + 29)], session: session)
        let lines = csv.split(separator: "\n")
        let header = lines[0].split(separator: ",", omittingEmptySubsequences: false)
        let stageIndex = try XCTUnwrap(header.firstIndex(of: "estimated_stage"))
        let stages = lines.dropFirst().map {
            String($0.split(separator: ",", omittingEmptySubsequences: false)[stageIndex])
        }
        XCTAssertEqual(stages, ["wake", "", "", "light", "light"])
    }
}


extension SleepSessionTests {
    func testDiagnosticLookbackNearUnixEpochKeepsAvailableRows() throws {
        let night = knownNight()
        let nearEpoch = SleepSession(
            version: night.version, sourceStartUnix: 10,
            startUnix: 10, endUnix: 100,
            staging: night.staging, heartRate: [], movementBouts: 0,
            isEdited: false, sourceEndUnix: 100)
        let csv = try SleepDiagnostics.csv(
            samples: [sample(5), sample(20), sample(100)],
            session: nearEpoch, preSleepSeconds: 1800)
        let lines = csv.split(separator: "\n")
        XCTAssertEqual(lines.count, 3, "Only observed rows before end are exported")
        XCTAssertEqual(lines.dropFirst().map { Int($0.split(separator: ",")[3])! },
                       [5, 20])
    }
}


extension SleepSessionTests {
    func testDiagnosticRejectsInvalidEditedSleepWindow() {
        let night = knownNight()
        let invalid = SleepSession(
            version: night.version, sourceStartUnix: night.sourceStartUnix,
            startUnix: night.endUnix, endUnix: night.startUnix,
            staging: night.staging, heartRate: [], movementBouts: 0,
            isEdited: true, sourceEndUnix: night.sourceEndUnix)
        XCTAssertThrowsError(try SleepDiagnostics.csv(
            samples: [sample(night.startUnix)], session: invalid)) { error in
            guard case SleepDiagnostics.ExportError.noNight = error else {
                return XCTFail("Invalid window should report noNight, got \(error)")
            }
        }
    }
    func testLateQuietHistoryCannotExtendSavedWakeWithoutConfirmedSleepState() throws {
        // A new build must not extend the canonical wake merely because
        // late on-wrist quiet samples arrived with no confirmed sleep state.
        let oldSeconds = 7 * 3600
        let lateSeconds = 26 * 60
        let rows = (0..<(oldSeconds + lateSeconds)).map { sample(start + $0) }
        let saved = SleepSession.make(samples: Array(rows.prefix(oldSeconds)),
                                      period: period(oldSeconds))
        let replacement = SleepSession.make(samples: rows,
                                            period: period(oldSeconds + lateSeconds))
        XCTAssertTrue(saved.isComplete)
        XCTAssertTrue(replacement.isComplete)
        let merged = SleepSession.retainingUncovered(
            previous: [saved], fresh: [replacement],
            coverageStart: start, coverageEnd: start + rows.count - 1, samples: rows)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].endUnix, saved.endUnix,
                       "Unknown-state quiet tail must not move a saved wake boundary")
    }

    func testThreeMinuteSustainedHRTransitionTrimsAwakeInBedPrefixAndIgnoresOneMinuteSurge() {
        var rows: [V18Sample] = []
        let dayStart = Int(Calendar.current.startOfDay(
            for: Date(timeIntervalSince1970: 1_700_000_000)
        ).timeIntervalSince1970)
        let base = dayStart + 23 * 3600
        func addStretch(_ startOffset: Int, _ count: Int, hr: Int, accel: Double) {
            for i in 0..<count {
                rows.append(sample(base + startOffset + i, hr: hr, accel: accel))
            }
        }
        addStretch(0, 600, hr: 85, accel: 0.30)
        addStretch(600, 2700, hr: 83, accel: 0.01)   // 45m quiet awake-in-bed prefix
        addStretch(3300, 1500, hr: 60, accel: 0.01)
        addStretch(4800, 60, hr: 85, accel: 0.01)     // 1-minute surge: must NOT split
        addStretch(4860, 3840, hr: 60, accel: 0.01)
        addStretch(8700, 600, hr: 85, accel: 0.30)

        let periods = SleepDetect.detect(rows)
        XCTAssertEqual(periods.count, 1)
        XCTAssertGreaterThanOrEqual(periods[0].startUnix, base + 3300)
        XCTAssertLessThan(periods[0].startUnix, base + 3600)
        XCTAssertEqual(periods[0].endUnix, base + 8699)
    }

}


extension SleepSessionTests {
    private func confirmedWakeFixture() -> (old: SleepSession, proposed: SleepSession, rows: [V18Sample], period: SleepPeriod) {
        // Deliberately UTC midnight, not a daytime pendingCandidate.
        let nightStart = start - 8 * 3600
        let length = 7 * 3600, tail = 26 * 60
        let original = (0..<length).map { sample(nightStart + $0) }
        let rows = original + (0..<tail).map { sample(nightStart + length + $0) }
        let held = SleepPeriod(startUnix: nightStart, endUnix: nightStart + length - 1,
            quietFraction: 0, meanHR: 55, wakeEvents: 0)
        let expanded = SleepPeriod(startUnix: nightStart, endUnix: nightStart + length + tail - 1,
            quietFraction: 0, meanHR: 55, wakeEvents: 0)
        return (SleepSession.make(samples: original, period: held, timezoneIdentifier: "UTC"),
                SleepSession.make(samples: rows, period: expanded, timezoneIdentifier: "UTC"), rows, held)
    }

    func testCurrentConfirmedWakeRestagesChangedRowsBeforeBothRetentionLanes() throws {
        let f = confirmedWakeFixture()
        XCTAssertTrue(f.old.isComplete)
        XCTAssertTrue(f.proposed.isComplete)
        let rows = f.rows.map {
            $0.unix < f.old.startUnix + 3600 ? sample($0.unix, hr: 98, accel: 0.14) : $0
        }
        let proposed = SleepSession.make(samples: rows, period: f.proposed.sourcePeriod, timezoneIdentifier: "UTC")
        let expected = SleepSession.make(samples: rows, period: f.period, timezoneIdentifier: "UTC")
        XCTAssertTrue(expected.isComplete)
        XCTAssertNotEqual(expected.staging, f.old.staging)
        guard case .restaged(let actual) = SleepSession.restagingConfirmedWake(
            authority: f.old, previous: [f.old], fresh: [proposed], samples: rows, overrides: [:])
        else { return XCTFail("Fully covered proven old bound must be restaged.") }
        XCTAssertEqual(actual, expected)
        for upgrade in [false, true] {
            let result = SleepSession.retainingUncovered(previous: [f.old], fresh: [actual],
                coverageStart: rows.first?.unix, coverageEnd: rows.last?.unix,
                samples: rows, upgradeReconcile: upgrade)
            XCTAssertEqual(result, [expected])
            // A subsequent exact replay must preserve the same complete
            // restaged bounds after authority was durably carried by BandLink.
            guard case .restaged(let repeated) = SleepSession.restagingConfirmedWake(
                authority: actual, previous: result, fresh: [proposed], samples: rows, overrides: [:])
            else { return XCTFail("Identical second replay must preserve the held window.") }
            XCTAssertEqual(repeated, expected)
        }
    }

    func testConfirmedWakeHoldDoesNotClaimMissingOrAmbiguousEvidence() {
        let f = confirmedWakeFixture()
        let missing = f.rows.filter { !(f.old.startUnix + 600..<f.old.startUnix + 7200).contains($0.unix) }
        let partial = SleepSession.make(samples: missing, period: f.proposed.sourcePeriod, timezoneIdentifier: "UTC")
        guard case .provisional(let evaluation) = SleepSession.restagingConfirmedWake(
            authority: f.old, previous: [f.old], fresh: [partial], samples: missing, overrides: [:])
        else { return XCTFail("Actual incomplete held-window evaluation is required, not stale stages or an expanded candidate.") }
        XCTAssertEqual(evaluation, SleepSession.make(samples: missing, period: f.period, timezoneIdentifier: "UTC"))
        XCTAssertEqual(evaluation.endUnix, f.old.endUnix)
        XCTAssertFalse(evaluation.isComplete)
        XCTAssertNotEqual(evaluation.staging, f.old.staging)
        XCTAssertEqual(SleepSession.retainingHeldEvaluation([f.old], held: evaluation, requiresPending: true), [evaluation])
        XCTAssertNil(SleepSession.retainingHeldEvaluation([f.old], held: evaluation, requiresPending: false))
        XCTAssertNil(SleepSession.retainingHeldEvaluation([f.old, f.old], held: evaluation, requiresPending: true))
        XCTAssertNil(SleepSession.retainingHeldEvaluation([evaluation, f.old], held: evaluation, requiresPending: true))
        XCTAssertNil(SleepSession.retainingHeldEvaluation([evaluation, evaluation], held: evaluation, requiresPending: true))
        XCTAssertEqual(SleepSession.retainingHeldEvaluation([evaluation], held: evaluation, requiresPending: false), [evaluation])
        guard case .unchanged = SleepSession.restagingConfirmedWake(authority: nil, previous: [f.old],
            fresh: [f.proposed], samples: f.rows, overrides: [:])
        else { return XCTFail("Unknown restored authority must retain the ordinary lane.") }
        guard case .insufficientCurrentEvidence = SleepSession.restagingConfirmedWake(
            authority: f.old, previous: [f.old, f.old], fresh: [f.proposed], samples: f.rows, overrides: [:])
        else { return XCTFail("Competing prior windows cannot mint held authority.") }
        for marker in [f.old.startUnix - 1, f.old.startUnix, f.old.endUnix + 181, f.old.endUnix + 400] {
            var old = f.old, proposed = f.proposed
            old.resumptionWakeUnix = marker
            proposed.resumptionWakeUnix = marker
            guard case .unchanged = SleepSession.restagingConfirmedWake(authority: old, previous: [old],
                fresh: [proposed], samples: f.rows, overrides: [:])
            else { return XCTFail("Impossible old marker must not be incorporated into a restaged night.") }
        }
    }

    func testHeldWakeIncompleteProjectionPersistsSeparateValidatedEvidenceAndResolvesOnlyWithFreshExactInput() throws {
        let f = confirmedWakeFixture()
        let source = "synthetic-source-A"
        let missing = f.rows.filter { !(f.old.startUnix + 600..<f.old.startUnix + 7200).contains($0.unix) }
        let expanded = SleepSession.make(samples: missing, period: f.proposed.sourcePeriod, timezoneIdentifier: "UTC")
        guard case .provisional(let actual) = SleepSession.restagingConfirmedWake(
            authority: f.old, previous: [f.old], fresh: [expanded], samples: missing, overrides: [:]) else {
            return XCTFail("actual fresh incomplete disposition is required")
        }
        let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(f.old.endUnix - 1)),
            calendar: SleepReliabilityV5.wakeDayCalendar(for: f.old))
        let day = DayMetrics(dateKey: key, state: "sleep", restingHR: 55, lnRMSSD: 4, hrvWindowSeconds: 300,
            sleepHours: 7, sleepStartUnix: f.old.startUnix, sleepEndUnix: f.old.endUnix - 1,
            strain: 9, steps: 1223, sleepDurationReliable: true, respiratoryRate: 16,
            sleepPerformancePct: 93, zoneSeconds: [1, 2, 3, 4, 5], awakeLnRMSSD: 3.4, awakeRestingHR: 70,
            respiratoryWindows: 4, rrCoverageSeconds: 25300, skinTemperatureC: 34,
            stepValidSeconds: 5000, stepMaxGapSeconds: 30, stepCoverageSource: "synthetic")
        var old = CaptureSummary.empty
        old.sleepSessions = [f.old]
        old.sleepStaging = f.old.staging
        old.confirmedWakeSessionID = f.old.lifecycleID
        old.confirmedOnsetSessionID = f.old.lifecycleID
        XCTAssertFalse(old.latestSleepPublicationPending)
        // Optional field must decode absent on historical JSON snapshots.
        XCTAssertNil(try JSONDecoder().decode(CaptureSummary.self, from: JSONEncoder().encode(old)).provisionalHeldWakeEvaluations)
        var pending = old
        pending.sleepSessions = [actual]
        pending.sleepStaging = actual.staging
        pending.reconcileHeldWakeEvaluations(previous: old, sourceToken: source, authority: f.old,
            held: actual, requiresPending: true, freshlyEvaluated: [actual], priorDays: [day], samples: missing)
        XCTAssertTrue(pending.latestSleepPublicationPending)
        XCTAssertFalse(pending.latestSleepWakePending)
        XCTAssertFalse(pending.latestSleepOnsetPending)
        XCTAssertNil(pending.sleepStaging)
        XCTAssertEqual(pending.unscoredSleepSessionIDs, [actual.lifecycleID])
        XCTAssertEqual(pending.heldWakeAuthoritySubject(sourceToken: source)?.validated, f.old)
        XCTAssertEqual(pending.heldWakeAuthoritySubject(sourceToken: source)?.current, actual)
        XCTAssertNil(pending.heldWakeAuthoritySubject(sourceToken: "another-source"))
        XCTAssertNil(pending.latestValidatedHeldWakeEvaluation(sourceToken: "another-source"))
        XCTAssertEqual(pending.latestValidatedHeldWakeEvaluation(sourceToken: source)?.lastValidatedDay, day)
        let impossible = DayMetrics(dateKey: key, state: "sleep", restingHR: 55, lnRMSSD: 4,
            hrvWindowSeconds: 300, sleepHours: 0, sleepStartUnix: f.old.startUnix, sleepEndUnix: f.old.endUnix - 1,
            strain: nil, steps: nil, sleepDurationReliable: true)
        XCTAssertGreaterThan(f.old.asleepHours ?? 0, 0)
        XCTAssertFalse(ProvisionalHeldWakeEvaluation.qualifiedDay(impossible, for: f.old))
        let masked = day.awaitingHeldWakeEvaluation()
        XCTAssertEqual(masked.state, "sleep_pending")
        XCTAssertNil(masked.reliableSleepHours)
        XCTAssertNil(masked.sleepStartUnix); XCTAssertNil(masked.sleepEndUnix)
        XCTAssertNil(masked.restingHR); XCTAssertNil(masked.lnRMSSD)
        XCTAssertNil(masked.qualifiedRespiratoryRate); XCTAssertNil(masked.sleepPerformancePct)
        XCTAssertNil(masked.qualifiedSkinTemperature); XCTAssertNil(masked.qualifiedOxygenCandidate)
        XCTAssertEqual(masked.strain, day.strain); XCTAssertEqual(masked.steps, day.steps)
        XCTAssertEqual(masked.zoneSeconds, day.zoneSeconds); XCTAssertEqual(masked.awakeLnRMSSD, day.awakeLnRMSSD)
        XCTAssertEqual(masked.stepValidSeconds, day.stepValidSeconds)
        let saved = SavedBandMetrics(days: [masked], summary: pending, sleepAnalysis: nil, estimatedSleepPerformance: nil)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try BandMetricsStorage.save(saved, support: directory, removeLegacy: false)
        let loaded = try XCTUnwrap(BandMetricsStorage.load(support: directory))
        XCTAssertEqual(loaded.summary, pending); XCTAssertEqual(loaded.days, [masked])
        XCTAssertNil(loaded.sleepAnalysis); XCTAssertNil(loaded.estimatedSleepPerformance)
        let raw = try XCTUnwrap(BandMetricsStorage.rawPreferences(support: directory))
        let exportedSummary = try JSONDecoder().decode(CaptureSummary.self,
            from: XCTUnwrap(raw[BandMetricsStorage.summaryKey]))
        XCTAssertEqual(exportedSummary, pending)
        XCTAssertEqual(try JSONDecoder().decode([DayMetrics].self,
            from: XCTUnwrap(raw[BandMetricsStorage.daysKey])), [masked])
        var duplicate = pending
        let record = try XCTUnwrap(pending.provisionalHeldWakeEvaluations?.first)
        duplicate.provisionalHeldWakeEvaluations = [record, record]
        XCTAssertNil(duplicate.heldWakeAuthoritySubject(sourceToken: source))
        XCTAssertTrue(duplicate.latestSleepPublicationPending)
        XCTAssertEqual(duplicate.unscoredSleepSessionIDs, [actual.lifecycleID])
        var malformed = pending
        malformed.provisionalHeldWakeEvaluations = [.init(sourceToken: "", validated: record.validated,
            current: record.current, lastValidatedDay: record.lastValidatedDay)]
        XCTAssertNil(malformed.heldWakeAuthoritySubject(sourceToken: source))
        XCTAssertTrue(malformed.latestSleepPublicationPending)
        // An exact same-bound second evaluation must remain eligible for the
        // original bound, but cannot borrow the previous stage result.
        guard case .provisional(let repeated) = SleepSession.restagingConfirmedWake(
            authority: f.old, previous: [actual], fresh: [actual], samples: missing, overrides: [:]) else {
            return XCTFail("same-bound incomplete replay must remain pending")
        }
        XCTAssertEqual(repeated, actual)
        var next = pending
        next.sleepSessions = [f.old]
        // A retained old value is not fresh evidence.
        next.reconcileHeldWakeEvaluations(previous: pending, sourceToken: source, authority: nil, held: nil,
            requiresPending: false, freshlyEvaluated: [], priorDays: [masked], samples: f.rows)
        XCTAssertTrue(next.latestSleepPublicationPending)
        // Another peer cannot retire the pending record.
        next.reconcileHeldWakeEvaluations(previous: pending, sourceToken: "another-source", authority: nil, held: nil,
            requiresPending: false, freshlyEvaluated: [f.old], priorDays: [masked], samples: f.rows)
        XCTAssertTrue(next.latestSleepPublicationPending)
        next.reconcileHeldWakeEvaluations(previous: pending, sourceToken: source, authority: nil, held: nil,
            requiresPending: false, freshlyEvaluated: [f.old], priorDays: [masked], samples: f.rows)
        XCTAssertFalse(next.latestSleepPublicationPending)
        XCTAssertNil(next.provisionalHeldWakeEvaluations)
        var edited = pending
        edited.sleepSessions = [SleepSession.make(samples: f.rows, period: f.period,
            correctedTimes: [f.old.startUnix, f.old.endUnix], timezoneIdentifier: "UTC")]
        XCTAssertFalse(edited.latestHeldWakeEvaluationPending)
        XCTAssertNil(edited.heldWakeAuthoritySubject(sourceToken: source))
        XCTAssertEqual(edited.provisionalHeldWakeEvaluations?.first?.validated, f.old)
    }

    func testHeldPendingDayUsesActualTimezoneAndKeepsIndependentSameDayPrimary() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let midnight = Int(utc.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)).timeIntervalSince1970)
        func night(_ start: Int, _ end: Int, complete: Bool, zone: String = "UTC") -> SleepSession {
            let stage = complete ? SleepStaging(segments: [.init(startUnix: start, endUnix: end, stage: .light)],
                deepMinutes: 0, lightMinutes: Double(end - start) / 60, remMinutes: 0, wakeMinutes: 0,
                epochs: (end - start) / 30, hrCoverage: 1, reason: nil) : .unavailable
            return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start, startUnix: start,
                endUnix: end, staging: stage, heartRate: [], movementBouts: 0, isEdited: false,
                sourceEndUnix: end, bandSleepConfirmed: true, timezoneIdentifier: zone)
        }
        let old = night(midnight + 3600, midnight + 9000, complete: true)
        let waiting = night(old.startUnix, old.endUnix, complete: false)
        let other = night(midnight + 4 * 3600, midnight + 10 * 3600, complete: true)
        var state = CaptureSummary.empty
        state.sleepSessions = [waiting, other]
        state.confirmedWakeSessionID = other.lifecycleID; state.confirmedOnsetSessionID = other.lifecycleID
        state.provisionalHeldWakeEvaluations = [.init(sourceToken: "synthetic-A", validated: old,
            current: waiting, lastValidatedDay: nil)]
        let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(other.endUnix - 1)), calendar: utc)
        XCTAssertEqual(state.latestSleepSession, other)
        XCTAssertFalse(state.latestSleepPublicationPending)
        XCTAssertEqual(state.unscoredSleepSessionIDs, [waiting.lifecycleID])
        XCTAssertEqual(state.heldEvaluationAffectedDayPrimaries(calendar: utc)[key], other)
        let pendingDays = state.provisionalHeldWakeDayKeys(calendar: utc)
        XCTAssertFalse(pendingDays.contains(key))
        let pendingRow = DayMetrics(dateKey: key, state: "sleep", restingHR: 55, lnRMSSD: 4, hrvWindowSeconds: 300,
            sleepHours: 1.5, sleepStartUnix: old.startUnix, sleepEndUnix: old.endUnix - 1,
            strain: 6, steps: 900, sleepDurationReliable: true)
        let validRow = DayMetrics(dateKey: key, state: "sleep", restingHR: 50, lnRMSSD: 4.1, hrvWindowSeconds: 300,
            sleepHours: 6, sleepStartUnix: other.startUnix, sleepEndUnix: other.endUnix - 1,
            strain: 8, steps: 1223, sleepDurationReliable: true)
        let pendingSessions = state.provisionalHeldWakeSessions
        XCTAssertTrue(ProvisionalHeldWakeEvaluation.masksDay(pendingRow, primaryPendingDays: pendingDays, pendingSessions: pendingSessions))
        XCTAssertFalse(ProvisionalHeldWakeEvaluation.masksDay(validRow, primaryPendingDays: pendingDays, pendingSessions: pendingSessions))
        XCTAssertFalse(ProvisionalHeldWakeEvaluation.masksDay(validRow, primaryPendingDays: [], pendingSessions: pendingSessions), "HealthKit exact-bound deny must preserve unrelated qualified night")
        let refined = SleepSession(version: waiting.version, sourceStartUnix: waiting.sourceStartUnix,
            startUnix: waiting.startUnix + 60, endUnix: waiting.endUnix, staging: .unavailable,
            heartRate: [], movementBouts: 0, isEdited: false, sourceEndUnix: waiting.sourceEndUnix,
            bandSleepConfirmed: true, timezoneIdentifier: waiting.timezoneIdentifier)
        var decoded = state; decoded.sleepSessions = [refined, other]
        XCTAssertEqual(decoded.unscoredSleepSessionIDs, [waiting.lifecycleID])
        XCTAssertNotEqual(decoded.heldWakeAuthoritySubject(sourceToken: "synthetic-A")?.current, refined)
        let linked = decoded.provisionalHeldWakeBoundSessions
        XCTAssertTrue(ProvisionalHeldWakeEvaluation.masksDay(pendingRow,
            primaryPendingDays: decoded.provisionalHeldWakeDayKeys(calendar: utc), pendingSessions: linked))
        XCTAssertTrue(ProvisionalHeldWakeEvaluation.masksDay(pendingRow, primaryPendingDays: [], pendingSessions: linked),
            "HealthKit must deny exact prior bound of current active pending lifecycle")
        XCTAssertFalse(ProvisionalHeldWakeEvaluation.masksDay(validRow, primaryPendingDays: [], pendingSessions: linked))
        // Inconsistent record metadata cannot create a trusted prior bound.
        decoded.provisionalHeldWakeEvaluations = [.init(sourceToken: "", validated: old, current: waiting, lastValidatedDay: nil)]
        XCTAssertEqual(decoded.provisionalHeldWakeBoundSessions, [refined])
        XCTAssertEqual(decoded.unscoredSleepSessionIDs, [refined.lifecycleID])
        let maskedRows = ProvisionalHeldWakeEvaluation.maskingDays([pendingRow, validRow],
            primaryPendingDays: pendingDays, pendingSessions: pendingSessions)
        XCTAssertEqual(maskedRows, [pendingRow.awaitingHeldWakeEvaluation(), validRow])
        XCTAssertTrue(ProvisionalHeldWakeEvaluation.shouldPersistMorningProjection(summaryChanged: false,
            hasPendingSessions: true, projectionChanged: true))
        XCTAssertFalse(ProvisionalHeldWakeEvaluation.shouldPersistMorningProjection(summaryChanged: false,
            hasPendingSessions: true, projectionChanged: false))
        XCTAssertFalse(ProvisionalHeldWakeEvaluation.shouldPersistMorningProjection(summaryChanged: false,
            hasPendingSessions: false, projectionChanged: true))
        let maskedOld = pendingRow.awaitingHeldWakeEvaluation()
        XCTAssertTrue(DailyAnalysis.replacesSleep(previous: maskedOld, fresh: validRow, coverageStart: other.startUnix,
            coverageEnd: other.endUnix - 1))
        let merged = DailyAnalysis.mergeDay(previous: maskedOld, fresh: validRow, replacesSleep: true)
        XCTAssertEqual(merged.sleepStartUnix, validRow.sleepStartUnix)
        XCTAssertEqual(merged.reliableSleepHours, validRow.reliableSleepHours)
        // Stored record's UTC zone cannot choose the wrong active alias.
        let drift = night(waiting.startUnix, waiting.endUnix, complete: false, zone: "Pacific/Pago_Pago")
        state.sleepSessions = [drift]
        let wake = Date(timeIntervalSince1970: Double(drift.endUnix - 1))
        let expected: Set<String> = [JournalStore.dayKey(for: wake, calendar: utc),
            JournalStore.dayKey(for: wake, calendar: SleepReliabilityV5.wakeDayCalendar(for: drift, fallback: utc))]
        XCTAssertEqual(expected.count, 2)
        XCTAssertEqual(state.provisionalHeldWakeDayKeys(calendar: utc), expected)
        XCTAssertNil(state.heldWakeAuthoritySubject(sourceToken: "synthetic-A"))
    }

    func testConfirmedWakeHoldRejectsMalformedStageableBoundsBeforeDurationArithmetic() {
        let f = confirmedWakeFixture()
        let malformed = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: Int.min, startUnix: Int.min, endUnix: Int.max,
            staging: f.old.staging, heartRate: f.old.heartRate, movementBouts: 0, isEdited: false,
            sourceEndUnix: Int.max, timezoneIdentifier: "UTC")
        guard case .unchanged = SleepSession.restagingConfirmedWake(
            authority: malformed, previous: [malformed], fresh: [f.proposed], samples: f.rows, overrides: [:])
        else { return XCTFail("Invalid stageable persisted bounds must be rejected before isComplete.") }
    }

    func testConfirmedWakeHoldPreservesPositiveReturnAndExplicitEdit() {
        let f = confirmedWakeFixture()
        let rows = f.rows.map { $0.unix >= f.old.endUnix ? confirmedSleepSample($0.unix) : $0 }
        let positive = SleepSession.make(samples: rows, period: f.proposed.sourcePeriod, timezoneIdentifier: "UTC")
        guard case .unchanged = SleepSession.restagingConfirmedWake(authority: f.old, previous: [f.old],
            fresh: [positive], samples: rows, overrides: [:])
        else { return XCTFail("Five minutes of continuous positive sleep retains the existing acceptance.") }
        var resumed = f.proposed
        resumed.resumptionWakeUnix = f.old.endUnix + 60
        guard case .unchanged = SleepSession.restagingConfirmedWake(authority: f.old, previous: [f.old],
            fresh: [resumed], samples: f.rows, overrides: [:])
        else { return XCTFail("Valid corroborated resumption remains eligible.") }
        let edits = [String(f.old.sourceStartUnix): [f.old.startUnix, f.old.endUnix]]
        guard case .unchanged = SleepSession.restagingConfirmedWake(authority: f.old, previous: [f.old],
            fresh: [f.proposed], samples: f.rows, overrides: edits)
        else { return XCTFail("Saved correction remains authoritative.") }
    }

    func testConfirmedWakeReconciliationPrecedesActivityAndStrainInputs() throws {
        let f = confirmedWakeFixture()
        var called = false
        let result = CaptureSummary.make(samples: f.rows, sex: .unspecified, maxHR: 190,
            reconcileConfirmedWake: { _, current in
                called = true
                XCTAssertEqual(current, f.rows)
                return [f.old]
            })
        XCTAssertTrue(called)
        XCTAssertEqual(result.sleepSessions, [f.old])
        let resting = try XCTUnwrap(result.restingHeartRate)
        XCTAssertEqual(result.strain, WhoopDerivedStrain.score(f.rows, excludingSleepPeriods: [f.period],
            restingHR: resting, maxHR: 190))
        XCTAssertEqual(result.activities, ActivityDetect.detect(f.rows, sleepPeriods: [f.period],
            restingHR: resting, maxHR: 190))
    }
}


extension SleepSessionTests {
    func testDiagnosticCSVRowCoverageUsesExactClampedHalfOpenIntervalsAndDistinctSeconds() throws {
        let end = start + 120
        let staging = SleepStaging(
            segments: [SleepStageSegment(startUnix: start, endUnix: start + 30, stage: .light)],
            deepMinutes: 0, lightMinutes: 0.5, remMinutes: 0, wakeMinutes: 0,
            epochs: 1, hrCoverage: 0, reason: nil)
        let night = SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: staging, heartRate: [],
            movementBouts: 0, isEdited: false, sourceEndUnix: end, timezoneIdentifier: "Etc/UTC")
        let rows = [start - 3601, start - 3600, start - 3600, start - 1, start,
                    start + 60, end - 1, end, end + 10799, end + 10800].map { sample($0) }
        let rendered = try SleepDiagnostics.render(samples: rows, session: night,
            preSleepSeconds: 10800, postSleepSeconds: Int.max)
        XCTAssertEqual(rendered.text, try SleepDiagnostics.csv(samples: rows, session: night,
            preSleepSeconds: 10800, postSleepSeconds: Int.max))
        let lines = rendered.text.split(separator: "\n")
        let header = try XCTUnwrap(lines.first).split(separator: ",", omittingEmptySubsequences: false)
        let timeIndex = try XCTUnwrap(header.firstIndex(of: "unix"))
        let stageIndex = try XCTUnwrap(header.firstIndex(of: "estimated_stage"))
        let fields = lines.dropFirst().map { $0.split(separator: ",", omittingEmptySubsequences: false) }
        XCTAssertEqual(fields.compactMap { Int($0[timeIndex]) },
                       [start - 3600, start - 3600, start - 1, start, start + 60, end - 1, end, end + 10799],
                       "Coverage must not deduplicate, extend or otherwise change the legacy CSV.")
        XCTAssertTrue(fields.filter { (Int($0[timeIndex]) ?? 0) < start || (Int($0[timeIndex]) ?? 0) >= end }
            .allSatisfy { $0[stageIndex].isEmpty })
        let c = rendered.coverage
        XCTAssertEqual(c.requestedPreSeconds, 10800)
        XCTAssertEqual(c.requestedPostSeconds, Int.max)
        XCTAssertEqual(c.recordedTimezoneIdentifier, "Etc/UTC")
        XCTAssertEqual(c.pre.startUnix, start - 3600)
        XCTAssertEqual(c.pre.endExclusiveUnix, start)
        XCTAssertEqual(c.pre.intervalSeconds, 3600)
        XCTAssertEqual(c.pre.observedTimestampSeconds, 2)
        XCTAssertEqual(c.pre.secondsWithoutRetainedRows, 3598)
        XCTAssertEqual(c.pre.firstObservedUnix, start - 3600)
        XCTAssertEqual(c.pre.lastObservedUnix, start - 1)
        XCTAssertEqual(c.saved.startUnix, start)
        XCTAssertEqual(c.saved.endExclusiveUnix, end)
        XCTAssertEqual(c.saved.intervalSeconds, 120)
        XCTAssertEqual(c.saved.observedTimestampSeconds, 3)
        XCTAssertEqual(c.saved.secondsWithoutRetainedRows, 117)
        XCTAssertEqual(c.saved.firstObservedUnix, start)
        XCTAssertEqual(c.saved.lastObservedUnix, end - 1)
        XCTAssertEqual(c.post.startUnix, end)
        XCTAssertEqual(c.post.endExclusiveUnix, end + 10800)
        XCTAssertEqual(c.post.intervalSeconds, 10800)
        XCTAssertEqual(c.post.observedTimestampSeconds, 2)
        XCTAssertEqual(c.post.secondsWithoutRetainedRows, 10798)
        XCTAssertEqual(c.post.firstObservedUnix, end)
        XCTAssertEqual(c.post.lastObservedUnix, end + 10799)
        XCTAssertEqual(c.pre.observedTimestampSeconds + c.saved.observedTimestampSeconds
            + c.post.observedTimestampSeconds, Set(fields.compactMap { Int($0[timeIndex]) }).count)
    }

    func testDiagnosticCSVRowCoverageReportsEmptyContextAndUnknownZoneWithoutInventingRows() throws {
        let end = start + 60
        let night = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: end,
            staging: .unavailable, heartRate: [], movementBouts: 0,
            isEdited: false, sourceEndUnix: end, timezoneIdentifier: nil)
        let rendered = try SleepDiagnostics.render(samples: [sample(start + 1)], session: night,
            preSleepSeconds: 1800, postSleepSeconds: 10800)
        XCTAssertNil(rendered.coverage.recordedTimezoneIdentifier)
        XCTAssertEqual(rendered.coverage.pre.intervalSeconds, 1800)
        XCTAssertEqual(rendered.coverage.pre.observedTimestampSeconds, 0)
        XCTAssertEqual(rendered.coverage.pre.secondsWithoutRetainedRows, 1800)
        XCTAssertNil(rendered.coverage.pre.firstObservedUnix)
        XCTAssertNil(rendered.coverage.pre.lastObservedUnix)
        XCTAssertEqual(rendered.coverage.saved.observedTimestampSeconds, 1)
        XCTAssertEqual(rendered.coverage.saved.secondsWithoutRetainedRows, 59)
        XCTAssertEqual(rendered.coverage.post.intervalSeconds, 10800)
        XCTAssertEqual(rendered.coverage.post.observedTimestampSeconds, 0)
        XCTAssertEqual(rendered.coverage.post.secondsWithoutRetainedRows, 10800)
        XCTAssertNil(rendered.coverage.post.firstObservedUnix)
        XCTAssertNil(rendered.coverage.post.lastObservedUnix)
        XCTAssertEqual(rendered.text.split(separator: "\n").count, 2)
        XCTAssertThrowsError(try SleepDiagnostics.render(samples: [], session: night,
            preSleepSeconds: 1800, postSleepSeconds: 10800))
    }

    func testDiagnosticCSVWithCoverageWritesOnlyTheExactLegacyCSVBytes() throws {
        let end = start + 60
        let staging = SleepStaging(
            segments: [SleepStageSegment(startUnix: start, endUnix: end, stage: .light)],
            deepMinutes: 0, lightMinutes: 1, remMinutes: 0, wakeMinutes: 0,
            epochs: 2, hrCoverage: 0, reason: nil)
        let session = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: end, staging: staging,
            heartRate: [], movementBouts: 0, isEdited: false, sourceEndUnix: end,
            timezoneIdentifier: "Etc/UTC")
        let rows = [sample(start)]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let header = "window_start_unix,window_end_unix,algorithm_version,unix,record_index,subsec_q15,heart_rate_bpm,rr_ms,dynamic_accel_g,gravity_x_g,gravity_y_g,gravity_z_g,band_state,hr_quality_flags,estimated_stage,skin_temp_c,temp_aux1_c,temp_aux2_c,spo2_candidate_raw,spo2_candidate_pct,spo2_candidate_kind,cardiac_flags,signal_quality_log_variance,step_motion_counter,activity_class,wearing"
        let fields = [String(start), String(end), String(SleepSession.algorithmVersion), String(start),
                      String(start), "0", "55", "", "0.01", "0.0", "0.0", "1.0", "", "", "light",
                      "", "", "", "", "", "absent", "", "", "", "0", "1"]
        let expected = header + "\n" + fields.joined(separator: ",") + "\n"
        let exported = try SleepDiagnostics.writeWithCoverage(samples: rows, session: session,
            directory: directory, preSleepSeconds: 1800, postSleepSeconds: 10800)
        XCTAssertEqual(try Data(contentsOf: exported.url), Data(expected.utf8))
        XCTAssertEqual(try SleepDiagnostics.csv(samples: rows, session: session,
            preSleepSeconds: 1800, postSleepSeconds: 10800), expected)
        XCTAssertEqual(exported.coverage.saved.observedTimestampSeconds, 1)
        XCTAssertEqual(exported.coverage.saved.secondsWithoutRetainedRows, 59)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [exported.url.lastPathComponent])
        XCTAssertEqual(exported.url.pathExtension, "csv")
        XCTAssertThrowsError(try SleepDiagnostics.writeWithCoverage(samples: [], session: session,
            directory: directory, preSleepSeconds: 1800, postSleepSeconds: 10800))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [exported.url.lastPathComponent],
            "A failed render must not publish a second file or a coverage-only artifact.")
    }
}


extension SleepSessionTests {
    func testDiagnosticCSVPresentationRequiresLiveMatchingRequestAndExactSavedSession() {
        let end = start + 60
        let selected = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: end, staging: .unavailable,
            heartRate: [], movementBouts: 0, isEdited: false, sourceEndUnix: end,
            timezoneIdentifier: "Etc/UTC")
        // Same lifecycle and boundaries, but a changed stored night is not
        // the exact saved-session snapshot for the previous CSV.
        var changed = selected
        changed.bandSleepConfirmed = true
        XCTAssertEqual(changed.lifecycleID, selected.lifecycleID)
        XCTAssertNotEqual(changed, selected)
        let request = SleepDiagnostics.PresentationRequest(id: UUID())
        let otherRequest = SleepDiagnostics.PresentationRequest(id: UUID())
        XCTAssertTrue(request.permitsPublication(current: request, requestedSession: selected,
                                                  selectedSession: selected, cancelled: false))
        XCTAssertFalse(request.permitsPublication(current: request, requestedSession: selected,
                                                   selectedSession: selected, cancelled: true))
        XCTAssertFalse(request.permitsPublication(current: request, requestedSession: selected,
                                                   selectedSession: changed, cancelled: false))
        XCTAssertFalse(request.permitsPublication(current: request, requestedSession: selected,
                                                   selectedSession: nil, cancelled: false))
        XCTAssertFalse(request.permitsPublication(current: nil, requestedSession: selected,
                                                   selectedSession: selected, cancelled: false))
        XCTAssertFalse(request.permitsPublication(current: otherRequest, requestedSession: selected,
                                                   selectedSession: selected, cancelled: false))
        var invalidated = request
        invalidated.invalidate()
        XCTAssertEqual(invalidated.id, request.id)
        XCTAssertFalse(invalidated.isCurrent)
        XCTAssertFalse(request.permitsPublication(current: invalidated, requestedSession: selected,
                                                   selectedSession: selected, cancelled: false))
        XCTAssertFalse(invalidated.permitsPublication(current: request, requestedSession: selected,
                                                       selectedSession: selected, cancelled: false))
        XCTAssertTrue(otherRequest.permitsPublication(current: otherRequest, requestedSession: selected,
                                                       selectedSession: selected, cancelled: false))
    }
}

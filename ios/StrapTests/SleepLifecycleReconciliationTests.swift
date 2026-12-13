import XCTest
@testable import Strap

final class SleepLifecycleReconciliationTests: XCTestCase {
    func testPrematureTerminationReconcilesWhenDelayedHistoryExtendsNight() {
        var lifecycle = SleepLifecycleSnapshot()
        let start = 1_795_200_000
        let prematureEnd = start + 3_900 // ~1h5m premature end
        let fullEnd = start + 7 * 3_600

        lifecycle.confirm(sessionID: "\(start)-\(prematureEnd)", startUnix: start)
        lifecycle.observeProvisionalWake(sessionID: "\(start)-\(prematureEnd)")
        lifecycle.end(sessionID: "\(start)-\(prematureEnd)", at: prematureEnd)
        lifecycle.finishProcessing(sessionID: "\(start)-\(prematureEnd)", hasJournalQuestions: true)
        XCTAssertEqual(lifecycle.phase, .journalPending)

        let extended = SleepPeriod(
            startUnix: start, endUnix: fullEnd - 1,
            quietFraction: 0.98, meanHR: 64, wakeEvents: 1
        )
        let reconciled = lifecycle.reconcileAutomaticExtension(
            extended, id: "\(start)-\(fullEnd)", isEdited: false, isOngoing: false
        )
        XCTAssertTrue(reconciled)
        XCTAssertEqual(lifecycle.phase, .processing)
        XCTAssertEqual(lifecycle.sessionID, "\(start)-\(fullEnd)")
        XCTAssertEqual(lifecycle.endedAtUnix, fullEnd)
        XCTAssertFalse(lifecycle.journalPresented)

        lifecycle.finishProcessing(sessionID: "\(start)-\(fullEnd)", hasJournalQuestions: true)
        XCTAssertEqual(lifecycle.phase, .journalPending)
    }

    func testLateOnsetShiftReconcilesAndOngoingNightReopensToDetected() {
        var lifecycle = SleepLifecycleSnapshot()
        let lateStart = 1_795_203_600
        let earlyStart = lateStart - 2_400
        let firstEnd = lateStart + 4_200
        let ongoingEnd = lateStart + 10_800

        lifecycle.confirm(sessionID: "\(lateStart)-\(firstEnd)", startUnix: lateStart)
        lifecycle.end(sessionID: "\(lateStart)-\(firstEnd)", at: firstEnd)
        lifecycle.finishProcessing(sessionID: "\(lateStart)-\(firstEnd)", hasJournalQuestions: false)
        XCTAssertEqual(lifecycle.phase, .completed)

        let shifted = SleepPeriod(
            startUnix: earlyStart, endUnix: ongoingEnd - 1,
            quietFraction: 0.97, meanHR: 63, wakeEvents: 0
        )
        let reconciled = lifecycle.reconcileAutomaticExtension(
            shifted, id: "\(earlyStart)-\(ongoingEnd)", isEdited: false, isOngoing: true
        )
        XCTAssertTrue(reconciled)
        XCTAssertEqual(lifecycle.phase, .detected)
        XCTAssertEqual(lifecycle.confirmedStartUnix, earlyStart)
        XCTAssertNil(lifecycle.endedAtUnix)
        XCTAssertEqual(lifecycle.sessionID, "\(earlyStart)-\(ongoingEnd)")
    }

    func testCorrectedOnsetUpdatesCompletedNightWithoutReopeningJournal() {
        var lifecycle = SleepLifecycleSnapshot()
        let start = 1_700_000_000
        let end = start + 6 * 3600
        let originalID = "\(start)-\(end)"
        lifecycle.confirm(sessionID: originalID, startUnix: start)
        lifecycle.end(sessionID: originalID, at: end)
        lifecycle.finishProcessing(sessionID: originalID, hasJournalQuestions: true)
        lifecycle.acknowledgeJournal(sessionID: originalID)

        let correctedStart = start + 35 * 60
        let corrected = SleepPeriod(startUnix: correctedStart, endUnix: end - 1,
                                    quietFraction: 0.96, meanHR: 62, wakeEvents: 1)
        let correctedID = "\(correctedStart)-\(end)"
        XCTAssertFalse(lifecycle.reconcileAutomaticExtension(corrected, id: correctedID,
                                                             isEdited: false, isOngoing: true))
        XCTAssertTrue(lifecycle.reconcileAutomaticExtension(corrected, id: correctedID,
                                                            isEdited: false, isOngoing: false))
        XCTAssertEqual(lifecycle.phase, .completed)
        XCTAssertEqual(lifecycle.sessionID, correctedID)
        XCTAssertEqual(lifecycle.confirmedStartUnix, correctedStart)
        XCTAssertEqual(lifecycle.endedAtUnix, end)
        XCTAssertTrue(lifecycle.journalPresented)
        XCTAssertFalse(lifecycle.reconcileAutomaticExtension(corrected, id: correctedID,
                                                             isEdited: false, isOngoing: false))
    }

    func testEditedWakeBoundaryIsNeverOverriddenByAutomaticExtension() {
        var lifecycle = SleepLifecycleSnapshot()
        let start = 1_795_200_000
        let manualEnd = start + 5 * 3_600
        let extendedEnd = start + 8 * 3_600

        lifecycle.confirm(sessionID: "\(start)-\(manualEnd)", startUnix: start)
        lifecycle.end(sessionID: "\(start)-\(manualEnd)", at: manualEnd, resultingSessionID: "\(start)-\(manualEnd)")
        lifecycle.finishProcessing(sessionID: "\(start)-\(manualEnd)", hasJournalQuestions: false)

        let extended = SleepPeriod(
            startUnix: start, endUnix: extendedEnd - 1,
            quietFraction: 0.98, meanHR: 62, wakeEvents: 0
        )
        XCTAssertFalse(
            lifecycle.reconcileAutomaticExtension(
                extended, id: "\(start)-\(extendedEnd)", isEdited: true, isOngoing: false
            )
        )
        XCTAssertEqual(lifecycle.endedAtUnix, manualEnd)
        XCTAssertEqual(lifecycle.phase, .completed)
    }

    func testSeparateSubsequentNightDoesNotTriggerExtensionReconciliation() {
        var lifecycle = SleepLifecycleSnapshot()
        let night1Start = 1_795_100_000
        let night1End = night1Start + 7 * 3_600
        let night2Start = night1End + 16 * 3_600
        let night2End = night2Start + 7 * 3_600

        lifecycle.confirm(sessionID: "\(night1Start)-\(night1End)", startUnix: night1Start)
        lifecycle.end(sessionID: "\(night1Start)-\(night1End)", at: night1End)
        lifecycle.finishProcessing(sessionID: "\(night1Start)-\(night1End)", hasJournalQuestions: false)

        let nextNight = SleepPeriod(
            startUnix: night2Start, endUnix: night2End - 1,
            quietFraction: 0.98, meanHR: 64, wakeEvents: 0
        )
        XCTAssertFalse(
            lifecycle.reconcileAutomaticExtension(
                nextNight, id: "\(night2Start)-\(night2End)", isEdited: false, isOngoing: true
            )
        )
        lifecycle.confirm(sessionID: "\(night2Start)-\(night2End)", startUnix: night2Start)
        XCTAssertEqual(lifecycle.phase, .detected)
        XCTAssertEqual(lifecycle.confirmedStartUnix, night2Start)
    }

    func testCaptureSummaryMakeForwardsSleepTraceSink() {
        let base = 1_795_200_000
        var samples: [V18Sample] = []
        for offset in 0..<1800 {
            let header = BandRecordHeader(
                version: 18, flags: 128, recordIndex: UInt32(offset),
                unix: UInt32(base + offset), subsecQ15: 0
            )
            samples.append(V18Sample(
                header: header,
                heartRate: 92,
                rrIntervalsMS: [650],
                dynamicAccelG: 0.25,
                sleepState: 0
            ))
        }
        for offset in 1800..<9000 {
            let header = BandRecordHeader(
                version: 18, flags: 128, recordIndex: UInt32(offset),
                unix: UInt32(base + offset), subsecQ15: 0
            )
            samples.append(V18Sample(
                header: header,
                heartRate: 60,
                rrIntervalsMS: [1000],
                dynamicAccelG: 0.005,
                sleepState: 2
            ))
        }

        var gates: [String] = []
        let summary = CaptureSummary.make(
            samples: samples,
            sex: .male,
            maxHR: 190,
            sleepTraceSink: { trace in
                if let gate = trace["gate"] as? String { gates.append(gate) }
            }
        )
        XCTAssertFalse(summary.sleepPeriods.isEmpty)
        XCTAssertTrue(gates.contains("hrConfirm"))
    }
}

final class HomeProvisionalSleepNoticeTests: XCTestCase {
    func testSavedWakeConfirmationBelongsToTheExactCanonicalSession() throws {
        let midnight = try XCTUnwrap(Calendar.current.date(from: DateComponents(
            year: 2026, month: 10, day: 18, hour: 0)))
        let end = Int(midnight.timeIntervalSince1970)
        let start = end - 68 * 60
        let source = SleepPeriod(startUnix: start, endUnix: end - 1,
                                 quietFraction: 1, meanHR: 55, wakeEvents: 0)
        let partial = SleepSession.make(samples: [], period: source)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [partial]
        XCTAssertTrue(summary.latestSleepWakePending)
        summary.confirmedWakeSessionID = partial.lifecycleID
        XCTAssertFalse(summary.latestSleepWakePending)
        XCTAssertTrue(summary.latestSleepOnsetPending)
        XCTAssertTrue(summary.latestSleepPublicationPending)
        summary.confirmedOnsetSessionID = partial.lifecycleID
        XCTAssertFalse(summary.latestSleepPublicationPending)
        let extended = SleepPeriod(startUnix: start, endUnix: end + 3600,
                                   quietFraction: 1, meanHR: 55, wakeEvents: 0)
        summary.sleepSessions = [SleepSession.make(samples: [], period: extended)]
        let reloaded = try JSONDecoder().decode(CaptureSummary.self, from: JSONEncoder().encode(summary))
        XCTAssertTrue(reloaded.latestSleepWakePending)
        summary.sleepSessions = [SleepSession.make(samples: [], period: source, correctedTimes: [start, end - 60])]
        XCTAssertFalse(summary.latestSleepWakePending)
    }

    func testResumeFromDetectedIsIdempotentForOngoingSleep() {
        var lifecycle = SleepLifecycleSnapshot()
        let start = 1_795_200_000
        let end = start + 7 * 3_600

        lifecycle.confirm(sessionID: "\(start)-\(end)", startUnix: start)
        XCTAssertEqual(lifecycle.phase, .detected)

        // resume() from .detected (ongoing sleep) must keep it in .detected.
        lifecycle.resume(sessionID: "\(start)-\(end)")
        XCTAssertEqual(lifecycle.phase, .detected)
        XCTAssertEqual(lifecycle.sessionID, "\(start)-\(end)")
    }

    func testResumeRejectsWrongSessionID() {
        var lifecycle = SleepLifecycleSnapshot()
        let start = 1_795_200_000
        let end = start + 7 * 3_600

        lifecycle.confirm(sessionID: "\(start)-\(end)", startUnix: start)
        lifecycle.observeProvisionalWake(sessionID: "\(start)-\(end)")
        XCTAssertEqual(lifecycle.phase, .provisionalWake)

        // resume() with a different session ID must be rejected.
        lifecycle.resume(sessionID: "different-session")
        XCTAssertEqual(lifecycle.phase, .provisionalWake)
        XCTAssertEqual(lifecycle.sessionID, "\(start)-\(end)")
    }

    func testConfirmFromProvisionalWakeStartsNewSession() {
        var lifecycle = SleepLifecycleSnapshot()
        let start1 = 1_795_200_000
        let end1 = start1 + 7 * 3_600
        let start2 = end1 + 3_600 // next night, after previous end
        let end2 = start2 + 7 * 3_600

        lifecycle.confirm(sessionID: "\(start1)-\(end1)", startUnix: start1)
        lifecycle.observeProvisionalWake(sessionID: "\(start1)-\(end1)")
        XCTAssertEqual(lifecycle.phase, .provisionalWake)

        // confirm() a new session from .provisionalWake should succeed.
        lifecycle.confirm(sessionID: "\(start2)-\(end2)", startUnix: start2)
        XCTAssertEqual(lifecycle.phase, .detected)
        XCTAssertEqual(lifecycle.sessionID, "\(start2)-\(end2)")
        XCTAssertEqual(lifecycle.confirmedStartUnix, start2)
        XCTAssertNil(lifecycle.endedAtUnix)
    }

    func testConfirmFromProvisionalWakeRejectsOverlappingSession() {
        var lifecycle = SleepLifecycleSnapshot()
        let start = 1_795_200_000
        let end = start + 7 * 3_600

        lifecycle.confirm(sessionID: "\(start)-\(end)", startUnix: start)
        lifecycle.observeProvisionalWake(sessionID: "\(start)-\(end)")
        XCTAssertEqual(lifecycle.phase, .provisionalWake)

        // confirm() the same session (overlapping) should be rejected.
        lifecycle.confirm(sessionID: "\(start)-\(end)", startUnix: start)
        XCTAssertEqual(lifecycle.phase, .provisionalWake)
    }

    func testOngoingSleepStaysInDetectedNotProvisionalWake() {
        // Simulates syncSleepLifecycle behavior: when isOngoing is true,
        // resume() keeps the lifecycle in .detected and observeProvisionalWake()
        // is not called.
        var lifecycle = SleepLifecycleSnapshot()
        let start = 1_795_200_000
        let end = start + 7 * 3_600

        lifecycle.confirm(sessionID: "\(start)-\(end)", startUnix: start)
        XCTAssertEqual(lifecycle.phase, .detected)

        // resume() only (no observeProvisionalWake) for ongoing sleep.
        lifecycle.resume(sessionID: "\(start)-\(end)")
        XCTAssertEqual(lifecycle.phase, .detected)
        XCTAssertNil(lifecycle.endedAtUnix)
    }

    func testPrematureFinalizationPreventedWhenOngoing() {
        var lifecycle = SleepLifecycleSnapshot()
        let start = 1_795_200_000
        let end = start + 7 * 3_600

        lifecycle.confirm(sessionID: "\(start)-\(end)", startUnix: start)
        lifecycle.observeProvisionalWake(sessionID: "\(start)-\(end)")
        XCTAssertEqual(lifecycle.phase, .provisionalWake)

        // resume() moves back to .detected; end() is not called,
        // so the night is not prematurely finalized.
        lifecycle.resume(sessionID: "\(start)-\(end)")
        XCTAssertEqual(lifecycle.phase, .detected)
        XCTAssertNil(lifecycle.endedAtUnix)
    }
}

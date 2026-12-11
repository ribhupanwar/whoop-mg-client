import XCTest
@testable import Strap

final class HistoryProgressTests: XCTestCase {
    func testInitialHistoryTimeoutDistinguishesSubscriptionQueueAndFirstFrame() {
        let start = Date(timeIntervalSince1970: 1000)
        func timeout(_ elapsed: TimeInterval, queued: TimeInterval? = nil,
                     written: TimeInterval? = nil, accepted: TimeInterval? = nil) -> HistorySyncPolicy.InitialDrainTimeout? {
            HistorySyncPolicy.initialDrainTimeout(
                now: start.addingTimeInterval(elapsed), startedAt: start,
                queuedAt: queued.map { start.addingTimeInterval($0) },
                writtenAt: written.map { start.addingTimeInterval($0) },
                firstFrameSeconds: 25, acceptedAt: accepted.map { start.addingTimeInterval($0) })
        }
        XCTAssertNil(timeout(24.9))
        XCTAssertEqual(timeout(25), .notificationReadiness)

        // A subscription confirmed at 24s is allowed to queue the request.
        // The old drain-start deadline would falsely report no history here.
        XCTAssertNil(timeout(25, queued: 24))
        XCTAssertNil(timeout(83.9, queued: 24))
        XCTAssertEqual(timeout(84, queued: 24), .commandWrite)

        // The actual ATT completion is the start of the full 25-second
        // first-frame window, even after a delayed queue/write.
        XCTAssertNil(timeout(79, queued: 24, written: 70))
        XCTAssertNil(timeout(94.9, queued: 24, written: 70))
        XCTAssertEqual(timeout(95, queued: 24, written: 70), .firmwareResponse)
        XCTAssertNil(timeout(104.9, queued: 24, written: 70, accepted: 80))
        XCTAssertEqual(timeout(105, queued: 24, written: 70, accepted: 80), .firstFrame)
    }

    func testRecoveryWaitsForMatchingAbortResponseAndATTWrite() {
        var abort = HistoryCommandExchange(sequence: 42)
        XCTAssertFalse(abort.receive(sequence: 41, success: true))
        XCTAssertTrue(abort.receive(sequence: 42, success: true))
        XCTAssertFalse(abort.isConfirmed)
        XCTAssertFalse(abort.receive(sequence: 42, success: false))
        abort.noteWrite()
        XCTAssertTrue(abort.isConfirmed)

        var rejected = HistoryCommandExchange(sequence: 43)
        rejected.noteWrite()
        XCTAssertTrue(rejected.receive(sequence: 43, success: false))
        XCTAssertFalse(rejected.isConfirmed)
    }

    func testHistoricalTrimAcknowledgementNeedsFirmwareSuccessAfterATTWrite() {
        var exchange = HistoryCommandExchange(sequence: 27)
        exchange.noteWrite()
        XCTAssertFalse(exchange.isConfirmed)
        XCTAssertFalse(exchange.receive(sequence: 26, success: true))
        XCTAssertFalse(exchange.isConfirmed)
        XCTAssertTrue(exchange.receive(sequence: 27, success: true))
        XCTAssertTrue(exchange.isConfirmed)
        XCTAssertFalse(exchange.receive(sequence: 27, success: true))
    }

    func testProgressHasNoInventedFractionBeforeWorkAndReportsStalls() {
        let began = Date(timeIntervalSince1970: 1000)
        let preparing = HistoryProgress(stage: .preparing, completed: 0, total: 0, reused: 0,
                                        startedAt: began, lastStepAt: began)
        XCTAssertNil(preparing.fraction)
        XCTAssertTrue(preparing.detail(now: began.addingTimeInterval(120)).contains("Last progress 120s ago"))
        let days = HistoryProgress(stage: .days, completed: 3, total: 6, reused: 0,
                                  startedAt: began, lastStepAt: began.addingTimeInterval(30))
        XCTAssertEqual(days.fraction, 0.5)
        XCTAssertTrue(days.detail(now: began.addingTimeInterval(30)).contains("about 1 min left"))
        let cached = HistoryProgress(stage: .days, completed: 3, total: 6, reused: 3,
                                    startedAt: began, lastStepAt: began.addingTimeInterval(30))
        XCTAssertFalse(cached.detail(now: began.addingTimeInterval(30)).contains("left"))
    }
    func testIncompleteNightResumesDespiteForegroundCooldown() {
        // Regression: a timed-out drain persisted an incomplete night whose
        // saved wake (06:08) preceded the real end (06:38). The foreground
        // cooldown must not suppress the recovery attempt on resume.
        let last = Date(timeIntervalSince1970: 1000)
        let justAttempted = last // 0s since last attempt: cooldown would block
        XCTAssertTrue(HistorySyncPolicy.shouldResumeIncompleteForeground(
            hasIncompleteHistory: true, now: justAttempted, lastAttempt: last))
        // Without an incomplete night, the foreground cooldown still applies.
        XCTAssertFalse(HistorySyncPolicy.shouldResumeIncompleteForeground(
            hasIncompleteHistory: false, now: justAttempted, lastAttempt: last))
        // After the cooldown elapses, a normal foreground sync resumes anyway.
        XCTAssertTrue(HistorySyncPolicy.shouldResumeIncompleteForeground(
            hasIncompleteHistory: false, now: last.addingTimeInterval(90), lastAttempt: last))
    }
    func testFirstEndSleepRefreshesStaleHistoryButNeverDuplicatesRecentPulls() {
        let now = Date(timeIntervalSince1970: 10_000)
        func due(_ tail: Int?, _ attempt: TimeInterval?, acknowledged: Bool = false) -> Bool {
            HistorySyncPolicy.shouldRefreshForManualSleepEnd(
                now: now, latestRetainedUnix: tail,
                lastAttempt: attempt.map { now.addingTimeInterval(-$0) },
                alreadyAcknowledged: acknowledged
            )
        }
        XCTAssertTrue(due(9_000, 91))
        XCTAssertTrue(due(9_910, 90))
        XCTAssertTrue(due(nil, nil))
        XCTAssertFalse(due(9_911, 91))
        XCTAssertFalse(due(10_001, 91))
        XCTAssertFalse(due(9_000, 89))
        XCTAssertFalse(due(nil, 0))
        XCTAssertFalse(due(9_000, nil, acknowledged: true))
    }

    func testAutomaticSyncBackoffNeverDelaysManualOrForegroundSync() {
        let last = Date(timeIntervalSince1970: 1000)
        XCTAssertFalse(HistorySyncPolicy.shouldSync(now: last.addingTimeInterval(899), lastAttempt: last))
        XCTAssertTrue(HistorySyncPolicy.shouldSync(now: last.addingTimeInterval(900), lastAttempt: last))
        XCTAssertFalse(HistorySyncPolicy.shouldSync(now: last.addingTimeInterval(900), lastAttempt: last, emptyStreak: 8))
        XCTAssertTrue(HistorySyncPolicy.shouldSync(now: last.addingTimeInterval(3600), lastAttempt: last, emptyStreak: 8))
        XCTAssertTrue(HistorySyncPolicy.shouldSync(now: last, lastAttempt: last, manual: true, emptyStreak: 8))
        XCTAssertTrue(HistorySyncPolicy.shouldSync(now: last.addingTimeInterval(90), lastAttempt: last,
                                                 foreground: true, emptyStreak: 8))
        XCTAssertTrue(HistorySyncPolicy.shouldSync(now: last, lastAttempt: nil))
    }
    func testBacklogContinuationRequiresProgressAndHasHardStop() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertTrue(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 8000, previous: 7000, attempts: 0, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: false, sealedAndAcknowledged: true, newestInserted: 8000, previous: 7000, attempts: 0, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 8000, previous: 8000, attempts: 0, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: nil, previous: 7000, attempts: 0, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 8000, previous: 7000, attempts: HistorySyncPolicy.maximumContinuationAttempts, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 9900, previous: 7000, attempts: 0, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 11_000, previous: 7000, attempts: 0, now: now))
    }
    func testClockLossRequiresSynchronizationFromTheSameBand() {
        let first = UUID()
        let second = UUID()
        var gate = HistoryClockGate()
        let originalRevision = gate.revision
        gate.noteLoss(on: first)
        XCTAssertNotEqual(gate.revision, originalRevision)
        XCTAssertFalse(gate.permitsHistory(on: first))
        XCTAssertTrue(gate.permitsHistory(on: second))
        gate.noteLoss(on: second)
        XCTAssertFalse(gate.permitsHistory(on: first))
        XCTAssertFalse(gate.permitsHistory(on: second))
        gate.noteSynchronization(on: second)
        XCTAssertTrue(gate.permitsHistory(on: second))
        XCTAssertFalse(gate.permitsHistory(on: first))
        gate.noteSynchronization(on: first)
        XCTAssertTrue(gate.permitsHistory(on: first))
        XCTAssertNotEqual(gate.revision, originalRevision, "Old continuation work stays invalid after RTC recovery")
    }
    func testContinuationBeyondOldThreePassLimitStillRequiresProgress() {
        let now = Date(timeIntervalSince1970: 50_000)
        XCTAssertTrue(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true,
            newestInserted: 8_000, previous: 7_000, attempts: 3, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true,
            newestInserted: 8_000, previous: 8_000, attempts: 3, now: now))
    }

    func testContinuationRequiresASealedAndAcknowledgedPass() {
        let now = Date(timeIntervalSince1970: 50_000)
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: false,
            newestInserted: 2_000, previous: 1_000, attempts: 0, now: now))
    }

    func testContinuationBudgetRemainsBoundedWhileDurableRowsAdvance() {
        let now = Date(timeIntervalSince1970: 50_000)
        var frontier: Int? = 1_000
        for attempt in 0..<HistorySyncPolicy.maximumContinuationAttempts {
            let committed = 2_000 + attempt * 1_000
            XCTAssertTrue(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: committed,
                previous: frontier, attempts: attempt, now: now))
            frontier = committed
        }
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 2_000 + HistorySyncPolicy.maximumContinuationAttempts * 1_000,
            previous: frontier, attempts: HistorySyncPolicy.maximumContinuationAttempts, now: now))
    }
}

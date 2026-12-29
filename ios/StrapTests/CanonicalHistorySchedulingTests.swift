import Foundation
import XCTest
#if canImport(Strap)
@testable import Strap
#endif

final class CanonicalHistorySchedulingTests: XCTestCase {
    private let peer = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private func identity(peer: UUID? = nil, connection: UInt64 = 5,
                          generation: Int = 8, clock: Int = 2) -> ForegroundHistoryIntent.ReceiptIdentity {
        .init(peer: peer ?? self.peer, connectionGeneration: connection,
              historyGeneration: generation, clockRevision: clock)
    }
    private func receipt(at completed: TimeInterval = 100) -> ForegroundHistoryIntent.CleanReceipt {
        .init(identity: identity(), completedUptime: completed)
    }

    func testActualWorkerOwnerCannotBeReplacedOrReleasedByAnotherRequest() {
        var lease = CanonicalHistoryWorkerLease()
        XCTAssertFalse(lease.isActive)
        XCTAssertTrue(lease.acquire(request: 23))
        XCTAssertFalse(lease.acquire(request: 24))
        XCTAssertFalse(lease.release(request: 24))
        XCTAssertEqual(lease.owner, 23)
        // A UI edit or generation supersession does not release physical ownership.
        XCTAssertTrue(lease.release(request: 23))
        XCTAssertFalse(lease.release(request: 23))
        XCTAssertTrue(lease.acquire(request: 24))
        XCTAssertFalse(lease.release(request: 23))
        XCTAssertEqual(lease.owner, 24)
        XCTAssertTrue(lease.release(request: 24))
        XCTAssertFalse(lease.isActive)
    }

    func testActualSerialFenceWaitsForWorkerAndEarlierResultCallback() {
        let worker = DispatchQueue(label: "synthetic.worker")
        let callback = DispatchQueue(label: "synthetic.result")
        let workerEntered = DispatchSemaphore(value: 0)
        let resultEntered = DispatchSemaphore(value: 0)
        let workerMayReturn = DispatchSemaphore(value: 0)
        let resultMayReturn = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)
        defer { workerMayReturn.signal(); resultMayReturn.signal() }
        worker.async {
            callback.async {
                resultEntered.signal()
                _ = resultMayReturn.wait(timeout: .now() + 5)
            }
            CanonicalHistoryWorkerLease.enqueueReleaseFence(on: worker, callbackQueue: callback) {
                released.signal()
            }
            workerEntered.signal()
            _ = workerMayReturn.wait(timeout: .now() + 5)
        }
        XCTAssertEqual(workerEntered.wait(timeout: .now() + 1), .success)
        XCTAssertEqual(resultEntered.wait(timeout: .now() + 1), .success)
        XCTAssertEqual(released.wait(timeout: .now() + 0.03), .timedOut)
        workerMayReturn.signal()
        XCTAssertEqual(released.wait(timeout: .now() + 0.03), .timedOut)
        resultMayReturn.signal()
        XCTAssertEqual(released.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(released.wait(timeout: .now() + 0.03), .timedOut)
    }

    func testForegroundIntentUsesFixedReceiptDeadlineAcrossBounces() {
        var intent = ForegroundHistoryIntent()
        let initial = Date(timeIntervalSince1970: 1_790_000_000)
        XCTAssertTrue(intent.activate(at: initial))
        let bound = 100 + HistorySyncPolicy.foregroundSeconds
        for now in [100.0, 125.0, 170.0, bound - 0.01] {
            intent.sceneBecameInactive()
            XCTAssertTrue(intent.activate(at: initial.addingTimeInterval(now)))
            XCTAssertEqual(intent.pendingAt, initial)
            XCTAssertEqual(intent.deferralDeadline(nowUptime: now, receipt: receipt(),
                currentIdentity: identity(), clean: true, canonicalWorkPending: true), bound)
        }
        XCTAssertNil(intent.deferralDeadline(nowUptime: bound, receipt: receipt(),
            currentIdentity: identity(), clean: true, canonicalWorkPending: true))
        // Actual normal beginDrain consumes exactly once, not the hold decision.
        XCTAssertEqual(intent.beginDrain(), initial)
        XCTAssertNil(intent.beginDrain())
    }

    func testUnknownOrDifferentAuthenticatedReceiptAndUnsafeWorkNeverHold() {
        var intent = ForegroundHistoryIntent()
        XCTAssertTrue(intent.activate(at: Date()))
        for mismatch in [nil, identity(peer: UUID()), identity(connection: 6),
                         identity(generation: 9), identity(clock: 3)] {
            XCTAssertNil(intent.deferralDeadline(nowUptime: 110, receipt: receipt(),
                currentIdentity: mismatch, clean: true, canonicalWorkPending: true))
        }
        XCTAssertNil(intent.deferralDeadline(nowUptime: 110, receipt: nil,
            currentIdentity: identity(), clean: true, canonicalWorkPending: true))
        XCTAssertNil(intent.deferralDeadline(nowUptime: 110, receipt: receipt(),
            currentIdentity: identity(), clean: false, canonicalWorkPending: true))
        XCTAssertNil(intent.deferralDeadline(nowUptime: 110, receipt: receipt(),
            currentIdentity: identity(), clean: true, canonicalWorkPending: false))
        for invalid in [99.0, .nan, .infinity, -.infinity] {
            XCTAssertNil(intent.deferralDeadline(nowUptime: invalid, receipt: receipt(),
                currentIdentity: identity(), clean: true, canonicalWorkPending: true))
        }
        for invalidReceipt in [-1.0, .nan, .infinity] {
            XCTAssertNil(intent.deferralDeadline(nowUptime: 110, receipt: receipt(at: invalidReceipt),
                currentIdentity: identity(), clean: true, canonicalWorkPending: true))
        }
        intent.deactivate()
        XCTAssertNil(intent.pendingAt)
        XCTAssertNil(intent.deferralDeadline(nowUptime: 110, receipt: receipt(),
            currentIdentity: identity(), clean: true, canonicalWorkPending: true))
    }

    func testOrdinaryLockUnlockCooldownIsFixedAndNeverConsumesIntent() {
        let activation = Date(timeIntervalSince1970: 1_790_000_000)
        for (saved, running) in [(true, false), (false, true), (true, true)] {
            var intent = ForegroundHistoryIntent()
            XCTAssertTrue(intent.activate(at: activation))
            let bound = 100 + HistorySyncPolicy.foregroundSeconds
            for elapsed in [3.0, 25.0, 89.0] {
                intent.sceneBecameInactive()
                XCTAssertTrue(intent.activate(at: activation.addingTimeInterval(elapsed)))
                XCTAssertEqual(intent.pendingAt, activation)
                XCTAssertEqual(intent.ordinaryDeferralDeadline(nowUptime: 100 + elapsed,
                    receipt: receipt(), currentIdentity: identity(), clean: true,
                    savedCurrent: saved, canonicalWorkCurrent: running), bound)
            }
            XCTAssertNil(intent.ordinaryDeferralDeadline(nowUptime: bound,
                receipt: receipt(), currentIdentity: identity(), clean: true,
                savedCurrent: saved, canonicalWorkCurrent: running))
            XCTAssertEqual(intent.beginDrain(), activation)
            XCTAssertNil(intent.beginDrain(), "Only an actual drain consumes the queued request")
        }
    }

    func testOrdinaryCooldownRejectsDirtyUnknownOrWorkerlessPendingAndKeepsBackgroundDeadline() {
        let activation = Date(timeIntervalSince1970: 1_790_000_000)
        var intent = ForegroundHistoryIntent()
        XCTAssertTrue(intent.activate(at: activation))
        func deadline(clean: Bool = true, saved: Bool = true, running: Bool = false,
                      scope: ForegroundHistoryIntent.ReceiptIdentity? = nil,
                      at: TimeInterval = 125) -> TimeInterval? {
            intent.ordinaryDeferralDeadline(nowUptime: at, receipt: receipt(),
                currentIdentity: scope ?? identity(), clean: clean,
                savedCurrent: saved, canonicalWorkCurrent: running)
        }
        XCTAssertNil(deadline(clean: false))
        XCTAssertNil(deadline(saved: false, running: false))
        XCTAssertNil(deadline(scope: identity(peer: UUID())))
        XCTAssertNil(deadline(scope: identity(connection: 6)))
        XCTAssertNil(deadline(scope: identity(generation: 9)))
        XCTAssertNil(deadline(scope: identity(clock: 3)))
        for invalid in [99.0, .nan, .infinity, -.infinity, 190.0] { XCTAssertNil(deadline(at: invalid)) }
        XCTAssertNil(intent.ordinaryDeferralDeadline(nowUptime: 125, receipt: nil,
            currentIdentity: identity(), clean: true, savedCurrent: true, canonicalWorkCurrent: false))
        XCTAssertNil(intent.ordinaryDeferralDeadline(nowUptime: 125, receipt: receipt(),
            currentIdentity: nil, clean: true, savedCurrent: true, canonicalWorkCurrent: false))
        intent.deactivate()
        XCTAssertNil(deadline())
        XCTAssertTrue(intent.activate(at: activation.addingTimeInterval(25)))
        XCTAssertEqual(deadline(), 100 + HistorySyncPolicy.foregroundSeconds)
        XCTAssertEqual(intent.beginDrain(), activation.addingTimeInterval(25))
        XCTAssertNil(deadline())
    }

    func testOrdinaryCanonicalScopeIsBoundToTheExactInputAndCompletion() {
        typealias Scope = ForegroundHistoryIntent.CanonicalInputScope
        let completed = Date(timeIntervalSince1970: 1_790_000_000)
        func scope(receiptValue: ForegroundHistoryIntent.CleanReceipt? = nil,
                   completedAt: Date? = nil, request: Int = 4, retained: Int = 8,
                   first: Int = 100, last: Int = 109, sleep: Int = 2,
                   correction: Int = 3, wake: Int = 5) -> Scope {
            .init(receipt: receiptValue ?? receipt(), completedAt: completedAt ?? completed,
                  request: request, retainedRevision: retained, retainedFirstUnix: first,
                  retainedLastUnix: last, sleepGeneration: sleep,
                  correctionRevision: correction, wakeRevision: wake)
        }
        let original = scope()
        XCTAssertEqual(original, scope())
        for changed in [scope(receiptValue: receipt(at: 101)),
                        scope(completedAt: completed.addingTimeInterval(1)),
                        scope(request: 5), scope(retained: 9), scope(first: 99), scope(last: 110),
                        scope(sleep: 3), scope(correction: 4), scope(wake: 6)] {
            XCTAssertNotEqual(original, changed)
        }
    }

    func testBackgroundCancellationObservationIsBoundedAndNotAHoldProof() {
        let completed = Date(timeIntervalSince1970: 1_790_000_000)
        func scope(at uptime: TimeInterval = 100) -> ForegroundHistoryIntent.CanonicalInputScope {
            .init(receipt: receipt(at: uptime), completedAt: completed, request: 23,
                  retainedRevision: 5, retainedFirstUnix: 1, retainedLastUnix: 2,
                  sleepGeneration: 6, correctionRevision: 7, wakeRevision: 8)
        }
        let captured = scope()
        var intent = ForegroundHistoryIntent()
        XCTAssertTrue(intent.activate(at: completed))
        let deadline = captured.receipt.completedUptime + HistorySyncPolicy.foregroundSeconds
        for now in [100.0, 125.0, deadline - 0.001] {
            XCTAssertTrue(captured.canObserveBackgroundCancellation(currentRequest: 23,
                refreshPending: true, nowUptime: now))
            // Observation of a workerless retry never authorizes the old
            // ordinary hold itself.
            XCTAssertNil(intent.ordinaryDeferralDeadline(nowUptime: now,
                receipt: captured.receipt, currentIdentity: captured.receipt.identity,
                clean: true, savedCurrent: false, canonicalWorkCurrent: false))
        }
        XCTAssertFalse(captured.canObserveBackgroundCancellation(currentRequest: 24,
            refreshPending: true, nowUptime: 125))
        XCTAssertFalse(captured.canObserveBackgroundCancellation(currentRequest: 23,
            refreshPending: false, nowUptime: 125))
        for now in [99.0, deadline, deadline + 1, .nan, .infinity, -.infinity] {
            XCTAssertFalse(captured.canObserveBackgroundCancellation(currentRequest: 23,
                refreshPending: true, nowUptime: now))
        }
        for bad in [-1.0, .nan, .infinity, -.infinity] {
            XCTAssertFalse(scope(at: bad).canObserveBackgroundCancellation(currentRequest: 23,
                refreshPending: true, nowUptime: 125))
        }
    }

    func testActualArchiveRoutingNeverBlocksDurabilityForWorkerOwnership() {
        for foreground in [false, true] {
            for drain in [false, true] {
                for worker in [false, true] {
                    let expected: HistoryArchiveMergeRoute = foreground && !drain && !worker
                        ? .persistAndHydrate : .persistOnly
                    XCTAssertEqual(HistoryArchiveMergePolicy.route(foregroundActive: foreground,
                        drainActive: drain, canonicalWorkerActive: worker), expected)
                }
            }
        }
    }

    func testExistingRevisionGuardRejectsSameTailLateInsertAndBoundsRetries() {
        // Synthetic acquisition seconds: late durable arrival is older than
        // the immutable worker snapshot's last acquisition time.
        var retained = [100, 102, 103]
        let captured = retained
        let oldRevision = 1
        retained.insert(101, at: 1)
        let currentRevision = 2
        XCTAssertEqual(captured, [100, 102, 103])
        XCTAssertEqual(retained.last, captured.last)
        var attempts = SleepPublicationGuard.initialFullRecalcRetryAttempts(isInternalRetry: false, currentAttempts: 50)
        XCTAssertEqual(attempts, 0)
        for _ in 0..<SleepPublicationGuard.maxFullRecalcRetries {
            XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
                sleepGenerationChanged: oldRevision != currentRevision,
                tailStale: false, retainedAdvanced: false, retryAttempts: attempts), .retryFromFreshSnapshot)
            attempts += 1
            attempts = SleepPublicationGuard.initialFullRecalcRetryAttempts(isInternalRetry: true, currentAttempts: attempts)
        }
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(sleepGenerationChanged: true,
            tailStale: false, retainedAdvanced: false, retryAttempts: attempts), .deferToNextTrigger)
        let fresh = retained
        XCTAssertEqual(fresh, [100, 101, 102, 103])
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(sleepGenerationChanged: false,
            tailStale: false, retainedAdvanced: false, retryAttempts: attempts), .publish)
    }
}

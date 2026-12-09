import XCTest
@testable import Strap

/// Deterministic regression tests for causal leaf revisions, strict dependency
/// settlement, atomic publication, cancellation boundaries, persistence retry,
/// competing execution owners and restoration continuity.
///
/// No sleeps: concurrency uses semaphores that open at named synchronisation points.
/// Synthetic inputs only. Native CI is the verification authority.
final class MetricCausalSettlementTests: XCTestCase {
    private let fx = MetricEngineFixture(days: 10, baselineDays: 3)

    private func makeGate(persistence: MetricPublicationPersistence? = nil) -> MetricPublicationGate {
        MetricPublicationGate(graph: fx.graph,
                              ledger: MetricRevisionLedger(vector: MetricRevisionVector(
                                deviceIdentifier: "band-A", timezoneIdentifier: "UTC", algorithmVersion: 7),
                                epoch: "epoch-causal"),
                              persistence: persistence, clock: { 1_796_900_000 })
    }

    private func leaf(_ value: Double?) -> MetricLeafPayload {
        MetricLeafPayload(outcome: .measured(value))
    }

    private func item(_ gate: MetricPublicationGate, _ node: MetricNodeID, _ value: Double?) -> MetricGroupItem {
        guard let snapshot = gate.capture(node) else { preconditionFailure("unknown node \(node)") }
        return MetricGroupItem(snapshot: snapshot, computation: MetricComputation(outcome: .measured(value)))
    }

    private func isLeafChange(_ reason: MetricStaleReason) -> Bool {
        if case .leafChanged = reason { return true }
        return false
    }

    // MARK: Leaf-input identity (ABA)

    func testLeafABAMutationIsRejectedEvenWhenPayloadReturnsToEarlierValue() {
        let gate = makeGate()
        let node = fx.node(.steps, 0)
        gate.applyLeafInput(node, payload: leaf(5_000))                 // A
        guard let captured = gate.capture(node) else { return XCTFail("capture failed") }
        gate.applyLeafInput(node, payload: leaf(6_000))                 // B
        gate.applyLeafInput(node, payload: leaf(5_000))                 // A again

        let current = gate.currentLedger().leafStamp(for: node)
        XCTAssertEqual(current.digest, captured.leaf.digest, "the content digest has returned")
        XCTAssertNotEqual(current.revision, captured.leaf.revision, "but the committed mutation differs")

        let outcome = gate.publish([MetricGroupItem(snapshot: captured,
                                                    computation: MetricComputation(outcome: .measured(5_000)))])
        guard case .rejectedStale(let stale) = outcome else { return XCTFail("ABA must be rejected, got \(outcome)") }
        XCTAssertTrue(stale[node]?.contains(where: isLeafChange) == true)
        XCTAssertNil(gate.published(node))
    }

    func testFailedLeafInputPersistenceRecordsNothingAndRetryIsClean() {
        let sink = ScriptedPersistence()
        sink.ledgerFailuresRemaining = 1
        let gate = makeGate(persistence: sink)
        let node = fx.node(.steps, 0)

        let effect = gate.applyLeafInput(node, payload: leaf(5))
        XCTAssertNotNil(effect.persistenceError)
        XCTAssertNil(gate.currentLedger().leafRecord(for: node))
        XCTAssertEqual(gate.currentLedger().leafSequence, 0, "an unrecorded mutation consumes no revision")

        XCTAssertNil(gate.applyLeafInput(node, payload: leaf(5)).persistenceError)
        XCTAssertEqual(gate.currentLedger().leafStamp(for: node).revision, 1)
    }

    // MARK: Mutation between compute completion and publication

    func testMutationBetweenComputeCompletionAndPublicationIsRejectedThenRecomputed() {
        let gate = makeGate()
        let node = fx.node(.steps, 0)
        gate.applyLeafInput(node, payload: leaf(5_000))
        let world = MetricTestWorld()
        var mutated = false
        let scheduler = MetricExecutionScheduler(gate: gate) { snapshot, context in
            let computation = try world.compute(snapshot, context)
            if !mutated {
                mutated = true
                // The input moves after the value was computed and before publication.
                gate.applyLeafInput(node, payload: self.leaf(6_000))
            }
            return computation
        }

        scheduler.request(node)
        XCTAssertEqual(scheduler.runNext(), .rejectedStale(node))
        XCTAssertNil(gate.published(node))
        XCTAssertEqual(scheduler.runNext(), .published(node: node, changedOutput: true))
        XCTAssertEqual(gate.published(node)?.outcome, .value(6_000))
        XCTAssertEqual(world.computeCounts[node], 2)
    }

    // MARK: Missing required dependencies and optional absence

    func testMissingRequiredUpstreamIsNeverSettled() {
        let gate = makeGate()
        let recovery = fx.node(.recovery, 0)
        guard let snapshot = gate.capture(recovery) else { return XCTFail("capture failed") }
        let required = snapshot.upstream.filter { $0.required }
        XCTAssertFalse(required.isEmpty)
        XCTAssertTrue(required.allSatisfy { $0.state == .missing })
        XCTAssertTrue(snapshot.isProvisional)

        _ = gate.publish([MetricGroupItem(snapshot: snapshot,
                                          computation: MetricComputation(outcome: .missing(.upstreamMissing)))])
        XCTAssertEqual(gate.published(recovery)?.provenance.isProvisional, true)
        XCTAssertFalse(gate.isCanonical(recovery))
    }

    func testRequiredDependenciesSettleDependentsOnlyOnceTheyPublish() {
        let gate = makeGate()
        let world = MetricTestWorld()
        let scheduler = MetricExecutionScheduler(gate: gate) { snapshot, context in
            try world.compute(snapshot, context)
        }
        for anchor in fx.anchors {
            for kind in [MetricNodeKind.sleepSession, .strain, .steps, .calories, .stress] {
                gate.applyLeafInput(MetricNodeID(kind: kind, dayKey: anchor.key), payload: leaf(7))
            }
        }
        for node in fx.graph.nodeIDs { scheduler.request(node) }
        scheduler.drain()

        let recovery = fx.node(.recovery, 0)
        XCTAssertNotNil(gate.published(recovery))
        XCTAssertEqual(gate.published(recovery)?.provenance.isProvisional, false)
        XCTAssertTrue(gate.isCanonical(recovery))
    }

    func testAbsentOptionalUpstreamIsNotApplicableRatherThanMissing() {
        let gate = makeGate()
        guard let snapshot = gate.capture(fx.node(.hrvBaseline, 0)) else { return XCTFail("capture failed") }
        XCTAssertFalse(snapshot.upstream.isEmpty)
        XCTAssertTrue(snapshot.upstream.allSatisfy { !$0.required && $0.state == .notApplicable })
        XCTAssertFalse(snapshot.isProvisional, "an absent optional dependency never blocks settlement")
    }

    // MARK: Unchanged-output settlement

    func testUnchangedOutputSettlesProvisionalDependentsWithoutRecomputation() {
        let gate = makeGate()
        let session = fx.node(.sleepSession, 0)
        let score = fx.node(.sleepScore, 0)
        gate.applyLeafInput(session, payload: leaf(7))
        _ = gate.publish([item(gate, session, 7)])

        // The score is captured while its session is still queued: provisional.
        guard let pendingScore = gate.capture(score, pendingUpstream: [session]) else {
            return XCTFail("capture failed")
        }
        XCTAssertTrue(pendingScore.isProvisional)
        _ = gate.publish([MetricGroupItem(snapshot: pendingScore,
                                          computation: MetricComputation(outcome: .measured(8)))])
        XCTAssertEqual(gate.published(score)?.provenance.isProvisional, true)
        XCTAssertFalse(gate.isCanonical(score))

        // The session is re-published with identical numbers: no output changed.
        let republish = gate.publish([item(gate, session, 7)])
        guard case .published(_, let changed) = republish else { return XCTFail("republish: \(republish)") }
        XCTAssertTrue(changed.isEmpty)
        XCTAssertEqual(gate.published(score)?.provenance.isProvisional, false,
                       "settled without recomputing the score")
        XCTAssertTrue(gate.isCanonical(score))
    }

    // MARK: Atomic publication with reused members

    func testStaleReusedGroupMemberRejectsTheWholeGroup() {
        let gate = makeGate()
        let session = fx.node(.sleepSession, 0)
        let score = fx.node(.sleepScore, 0)
        gate.applyLeafInput(session, payload: leaf(7))
        _ = gate.publish([item(gate, session, 7)])
        guard let existing = gate.published(session), let reusedSnapshot = gate.capture(session) else {
            return XCTFail("setup failed")
        }
        let reused = MetricGroupItem(snapshot: reusedSnapshot,
                                     computation: MetricComputation(outcome: existing.outcome,
                                                                    payloadDigest: existing.provenance.payloadDigest),
                                     isReused: true)
        let generation = gate.currentGeneration
        gate.applyLeafInput(session, payload: leaf(8))          // the reused member's input moves
        let scoreItem = item(gate, score, 88)

        let outcome = gate.publish([reused, scoreItem])
        guard case .rejectedStale(let stale) = outcome else { return XCTFail("expected rejection, got \(outcome)") }
        XCTAssertTrue(stale[session]?.contains(where: isLeafChange) == true)
        XCTAssertNil(stale[score], "the valid member is rejected only together with the group")
        XCTAssertEqual(gate.currentGeneration, generation)
        XCTAssertNil(gate.published(score))
    }

    // MARK: Cancellation at the publication boundary

    func testCancellationAtThePublicationBoundaryIsLinearised() {
        let node = fx.node(.steps, 0)

        // Cancelled before the commit point: nothing is published.
        let gate = makeGate()
        gate.applyLeafInput(node, payload: leaf(5_000))
        let token = MetricCancellationToken()
        gate.publicationBoundaryHook = { _ = token.cancel() }
        let rejected = gate.publish([item(gate, node, 5_000)], token: token)
        XCTAssertEqual(rejected, .rejectedCancelled([node]))
        XCTAssertNil(gate.published(node))
        gate.publicationBoundaryHook = nil

        // Cancelled after the commit point: publication completes and the cancel is refused.
        let sink = ScriptedPersistence()
        let late = MetricCancellationToken()
        sink.onPersist = { _ = late.cancel() }
        let committing = makeGate(persistence: sink)
        committing.applyLeafInput(node, payload: leaf(5_000))
        let published = committing.publish([item(committing, node, 5_000)], token: late)
        guard case .published = published else { return XCTFail("expected publication, got \(published)") }
        XCTAssertEqual(committing.published(node)?.outcome, .value(5_000))
    }

    func testCancellationDuringComputeIsNeverPublishedThroughTheScheduler() {
        let gate = makeGate()
        let node = fx.node(.steps, 0)
        gate.applyLeafInput(node, payload: leaf(5_000))
        let world = MetricTestWorld()
        let scheduler = MetricExecutionScheduler(gate: gate) { snapshot, context in
            let computation = try world.compute(snapshot, context)
            _ = context.token.cancel()          // cancellation arrives at the publication boundary
            return computation
        }
        scheduler.request(node)
        XCTAssertEqual(scheduler.runNext(), .cancelled(node))
        XCTAssertNil(gate.published(node))
        XCTAssertEqual(gate.currentGeneration, 0)
    }

    // MARK: Persistence failure and retry

    func testPersistenceFailureRequeuesWorkAndRetrySucceeds() {
        let sink = ScriptedPersistence()
        let gate = makeGate(persistence: sink)
        let world = MetricTestWorld()
        let scheduler = MetricExecutionScheduler(gate: gate) { snapshot, context in
            try world.compute(snapshot, context)
        }
        let session = fx.node(.sleepSession, 0)
        let score = fx.node(.sleepScore, 0)
        gate.applyLeafInput(session, payload: leaf(7))

        sink.failuresRemaining = 1
        scheduler.request(session)
        guard case .persistenceFailed(let failed, _)? = scheduler.runNext() else {
            return XCTFail("expected a persistence failure")
        }
        XCTAssertEqual(failed, session)
        XCTAssertNil(gate.published(session))
        XCTAssertTrue(scheduler.pendingNodes.contains(session), "the work is requeued, not dropped")

        scheduler.request(score)
        scheduler.drain()
        XCTAssertNotNil(gate.published(session))
        XCTAssertEqual(gate.published(score)?.provenance.isProvisional, false)
        XCTAssertTrue(gate.isCanonical(score))
    }

    func testFailedPublicationDoesNotSettleProvisionalDependents() {
        let sink = ScriptedPersistence()
        let gate = makeGate(persistence: sink)
        let session = fx.node(.sleepSession, 0)
        let score = fx.node(.sleepScore, 0)
        gate.applyLeafInput(session, payload: leaf(7))
        _ = gate.publish([item(gate, session, 7)])
        guard let pendingScore = gate.capture(score, pendingUpstream: [session]) else {
            return XCTFail("capture failed")
        }
        _ = gate.publish([MetricGroupItem(snapshot: pendingScore,
                                          computation: MetricComputation(outcome: .measured(8)))])
        XCTAssertEqual(gate.published(score)?.provenance.isProvisional, true)

        // Re-publishing the session would settle the score, but persistence fails.
        sink.failuresRemaining = 1
        guard case .rejectedPersistence = gate.publish([item(gate, session, 7)]) else {
            return XCTFail("expected persistence rejection")
        }
        XCTAssertEqual(gate.published(score)?.provenance.isProvisional, true, "no false settlement")
        XCTAssertFalse(gate.isCanonical(score))

        // The retry succeeds and settles the score.
        guard case .published = gate.publish([item(gate, session, 7)]) else { return XCTFail("retry failed") }
        XCTAssertEqual(gate.published(score)?.provenance.isProvisional, false)
        XCTAssertTrue(gate.isCanonical(score))
    }

    // MARK: Concurrent competing execution owners

    func testCompetingExecutionOwnersAreExclusiveAndOlderOwnerCannotReleaseNewer() {
        let gate = makeGate()
        let node = fx.node(.steps, 0)
        gate.applyLeafInput(node, payload: leaf(1))
        let calls = CallCounter()
        let firstEntered = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let secondEntered = DispatchSemaphore(value: 0)
        let releaseSecond = DispatchSemaphore(value: 0)
        let scheduler = MetricExecutionScheduler(gate: gate) { _, context in
            let call = calls.next()
            if call == 1 {
                firstEntered.signal()
                releaseFirst.wait()
            } else if call == 2 {
                secondEntered.signal()
                releaseSecond.wait()
            }
            return MetricComputation(outcome: context.leafInput?.outcome ?? .missing(.noInput))
        }
        scheduler.request(node)

        // Owner one is running and blocked inside compute.
        let firstOutcome = Box<MetricRunOutcome?>(nil)
        let firstDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            firstOutcome.value = scheduler.runNext()
            firstDone.signal()
        }
        firstEntered.wait()
        XCTAssertNil(scheduler.runNext(), "a live owner keeps the node out of competing execution")
        XCTAssertEqual(scheduler.runGroup([node]), .deferred([node]), "a live owner blocks a group claim")

        // Supersede owner one: its token is cancelled and the node is requeued.
        scheduler.applyLeafInput(node, payload: leaf(2))
        let secondOutcome = Box<MetricRunOutcome?>(nil)
        let secondDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            secondOutcome.value = scheduler.runNext()
            secondDone.signal()
        }
        secondEntered.wait()

        // Owner one resumes. It is cancelled, so it cannot publish, and it must not release owner two.
        releaseFirst.signal()
        firstDone.wait()
        XCTAssertEqual(firstOutcome.value, .cancelled(node))
        XCTAssertEqual(scheduler.runGroup([node]), .deferred([node]), "the newer owner still holds the node")
        XCTAssertNil(gate.published(node))

        releaseSecond.signal()
        secondDone.wait()
        XCTAssertEqual(secondOutcome.value, .published(node: node, changedOutput: true))
        XCTAssertEqual(gate.published(node)?.outcome, .value(2))
    }

    // MARK: Process restoration and revision continuity

    func testProcessRestorationPreservesRevisionContinuityAndRejectsRollback() throws {
        let gate = makeGate()
        let node = fx.node(.steps, 0)
        gate.applyLeafInput(node, payload: leaf(1))
        let earlyLedger = gate.currentLedger()
        gate.applyLeafInput(node, payload: leaf(2))
        _ = gate.publish([item(gate, node, 2)])

        let ledgerData = try JSONEncoder().encode(gate.currentLedger())
        let resultData = try JSONEncoder().encode(Array(gate.consistentView().results.values))

        // A new process restores both from durable state.
        let ledger = try JSONDecoder().decode(MetricRevisionLedger.self, from: ledgerData)
        let results = try JSONDecoder().decode([MetricPublishedResult].self, from: resultData)
        let restored = try MetricPublicationGate.restore(graph: fx.graph, ledger: ledger, results: results,
                                                         clock: { 1_796_900_100 })
        XCTAssertTrue(restored.rejected.isEmpty, "\(restored.rejected)")
        XCTAssertEqual(restored.gate.freshness(of: node), .current)
        XCTAssertEqual(restored.gate.currentLedger().epoch, "epoch-causal", "the lineage is preserved")

        // Continuity: the next committed revision is strictly newer, never a repeat.
        let before = ledger.leafStamp(for: node).revision
        restored.gate.applyLeafInput(node, payload: leaf(3))
        XCTAssertGreaterThan(restored.gate.currentLedger().leafStamp(for: node).revision, before)
        guard case .stale = restored.gate.freshness(of: node) else {
            return XCTFail("a new leaf input must stale the restored result")
        }

        // Rollback: a ledger older than the result it must verify is rejected.
        let rolledBack = try MetricPublicationGate.restore(graph: fx.graph, ledger: earlyLedger, results: results)
        XCTAssertNotNil(rolledBack.rejected[node])
        XCTAssertNil(rolledBack.gate.published(node))

        // A different lineage cannot adopt old results even though its counters match.
        let foreignLedger = MetricRevisionLedger(vector: ledger.vector, epoch: "epoch-other")
        let foreign = try MetricPublicationGate.restore(graph: fx.graph, ledger: foreignLedger, results: results)
        XCTAssertNotNil(foreign.rejected[node])
        XCTAssertNil(foreign.gate.published(node))
    }
}

// MARK: - Test helpers

/// Scripted durable sink. Failures are counted down deterministically.
private final class ScriptedPersistence: MetricPublicationPersistence {
    struct Boom: Error {}
    var failuresRemaining = 0
    var ledgerFailuresRemaining = 0
    /// Runs inside the commit, before the scripted outcome.
    var onPersist: (() -> Void)?

    func persist(results: [MetricPublishedResult], ledger: MetricRevisionLedger) throws {
        onPersist?()
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw Boom()
        }
    }

    func persistLedger(_ ledger: MetricRevisionLedger) throws {
        if ledgerFailuresRemaining > 0 {
            ledgerFailuresRemaining -= 1
            throw Boom()
        }
    }
}

/// Lock-protected call counter, safe to read from the computing thread.
private final class CallCounter {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

/// Mutable box for values produced on a background queue.
private final class Box<Value> {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

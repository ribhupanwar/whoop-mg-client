import XCTest
@testable import Strap

/// Stand-in for the real, validated metric formulas. Leaf metrics read the frozen
/// leaf payload from the context; derived metrics read upstream outcomes from it.
final class MetricTestWorld {
    private(set) var computeCounts: [MetricNodeID: Int] = [:]
    var onCompute: ((MetricNodeID) -> Void)?

    func compute(_ snapshot: MetricSnapshot, _ context: MetricComputeContext) throws -> MetricComputation {
        let node = snapshot.node
        computeCounts[node, default: 0] += 1
        onCompute?(node)
        if context.token.isCancelled { throw MetricCancelled() }
        let upstream = snapshot.upstream.map { $0.node }
        switch node.kind {
        case .sleepSession, .strain, .steps, .calories, .stress:
            return MetricComputation(outcome: context.leafInput?.outcome ?? .missing(.noInput))
        case .sleepScore, .overnightHRV, .restingHR, .respiratoryRate:
            guard let first = upstream.first, let value = context.upstreamOutcome(first)?.value else {
                return MetricComputation(outcome: .missing(.upstreamMissing))
            }
            return MetricComputation(outcome: .measured(value + 1))
        case .hrvBaseline, .rhrBaseline:
            let readings = upstream.compactMap { context.upstreamOutcome($0)?.value }
            guard !readings.isEmpty else { return MetricComputation(outcome: .missing(.noInput)) }
            return MetricComputation(outcome: .measured(readings.reduce(0, +) / Double(readings.count)))
        case .recovery:
            let readings = upstream.map { context.upstreamOutcome($0)?.value }
            guard readings.allSatisfy({ $0 != nil }) else {
                return MetricComputation(outcome: .missing(.upstreamMissing))
            }
            return MetricComputation(outcome: .measured(readings.compactMap { $0 }.reduce(0, +)))
        }
    }
}

/// Deterministic coverage for incremental execution: coalescing, reuse,
/// stale asynchronous results, concurrent corrections, late history, midnight
/// rollover, algorithm upgrades, cancellation and atomic group runs.
/// Synthetic inputs only. Leaf inputs are committed through the revision ledger.
final class MetricExecutionSchedulerTests: XCTestCase {
    private struct Rig {
        let gate: MetricPublicationGate
        let scheduler: MetricExecutionScheduler
        let world: MetricTestWorld
    }

    private func makeRig(_ fx: MetricEngineFixture) -> Rig {
        let gate = MetricPublicationGate(
            graph: fx.graph,
            ledger: MetricRevisionLedger(vector: MetricRevisionVector(
                deviceIdentifier: "band-A", timezoneIdentifier: "UTC", algorithmVersion: 7),
                epoch: "epoch-scheduler"),
            clock: { 1_796_900_000 })
        let world = MetricTestWorld()
        let scheduler = MetricExecutionScheduler(
            gate: gate,
            compute: { snapshot, context in try world.compute(snapshot, context) })
        let rig = Rig(gate: gate, scheduler: scheduler, world: world)
        for anchor in fx.anchors {
            setLeaf(rig, MetricNodeID(kind: .sleepSession, dayKey: anchor.key), 7 + Double(fx.anchors.firstIndex(of: anchor) ?? 0))
            setLeaf(rig, MetricNodeID(kind: .strain, dayKey: anchor.key), 10 + Double(fx.anchors.firstIndex(of: anchor) ?? 0))
            setLeaf(rig, MetricNodeID(kind: .steps, dayKey: anchor.key), 5_000)
            setLeaf(rig, MetricNodeID(kind: .calories, dayKey: anchor.key), 2_000)
            setLeaf(rig, MetricNodeID(kind: .stress, dayKey: anchor.key), 1.5)
        }
        return rig
    }

    /// Commits a leaf input through the scheduler (durable first, then enqueues affected work).
    private func setLeaf(_ rig: Rig, _ node: MetricNodeID, _ value: Double?) {
        rig.scheduler.applyLeafInput(node, payload: MetricLeafPayload(outcome: .measured(value)))
    }

    private func seed(_ rig: Rig, _ fx: MetricEngineFixture) {
        for node in fx.graph.nodeIDs { rig.scheduler.request(node) }
        rig.scheduler.drain()
    }

    private func correction(_ fx: MetricEngineFixture, day offset: Int) -> (inout MetricRevisionLedger) -> MetricChange? {
        let range = MetricTimeRange(start: fx.unix(offset - 1, hour: 23), end: fx.unix(offset, hour: 7))
        let owner = fx.anchor(offset).key
        return { $0.recordManualCorrection(range: range, ownerDayKey: owner) }
    }

    // MARK: Coalescing and reuse

    func testDuplicateRequestsCoalesceIntoOneComputation() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        let node = fx.node(.strain, 0)
        XCTAssertEqual(rig.scheduler.request(node), .queued)
        XCTAssertEqual(rig.scheduler.request(node), .coalesced)
        XCTAssertEqual(rig.scheduler.request(node, priority: .currentNight), .upgraded)
        XCTAssertEqual(rig.scheduler.pendingNodes, [node])
        rig.scheduler.drain()
        XCTAssertEqual(rig.world.computeCounts[node], 1)
        XCTAssertEqual(rig.gate.published(node)?.outcome, .value(19))
    }

    func testUnknownNodeIsReportedNotQueued() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        let unknown = MetricNodeID(kind: .strain, dayKey: "1999-01-01")
        XCTAssertEqual(rig.scheduler.request(unknown), .unknownNode)
        XCTAssertTrue(rig.scheduler.pendingNodes.isEmpty)
    }

    func testIdenticalInputReusesPublishedResultWithoutComputing() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        seed(rig, fx)
        let counts = rig.world.computeCounts
        for node in fx.graph.nodeIDs where node.kind == .strain || node.kind == .steps {
            XCTAssertEqual(rig.scheduler.request(node), .reused)
        }
        XCTAssertTrue(rig.scheduler.pendingNodes.isEmpty)
        XCTAssertEqual(rig.world.computeCounts, counts)
    }

    func testRepeatedLeafInputForcesRecomputeEvenWhenPayloadIsUnchanged() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        let node = fx.node(.steps, -2)
        rig.scheduler.request(node)
        rig.scheduler.drain()
        let before = rig.world.computeCounts[node] ?? 0
        XCTAssertEqual(rig.scheduler.request(node), .reused)

        setLeaf(rig, node, 5_000)            // identical content, but a new committed mutation
        XCTAssertTrue(rig.scheduler.pendingNodes.contains(node))
        rig.scheduler.drain()
        XCTAssertEqual(rig.world.computeCounts[node], before + 1)
        XCTAssertEqual(rig.gate.freshness(of: node), .current)
    }

    // MARK: Causal replacement and early cutoff

    func testCorrectionSchedulesOnlyAffectedReplacementWork() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        seed(rig, fx)
        let before = rig.world.computeCounts
        let session = fx.node(.sleepSession, -5)
        setLeaf(rig, session, 99)

        let affected = rig.scheduler.apply(correction(fx, day: -5))
        XCTAssertEqual(rig.scheduler.pendingNodes, affected)
        XCTAssertTrue(affected.contains(session))
        XCTAssertTrue(affected.isDisjoint(with: fx.nodes([.strain, .steps, .calories, .stress], Array(-9...0))))

        rig.scheduler.drain()
        XCTAssertEqual(rig.world.computeCounts[session], (before[session] ?? 0) + 1)
        XCTAssertEqual(rig.world.computeCounts[fx.node(.strain, -5)], before[fx.node(.strain, -5)])
        XCTAssertEqual(rig.world.computeCounts[fx.node(.sleepSession, -4)], before[fx.node(.sleepSession, -4)])
        XCTAssertEqual(rig.gate.published(fx.node(.sleepScore, -5))?.outcome, .value(100))
        for node in affected { XCTAssertEqual(rig.gate.freshness(of: node), .current, "\(node)") }
    }

    func testEarlyCutoffReusesDownstreamWhenOutputIsUnchanged() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        seed(rig, fx)
        let before = rig.world.computeCounts
        let session = fx.node(.sleepSession, -5)

        rig.scheduler.apply(correction(fx, day: -5))   // value deliberately unchanged
        rig.scheduler.drain()

        XCTAssertEqual(rig.world.computeCounts[session], (before[session] ?? 0) + 1)
        XCTAssertEqual(rig.world.computeCounts[fx.node(.sleepScore, -5)], before[fx.node(.sleepScore, -5)])
        XCTAssertEqual(rig.world.computeCounts[fx.node(.recovery, -3)], before[fx.node(.recovery, -3)])
        XCTAssertGreaterThan(rig.scheduler.stats.reuseCount, 0)
    }

    func testLateHistoryRecomputesOnlyOverlappingNight() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        seed(rig, fx)
        let before = rig.world.computeCounts

        let affected = rig.scheduler.apply { $0.recordLateArchive(range: .instant(fx.unix(-5, hour: 3))) }
        XCTAssertTrue(affected.contains(fx.node(.strain, -5)))
        XCTAssertFalse(affected.contains(fx.node(.strain, -4)))
        rig.scheduler.drain()

        XCTAssertEqual(rig.world.computeCounts[fx.node(.strain, -5)], (before[fx.node(.strain, -5)] ?? 0) + 1)
        XCTAssertEqual(rig.world.computeCounts[fx.node(.strain, -4)], before[fx.node(.strain, -4)])
        XCTAssertEqual(rig.world.computeCounts[fx.node(.sleepSession, -4)], before[fx.node(.sleepSession, -4)])
        XCTAssertEqual(rig.world.computeCounts[fx.node(.recovery, -3)], before[fx.node(.recovery, -3)],
                       "unchanged outputs are reused downstream")
    }

    // MARK: Stale asynchronous results, concurrent corrections, cancellation

    func testStaleAsynchronousResultIsRejectedAndOnlyThatNodeIsReplaced() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        let node = fx.node(.sleepSession, 0)
        var fired = false
        rig.world.onCompute = { computing in
            guard computing == node, !fired else { return }
            fired = true
            // A leaf change and a correction land on other paths while the calculation runs.
            rig.gate.applyLeafInput(node, payload: MetricLeafPayload(outcome: .measured(42)))
            rig.gate.apply(self.correction(fx, day: 0))
        }
        rig.scheduler.request(node)
        XCTAssertEqual(rig.scheduler.runNext(), .rejectedStale(node))
        XCTAssertNil(rig.gate.published(node), "the stale value is never published")
        XCTAssertEqual(rig.scheduler.pendingNodes, [node], "only the affected node is replaced")

        XCTAssertEqual(rig.scheduler.runNext(), .published(node: node, changedOutput: true))
        XCTAssertEqual(rig.gate.published(node)?.outcome, .value(42))
        XCTAssertEqual(rig.world.computeCounts[node], 2)
        XCTAssertEqual(rig.scheduler.stats.staleRejections, 1)
    }

    func testConcurrentCorrectionsConvergeOnTheLatestInputs() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        let node = fx.node(.sleepSession, -1)
        var fired = false
        rig.world.onCompute = { computing in
            guard computing == node, !fired else { return }
            fired = true
            rig.gate.applyLeafInput(node, payload: MetricLeafPayload(outcome: .measured(50)))
            rig.gate.apply(self.correction(fx, day: -1))
            rig.gate.applyLeafInput(node, payload: MetricLeafPayload(outcome: .measured(51)))
            rig.gate.apply(self.correction(fx, day: -1))
        }
        rig.scheduler.request(node)
        let outcomes = rig.scheduler.drain()
        XCTAssertEqual(outcomes, [.rejectedStale(node), .published(node: node, changedOutput: true)])
        XCTAssertEqual(rig.gate.published(node)?.outcome, .value(51))
        XCTAssertEqual(rig.gate.freshness(of: node), .current)
    }

    func testCancelledCalculationNeverPublishesAndIsReplaced() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        let node = fx.node(.sleepSession, 0)
        var fired = false
        rig.world.onCompute = { computing in
            guard computing == node, !fired else { return }
            fired = true
            rig.gate.applyLeafInput(node, payload: MetricLeafPayload(outcome: .measured(60)))
            rig.scheduler.apply(self.correction(fx, day: 0))   // cancels the running token
        }
        rig.scheduler.request(node)
        XCTAssertEqual(rig.scheduler.runNext(), .cancelled(node))
        XCTAssertNil(rig.gate.published(node))
        XCTAssertGreaterThanOrEqual(rig.scheduler.stats.cancellations, 1)
        XCTAssertEqual(rig.scheduler.runNext(), .published(node: node, changedOutput: true))
        XCTAssertEqual(rig.gate.published(node)?.outcome, .value(60))
    }

    func testCancelAllDropsQueuedAndRunningWorkWithoutRequeueing() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        for node in fx.nodes([.strain, .steps], [-3, -2, -1, 0]) { rig.scheduler.request(node) }
        XCTAssertFalse(rig.scheduler.pendingNodes.isEmpty)
        rig.scheduler.cancelAll()
        XCTAssertTrue(rig.scheduler.pendingNodes.isEmpty)
        XCTAssertNil(rig.scheduler.runNext())

        let node = fx.node(.strain, 0)
        rig.world.onCompute = { computing in
            if computing == node { rig.scheduler.cancelAll() }
        }
        rig.scheduler.request(node)
        XCTAssertEqual(rig.scheduler.runNext(), .cancelled(node))
        XCTAssertTrue(rig.scheduler.pendingNodes.isEmpty, "explicit cancellation is not retried")
        XCTAssertNil(rig.gate.published(node))
    }

    // MARK: Prioritisation

    func testCurrentNightRunsBeforeHistoricalBacklog() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        for node in fx.graph.nodeIDs { rig.scheduler.request(node) }
        let graph = rig.gate.currentGraph()
        let currentNightCount = rig.scheduler.pendingNodes
            .filter { MetricPriority.classify($0, graph: graph) == .currentNight }.count
        XCTAssertGreaterThan(currentNightCount, 0)

        var first: [MetricNodeID] = []
        for _ in 0..<currentNightCount {
            if let outcome = rig.scheduler.runNext() { first.append(outcome.node) }
        }
        XCTAssertEqual(first.count, currentNightCount)
        for node in first {
            XCTAssertEqual(MetricPriority.classify(node, graph: graph), .currentNight, "\(node)")
        }
        XCTAssertTrue(rig.scheduler.pendingNodes.contains(fx.node(.strain, -5)),
                      "historical work is still queued, not blocking")
    }

    func testRunLimitedToCurrentNightLeavesHistoryQueued() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        rig.scheduler.request(fx.node(.sleepSession, -6))
        rig.scheduler.request(fx.node(.sleepSession, 0))
        let outcomes = rig.scheduler.drain(upTo: .currentNight)
        XCTAssertEqual(outcomes.map { $0.node }, [fx.node(.sleepSession, 0)])
        XCTAssertEqual(rig.scheduler.pendingNodes, [fx.node(.sleepSession, -6)])
    }

    // MARK: Algorithm upgrade and midnight rollover

    func testAlgorithmUpgradeRecomputesEverythingOnce() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        seed(rig, fx)
        let before = rig.world.computeCounts

        let affected = rig.scheduler.apply { $0.setAlgorithmVersion(8) }
        XCTAssertEqual(affected, Set(fx.graph.nodeIDs))
        rig.scheduler.drain()

        for node in fx.graph.nodeIDs {
            XCTAssertGreaterThan(rig.world.computeCounts[node] ?? 0, before[node] ?? 0, "\(node)")
            XCTAssertEqual(rig.gate.freshness(of: node), .current, "\(node)")
            XCTAssertEqual(rig.gate.published(node)?.provenance.calculationVersion, 8)
        }
    }

    func testMidnightRolloverKeepsYesterdayCurrent() {
        let before = MetricEngineFixture(days: 10, baselineDays: 3, endDay: 9)
        let after = MetricEngineFixture(days: 10, baselineDays: 3, endDay: 10)
        let rig = makeRig(after)
        rig.gate.updateGraph(before.graph)
        seed(rig, before)

        let yesterdayStrain = before.node(.strain, 0)
        let yesterdayRecovery = before.node(.recovery, -1)
        XCTAssertEqual(rig.gate.freshness(of: yesterdayStrain), .current)

        rig.scheduler.updateGraph(after.graph)
        XCTAssertEqual(rig.gate.freshness(of: yesterdayStrain), .current)
        XCTAssertEqual(rig.gate.freshness(of: yesterdayRecovery), .current)
        XCTAssertEqual(rig.gate.freshness(of: after.node(.strain, 0)), .missing)

        let today = after.node(.strain, 0)
        XCTAssertEqual(rig.scheduler.request(today), .queued)
        rig.scheduler.drain()
        XCTAssertEqual(rig.gate.freshness(of: today), .current)

        // A sample just after midnight belongs to the new day only.
        let affected = rig.scheduler.apply { $0.recordLateArchive(range: .instant(after.unix(0, hour: 0) + 600)) }
        XCTAssertTrue(affected.contains(today))
        XCTAssertFalse(affected.contains(yesterdayStrain))
        XCTAssertEqual(rig.gate.freshness(of: yesterdayStrain), .current)
    }

    // MARK: Atomic Sleep/Recovery group

    private func currentNightGroup(_ fx: MetricEngineFixture) -> Set<MetricNodeID> {
        fx.nodes([.sleepSession, .sleepScore, .overnightHRV, .restingHR, .respiratoryRate,
                  .hrvBaseline, .rhrBaseline, .recovery], [0])
    }

    func testGroupRunPublishesRelatedResultsAtomicallyAndMissingStaysMissing() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        let group = currentNightGroup(fx)
        guard case .published(let generation, let changed) = rig.scheduler.runGroup(group) else {
            return XCTFail("group should publish")
        }
        XCTAssertEqual(generation, 1)
        XCTAssertEqual(Set(changed), group)

        let view = rig.gate.consistentView()
        for node in group {
            XCTAssertEqual(view.results[node]?.provenance.publicationGeneration, 1, "\(node)")
        }
        XCTAssertEqual(view.outcome(fx.node(.sleepScore, 0)), .value(17))
        // No earlier nights were published, so the baseline and Recovery stay missing, never zero.
        XCTAssertEqual(view.outcome(fx.node(.hrvBaseline, 0)), .missing(.noInput))
        XCTAssertEqual(view.outcome(fx.node(.recovery, 0)), .missing(.upstreamMissing))
        XCTAssertNil(view.outcome(fx.node(.recovery, 0))?.value)
    }

    func testStaleGroupCommitsNothingAndRequeuesOnlyAffectedMembers() {
        let fx = MetricEngineFixture(days: 10, baselineDays: 3)
        let rig = makeRig(fx)
        let group = currentNightGroup(fx)
        var fired = false
        rig.world.onCompute = { computing in
            guard computing == fx.node(.overnightHRV, 0), !fired else { return }
            fired = true
            rig.gate.apply { $0.recordLateArchive(range: .instant(fx.unix(0, hour: 3))) }
        }
        let outcome = rig.scheduler.runGroup(group)
        guard case .rejectedStale(let stale, let requeued) = outcome else {
            return XCTFail("expected the group to be rejected")
        }
        XCTAssertEqual(stale, fx.nodes([.sleepSession, .overnightHRV, .restingHR, .respiratoryRate], [0]))
        XCTAssertEqual(requeued, fx.nodes([.sleepSession, .sleepScore, .overnightHRV, .restingHR,
                                           .respiratoryRate, .recovery], [0]))
        XCTAssertFalse(requeued.contains(fx.node(.hrvBaseline, 0)))
        XCTAssertEqual(rig.gate.currentGeneration, 0, "nothing was committed")
        XCTAssertEqual(rig.scheduler.pendingNodes, requeued)

        rig.scheduler.drain()
        for node in requeued { XCTAssertNotNil(rig.gate.published(node), "\(node)") }
        XCTAssertEqual(rig.world.computeCounts[fx.node(.hrvBaseline, 0)], 1,
                       "a valid member was memoised, not recomputed")
    }
}

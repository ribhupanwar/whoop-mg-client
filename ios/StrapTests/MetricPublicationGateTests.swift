import XCTest
@testable import Strap

/// Deterministic coverage for snapshots, compare-and-publish, atomic groups,
/// provenance and missing-data handling. Synthetic inputs only.
/// These tests run in native CI; they are not executed in offline authoring environments.
final class MetricPublicationGateTests: XCTestCase {
    private let fx = MetricEngineFixture(days: 12, baselineDays: 5)

    private func makeGate(persistence: MetricPublicationPersistence? = nil) -> MetricPublicationGate {
        MetricPublicationGate(graph: fx.graph,
                              ledger: MetricRevisionLedger(vector: MetricRevisionVector(
                                deviceIdentifier: "band-A", timezoneIdentifier: "UTC", algorithmVersion: 7),
                                epoch: "epoch-gate"),
                              persistence: persistence, clock: { 1_796_900_000 })
    }

    private func item(_ gate: MetricPublicationGate, _ node: MetricNodeID, _ value: Double?,
                      provisional: [MetricUpstreamStamp] = []) -> MetricGroupItem {
        guard let snapshot = gate.capture(node, provisionalUpstream: provisional) else {
            XCTFail("unknown node \(node)")
            preconditionFailure()
        }
        return MetricGroupItem(snapshot: snapshot, computation: MetricComputation(outcome: .measured(value)))
    }

    func testPublishRecordsDurableProvenance() throws {
        let gate = makeGate()
        let node = fx.node(.strain, 0)
        XCTAssertEqual(gate.publish([item(gate, node, 11.5)]), .published(generation: 1, changedNodes: [node]))
        let result = try XCTUnwrap(gate.published(node))
        XCTAssertEqual(result.outcome, .value(11.5))
        XCTAssertEqual(result.provenance.deviceIdentifier, "band-A")
        XCTAssertEqual(result.provenance.calculationVersion, 7)
        XCTAssertEqual(result.provenance.validity, .valid)
        XCTAssertEqual(result.provenance.publishedAtUnix, 1_796_900_000)
        XCTAssertEqual(result.provenance.inputRange, fx.graph.spec(for: node)?.inputRange)
        XCTAssertFalse(result.provenance.effectiveRevisions.isEmpty)
        XCTAssertEqual(result.provenance.leaf.epoch, "epoch-gate")

        let decoded = try JSONDecoder().decode(MetricPublishedResult.self,
                                               from: JSONEncoder().encode(result))
        XCTAssertEqual(decoded, result)
    }

    func testStaleSnapshotIsRejectedAfterCorrection() {
        let gate = makeGate()
        let node = fx.node(.sleepSession, -1)
        let pending = item(gate, node, 7.2)
        gate.apply { $0.recordManualCorrection(
            range: MetricTimeRange(start: fx.unix(-2, hour: 23), end: fx.unix(-1, hour: 7)),
            ownerDayKey: fx.anchor(-1).key) }
        guard case .rejectedStale(let stale) = gate.publish([pending]) else {
            return XCTFail("stale result must be rejected")
        }
        XCTAssertTrue(stale[node]?.contains(.componentChanged(.manualCorrection, captured: 0, current: 1)) == true)
        XCTAssertNil(gate.published(node))
        XCTAssertEqual(gate.currentGeneration, 0)
    }

    func testUnrelatedChangeDoesNotRejectPublication() {
        let gate = makeGate()
        let node = fx.node(.strain, -1)
        let pending = item(gate, node, 9.0)
        gate.apply { $0.recordManualCorrection(
            range: MetricTimeRange(start: fx.unix(-1, hour: 0), end: fx.unix(-1, hour: 7)),
            ownerDayKey: fx.anchor(-1).key) }
        gate.apply { $0.recordLateArchive(range: .instant(fx.unix(-5, hour: 3))) }
        XCTAssertEqual(gate.publish([pending]), .published(generation: 1, changedNodes: [node]))
    }

    func testUpstreamDigestMismatchRejectsDownstream() {
        let gate = makeGate()
        let session = fx.node(.sleepSession, 0)
        let score = fx.node(.sleepScore, 0)
        XCTAssertNotEqual(gate.publish([item(gate, session, 7.0)]), .rejectedCancelled([]))
        let pendingScore = item(gate, score, 80)
        // Session republished with a different value after the score was captured.
        gate.apply { $0.recordLateArchive(range: .instant(fx.unix(0, hour: 3))) }
        XCTAssertNotNil(gate.publish([item(gate, session, 6.0)]))
        guard case .rejectedStale(let stale) = gate.publish([pendingScore]) else {
            return XCTFail("score computed from the old session must be rejected")
        }
        XCTAssertTrue(stale[score]?.contains(.upstreamChanged(session)) == true)
    }

    func testMissingUpstreamIsDistinctFromPublishedMissing() {
        let gate = makeGate()
        let session = fx.node(.sleepSession, 0)
        let score = fx.node(.sleepScore, 0)
        let captured = item(gate, score, nil)      // captured while session has no result
        XCTAssertNotNil(captured.snapshot.upstream.first)
        XCTAssertNil(captured.snapshot.upstream[0].digest)
        XCTAssertEqual(captured.snapshot.upstream[0].state, .missing, "a required upstream with no result is missing")
        _ = gate.publish([item(gate, session, nil)]) // session now published as missing
        guard case .rejectedStale = gate.publish([captured]) else {
            return XCTFail("no result and a published missing result are different inputs")
        }
    }

    func testGroupCommitIsAtomicAndConsistent() {
        let gate = makeGate()
        let session = fx.node(.sleepSession, 0)
        let score = fx.node(.sleepScore, 0)
        let sessionItem = item(gate, session, 7.5)
        let scoreItem = item(gate, score, 88, provisional: [
            MetricUpstreamStamp(node: session, digest: sessionItem.computation.outputDigest, outcome: nil,
                                state: .settled, required: true)])
        XCTAssertEqual(gate.publish([sessionItem, scoreItem]),
                       .published(generation: 1, changedNodes: [session, score]))
        let view = gate.consistentView()
        XCTAssertEqual(view.generation, 1)
        XCTAssertEqual(view.results[session]?.provenance.publicationGeneration, 1)
        XCTAssertEqual(view.results[score]?.provenance.publicationGeneration, 1)
        XCTAssertEqual(gate.freshness(of: score), .current)
    }

    func testGroupWithOneStaleMemberCommitsNothing() {
        let gate = makeGate()
        let strain = fx.node(.strain, 0)
        let steps = fx.node(.steps, 0)
        let strainItem = item(gate, strain, 10)
        let stepsItem = item(gate, steps, 5_000)
        gate.apply { $0.recordLateArchive(range: .instant(fx.unix(0, hour: 9))) }
        guard case .rejectedStale(let stale) = gate.publish([strainItem, stepsItem]) else {
            return XCTFail("expected stale rejection")
        }
        XCTAssertEqual(Set(stale.keys), [strain, steps])
        XCTAssertNil(gate.published(strain))
        XCTAssertNil(gate.published(steps))
        XCTAssertEqual(gate.consistentView().generation, 0)

        // Only one of the two is genuinely stale when the change is narrower.
        let calories = fx.node(.calories, -2)
        let caloriesItem = item(gate, calories, 2_000)
        let freshStrain = item(gate, strain, 10)
        gate.apply { $0.recordUserConfiguration(reason: "max_hr") }
        guard case .rejectedStale(let narrow) = gate.publish([caloriesItem, item(gate, steps, 5_000)]) else {
            return XCTFail("calories depends on user configuration")
        }
        XCTAssertEqual(Set(narrow.keys), [calories])
        XCTAssertNil(gate.published(steps), "a valid member is not committed when the group is rejected")
        XCTAssertNotNil(freshStrain)
    }

    func testConsistentViewIsImmutableAcrossLaterPublication() {
        let gate = makeGate()
        let node = fx.node(.steps, 0)
        _ = gate.publish([item(gate, node, 1_000)])
        let before = gate.consistentView()
        gate.apply { $0.recordLateArchive(range: .instant(fx.unix(0, hour: 5))) }
        _ = gate.publish([item(gate, node, 2_000)])
        XCTAssertEqual(before.outcome(node), .value(1_000))
        XCTAssertEqual(gate.consistentView().outcome(node), .value(2_000))
        XCTAssertGreaterThan(gate.consistentView().generation, before.generation)
    }

    func testMissingDataStaysMissingNeverZero() throws {
        XCTAssertEqual(MetricOutcome.measured(nil), .missing(.noInput))
        XCTAssertEqual(MetricOutcome.measured(.nan), .missing(.nonFinite))
        XCTAssertEqual(MetricOutcome.measured(.infinity), .missing(.nonFinite))
        XCTAssertEqual(MetricOutcome.measured(0), .value(0), "a measured zero is a value")
        XCTAssertNil(MetricOutcome.missing(.insufficientCoverage).value)

        let gate = makeGate()
        let node = fx.node(.overnightHRV, 0)
        _ = gate.publish([MetricGroupItem(
            snapshot: try XCTUnwrap(gate.capture(node)),
            computation: MetricComputation(outcome: .missing(.insufficientCoverage)))])
        let result = try XCTUnwrap(gate.published(node))
        XCTAssertEqual(result.provenance.validity, .missing(.insufficientCoverage))
        XCTAssertNil(result.outcome.value)
        XCTAssertNotEqual(result.provenance.outputDigest,
                          MetricComputation(outcome: .value(0)).outputDigest)
    }

    func testFreshnessTracksLateHistoryAndAlgorithmUpgrade() {
        let gate = makeGate()
        let node = fx.node(.strain, -2)
        XCTAssertEqual(gate.freshness(of: node), .missing)
        _ = gate.publish([item(gate, node, 8)])
        XCTAssertEqual(gate.freshness(of: node), .current)
        gate.apply { $0.recordLateArchive(range: .instant(fx.unix(-6, hour: 3))) }
        XCTAssertEqual(gate.freshness(of: node), .current, "late data elsewhere does not stale it")
        gate.apply { $0.recordLateArchive(range: .instant(fx.unix(-2, hour: 3))) }
        guard case .stale = gate.freshness(of: node) else { return XCTFail("late history must stale it") }

        let other = fx.node(.steps, -4)
        _ = gate.publish([item(gate, other, 100)])
        XCTAssertEqual(gate.freshness(of: other), .current)
        gate.apply { $0.setAlgorithmVersion(8) }
        guard case .stale = gate.freshness(of: other) else { return XCTFail("algorithm upgrade must stale it") }
    }

    func testPersistenceFailureCommitsNothing() {
        final class Failing: MetricPublicationPersistence {
            struct Boom: Error {}
            func persist(results: [MetricPublishedResult], ledger: MetricRevisionLedger) throws { throw Boom() }
        }
        let sink = Failing()
        let gate = makeGate(persistence: sink)
        let node = fx.node(.steps, 0)
        guard case .rejectedPersistence = gate.publish([item(gate, node, 10)]) else {
            return XCTFail("expected persistence rejection")
        }
        XCTAssertNil(gate.published(node))
        XCTAssertEqual(gate.currentGeneration, 0)
    }

    func testCancelledTokenNeverPublishes() {
        let gate = makeGate()
        let node = fx.node(.steps, 0)
        let token = MetricCancellationToken()
        let pending = item(gate, node, 10)
        token.cancel()
        XCTAssertEqual(gate.publish([pending], token: token), .rejectedCancelled([node]))
        XCTAssertNil(gate.published(node))
    }

    func testIdenticalRepublishKeepsGeneration() {
        let gate = makeGate()
        let node = fx.node(.steps, 0)
        _ = gate.publish([item(gate, node, 10)])
        gate.apply { $0.recordLateArchive(range: .instant(fx.unix(0, hour: 4))) }
        XCTAssertEqual(gate.publish([item(gate, node, 10)]), .published(generation: 1, changedNodes: []))
        XCTAssertEqual(gate.freshness(of: node), .current, "provenance is refreshed to the new revisions")
    }

    func testSnapshotFingerprintIsStableAndInputSensitive() throws {
        let gate = makeGate()
        let node = fx.node(.strain, 0)
        let first = try XCTUnwrap(gate.capture(node))
        let second = try XCTUnwrap(gate.capture(node))
        XCTAssertEqual(first.fingerprint, second.fingerprint)
        gate.applyLeafInput(node, payload: MetricLeafPayload(outcome: .measured(3)))
        XCTAssertNotEqual(first.fingerprint, try XCTUnwrap(gate.capture(node)).fingerprint,
                          "a committed leaf input changes the identity")
        gate.apply { $0.setAlgorithmVersion(8) }
        XCTAssertNotEqual(first.fingerprint, try XCTUnwrap(gate.capture(node)).fingerprint)
    }
}

import XCTest
@testable import Strap

/// Deterministic coverage for causal invalidation. Synthetic inputs only.
/// These tests have NOT been compiled or executed in this offline environment.
final class MetricDependencyGraphTests: XCTestCase {
    private let fx = MetricEngineFixture(days: 12, baselineDays: 5)

    func testSleepCorrectionInvalidatesOnlyDependentMetrics() {
        // Night owned by day -3, crossing midnight from day -4.
        var ledger = MetricRevisionLedger()
        let change = ledger.recordManualCorrection(
            range: MetricTimeRange(start: fx.unix(-4, hour: 23), end: fx.unix(-3, hour: 7)),
            ownerDayKey: fx.anchor(-3).key)

        let affected = fx.graph.affectedNodes(by: change)

        var expected = fx.nodes([.sleepSession, .sleepScore, .overnightHRV, .restingHR,
                                 .respiratoryRate, .recovery], [-3])
        expected.formUnion(fx.nodes([.hrvBaseline, .rhrBaseline, .recovery], [-2, -1, 0]))
        XCTAssertEqual(affected, expected)

        // Unrelated metrics and neighbouring nights stay untouched.
        XCTAssertTrue(affected.isDisjoint(with: fx.nodes([.strain, .steps, .calories, .stress], Array(-11...0))))
        XCTAssertFalse(affected.contains(fx.node(.sleepSession, -4)), "owner day scopes the correction")
        XCTAssertFalse(affected.contains(fx.node(.sleepSession, -2)))
        XCTAssertFalse(affected.contains(fx.node(.hrvBaseline, -3)), "a baseline only sees earlier days")
        XCTAssertFalse(affected.contains(fx.node(.recovery, -4)))
    }

    func testRollingBaselineWindowBoundsTheBlastRadius() {
        var ledger = MetricRevisionLedger()
        let change = ledger.recordManualCorrection(
            range: MetricTimeRange(start: fx.unix(-9, hour: 0), end: fx.unix(-9, hour: 8)),
            ownerDayKey: fx.anchor(-9).key)
        let affected = fx.graph.affectedNodes(by: change)
        XCTAssertTrue(affected.contains(fx.node(.recovery, -4)), "day -4 baseline window is -9...-5")
        XCTAssertFalse(affected.contains(fx.node(.recovery, -3)), "day -3 window starts at -8")
        XCTAssertFalse(affected.contains(fx.node(.hrvBaseline, -3)))
    }

    func testLateHistoryInsideAWindowReachesOnlyOverlappingNights() {
        var ledger = MetricRevisionLedger()
        let change = ledger.recordLateArchive(
            range: MetricTimeRange(start: fx.unix(-3, hour: 2), end: fx.unix(-3, hour: 3)))
        let direct = fx.graph.directlyAffected(by: change)
        XCTAssertTrue(direct.contains(fx.node(.sleepSession, -3)))
        XCTAssertTrue(direct.contains(fx.node(.overnightHRV, -3)))
        XCTAssertTrue(direct.contains(fx.node(.strain, -3)))
        XCTAssertFalse(direct.contains(fx.node(.sleepSession, -2)))
        XCTAssertFalse(direct.contains(fx.node(.strain, -2)))
        XCTAssertFalse(direct.contains(fx.node(.recovery, -3)), "recovery reads raw data only through upstream nodes")
        XCTAssertTrue(fx.graph.affectedNodes(by: change).contains(fx.node(.recovery, -3)))
    }

    func testMidnightBoundaryBelongsToExactlyOneWallClockDay() {
        var ledger = MetricRevisionLedger()
        let justAfter = ledger.recordLateArchive(range: .instant(fx.unix(0, hour: 0) + 600))
        let afterSet = fx.graph.directlyAffected(by: justAfter)
        XCTAssertTrue(afterSet.contains(fx.node(.strain, 0)))
        XCTAssertFalse(afterSet.contains(fx.node(.strain, -1)))
        XCTAssertTrue(afterSet.contains(fx.node(.sleepSession, 0)))
        XCTAssertFalse(afterSet.contains(fx.node(.sleepSession, -1)))

        let justBefore = ledger.recordLateArchive(range: .instant(fx.unix(0, hour: 0) - 600))
        let beforeSet = fx.graph.directlyAffected(by: justBefore)
        XCTAssertTrue(beforeSet.contains(fx.node(.strain, -1)))
        XCTAssertFalse(beforeSet.contains(fx.node(.strain, 0)))
        // Evening data may belong to tonight's session, so both nights are
        // invalidated conservatively.
        XCTAssertTrue(beforeSet.contains(fx.node(.sleepSession, 0)))
        XCTAssertTrue(beforeSet.contains(fx.node(.sleepSession, -1)))

        let exactlyMidnight = ledger.recordLateArchive(range: .instant(fx.unix(0, hour: 0)))
        let midnightSet = fx.graph.directlyAffected(by: exactlyMidnight)
        XCTAssertTrue(midnightSet.contains(fx.node(.strain, 0)))
        XCTAssertFalse(midnightSet.contains(fx.node(.strain, -1)), "day ranges are half-open")
    }

    func testAlgorithmUpgradeInvalidatesEverything() {
        var ledger = MetricRevisionLedger()
        guard let change = ledger.setAlgorithmVersion(9) else { return XCTFail("expected change") }
        XCTAssertEqual(fx.graph.affectedNodes(by: change), Set(fx.graph.nodeIDs))
    }

    func testUserConfigurationSparesRawOnlyMetrics() {
        var ledger = MetricRevisionLedger()
        let change = ledger.recordUserConfiguration(reason: "sleep_need")
        let direct = fx.graph.directlyAffected(by: change)
        XCTAssertTrue(direct.contains(fx.node(.sleepScore, 0)))
        XCTAssertTrue(direct.contains(fx.node(.recovery, 0)))
        XCTAssertFalse(direct.contains(fx.node(.steps, 0)))
        XCTAssertFalse(direct.contains(fx.node(.overnightHRV, 0)))
        XCTAssertFalse(direct.contains(fx.node(.sleepSession, 0)))
    }

    func testDeviceChangeSparesUserConfigurationOnlyMetrics() {
        var ledger = MetricRevisionLedger()
        guard let change = ledger.setDevice("band-B") else { return XCTFail("expected change") }
        let direct = fx.graph.directlyAffected(by: change)
        XCTAssertTrue(direct.contains(fx.node(.steps, -2)))
        XCTAssertTrue(direct.contains(fx.node(.sleepSession, -2)))
        XCTAssertFalse(direct.contains(fx.node(.sleepScore, -2)))
        XCTAssertFalse(direct.contains(fx.node(.recovery, -2)))
    }

    func testDSTDayAnchorsUseCalendarArithmetic() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let end = cal.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12)) ?? Date()
        let anchors = MetricDayAnchor.trailing(endingAt: end, count: 3, calendar: cal)
        XCTAssertEqual(anchors.count, 3)
        XCTAssertEqual(Set(anchors.map(\.key)).count, 3)
        XCTAssertEqual(anchors[1].end - anchors[1].start, 23 * 3600, "spring-forward day is 23 hours")
        XCTAssertEqual(anchors[0].end, anchors[1].start)
        XCTAssertEqual(anchors[1].end, anchors[2].start)
    }

    func testExecutionOrderIsTopological() {
        let order = fx.graph.executionOrder(Set(fx.graph.nodeIDs))
        var position: [MetricNodeID: Int] = [:]
        for (index, node) in order.enumerated() { position[node] = index }
        for node in order {
            for up in fx.graph.upstream(of: node) {
                XCTAssertLessThan(position[up] ?? Int.max, position[node] ?? -1,
                                  "\(up) must precede \(node)")
            }
        }
    }

    func testBaselinesReadOnlyEarlierDays() {
        let upstream = Set(fx.graph.upstream(of: fx.node(.hrvBaseline, 0)))
        XCTAssertEqual(upstream, fx.nodes([.overnightHRV], [-5, -4, -3, -2, -1]))
        XCTAssertFalse(upstream.contains(fx.node(.overnightHRV, 0)))
    }
}

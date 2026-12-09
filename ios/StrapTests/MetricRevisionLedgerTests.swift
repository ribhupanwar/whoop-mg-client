import XCTest
@testable import Strap

/// Deterministic coverage for the revision vector and ranged change ledger.
/// Every input is synthetic; no private recording is used.
/// These tests have NOT been compiled or executed in this offline environment.
final class MetricRevisionLedgerTests: XCTestCase {
    private let base = 1_796_000_000

    private func range(_ from: Int, _ to: Int) -> MetricTimeRange {
        MetricTimeRange(start: base + from, end: base + to)
    }

    func testRangesAreHalfOpen() {
        XCTAssertFalse(range(0, 100).overlaps(range(100, 200)))
        XCTAssertTrue(range(0, 101).overlaps(range(100, 200)))
        XCTAssertFalse(range(50, 50).overlaps(range(0, 100)), "empty range overlaps nothing")
        XCTAssertTrue(MetricTimeRange.instant(base + 5).overlaps(range(0, 10)))
    }

    func testEffectiveRevisionIsScopedToOverlappingRange() {
        var ledger = MetricRevisionLedger()
        ledger.recordLateArchive(range: range(0, 100))
        ledger.recordLateArchive(range: range(1_000, 1_100))
        XCTAssertEqual(ledger.effectiveRevision(.rawSensorArchive, over: range(0, 500)), 1)
        XCTAssertEqual(ledger.effectiveRevision(.rawSensorArchive, over: range(900, 1_200)), 2)
        XCTAssertEqual(ledger.effectiveRevision(.rawSensorArchive, over: range(200, 800)), 0)
        XCTAssertEqual(ledger.vector.rawSensorArchive, 2)
    }

    func testGlobalChangeTouchesEveryRange() {
        var ledger = MetricRevisionLedger()
        ledger.recordUserConfiguration(reason: "sleep_need")
        XCTAssertEqual(ledger.effectiveRevision(.userConfiguration, over: range(0, 10)), 1)
        XCTAssertEqual(ledger.effectiveRevision(.userConfiguration, over: range(9_000, 9_010)), 1)
        XCTAssertEqual(ledger.effectiveRevision(.userConfiguration, over: nil), 1)
    }

    func testOwnerDayScopesManualCorrection() {
        var ledger = MetricRevisionLedger()
        ledger.recordManualCorrection(range: range(0, 100), ownerDayKey: "2026-12-08")
        XCTAssertEqual(ledger.effectiveRevision(.manualCorrection, over: range(0, 100), ownerDayKey: "2026-12-08"), 1)
        XCTAssertEqual(ledger.effectiveRevision(.manualCorrection, over: range(0, 100), ownerDayKey: "2026-12-07"), 0)
        XCTAssertEqual(ledger.effectiveRevision(.manualCorrection, over: range(0, 100), ownerDayKey: nil), 1,
                       "an unowned query stays conservative")
    }

    func testSettersRecordOnlyRealChanges() {
        var ledger = MetricRevisionLedger(vector: MetricRevisionVector(deviceIdentifier: "band-A",
                                                                      timezoneIdentifier: "UTC",
                                                                      algorithmVersion: 5))
        XCTAssertNil(ledger.setDevice("band-A"))
        XCTAssertNil(ledger.setTimezone("UTC"))
        XCTAssertNil(ledger.setAlgorithmVersion(5))
        XCTAssertTrue(ledger.changes.isEmpty)

        XCTAssertNotNil(ledger.setDevice("band-B"))
        XCTAssertNotNil(ledger.setTimezone("Asia/Kolkata"))
        XCTAssertNotNil(ledger.setAlgorithmVersion(6))
        XCTAssertEqual(ledger.vector.sourceIdentity, 1)
        XCTAssertEqual(ledger.vector.dayBoundary, 1)
        XCTAssertEqual(ledger.vector.algorithm, 1)
        XCTAssertEqual(ledger.vector.deviceIdentifier, "band-B")
        XCTAssertEqual(ledger.vector.algorithmVersion, 6)
    }

    func testChangedComponentsDiff() {
        var ledger = MetricRevisionLedger()
        let before = ledger.vector
        ledger.recordBaseline(range: range(0, 10))
        ledger.recordUserConfiguration(reason: "x")
        XCTAssertEqual(Set(ledger.vector.changedComponents(from: before)), [.baseline, .userConfiguration])
    }

    func testCompactionOnlyOverInvalidates() {
        var ledger = MetricRevisionLedger()
        for index in 0..<40 {
            ledger.recordLateArchive(range: range(index * 10, index * 10 + 5))
        }
        let before = ledger.effectiveRevision(.rawSensorArchive, over: range(0, 5))
        ledger.compact(maxEntries: 16)
        XCTAssertLessThan(ledger.changes.count, 16)
        let after = ledger.effectiveRevision(.rawSensorArchive, over: range(0, 5))
        XCTAssertGreaterThanOrEqual(after, before)
        XCTAssertEqual(ledger.effectiveRevision(.rawSensorArchive, over: range(390, 395)), 40)
        XCTAssertEqual(ledger.vector.rawSensorArchive, 40, "counters never move backwards")
    }

    func testLedgerCodableRoundTrip() throws {
        var ledger = MetricRevisionLedger(vector: MetricRevisionVector(deviceIdentifier: "band-A",
                                                                      timezoneIdentifier: "UTC",
                                                                      algorithmVersion: 3))
        ledger.recordManualCorrection(range: range(0, 100), ownerDayKey: "2026-12-08")
        ledger.recordLateArchive(range: range(5, 6))
        let data = try JSONEncoder().encode(ledger)
        let decoded = try JSONDecoder().decode(MetricRevisionLedger.self, from: data)
        XCTAssertEqual(decoded, ledger)
    }

    func testDigestIsDeterministicAndSensitive() {
        func digest(_ value: Double, _ text: String) -> String {
            var d = MetricDigest(tag: 1)
            d.add(value)
            d.add(text)
            return d.finalize()
        }
        XCTAssertEqual(digest(1.5, "a"), digest(1.5, "a"))
        XCTAssertNotEqual(digest(1.5, "a"), digest(1.5, "b"))
        XCTAssertNotEqual(digest(1.5, "a"), digest(1.6, "a"))
        XCTAssertEqual(digest(0.0, "z"), digest(-0.0, "z"), "negative zero is normalised")
        XCTAssertEqual(digest(1.5, "a").count, 64)
    }
}

import Foundation
import XCTest
#if canImport(Strap)
@testable import Strap
#endif

/// Deterministic, tiny fixtures for the allocation-only canonical fast paths.
/// Synthetic values assert software contracts, not clinical accuracy.
final class PostNightAllocationEquivalenceTests: XCTestCase {
    private let origin = 1_790_000_000

    private func row(_ offset: Int, hr: Int = 70, worn: Bool = true,
                     pct: Int? = nil, kind: Spo2CandidateKind = .absent,
                     steps: Int? = nil, source: UInt8? = nil) -> V18Sample {
        let unix = UInt32(origin + offset)
        var aux: V18AuxiliaryDiagnostics?
        if let source {
            var inner = [UInt8](repeating: 0, count: 112)
            inner[0] = 0x2F
            inner[1] = 18
            inner[56] = source
            aux = V18AuxiliaryDiagnostics(inner: inner)
        }
        return V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: unix,
                                     unix: unix, subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: [], dynamicAccelG: worn ? 0.08 : 0.001,
            stepCounter: steps, skinTempC: worn ? nil : 20,
            spo2CandidatePct: pct, spo2CandidateKind: kind, auxiliaryDiagnostics: aux
        )
    }

    func testOxygenCanonicalMeanAndDiagnosticCountsRemainIndependent() {
        let rows = [
            row(0, pct: 70, kind: .saturated), // existing numeric eligibility is independent of the raw kind
            row(1, pct: 100, kind: .pct),
            row(2, worn: false, pct: 97, kind: .diagnostic),
            row(3, pct: 101, kind: .diagnostic),
            row(4, kind: .saturated),
            row(5, pct: 85, kind: .absent)
        ]
        XCTAssertFalse(rows[2].wearing)
        let expected = Spo2Summary(pct: 85, readings: 3, saturated: 2, diagnostic: 2, reason: nil)
        XCTAssertEqual(Recovery.spo2Summary(rows), expected)
        XCTAssertEqual(Recovery.spo2Summary(Array(rows.reversed())), expected)
    }

    func testOxygenConflictingReplayRetainsFirstEligibleAndUnavailableReason() {
        let good = row(1, pct: 90, kind: .pct)
        let other = row(1, pct: 100, kind: .saturated)
        let replay = [row(1, worn: false, pct: 97, kind: .diagnostic),
                      row(2, kind: .diagnostic), row(0, pct: 70, kind: .pct), good, other]
        XCTAssertEqual(Recovery.spo2Summary(replay),
            Spo2Summary(pct: 80, readings: 2, saturated: 0, diagnostic: 1, reason: nil))
        XCTAssertEqual(Recovery.spo2Summary([other, good]).pct, 100)
        let unavailable = Recovery.spo2Summary([row(0, worn: false, pct: 95, kind: .pct),
                                                row(1, kind: .saturated)])
        XCTAssertNil(unavailable.pct)
        XCTAssertEqual(unavailable.readings, 0)
        XCTAssertEqual(unavailable.saturated, 1)
        XCTAssertEqual(unavailable.reason,
            "the strap produced no eligible in-band (70-100) candidate — no SpO2 % is produced")
    }

    func testStepsCanonicalAndReplayPreserveSourceTombstonesWrapAndConflict() {
        let rows = [
            row(0, steps: 65530, source: 0),
            row(1, steps: 65535, source: 0),
            row(2, steps: 3, source: 0),
            row(3, steps: 4, source: 0x20), // unsupported source breaks continuity
            row(4, steps: 5, source: 0),
            row(5, steps: 7, source: 0),
            row(6, worn: false, steps: nil), // contact tombstone even without counter
            row(7, steps: 9, source: 0),
            row(8, steps: 10, source: 0)
        ]
        XCTAssertFalse(rows[6].wearing)
        XCTAssertEqual(StepCounter.total(rows), 12)
        XCTAssertEqual(StepCounter.total(Array(rows.reversed())), 12)
        XCTAssertEqual(StepCounter.total([row(5, steps: 8, source: 0)] + rows), 10)
        XCTAssertNil(StepCounter.total([row(0, steps: nil)]))
        XCTAssertEqual(StepCounter.total([row(0, steps: 1), row(1, steps: 1)]), 0)
        let cadence = (0...60).map { row($0, steps: 2 * $0, source: 0) }
        XCTAssertEqual(StepCounter.rate(cadence, at: 60), 120)
    }

    private func period(_ a: Int, _ b: Int) -> SleepPeriod {
        SleepPeriod(startUnix: origin + a, endUnix: origin + b,
                    quietFraction: 0, meanHR: 0, wakeEvents: 0)
    }

    private func assertStrainEquivalent(_ rows: [V18Sample], _ sleep: [SleepPeriod],
                                        file: StaticString = #filePath, line: UInt = #line) {
        // Exact earlier CaptureSummary predicate, retained as a reference
        // within the test; it does not redefine physiology or the score table.
        let filtered = rows.filter { sample in
            !sleep.contains { $0.startUnix <= sample.unix && sample.unix <= $0.endUnix }
        }
        let expected = WhoopDerivedStrain.raw(filtered, restingHR: 55, maxHR: 185)
        let actual = WhoopDerivedStrain.raw(rows, excludingSleepPeriods: sleep, restingHR: 55, maxHR: 185)
        XCTAssertEqual(actual?.bitPattern, expected?.bitPattern, file: file, line: line)
        XCTAssertEqual(WhoopDerivedStrain.score(rows, excludingSleepPeriods: sleep, restingHR: 55, maxHR: 185)?.bitPattern,
                       WhoopDerivedStrain.score(filtered, restingHR: 55, maxHR: 185)?.bitPattern,
                       file: file, line: line)
    }

    func testLazyStrainExclusionUsesSameAdjacentPairsAndThreeSecondCap() throws {
        let rows = [0, 1, 2, 3, 4, 20].map { row($0, hr: 180) }
        let sleep = [period(1, 3)]
        let intensity = try XCTUnwrap(WhoopDerivedStrain.intensity(hr: 180, restingHR: 55, maxHR: 185))
        let expectedRaw = intensity * 3 / 691200.0 + intensity * 3 / 691200.0
        XCTAssertEqual(WhoopDerivedStrain.raw(rows, excludingSleepPeriods: sleep,
                                             restingHR: 55, maxHR: 185)?.bitPattern,
                       expectedRaw.bitPattern)
        assertStrainEquivalent(rows, sleep)
        assertStrainEquivalent(rows, [period(0, 2), period(2, 4), period(9, 7)])
        assertStrainEquivalent(rows, [period(0, 20)])
        assertStrainEquivalent(rows, [period(1, 20)])
        assertStrainEquivalent([], sleep)
        let wearBreak = [row(0, hr: 180), row(4, hr: 180, worn: false), row(20, hr: 180)]
        XCTAssertEqual(WhoopDerivedStrain.raw(wearBreak, excludingSleepPeriods: [],
                                             restingHR: 55, maxHR: 185), 0)
    }

    func testLazyStrainArbitraryOrderKeepsOriginalFirstRecordFallback() {
        let rows = [row(0, hr: 110), row(1, hr: 140), row(2, hr: 180), row(5, hr: 195)]
        let conflict = row(2, hr: 180, worn: false)
        let sleep = [period(1, 1)]
        assertStrainEquivalent([conflict] + Array(rows.reversed()), sleep)
        assertStrainEquivalent(rows + [conflict], sleep)
        assertStrainEquivalent(Array(rows.reversed()), sleep)
    }
}

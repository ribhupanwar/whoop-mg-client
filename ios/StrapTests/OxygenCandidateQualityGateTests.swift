import Foundation
import XCTest
@testable import Strap

/// Regression tests for the nightly oxygen research candidate. The candidate is
/// uncalibrated; these tests pin only which observations may contribute to it.
/// Expected values are hand-computed from the fixtures, not produced by the code under test.
final class OxygenCandidateQualityGateTests: XCTestCase {
    private let start = 1_800_000_000

    /// A worn record at `second` with an optional in-band candidate and signed PSNR.
    private func record(_ second: Int, pct: Int? = nil, kind: Spo2CandidateKind? = nil,
                        raw: Int? = nil, psnrA: Int? = 40, motion: Double? = 0.01,
                        statusWord: Int? = nil, statusWord1: Int? = nil,
                        statusWord2: Int? = nil) -> V18Sample {
        let resolvedKind = kind ?? (pct == nil ? .absent : .pct)
        return V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(second),
                                     unix: UInt32(start + second), subsecQ15: 0),
            heartRate: 60,
            rrIntervalsMS: [1000],
            dynamicAccelG: motion,
            spo2CandidateRaw: raw ?? pct,
            spo2CandidatePct: pct,
            spo2CandidateKind: resolvedKind,
            psnrA: psnrA,
            statusWord: statusWord, statusWord1: statusWord1, statusWord2: statusWord2
        )
    }

    func testGatedMeanKeepsOnlyPSNRAtLeast35AndMotionAtMost002() throws {
        var rows: [V18Sample] = []
        rows += (0..<10).map { record($0, pct: 90, psnrA: 40, motion: 0.01) }     // accepted
        rows += (10..<20).map { record($0, pct: 80, psnrA: 20, motion: 0.01) }    // PSNR 20 dB: rejected
        rows += (20..<30).map { record($0, pct: 95, psnrA: 40, motion: 0.05) }    // motion 0.05 g: rejected
        rows += (30..<40).map { record($0, pct: 99, psnrA: -128, motion: 0.01) }  // unavailable sentinel
        let evidence = OxygenHighSignalEvidence.calculate(rows)
        let candidate = try XCTUnwrap(evidence.candidateMean)
        XCTAssertEqual(candidate, 90.0, accuracy: 1e-9)
        XCTAssertEqual(evidence.candidateMedian, 90.0)
        XCTAssertEqual(evidence.acceptedWindowSeconds, 10)
    }

    func testAllChannelSaturationDisqualifiesCandidateAndConflictingReplay() {
        let clear = (0..<5).map { record($0, pct: 94,
            statusWord: 0x0B40, statusWord1: 0x0C01, statusWord2: 0x0C06) }
        XCTAssertEqual(OxygenHighSignalEvidence.calculate(clear).candidateMedian, 94)
        let clipped = (5..<10).map { record($0, pct: 99,
            statusWord: 0x2B40, statusWord1: 0x0C01, statusWord2: 0x0C06) }
        let report = OxygenHighSignalEvidence.calculate(clear + clipped)
        XCTAssertEqual(report.candidateMedian, 94)
        XCTAssertEqual(report.acceptedSeconds, 5)
        let conflict = record(2, pct: 94, statusWord: 0x2B40,
            statusWord1: 0x0C01, statusWord2: 0x0C06)
        XCTAssertNil(OxygenHighSignalEvidence.calculate(clear + [conflict]).candidateMedian)
        XCTAssertEqual(OxygenHighSignalEvidence.calculate(clear + [conflict]).acceptedSeconds, 4)
    }

    func testNegativeSignedPSNRIsRejectedNotReinterpretedAsHighQuality() {
        // Raw 0xFF is signed -1 dB. Under an unsigned reading it would be 255 and pass;
        // signed decoding correctly treats it as poor quality.
        let rows = (0..<10).map { record($0, pct: 85, psnrA: -1, motion: 0.01) }
        XCTAssertNil(OxygenHighSignalEvidence.calculate(rows).candidateMean)
    }

    func testFewerThanFiveAcceptedSecondsReturnsNil() {
        let rows = (0..<4).map { record($0, pct: 92, psnrA: 40, motion: 0.01) }
        XCTAssertNil(OxygenHighSignalEvidence.calculate(rows).candidateMean)
    }

    func testFivePlusAcceptedSecondsIsTheGatedMean() throws {
        let rows = (0..<5).map { record($0, pct: 90, psnrA: 40, motion: 0.01) }
            + (5..<10).map { record($0, pct: 94, psnrA: 40, motion: 0.01) }
        XCTAssertEqual(try XCTUnwrap(OxygenHighSignalEvidence.calculate(rows).candidateMean), 92.0, accuracy: 1e-9)
    }

    func testSaturatedAndDiagnosticBytesAreNotCandidates() throws {
        var rows: [V18Sample] = []
        rows += (0..<10).map { record($0, pct: 90, psnrA: 40, motion: 0.01) }
        // Bit 7 set: saturated sentinel. Other nonzero codes: diagnostic. Neither is a percentage.
        rows += (10..<20).map { record($0, kind: .saturated, raw: 200, psnrA: 40, motion: 0.01) }
        rows += (20..<30).map { record($0, kind: .diagnostic, raw: 32, psnrA: 40, motion: 0.01) }
        XCTAssertEqual(try XCTUnwrap(OxygenHighSignalEvidence.calculate(rows).candidateMean), 90.0, accuracy: 1e-9)
    }

    func testNightlyBurstMedianWeightsQualifyingWindowsEqually() throws {
        // One short and one long burst must each contribute one median.
        let rows = (0..<5).map { record($0, pct: 90) }
            + (1200..<1225).map { record($0, pct: 98) }
        let evidence = OxygenHighSignalEvidence.calculate(rows)
        XCTAssertEqual(evidence.candidateMedian, 94)
        XCTAssertEqual(evidence.candidateMean, 96.7)
        XCTAssertEqual(evidence.observedWindows, 2)
        XCTAssertEqual(evidence.acceptedWindows, 2)
        XCTAssertEqual(evidence.acceptedWindowSeconds, 30)
        XCTAssertEqual(OxygenHighSignalEvidence.calculate(Array(rows.reversed())), evidence)
    }

    func testSeparateSparseBurstsCannotPoolSecondsToQualify() {
        let rows = (0..<3).map { record($0, pct: 90) }
            + (1200..<1202).map { record($0, pct: 98) }
        let evidence = OxygenHighSignalEvidence.calculate(rows)
        XCTAssertNotNil(evidence.candidateMean) // diagnostic mean only
        XCTAssertNil(evidence.candidateMedian)
        XCTAssertEqual(evidence.acceptedWindows, 0)
        XCTAssertEqual(evidence.acceptedWindowSeconds, 0)
    }

    func testRejectedBytesPreserveBoundariesButCannotContributeToMedian() {
        let rows = (0..<5).map { record($0, pct: 90) }
            + (5..<25).map { record($0, kind: .saturated, raw: 200) }
            + (25..<30).map { record($0, pct: 98) }
        let evidence = OxygenHighSignalEvidence.calculate(rows)
        XCTAssertEqual(evidence.observedWindows, 1)
        XCTAssertEqual(evidence.acceptedWindows, 1)
        XCTAssertEqual(evidence.acceptedWindowSeconds, 10)
        XCTAssertEqual(evidence.candidateMedian, 94)
    }

    func testConflictingSecondCannotQualifyAnOtherwiseShortBurst() {
        let rows = (0..<5).map { record($0, pct: 94) } + [record(2, pct: 95)]
        let evidence = OxygenHighSignalEvidence.calculate(rows)
        XCTAssertNil(evidence.candidateMedian)
        XCTAssertEqual(evidence.acceptedSeconds, 4)
        XCTAssertEqual(evidence, OxygenHighSignalEvidence.calculate(Array(rows.reversed())))
    }

    func testConflictingDuplicateSecondIsExcludedFromTheCandidate() throws {
        var rows = (0..<10).map { record($0, pct: 90, psnrA: 40, motion: 0.01) }
        // Two records for second 3 with different candidate values: the second is excluded entirely.
        rows.append(record(3, pct: 95, psnrA: 40, motion: 0.01))
        XCTAssertEqual(try XCTUnwrap(OxygenHighSignalEvidence.calculate(rows).candidateMean), 90.0, accuracy: 1e-9)
    }
}

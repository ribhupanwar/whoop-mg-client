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
                        raw: Int? = nil, psnrA: Int? = 40, motion: Double? = 0.01) -> V18Sample {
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
            psnrA: psnrA
        )
    }

    func testGatedMeanKeepsOnlyPSNRAtLeast35AndMotionAtMost002() throws {
        var rows: [V18Sample] = []
        rows += (0..<10).map { record($0, pct: 90, psnrA: 40, motion: 0.01) }     // accepted
        rows += (10..<20).map { record($0, pct: 80, psnrA: 20, motion: 0.01) }    // PSNR 20 dB: rejected
        rows += (20..<30).map { record($0, pct: 95, psnrA: 40, motion: 0.05) }    // motion 0.05 g: rejected
        rows += (30..<40).map { record($0, pct: 99, psnrA: -128, motion: 0.01) }  // unavailable sentinel
        let candidate = try XCTUnwrap(OxygenHighSignalEvidence.calculate(rows).candidateMean)
        XCTAssertEqual(candidate, 90.0, accuracy: 1e-9)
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

    func testConflictingDuplicateSecondIsExcludedFromTheCandidate() throws {
        var rows = (0..<10).map { record($0, pct: 90, psnrA: 40, motion: 0.01) }
        // Two records for second 3 with different candidate values: the second is excluded entirely.
        rows.append(record(3, pct: 95, psnrA: 40, motion: 0.01))
        XCTAssertEqual(try XCTUnwrap(OxygenHighSignalEvidence.calculate(rows).candidateMean), 90.0, accuracy: 1e-9)
    }
}

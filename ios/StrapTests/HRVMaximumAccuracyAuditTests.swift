import Foundation
import XCTest
@testable import Strap

/// HRV maximum-accuracy audit regression tests (see STRAP_HRV_MAXIMUM_ACCURACY_AUDIT.md).
///
/// Expected values come from an independent Python port of Hrv.nnIntervals and Hrv.evaluateRuns,
/// not from the Swift implementation under test. Confirmed defects are strict expected failures:
/// they stay green while the defect exists and report an unexpected success once it is fixed.
/// Characterization tests pin current behaviour so any change to it is deliberate.
final class HRVMaximumAccuracyAuditTests: XCTestCase {
    private let start = 1_800_000_000

    private func strictExpectedFailure(_ message: String, _ body: () -> Void) {
        let options = XCTExpectedFailure.Options()
        options.isStrict = true
        XCTExpectFailure(message, options: options, failingBlock: body)
    }

    private func makeSample(_ second: Int, rr: [Int]) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18, flags: 128,
                recordIndex: UInt32(start + second),
                unix: UInt32(start + second),
                subsecQ15: 0
            ),
            heartRate: 60,
            rrIntervalsMS: rr,
            dynamicAccelG: 0.01,
            sleepState: 2,
            rrPaddingValid: true
        )
    }

    /// Run A: 25 contiguous beats alternating 800 and 820 ms. Run B: 25 beats alternating 880 and 900 ms,
    /// starting after a 10 s gap. Returns the per-second samples and the flat RR list.
    private func twoRunFixture() -> (samples: [V18Sample], flat: [Double]) {
        let runA = (0..<25).map { $0 % 2 == 0 ? 800 : 820 }
        let runB = (0..<25).map { $0 % 2 == 0 ? 880 : 900 }
        var samples: [V18Sample] = []
        for (offset, value) in runA.enumerated() {
            samples.append(makeSample(offset, rr: [value]))
        }
        for (offset, value) in runB.enumerated() {
            samples.append(makeSample(35 + offset, rr: [value]))
        }
        return (samples, (runA + runB).map { Double($0) })
    }

    // MARK: - Passing reference checks

    /// Python reference: pairs only inside contiguous runs, 48 successive differences of 20 ms,
    /// RMSSD = 20.0 ms over 50 clean beats.
    func testFromSamplesRMSSDRespectsGapAndMatchesPythonReference() throws {
        let fixture = twoRunFixture()
        let result = Hrv.fromSamples(fixture.samples)
        XCTAssertEqual(result.nnBeats, 50)
        XCTAssertEqual(try XCTUnwrap(result.rmssdMS), 20.0, accuracy: 1e-9)
    }

    /// Characterization of the fixed relative artifact rule (20 percent of the local median).
    /// Jitter-free sinusoidal RSA at 6 cycles per minute, mean RR 1200 ms. The rule keeps all beats at
    /// 100 ms amplitude and rejects 12 of 60 at 200 ms and 24 of 60 at 350 ms. Counts match the Python port.
    /// Whether 200 to 350 ms RSA is physiological at rest is NOT established here.
    func testCharacterization_FixedRelativeThresholdRemovesLargeGenuineRSA() {
        XCTAssertEqual(Hrv.nnIntervals(sinusoidalRR(amplitude: 100)).count, 60)
        XCTAssertEqual(Hrv.nnIntervals(sinusoidalRR(amplitude: 200)).count, 48)
        XCTAssertEqual(Hrv.nnIntervals(sinusoidalRR(amplitude: 350)).count, 36)
    }

    private func sinusoidalRR(amplitude: Double) -> [Double] {
        (0..<60).map { index -> Double in
            (1200.0 + amplitude * sin(2.0 * Double.pi * Double(index) / 10.0)).rounded()
        }
    }

    /// Native status layout as currently pinned: heartKeyHRV at inner bytes 21 to 22 (little endian),
    /// heartKeyStress at inner byte 23, and 0xFFFF as the unavailable sentinel. The offsets are UNVERIFIED
    /// against firmware captures (see the audit document). This test pins the parser, not the protocol.
    func testCharacterization_NativeStatusLayoutIsPinnedButUnverified() {
        var inner = [UInt8](repeating: 0, count: 26)
        inner[21] = 0x59
        inner[22] = 0x01
        inner[23] = 42
        let status = NativeECGStatus(inner: inner)
        XCTAssertEqual(status.heartKeyHRVRaw, 345)
        XCTAssertEqual(status.heartKeyStressRaw, 42)
        XCTAssertEqual(status.variabilityRaw, 345)

        var unavailable = inner
        unavailable[21] = 0xFF
        unavailable[22] = 0xFF
        XCTAssertNil(NativeECGStatus(inner: unavailable).variabilityRaw)
    }

    // MARK: - Confirmed defect (strict expected failure)

    /// Defect SR-1. Hrv.fromRR flattens RR across the whole input and computes successive differences
    /// over the accepted list, so the beat before a 10 s gap is paired with the beat after it. The Python
    /// reference gives 22.857 ms for this flat list, versus 20.0 ms for the gap-aware path. SleepReport.stressSplit
    /// feeds flattened RR into Hrv.fromRR, so the sleep stress split is affected. Remove this marker when the
    /// stress path becomes gap-aware.
    func testDefect_SR1_FromRRPairsAcrossGapsUnlikeFromSamples() {
        let fixture = twoRunFixture()
        let flatRMSSD = Hrv.fromRR(fixture.flat).rmssdMS ?? -1
        strictExpectedFailure("SR-1: fromRR pairs the beat before a gap with the beat after it") {
            XCTAssertEqual(flatRMSSD, 20.0, accuracy: 0.01)
        }
    }
}

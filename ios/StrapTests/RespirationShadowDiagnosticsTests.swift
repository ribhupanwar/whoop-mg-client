import Foundation
import XCTest
@testable import Strap

/// Shadow spectral and autocorrelation diagnostics, plus adversarial RR fixtures.
/// Assertions are exact, or wide invariants derived analytically from the fixture
/// design. Cases RR alone cannot separate are documented in
/// docs/research/respiration-literature-complexity-and-info-loss.md and are not
/// asserted as correct behaviour.
final class RespirationShadowDiagnosticsTests: XCTestCase {
    private typealias Diagnostics = RespirationShadowSpectralDiagnostics
    private typealias Candidate = RespirationEmptySecondCandidate
    private let start = 1_800_000_000

    private func sinusoid(count: Int, hz: Double, sampleHz: Double) -> [Double] {
        (0..<count).map { index -> Double in
            cos(2.0 * Double.pi * hz * Double(index) / sampleHz)
        }
    }

    /// Deterministic uniform noise in [-0.5, 0.5) from a 64-bit LCG.
    private func uniformNoise(count: Int, seed: UInt64) -> [Double] {
        var state = seed
        return (0..<count).map { _ -> Double in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / 9_007_199_254_740_992.0 - 0.5
        }
    }

    private func makeSample(_ index: Int, hr: Int, rr: [Int]) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18, flags: 128,
                recordIndex: UInt32(start + index),
                unix: UInt32(start + index),
                subsecQ15: 0
            ),
            heartRate: hr,
            rrIntervalsMS: rr,
            dynamicAccelG: 0.01,
            sleepState: 2,
            rrPaddingValid: true
        )
    }

    /// Beat stream from a closed-form RR(t). Each closing beat is binned into its second,
    /// matching the existing low-HR fixtures.
    private func records(hr: Int, seconds: Int, rrAt: (Double) -> Double) -> [V18Sample] {
        var beats: [Int: [Int]] = [:]
        var t = 0.0
        while t < Double(seconds) {
            let value = min(max(Int(rrAt(t).rounded()), 300), 2000)
            t += Double(value) / 1000.0
            if t < Double(seconds) {
                beats[Int(t), default: []].append(value)
            }
        }
        return (0..<seconds).map { makeSample($0, hr: hr, rr: beats[$0] ?? []) }
    }

    // MARK: - Spectral prominence

    func testSinusoidHasLargePeakToMedianRatio() throws {
        let x = sinusoid(count: 1200, hz: 0.25, sampleHz: 4)
        let result = try XCTUnwrap(
            Diagnostics.peakToMedian(x, sampleHz: 4, loHz: 0.05, hiHz: 0.5, stepHz: 0.005)
        )
        XCTAssertEqual(result.hz, 0.25, accuracy: 0.005)
        XCTAssertGreaterThan(result.ratio, 50)
    }

    func testWhiteNoisePeakToMedianStaysModest() throws {
        for seed in UInt64(1)...4 {
            let x = uniformNoise(count: 1200, seed: seed)
            let result = try XCTUnwrap(
                Diagnostics.peakToMedian(x, sampleHz: 4, loHz: 0.05, hiHz: 0.5, stepHz: 0.005)
            )
            XCTAssertLessThan(result.ratio, 40, "seed \(seed)")
        }
    }

    // MARK: - Autocorrelation agreement

    func testACFRecoversExactBreathingRate() throws {
        // Period 16 samples at 4 Hz is exactly 15 cpm, on the lag grid.
        let x = sinusoid(count: 1200, hz: 0.25, sampleHz: 4)
        let rpm = try XCTUnwrap(Diagnostics.acfRPM(x, sampleHz: 4, minRPM: 8, maxRPM: 25))
        XCTAssertEqual(rpm, 15.0, accuracy: 0.01)
    }

    // MARK: - Harmonic discrimination

    func testEqualAmplitudeHarmonicsAreIndistinguishableByPower() throws {
        // 0.25 Hz and 0.50 Hz both fall exactly on the DFT grid for 1200 samples at 4 Hz,
        // so the two components are orthogonal and carry equal power.
        let fundamental = sinusoid(count: 1200, hz: 0.25, sampleHz: 4)
        let harmonic = sinusoid(count: 1200, hz: 0.50, sampleHz: 4)
        let x = zip(fundamental, harmonic).map { pair -> Double in pair.0 + pair.1 }
        let ratio = try XCTUnwrap(Diagnostics.harmonicRatio(x, fundamentalHz: 0.25, sampleHz: 4))
        XCTAssertEqual(ratio, 1.0, accuracy: 0.01)
    }

    // MARK: - Adversarial RR fixtures

    /// A periodic artifact at 15 cpm that modulates RR exactly as RSA does produces the same
    /// RR series. No RR-only estimator can separate them, so the candidate publishes 15. This
    /// characterizes the limit; it is not evidence that the artifact is respiration.
    func testInBandPeriodicArtifactIsIndistinguishableFromRSA() throws {
        let base = 60_000.0 / 70.0
        let artifact = records(hr: 70, seconds: 1200) { t in
            base + 60.0 * sin(2.0 * Double.pi * 0.25 * t)
        }
        let rpm = try XCTUnwrap(Candidate.estimate(artifact).breathsPerMinute)
        XCTAssertEqual(rpm, 15.0, accuracy: 1.0)
    }

    /// Adversarial cross-window drift: 15 cpm for ten minutes, then about 20 cpm. Each window is
    /// individually periodic, but the windows disagree. Half-of-windows consensus must refuse.
    /// Derived analytically: the four window medians are 15, 15, 20, 20, so the centre is about 17.5
    /// and no window lies within 2 bpm of it. Confirm against the CI log.
    func testCrossWindowDriftIsRefusedByConsensus() {
        let base = 60_000.0 / 70.0
        let drift = records(hr: 70, seconds: 1200) { t in
            let hz = t < 600 ? 0.25 : 0.3333
            return base + 60.0 * sin(2.0 * Double.pi * hz * t)
        }
        XCTAssertNil(Candidate.estimate(drift).breathsPerMinute)
        XCTAssertNil(Respiration.estimate(drift).breathsPerMinute)
    }
}

import Foundation
import XCTest
@testable import Strap

/// Deterministic noise and periodic-artifact fixtures for the respiratory spectral path.
/// Seeded PRNG, so every run is reproducible. Synthetic signals only, not measurements.
///
/// Asserted: the consensus-gate integrity invariant under noise, and rejection of a
/// periodic artifact below the respiratory band. The false-positive rate for noise is
/// NOT asserted; it is printed as RESP_NOISE lines for review in the CI log.
final class RespirationNoiseFixtureTests: XCTestCase {
    private typealias Candidate = RespirationEmptySecondCandidate
    private let start = 1_800_000_000

    private enum NoiseModel {
        case white(sd: Double)
        case jitter(half: Double)
        case colored(phi: Double, sd: Double)
        case sinusoid(amplitudeMS: Double, hz: Double)

        var name: String {
            switch self {
            case .white: return "white"
            case .jitter: return "uniformJitter"
            case .colored: return "colored"
            case .sinusoid(_, let hz): return "sinusoid\(hz)Hz"
            }
        }
    }

    /// splitmix64: small, fast, and identical on every platform.
    private struct DeterministicRNG {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func uniform() -> Double {
            Double(next() >> 11) / 9_007_199_254_740_992.0
        }

        mutating func gaussian() -> Double {
            let u1 = max(uniform(), 1e-12)
            let u2 = uniform()
            return (-2.0 * log(u1)).squareRoot() * cos(2.0 * Double.pi * u2)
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

    /// Beat stream from a generative model. Each R-R value is binned into the
    /// second in which its closing beat occurs, matching the existing fixtures.
    private func records(model: NoiseModel, hr: Int, seconds: Int, seed: UInt64) -> [V18Sample] {
        var rng = DeterministicRNG(seed: seed)
        var beats: [Int: [Int]] = [:]
        let base = 60_000.0 / Double(hr)
        var colored = 0.0
        var t = 0.0
        while t < Double(seconds) {
            var rr = base
            switch model {
            case .white(let sd):
                rr += sd * rng.gaussian()
            case .jitter(let half):
                rr += half * (2.0 * rng.uniform() - 1.0)
            case .colored(let phi, let sd):
                colored = phi * colored + sd * rng.gaussian()
                rr += colored
            case .sinusoid(let amplitudeMS, let hz):
                rr += amplitudeMS * sin(2.0 * Double.pi * hz * t)
            }
            let value = min(max(Int(rr.rounded()), 300), 2000)
            t += Double(value) / 1000.0
            if t < Double(seconds) {
                beats[Int(t), default: []].append(value)
            }
        }
        return (0..<seconds).map { makeSample($0, hr: hr, rr: beats[$0] ?? []) }
    }

    func testSeededFixturesAreReproducible() {
        let first = records(model: .white(sd: 40), hr: 60, seconds: 300, seed: 3)
        let repeated = records(model: .white(sd: 40), hr: 60, seconds: 300, seed: 3)
        let other = records(model: .white(sd: 40), hr: 60, seconds: 300, seed: 4)
        XCTAssertEqual(first, repeated)
        XCTAssertNotEqual(first, other)
    }

    /// A strong 6 cpm (0.10 Hz) Mayer-band artifact sits below the 8-25 breaths/min band.
    /// Its dominant spectral bin must be filtered, so neither estimator may publish.
    func testMayerWaveBelowRespiratoryBandIsNotPublished() {
        let rows = records(model: .sinusoid(amplitudeMS: 60, hz: 0.10), hr: 70, seconds: 1200, seed: 7)
        XCTAssertNil(Candidate.estimate(rows).breathsPerMinute)
        XCTAssertNil(Respiration.estimate(rows).breathsPerMinute)
    }

    /// Gate-integrity invariant: whenever the candidate publishes, a majority of attempted
    /// windows must agree and the value must lie inside the plausible band. This holds by
    /// construction, and the test guards against a future edit that weakens it.
    func testNoiseNeverPublishesWithoutConsensus() {
        let models: [NoiseModel] = [.white(sd: 40), .jitter(half: 60), .colored(phi: 0.98, sd: 10)]
        for model in models {
            for seed in UInt64(1)...6 {
                let rows = records(model: model, hr: 60, seconds: 1200, seed: seed)
                let candidate = Candidate.estimate(rows)
                let production = Respiration.estimate(rows)
                print("RESP_NOISE model=\(model.name) seed=\(seed) "
                      + "candidate=\(String(describing: candidate.breathsPerMinute)) "
                      + "candidateWindows=\(candidate.acceptedWindows)/\(candidate.attemptedWindows) "
                      + "candidateAgreeing=\(candidate.agreeingWindows) "
                      + "production=\(String(describing: production.breathsPerMinute))")
                if let value = candidate.breathsPerMinute {
                    XCTAssertGreaterThanOrEqual(candidate.agreeingWindows * 2,
                                                candidate.attemptedWindows,
                                                "\(model.name) seed \(seed)")
                    XCTAssertTrue((8.0...25.0).contains(value), "\(model.name) seed \(seed)")
                }
            }
        }
    }
}

import Foundation

/// Guarded STRAP adaptation of published SP-C2 coefficients, not WHOOP's
/// proprietary score. The stress term is deliberately omitted: STRAP's stress
/// measure is not validated as equivalent to the reference's high-stress minutes.
enum SleepPerformanceSPC2 {
    struct Decision: Equatable {
        let score: Double
        let model: String
    }

    static let version = "sp-c2-duration-consistency-v1"
    static let fallbackVersion = "strap-legacy-composite-v1"

    static func select(asleepHours: Double, needHours: Double,
                       consistencyPct: Double?, legacyScore: Double,
                       enabled: Bool = true) -> Decision {
        let fallback = Decision(score: legacyScore, model: fallbackVersion)
        guard enabled, asleepHours.isFinite, needHours.isFinite,
              asleepHours > 0, asleepHours <= 24, needHours > 0, needHours <= 24,
              let consistencyPct, consistencyPct.isFinite,
              (0...100).contains(consistencyPct) else { return fallback }
        // Unlike the upstream export, zero consistency in STRAP is an actual
        // measured zero, not a sentinel. Missing consistency falls back.
        let raw = 94.81929 - 4.67893 * pow(asleepHours / needHours, -2.88390)
            + 0.23588 * (consistencyPct - 80)
        // Short-sleep extrapolation can go negative. Do not clip a broken
        // candidate into a seemingly valid measurement.
        guard raw.isFinite, (0...100).contains(raw) else { return fallback }
        return Decision(score: raw, model: version)
    }
}

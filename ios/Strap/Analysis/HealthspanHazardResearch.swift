import Foundation

/// PUBLIC hazard-ratio effective-age transform from WHOOP's 2025 Healthspan
/// white paper. Adjusted hazard ratios and nine individual curves are NOT
/// published: callers must provide scientifically supported, versioned values.
/// This model does not assert WHOOP Age parity and is not medical advice.
enum HealthspanHazardResearch {
    static let requiredContributors: Set<HealthspanContributor> =
        Set(HealthspanContributor.allCases)

    struct Impact: Equatable {
        let contributor: HealthspanContributor
        /// Hazard ratio relative to an explicit healthy reference, AFTER
        /// independently validated correlation adjustments, if applicable.
        let adjustedHazardRatio: Double
        let source: String
    }

    struct Estimate: Equatable {
        let chronologicalAge: Double
        let estimatedAge: Double
        let totalAgeImpact: Double
        let perContributorYears: [HealthspanContributor: Double]
    }

    /// Effective-age delta = ln(HR) / 0.1 = 10 * ln(HR).
    /// No placeholder coefficients or missing-contributor zero filling.
    static func ageImpact(hazardRatio: Double) -> Double? {
        guard hazardRatio.isFinite, hazardRatio > 0 else { return nil }
        let years = 10.0 * log(hazardRatio)
        return years.isFinite ? years : nil
    }

    static func estimate(chronologicalAge: Double, impacts: [Impact]) -> Estimate? {
        guard chronologicalAge.isFinite, (18...120).contains(chronologicalAge),
              impacts.count == requiredContributors.count else { return nil }

        var yearsByContributor: [HealthspanContributor: Double] = [:]
        for impact in impacts {
            guard !impact.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  yearsByContributor[impact.contributor] == nil,
                  let years = ageImpact(hazardRatio: impact.adjustedHazardRatio)
            else { return nil }
            yearsByContributor[impact.contributor] = years
        }
        guard Set(yearsByContributor.keys) == requiredContributors else { return nil }
        let sum = yearsByContributor.values.reduce(0, +)
        let age = chronologicalAge + sum
        guard sum.isFinite, age.isFinite else { return nil }
        return Estimate(chronologicalAge: chronologicalAge, estimatedAge: age,
                        totalAgeImpact: sum, perContributorYears: yearsByContributor)
    }

    /// White paper: compare current six-month WHOOP Age against a six-month
    /// projected age using sustained recent 30-day habits. Unlike WHOOP's
    /// undisclosed projection model, this function accepts BOTH evaluated ages.
    /// Results cannot be computed until both complete nine-metric models exist.
    static func paceOfAging(currentAge: Double, projectedAgeInSixMonths: Double) -> Double? {
        guard currentAge.isFinite, projectedAgeInSixMonths.isFinite else { return nil }
        let raw = (projectedAgeInSixMonths - currentAge) / 0.5
        return raw.isFinite ? min(3.0, max(-1.0, raw)) : nil
    }
}

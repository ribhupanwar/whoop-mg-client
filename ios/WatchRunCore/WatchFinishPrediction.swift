import Foundation

/// Watch-only, non-biometric finish prediction. Never uses HRV, recovery or strain.
enum WatchFinishPrediction {
    static let raceDistances: [Double] = [5_000, 10_000, 21_097.5, 42_195]

    /// Predicts active moving seconds at a selected distance using observed average pace.
    /// Returns nil for sparse, implausible or non-finite GPS-derived observations.
    static func projectedActiveSeconds(distanceMeters: Double,
                                       activeSeconds: TimeInterval,
                                       targetMeters: Double) -> TimeInterval? {
        guard distanceMeters.isFinite, activeSeconds.isFinite, targetMeters.isFinite,
              distanceMeters >= 500, activeSeconds >= 60,
              targetMeters > distanceMeters, targetMeters <= 42_195,
              activeSeconds / distanceMeters >= 0.10,
              activeSeconds / distanceMeters <= 1.8 else { return nil }
        let projected = activeSeconds * targetMeters / distanceMeters
        return projected.isFinite ? projected : nil
    }

    static func remainingActiveSeconds(distanceMeters: Double,
                                       activeSeconds: TimeInterval,
                                       targetMeters: Double) -> TimeInterval? {
        guard let total = projectedActiveSeconds(distanceMeters: distanceMeters,
                                                activeSeconds: activeSeconds,
                                                targetMeters: targetMeters) else { return nil }
        return max(0, total - activeSeconds)
    }
}

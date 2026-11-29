import Foundation

/// Personal records for standard running distances (in seconds).
struct WatchPersonalRecords: Codable, Equatable {
    static let distances: [(label: String, meters: Double)] = [
        ("1K", 1_000),
        ("5K", 5_000),
        ("10K", 10_000),
        ("Half", 21_097.5),
        ("Full", 42_195),
    ]

    /// Best active elapsed seconds keyed by distance label ("1K", "5K", "10K", "Half", "Full").
    var bestSecondsByDistance: [String: TimeInterval] = [:]

    /// Evaluates a completed (or in-progress) run and returns newly broken PR labels.
    mutating func update(distanceMeters: Double, activeSeconds: TimeInterval) -> [String] {
        guard distanceMeters.isFinite, activeSeconds.isFinite,
              distanceMeters >= 1_000, activeSeconds >= 120 else { return [] }
        var broken: [String] = []
        let avgPacePerMeter = activeSeconds / distanceMeters
        guard avgPacePerMeter >= 0.10, avgPacePerMeter <= 1.8 else { return [] }
        for item in Self.distances where distanceMeters >= item.meters {
            let estimatedTime = avgPacePerMeter * item.meters
            let prev = bestSecondsByDistance[item.label]
            if prev == nil || estimatedTime < prev! {
                bestSecondsByDistance[item.label] = estimatedTime
                broken.append(item.label)
            }
        }
        return broken
    }
}

/// First-half vs second-half aerobic decoupling (cardiac drift %) when valid HR & GPS exist.
struct WatchCardiacDrift: Equatable {
    /// Positive percentage = HR rose relative to pace in second half (cardiac drift).
    let driftPercent: Double
    let firstHalfAvgHR: Double
    let secondHalfAvgHR: Double

    static func evaluate(hrSamples: [(elapsed: TimeInterval, bpm: Double)],
                         firstHalfDistance: Double,
                         secondHalfDistance: Double,
                         totalElapsed: TimeInterval) -> WatchCardiacDrift? {
        guard totalElapsed >= 1_200,
              firstHalfDistance >= 1_000, secondHalfDistance >= 1_000 else { return nil }
        let midpoint = totalElapsed / 2.0
        let firstHR = hrSamples.filter { $0.elapsed < midpoint && (40...225).contains($0.bpm) }.map(\.bpm)
        let secondHR = hrSamples.filter { $0.elapsed >= midpoint && (40...225).contains($0.bpm) }.map(\.bpm)
        guard firstHR.count >= 6, secondHR.count >= 6 else { return nil }

        let avgHR1 = firstHR.reduce(0, +) / Double(firstHR.count)
        let avgHR2 = secondHR.reduce(0, +) / Double(secondHR.count)
        let speed1 = firstHalfDistance / midpoint
        let speed2 = secondHalfDistance / midpoint
        guard avgHR1 > 0, avgHR2 > 0, speed1 > 0, speed2 > 0 else { return nil }

        // Efficiency Factor = speed (m/min) / HR; drift = (EF1 - EF2) / EF1 * 100
        let ef1 = (speed1 * 60.0) / avgHR1
        let ef2 = (speed2 * 60.0) / avgHR2
        let drift = ((ef1 - ef2) / ef1) * 100.0
        guard drift.isFinite, (-40...60).contains(drift) else { return nil }
        return WatchCardiacDrift(driftPercent: drift, firstHalfAvgHR: avgHR1, secondHalfAvgHR: avgHR2)
    }
}

enum WatchReadinessTier: String, Codable, CaseIterable {
    case unspecified
    case green
    case yellow
    case red

    var label: String {
        switch self {
        case .unspecified: return "Not Set"
        case .green: return "Green (Peak)"
        case .yellow: return "Yellow (Steady)"
        case .red: return "Red (Recover)"
        }
    }

    var coachingCue: String {
        switch self {
        case .unspecified: return "Set readiness in Coach & Anchors for tailored pacing."
        case .green: return "Green readiness: cleared for threshold or race pace."
        case .yellow: return "Yellow readiness: keep effort aerobic and controlled."
        case .red: return "Red readiness: prioritize easy Zone 1–2 recovery pace."
        }
    }
}

struct WatchSensorProvenance: Codable, Equatable {
    var gpsSource: String = "Apple Watch GPS"
    var heartRateSource: String = "Apple Watch HealthKit"
    var cadenceSource: String = "Unavailable"
    var whoopWatchBleStatus: String = "Unsupported (WHOOP 5.0 pairs with iPhone)"
}

struct WatchPostRunSummary: Equatable {
    let distanceMeters: Double
    let elapsedSeconds: TimeInterval
    let averagePaceSecondsPerKm: Double?
    let averageHR: Double?
    let qualifiedStrain: Double?
    let cardiacDriftPercent: Double?
    let brokenPRs: [String]
    let coachingNote: String
}

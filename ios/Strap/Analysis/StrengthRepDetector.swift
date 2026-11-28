import Foundation

/// Experimental, opt-in strength recognition core. No automatic workout writes.
/// Input samples must be timestamped, calibrated wrist acceleration in g.
struct StrengthMotionSample: Sendable {
    let time: TimeInterval
    let x: Double
    let y: Double
    let z: Double
}

struct StrengthRepCandidate: Sendable, Equatable {
    let time: TimeInterval
    let amplitude: Double
}

struct StrengthSessionSummary: Sendable {
    let startedAt: Date
    let endedAt: Date
    let exercise: String?
    let repetitions: Int
    let sets: Int
    let activeSeconds: TimeInterval
    let restSeconds: TimeInterval
    let estimatedCalories: Double?
    let meanHeartRate: Double?
    let confidence: Double
}

/// Conservative movement-cycle detector. Deliberately does not infer an exercise
/// name or energy expenditure from acceleration alone.
struct StrengthRepDetector {
    private(set) var candidates: [StrengthRepCandidate] = []
    private var lastTime: TimeInterval?
    private var filtered = 0.0
    private var previous = 0.0
    private var rising = false
    private var trough = 0.0
    private var lastRepTime = -Double.infinity

    mutating func ingest(_ sample: StrengthMotionSample) {
        guard sample.time.isFinite, sample.x.isFinite, sample.y.isFinite,
              sample.z.isFinite else { return }
        if let lastTime {
            let dt = sample.time - lastTime
            guard dt > 0, dt <= 0.5 else {
                self.lastTime = sample.time
                filtered = 0
                previous = 0
                rising = false
                return
            }
        }
        lastTime = sample.time
        // Dynamic acceleration after gravity removal is required by the caller.
        let magnitude = sqrt(sample.x * sample.x + sample.y * sample.y + sample.z * sample.z)
        filtered = 0.18 * magnitude + 0.82 * filtered
        if filtered < previous { rising = false }
        if filtered > previous {
            if !rising {
                let amplitude = previous - trough
                if amplitude >= 0.16 && sample.time - lastRepTime >= 0.65 {
                    candidates.append(.init(time: sample.time, amplitude: amplitude))
                    lastRepTime = sample.time
                }
                trough = previous
            }
            rising = true
        }
        if !rising { trough = min(trough, filtered) }
        previous = filtered
    }

    /// A set requires at least three plausible repetitions, separated by no
    /// more than 4 seconds; longer pauses create distinct sets.
    func sets() -> [[StrengthRepCandidate]] {
        var groups: [[StrengthRepCandidate]] = []
        for candidate in candidates {
            if let last = groups.last?.last, candidate.time - last.time <= 4 {
                groups[groups.count - 1].append(candidate)
            } else {
                groups.append([candidate])
            }
        }
        return groups.filter { $0.count >= 3 }
    }

    var confirmedRepetitions: Int { sets().reduce(0) { $0 + $1.count } }
}

/// All exercise labels require a separately validated, device-specific model.
/// Never treat an unknown movement as a named lift.
enum StrengthExerciseRecognition: Sendable, Equatable {
    case unknown
    case candidate(name: String, confidence: Double)

    var safeLabel: String? {
        guard case let .candidate(name, confidence) = self,
              confidence.isFinite, confidence >= 0.90 else { return nil }
        return name
    }
}

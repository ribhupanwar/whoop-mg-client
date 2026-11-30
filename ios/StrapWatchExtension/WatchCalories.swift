import Foundation

// Sex is the canonical shared enum declared in Shared/ActivityKind.swift
// (cases male, female, unspecified). It is NOT redeclared here.

struct WatchCalories {
    static func bmrKcalPerDay(weightKg: Double, heightCm: Double, age: Double, sex: Sex) -> Double? {
        guard weightKg > 0, heightCm > 0, age > 0 else { return nil }
        switch sex {
        case .male:
            return 10 * weightKg + 6.25 * heightCm - 5 * age + 5
        case .female:
            return 10 * weightKg + 6.25 * heightCm - 5 * age - 161
        case .unspecified:
            return (10 * weightKg + 6.25 * heightCm - 5 * age + 5 + 10 * weightKg + 6.25 * heightCm - 5 * age - 161) / 2
        }
    }
    
    static func gateHR(restingHR: Double, maxHR: Double) -> Double? {
        guard maxHR > restingHR, restingHR > 0 else { return nil }
        return restingHR + 0.3 * (maxHR - restingHR)
    }
    
    static func keytelKcalPerS(hr: Double, maxHR: Double, weightKg: Double, age: Double, sex: Sex) -> Double {
        let sexFactor = sex == .male ? 1.0 : 0.0
        return (hr - 60) * (0.6309 * weightKg + 0.1988 * (maxHR - hr) + 0.2017 * age + 0.6343 * sexFactor - 55.0969) / 3600
    }
}

final class WatchCalorieShadowCapture {
    struct Anchors: Codable, Equatable {
        struct Profile: Codable, Equatable {
            let weightKg: Double
            let heightCm: Double
            let age: Double
            let sex: Sex
            let recoveredBaseline: Int
        }
        let profile: Profile
        let restingHR: Double
        let maxHR: Double
    }

    struct Sample: Codable, Equatable {
        let hr: Int
        let at: Date
    }

    private var samples: [Sample] = []
    private var anchors: Anchors?
    private var interrupted = false

    func append(hr: Int, at: Date, anchors: Anchors?) {
        guard !interrupted else { return }
        self.anchors = anchors
        samples.append(Sample(hr: hr, at: at))
    }
    
    func interrupt() {
        interrupted = true
    }
    
    func evidence(for session: WatchWorkoutSession) -> WatchCalorieShadowEvidence? {
        guard !samples.isEmpty else { return nil }
        return WatchCalorieShadowEvidence(
            workoutID: session.id,
            anchors: anchors,
            samples: samples
        )
    }
}

struct WatchCalorieShadowEvidence: Codable, Equatable {
    let workoutID: UUID
    let anchors: WatchCalorieShadowCapture.Anchors?
    let samples: [WatchCalorieShadowCapture.Sample]
}

extension WatchCalorieShadowCapture {
    static func write(_ evidence: WatchCalorieShadowEvidence, support: URL) throws {
        let dir = support.appendingPathComponent("Strap/CalorieShadow", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(evidence.workoutID.uuidString).json")
        let data = try JSONEncoder().encode(evidence)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
    
    static func remove(id: UUID, support: URL) {
        let file = support.appendingPathComponent("Strap/CalorieShadow/\(id.uuidString).json")
        try? FileManager.default.removeItem(at: file)
    }
}
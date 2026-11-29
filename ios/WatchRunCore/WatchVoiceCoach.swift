import Foundation

/// Configurable AirPods / Watch voice & haptic coaching scheduler.
struct WatchVoiceCoachPolicy: Codable, Equatable {
    enum SplitFrequency: String, Codable, CaseIterable {
        case every1km
        case every5min
        case every10min
        case off
    }

    var speakSplits: Bool = true
    var splitFrequency: SplitFrequency = .every1km
    var speakNavigation: Bool = true
    var speakPaceAlerts: Bool = false
    var targetPaceSecondsPerKm: Int = 360
    var speakZoneAlerts: Bool = false
    var speakFinishPrediction: Bool = true
    var fuelIntervalMinutes: Int = 0 // 0 = off; 20, 30, 45
    var intervalWorkSeconds: Int = 0 // 0 = off
    var intervalRestSeconds: Int = 0
    var quietMode: Bool = false
    var language: String = "en-US"
}

struct WatchCoachCue: Equatable {
    enum HapticKind: Equatable {
        case split
        case turn
        case warning
        case fuel
        case interval
        case finish
    }

    let english: String
    let hindi: String
    let haptic: HapticKind
}

/// Stateful cue generator for splits, fuel/hydration, intervals, and finish predictions.
struct WatchVoiceCoachState {
    var nextTimeSplitSeconds: TimeInterval = 300
    var nextFuelSeconds: TimeInterval = 0
    var nextFinishAnnouncementKm: Int = 5
    private var intervalPhaseStart: TimeInterval = 0
    private var inWorkInterval = true

    mutating func reset(policy: WatchVoiceCoachPolicy) {
        switch policy.splitFrequency {
        case .every5min: nextTimeSplitSeconds = 300
        case .every10min: nextTimeSplitSeconds = 600
        case .every1km, .off: nextTimeSplitSeconds = .infinity
        }
        nextFuelSeconds = policy.fuelIntervalMinutes > 0
            ? TimeInterval(policy.fuelIntervalMinutes * 60)
            : .infinity
        nextFinishAnnouncementKm = 5
        intervalPhaseStart = 0
        inWorkInterval = true
    }

    mutating func pollCues(elapsed: TimeInterval,
                           distanceMeters: Double,
                           targetRaceMeters: Double?,
                           projectedFinishSeconds: TimeInterval?,
                           policy: WatchVoiceCoachPolicy) -> [WatchCoachCue] {
        var cues: [WatchCoachCue] = []

        // Time-based splits (5 min / 10 min)
        if policy.speakSplits,
           (policy.splitFrequency == .every5min || policy.splitFrequency == .every10min),
           elapsed >= nextTimeSplitSeconds {
            let mins = Int(elapsed) / 60
            let km = String(format: "%.2f", distanceMeters / 1000)
            cues.append(WatchCoachCue(
                english: "\(mins) minutes elapsed. Distance \(km) kilometers.",
                hindi: "\(mins) मिनट पूरे। दूरी \(km) किलोमीटर।",
                haptic: .split
            ))
            let step: TimeInterval = policy.splitFrequency == .every5min ? 300 : 600
            nextTimeSplitSeconds += step
        }

        // Fuel & hydration reminder
        if policy.fuelIntervalMinutes > 0, elapsed >= nextFuelSeconds {
            cues.append(WatchCoachCue(
                english: "Fuel and hydration check. Take water or gel if needed.",
                hindi: "पानी और ऊर्जा का समय। ज़रूरत हो तो पानी पिएँ।",
                haptic: .fuel
            ))
            nextFuelSeconds += TimeInterval(policy.fuelIntervalMinutes * 60)
        }

        // Interval work/rest cues
        if policy.intervalWorkSeconds > 0, policy.intervalRestSeconds > 0 {
            let dur = TimeInterval(inWorkInterval ? policy.intervalWorkSeconds : policy.intervalRestSeconds)
            if elapsed - intervalPhaseStart >= dur {
                intervalPhaseStart = elapsed
                inWorkInterval.toggle()
                if inWorkInterval {
                    cues.append(WatchCoachCue(
                        english: "Interval work. Pick up the pace.",
                        hindi: "इंटरवल शुरू। रफ़्तार बढ़ाएँ।",
                        haptic: .interval
                    ))
                } else {
                    cues.append(WatchCoachCue(
                        english: "Interval recovery. Easy jog.",
                        hindi: "रिकवरी समय। धीमी दौड़।",
                        haptic: .interval
                    ))
                }
            }
        }

        // Finish prediction milestone every 5 km
        let kmDone = Int(distanceMeters / 1000)
        if policy.speakFinishPrediction,
           let projectedFinishSeconds,
           let targetRaceMeters,
           kmDone >= nextFinishAnnouncementKm,
           distanceMeters < targetRaceMeters {
            let totalMin = Int(projectedFinishSeconds) / 60
            let totalSec = Int(projectedFinishSeconds) % 60
            let targetKm = String(format: "%.1f", targetRaceMeters / 1000)
            cues.append(WatchCoachCue(
                english: "Projected \(targetKm) kilometer finish: \(totalMin) minutes \(totalSec) seconds.",
                hindi: "अनुमानित \(targetKm) किलोमीटर समय: \(totalMin) मिनट \(totalSec) सेकंड।",
                haptic: .finish
            ))
            nextFinishAnnouncementKm = kmDone + 5
        }

        return cues
    }
}

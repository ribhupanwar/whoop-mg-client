import AVFoundation
import CoreLocation
import Foundation

// MARK: - Auto-Pause / Auto-Resume (Phase 12, OpenStrap Workout Runner)

struct WorkoutAutoPauseMonitor: Equatable {
    static let stationarySpeedThresholdMPS = 0.45
    static let movingSpeedThresholdMPS = 0.90
    static let stationaryDwellSeconds: TimeInterval = 10.0
    // Match the existing Watch run recorder's continuity boundary.
    static let maximumObservationGapSeconds: TimeInterval = 15.0

    private(set) var stationarySince: Date?
    private(set) var lastObservedLocationAt: Date?
    private(set) var manualPauseActive: Bool = false
    private(set) var autoPaused: Bool = false

    enum Action: Equatable {
        case none
        case autoPause
        case autoResume
    }

    mutating func reset() {
        stationarySince = nil
        lastObservedLocationAt = nil
        manualPauseActive = false
        autoPaused = false
    }

    mutating func markManualPause() {
        manualPauseActive = true
        autoPaused = false
        stationarySince = nil
        lastObservedLocationAt = nil
    }

    mutating func markManualResume() {
        manualPauseActive = false
        autoPaused = false
        stationarySince = nil
        lastObservedLocationAt = nil
    }

    mutating func observe(
        speedMPS: Double?,
        distanceDeltaMeters: Double,
        at timestamp: Date,
        enabled: Bool,
        isRecording: Bool,
        isPaused: Bool
    ) -> Action {
        guard enabled, !manualPauseActive else {
            stationarySince = nil
            lastObservedLocationAt = nil
            return .none
        }
        guard timestamp.timeIntervalSinceReferenceDate.isFinite,
              distanceDeltaMeters.isFinite, distanceDeltaMeters >= 0 else { return .none }
        let gap = lastObservedLocationAt.map { timestamp.timeIntervalSince($0) }
        // A duplicate or out-of-order callback is not new motion evidence.
        if let gap, gap <= 0 { return .none }
        let continuous = gap.map { $0 <= Self.maximumObservationGapSeconds } ?? false
        if !continuous { stationarySince = nil }
        lastObservedLocationAt = timestamp
        // Never infer stationarity or movement from a displacement spanning
        // an unobserved GPS outage (or the first fix in a new segment).
        let qualifiedDelta = continuous ? distanceDeltaMeters : 0
        let effectiveSpeed: Double
        if let speedMPS, speedMPS.isFinite, speedMPS >= 0 {
            effectiveSpeed = speedMPS
        } else {
            guard continuous else { return .none }
            effectiveSpeed = qualifiedDelta >= 2.0 ? Self.movingSpeedThresholdMPS : 0.0
        }

        if isRecording && !isPaused {
            if effectiveSpeed < Self.stationarySpeedThresholdMPS && qualifiedDelta < 1.5 {
                if let since = stationarySince {
                    if timestamp.timeIntervalSince(since) >= Self.stationaryDwellSeconds {
                        autoPaused = true
                        stationarySince = nil
                        return .autoPause
                    }
                } else {
                    stationarySince = timestamp
                }
            } else {
                stationarySince = nil
            }
            return .none
        }

        if isPaused && autoPaused {
            if effectiveSpeed >= Self.movingSpeedThresholdMPS || qualifiedDelta >= 5.0 {
                autoPaused = false
                stationarySince = nil
                return .autoResume
            }
        }
        return .none
    }
}

// MARK: - Structured Intervals & Ghost Running (Phase 12)

struct WorkoutIntervalPlan: Codable, Equatable {
    var warmupSeconds: Int
    var workSeconds: Int
    var restSeconds: Int
    var repeats: Int
    var cooldownSeconds: Int

    static let standard4x3 = WorkoutIntervalPlan(
        warmupSeconds: 300,
        workSeconds: 180,
        restSeconds: 90,
        repeats: 4,
        cooldownSeconds: 300
    )

    struct Progress: Equatable {
        enum Phase: String, Equatable {
            case warmup = "Warm-up"
            case work = "Work"
            case rest = "Rest"
            case cooldown = "Cool-down"
            case complete = "Complete"
        }

        let phase: Phase
        let round: Int
        let totalRounds: Int
        let remainingSeconds: Int
        let identifier: String
    }

    func evaluate(elapsedSeconds: Int) -> Progress {
        let elapsed = max(0, elapsedSeconds)
        let r = max(1, repeats)
        var cursor = 0
        if warmupSeconds > 0 {
            if elapsed < cursor + warmupSeconds {
                return Progress(
                    phase: .warmup, round: 0, totalRounds: r,
                    remainingSeconds: cursor + warmupSeconds - elapsed,
                    identifier: "warmup"
                )
            }
            cursor += warmupSeconds
        }
        for round in 1...r {
            if workSeconds > 0 {
                if elapsed < cursor + workSeconds {
                    return Progress(
                        phase: .work, round: round, totalRounds: r,
                        remainingSeconds: cursor + workSeconds - elapsed,
                        identifier: "work-\(round)"
                    )
                }
                cursor += workSeconds
            }
            if restSeconds > 0 && round < r {
                if elapsed < cursor + restSeconds {
                    return Progress(
                        phase: .rest, round: round, totalRounds: r,
                        remainingSeconds: cursor + restSeconds - elapsed,
                        identifier: "rest-\(round)"
                    )
                }
                cursor += restSeconds
            }
        }
        if cooldownSeconds > 0, elapsed < cursor + cooldownSeconds {
            return Progress(
                phase: .cooldown, round: r, totalRounds: r,
                remainingSeconds: cursor + cooldownSeconds - elapsed,
                identifier: "cooldown"
            )
        }
        return Progress(phase: .complete, round: r, totalRounds: r, remainingSeconds: 0, identifier: "complete")
    }
}

struct GhostRunEvaluation: Equatable {
    let targetPaceSecondsPerKm: Double
    let expectedMeters: Double
    let leadMeters: Double
    let text: String

    static func evaluate(
        targetPaceSecondsPerKm: Double,
        elapsedSeconds: Int,
        actualDistanceMeters: Double
    ) -> GhostRunEvaluation? {
        guard targetPaceSecondsPerKm.isFinite, targetPaceSecondsPerKm > 60, elapsedSeconds > 0 else { return nil }
        let targetSpeedMPS = 1000.0 / targetPaceSecondsPerKm
        let expected = targetSpeedMPS * Double(elapsedSeconds)
        let lead = actualDistanceMeters - expected
        let absMeters = Int(abs(lead).rounded())
        let status = lead >= 5 ? "+\(absMeters) m ahead of ghost"
            : lead <= -5 ? "-\(absMeters) m behind ghost"
            : "On ghost pace"
        return GhostRunEvaluation(
            targetPaceSecondsPerKm: targetPaceSecondsPerKm,
            expectedMeters: expected,
            leadMeters: lead,
            text: status
        )
    }
}

// MARK: - Voice Cues (Phase 12 / 16)

final class WorkoutVoiceCueEngine {
    private let synthesizer = AVSpeechSynthesizer()
    private let speakOverride: ((String) -> Void)?
    private(set) var spokenHistory: [String] = []

    init(speakOverride: ((String) -> Void)? = nil) {
        self.speakOverride = speakOverride
    }

    static func formatSplitAnnouncement(kilometer: Int, splitSeconds: Int, avgHR: Int?) -> String {
        let mins = splitSeconds / 60
        let secs = splitSeconds % 60
        var base = "Kilometer \(kilometer) complete in \(mins) minutes \(secs) seconds."
        if let avgHR, (35...220).contains(avgHR) {
            base += " Heart rate \(avgHR)."
        }
        return base
    }

    func announce(_ text: String, enabled: Bool) {
        guard enabled, !text.isEmpty else { return }
        spokenHistory.append(text)
        if let speakOverride {
            speakOverride(text)
            return
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }
}

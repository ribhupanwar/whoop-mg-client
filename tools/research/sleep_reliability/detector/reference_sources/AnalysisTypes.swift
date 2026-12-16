import Foundation

// MARK: - Statistics

/// The few summary statistics the estimators below share. Python's statistics
/// module is the reference: the median averages the two middle values and the
/// standard deviation is the sample (n-1) form. Callers guard emptiness, so an
/// empty input yields .nan instead of trapping inside a UI-driven pass.
enum Stats {
    static func mean(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .nan }
        return values.reduce(0.0, +) / Double(values.count)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[middle] }
        return (sorted[middle - 1] + sorted[middle]) / 2.0
    }

    static func median(_ values: [Int]) -> Double {
        median(values.map(Double.init))
    }

    /// Sample standard deviation (n-1), matching statistics.stdev.
    static func sampleStdev(_ values: [Double]) -> Double? {
        guard values.count >= 2 else { return nil }
        let average = mean(values)
        let squares = values.reduce(0.0) { $0 + ($1 - average) * ($1 - average) }
        return (squares / Double(values.count - 1)).squareRoot()
    }

    static func populationStdev(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .nan }
        let average = mean(values)
        let squares = values.reduce(0.0) { $0 + ($1 - average) * ($1 - average) }
        return (squares / Double(values.count)).squareRoot()
    }

    static func rounded(_ value: Double, _ digits: Int) -> Double {
        let scale = pow(10.0, Double(digits))
        return (value * scale).rounded() / scale
    }
}

// MARK: - HRV

/// Standard HRV numbers from a beat train. All optional: an artefact-only
/// window produces no value rather than a zero.
struct HrvResult: Codable, Equatable {
    let beats: Int
    let nnBeats: Int
    let rmssdMS: Double?
    let sdnnMS: Double?
    let pnn50Pct: Double?
    let lnRMSSD: Double?
    let meanRRMS: Double?

    var rejectedBeats: Int { beats - nnBeats }

    static let empty = HrvResult(
        beats: 0, nnBeats: 0, rmssdMS: nil, sdnnMS: nil,
        pnn50Pct: nil, lnRMSSD: nil, meanRRMS: nil
    )
}

/// Detailed HRV calculation diagnostic summary for provenance auditing.
struct HrvDetailedDiagnostics: Codable, Equatable {
    let rawRRCount: Int
    let acceptedNNCount: Int
    let rejectedBeatsByReason: [String: Int]
    let coveragePercentage: Double
    let timestampGaps: Int
    let selectedCalculationWindow: String
    let finalRMSSD: Double?
    let finalLnRMSSD: Double?
}

// MARK: - Sleep

/// A detected sleep window from actigraphy + an HR drop. The stages come from
/// a separate estimate over the same window; a period carries no stage itself.
struct SleepPeriod: Codable, Equatable {
    let startUnix: Int
    let endUnix: Int
    let quietFraction: Double
    let meanHR: Double
    /// Movement bursts that ended inside the period. Actigraphy events, not
    /// verified awakenings.
    let wakeEvents: Int
    /// Provisional wake that was superseded by an observed return to sleep.
    var resumptionWakeUnix: Int? = nil

    var durationS: Int { endUnix - startUnix + 1 }
    var hours: Double { Double(durationS) / 3600.0 }
}

/// One bedtime-to-waketime span, used by the consistency rule.
struct NightSpan: Codable, Equatable {
    let startUnix: Int
    let endUnix: Int
}

/// A four-class estimate. Never a PSG reading and never presented as one.
enum SleepStage: String, Codable, CaseIterable, Identifiable {
    case wake, light, deep, rem

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wake: return "Awake"
        case .light: return "Light"
        case .deep: return "Deep"
        case .rem: return "REM"
        }
    }

    var icon: String {
        switch self {
        case .wake: return "sun.max.fill"
        case .light: return "moon.stars.fill"
        case .deep: return "moon.fill"
        case .rem: return "brain.head.profile"
        }
    }
}

/// A staged span. The end is EXCLUSIVE, unlike SleepPeriod's inclusive end, so
/// consecutive segments tile the window without an off-by-one gap.
struct SleepStageSegment: Codable, Equatable, Identifiable {
    let startUnix: Int
    let endUnix: Int
    let stage: SleepStage

    var id: Int { startUnix }
    var durationS: Int { endUnix - startUnix }
    var minutes: Double { Double(durationS) / 60.0 }
}

/// One window's staged hypnogram plus the per-stage totals the UI shows. A
/// `reason` with empty segments means the data could not support staging —
/// that is a refusal, not an all-light night.
struct SleepStaging: Codable, Equatable {
    let segments: [SleepStageSegment]
    let deepMinutes: Double
    let lightMinutes: Double
    let remMinutes: Double
    let wakeMinutes: Double
    let epochs: Int
    let hrCoverage: Double
    let reason: String?

    static let unavailable = SleepStaging(
        segments: [], deepMinutes: 0, lightMinutes: 0, remMinutes: 0,
        wakeMinutes: 0, epochs: 0, hrCoverage: 0,
        reason: "no sleep window to stage"
    )

    var asleepMinutes: Double { deepMinutes + lightMinutes + remMinutes }
    var restorativeMinutes: Double { deepMinutes + remMinutes }
    var totalMinutes: Double { asleepMinutes + wakeMinutes }

    func minutes(for stage: SleepStage) -> Double {
        switch stage {
        case .wake: return wakeMinutes
        case .light: return lightMinutes
        case .deep: return deepMinutes
        case .rem: return remMinutes
        }
    }

    var stageable: Bool { reason == nil && !segments.isEmpty }
}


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

    /// Population variance (dividing by n), matching statistics.pvariance.
    static func variance(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .nan }
        let average = mean(values)
        let squares = values.reduce(0.0) { $0 + ($1 - average) * ($1 - average) }
        return squares / Double(values.count)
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

struct StressSplit: Codable, Equatable {
    let highPct: Double?
    let mediumPct: Double?
    let lowPct: Double?
    let windows: Int
    let reason: String?
    /// Present only when each scored awake window has complete RR timestamp coverage.
    /// Older cached splits have no verified duration coverage.
    var durationCoverageSeconds: Int? = nil

    static let unavailable = StressSplit(
        highPct: nil, mediumPct: nil, lowPct: nil, windows: 0,
        reason: "no sleep-stress windows scored"
    )
}

/// One scored 5-minute window's stress index, plotted by the through-the-day
/// chart. Local 0-3 estimate, never a proprietary reading.
struct StressPoint: Codable, Equatable {
    let unix: Int
    let index: Double
    // Older persisted points have no raw deviation; decoding keeps this nil.
    let unclampedScore: Double?

    init(unix: Int, index: Double, unclampedScore: Double? = nil) {
        self.unix = unix
        self.index = index
        self.unclampedScore = unclampedScore
    }
}

struct SleepAnalysis: Codable, Equatable {
    let hours: Double
    let needHours: Double
    let hoursVsNeededPct: Double
    let efficiencyPct: Double
    let wakeEvents: Int
    let consistencyPct: Double?
    let consistencyNights: Int
    let stress: StressSplit
    let performancePct: Double?
    /// Nocturnal (in-bed) stress split from Stress Engine V2, computed alongside
    /// the protected sleep stress path. Nil when V2 has not produced a result.
    var nocturnalStressV2: StressEngineV2.StressSplitV2? = nil
    var sleepNeedBreakdown: SleepNeedBreakdown? = nil
    /// Research-only score; never feeds production performance or recovery.
    var experimentalPerformancePct: Double? = nil
    /// Optional for backwards-compatible decoding of pre-SP-C2 exports.
    var performanceModel: String? = nil
    var legacyPerformancePct: Double? = nil
}

// MARK: - Activities

struct ActivitySession: Codable, Equatable, Identifiable {
    let startUnix: Int
    let endUnix: Int
    /// "run", "walk", "workout" or "cardio" — a combined label, never the raw
    /// unverified gait byte alone.
    let kind: String
    let steps: Int
    let meanHR: Double?
    let walkTicks: Int
    let runTicks: Int
    var maxHR: Int? = nil
    var strain: Double? = nil
    var provenanceRank: Int? = nil
    var confidence: Double? = nil
    var correctionID: String? = nil

    // Optional for backward decoding. The observed session peak (maxHR)
    // and configured maximum used for estimating strain are different.
    struct StrainInputs: Codable, Equatable {
        let version: Int
        let restingHR: Double
        let maximumHR: Double
    }
    var strainInputs: StrainInputs? = nil

    var id: Int { startUnix }
    var durationS: Int { endUnix - startUnix + 1 }
    var minutes: Double { Double(durationS) / 60.0 }
    var effectiveProvenanceRank: Int { provenanceRank ?? 1 }
    var effectiveCorrectionKey: String { correctionID ?? "band-\(startUnix)-\(endUnix)" }
}

// MARK: - Baselines and scores

/// Personal norms from one value per day. Every baseline-relative score needs
/// at least a week of them before it means anything.
struct Baseline: Codable, Equatable {
    let lnRMSSDMean: Double
    let lnRMSSDSD: Double
    let rhrMean: Double
    let rhrSD: Double
    let days: Int

    static func fromDaily(lnRMSSD: [Double], rhr: [Double]) -> Baseline? {
        guard lnRMSSD.count >= 2, rhr.count >= 2 else { return nil }
        var hrvMoments = RunningMoments()
        var rhrMoments = RunningMoments()
        for value in lnRMSSD { hrvMoments.add(value) }
        for value in rhr { rhrMoments.add(value) }
        guard let hMean = hrvMoments.mean, let hrvSD = hrvMoments.sampleSD,
              let rMean = rhrMoments.mean, let rhrSD = rhrMoments.sampleSD else { return nil }
        return Baseline(
            lnRMSSDMean: hMean,
            lnRMSSDSD: hrvSD,
            rhrMean: rMean,
            rhrSD: rhrSD,
            days: min(lnRMSSD.count, rhr.count)
        )
    }
}

/// Canonical WHOOP Recovery tiers identified from binary type descriptor `0x10a0f2874`
/// and presentation boundaries `-[WHPTheme recoveryColorForRecoveryScore:]` at `0x100041d3c`.
public enum RecoveryLevel: Int, Codable {
    case highRecovery   = 0  // Green (raw score > 66.0, displaying >= 67%)
    case mediumRecovery = 1  // Yellow (33.0 < score <= 66.0, displaying 34% - 66%)
    case lowRecovery    = 2  // Red (raw score <= 33.0, displaying <= 33%)
    case calibrating    = 3  // Insufficient baseline (< 7 days)
    case deadEnd        = 4  // Missing / invalid data
}

struct RecoveryResult: Codable, Equatable {
    let score: Double?
    let reason: String?
    let hrvComponent: Double?
    let rhrComponent: Double?
    let sleepComponent: Double?

    var level: RecoveryLevel {
        guard let score else {
            if let reason, reason.lowercased().contains("baseline") {
                return .calibrating
            }
            return .deadEnd
        }
        if score > 66.0 { return .highRecovery }
        if score > 33.0 { return .mediumRecovery }
        return .lowRecovery
    }

    var band: String {
        switch level {
        case .highRecovery: return "green"
        case .mediumRecovery: return "yellow"
        case .lowRecovery: return "red"
        case .calibrating, .deadEnd: return "unavailable"
        }
    }
}

struct StressResult: Codable, Equatable {
    let index: Double?
    let reason: String?
    let diagnostics: StressDiagnostics?

    /// Historical display only: never promotes a stale score into the live result.
    /// A new day, future timestamp, invalid value or unavailable baseline stays unavailable.
    func lastMeasuredPoint(in series: [StressPoint]?, now: Date = Date(),
                           calendar: Calendar = .current) -> StressPoint? {
        guard index == nil,
              let stamp = diagnostics?.lastUpdateUnix,
              let point = series?.last, point.unix == stamp,
              point.index.isFinite, (0...3).contains(point.index) else { return nil }
        let measured = Date(timeIntervalSince1970: Double(stamp))
        guard now.timeIntervalSince(measured) > 600,
              calendar.isDate(measured, inSameDayAs: now) else { return nil }
        return point
    }

    var band: String {
        guard let index else { return "unavailable" }
        if index < Recovery.stressElevatedSD { return "low" }
        if index < Recovery.stressHighSD { return "elevated" }
        return "high"
    }
}

/// Canonical WHOOP VO2 Max source enumeration from binary strings (`0x109748af0`–`0x109748b50`).
public enum VO2MaxSource: String, Codable, CaseIterable {
    case internalEstimate = "INTERNAL_ESTIMATE"
    case manualLabTest    = "MANUAL_LAB_TEST"
    case manualWearable   = "MANUAL_WEARABLE"
    case manualOther      = "MANUAL_OTHER"

    public var title: String {
        switch self {
        case .internalEstimate: return "Internal Estimate"
        case .manualLabTest:    return "Lab Test"
        case .manualWearable:   return "Wearable"
        case .manualOther:      return "Manual Entry"
        }
    }
}

// MARK: - Respiration and SpO2

struct RespRate: Codable, Equatable {
    let breathsPerMinute: Double?
    let reason: String?
    let beats: Int
    let windows: Int

    var available: Bool { breathsPerMinute != nil }
}

/// The band's own candidate byte summarised. Never a clinical SpO2.
struct Spo2Summary: Codable, Equatable {
    let pct: Double?
    let readings: Int
    let saturated: Int
    let diagnostic: Int
    let reason: String?

    var available: Bool { pct != nil }
}

// MARK: - Day metrics

/// One local day's resting values, the input to a personal baseline.
struct DayMetrics: Identifiable, Equatable, Codable {
    let dateKey: String
    /// "sleep" when the day carried a detected night, otherwise "awake".
    /// Stress is scored against awake days only, sleep stress against nights.
    let state: String
    let restingHR: Double?
    let lnRMSSD: Double?
    let hrvWindowSeconds: Int
    let sleepHours: Double
    let sleepStartUnix: Int?
    let sleepEndUnix: Int?
    let strain: Double?
    let steps: Int?
    /// nil means a legacy quiet-fraction total, not verified by this version.
    var sleepDurationReliable: Bool? = nil
    /// Optional on legacy days; sourced from the canonical night's samples/report.
    var respiratoryRate: Double? = nil
    var sleepPerformancePct: Double? = nil
    /// Recorded awake HR seconds in Karvonen zones 1…5; nil means unavailable.
    var zoneSeconds: [Int]? = nil
    var awakeLnRMSSD: Double? = nil
    var awakeRestingHR: Double? = nil
    var restingHRWindowSeconds: Int? = nil
    var respiratoryWindows: Int? = nil
    /// Exact-night estimator explanation when respiratory rate is unavailable.
    /// Optional for legacy snapshots.
    var respiratoryReason: String? = nil
    /// Unique seconds within the canonical night carrying a valid R-R payload.
    /// Optional on legacy persisted snapshots (`nil` = unmeasured); distinct from row completeness.
    var rrCoverageSeconds: Int? = nil

    var qualifiedRespiratoryRate: Double? {
        guard respiratoryReason == nil, (respiratoryWindows ?? 0) > 0,
              let respiratoryRate, respiratoryRate.isFinite,
              (Respiration.plausibleMinBPM...Respiration.plausibleMaxBPM).contains(respiratoryRate) else { return nil }
        return respiratoryRate
    }

    /// True when valid R-R payload coverage spans the canonical night.
    /// Separate from row-level archive completeness.
    var rrCoverageComplete: Bool {
        guard let start = sleepStartUnix, let end = sleepEndUnix, end >= start,
              let rrCoverageSeconds else { return false }
        // DayMetrics stores the final second inclusively.
        return rrCoverageSeconds == end - start + 1
    }
    var skinTemperatureC: Double? = nil
    var skinTemperatureSeconds: Int? = nil
    var skinTemperatureSource: String? = nil
    var oxygenCandidatePct: Double? = nil
    var oxygenCandidateRecipe: String? = nil
    var zoneCoverageStartUnix: Int? = nil
    var zoneCoverageEndUnix: Int? = nil
    /// Evidence-backed step-sensor coverage seconds (actual valid on-wrist
    /// non-conflicting counter seconds, largest internal gap, and provenance).
    /// Optional on legacy persisted snapshots (`nil` = unmeasured -> `.unknown`).
    var stepValidSeconds: Int? = nil
    var stepMaxGapSeconds: Int? = nil
    var stepCoverageSource: String? = nil

    /// Classifies step completeness strictly from dense counter observations and
    /// internal gaps — never from awake HR endpoint timestamps.
    var stepCoverageClassification: AppleHealthStepHistory.DayStepCoverage {
        guard steps != nil, let valid = stepValidSeconds, let maxGap = stepMaxGapSeconds,
              valid >= 0, maxGap >= 0 else {
            return .unknown
        }
        if valid >= 14 * 3600 && maxGap <= 2 * 3600 {
            return .complete
        }
        if valid < 6 * 3600 {
            return .partial
        }
        return .unknown
    }

    var id: String { dateKey }

    /// The active projection has no qualified night. Preserve actual daytime
    /// fields while refusing sleep calculations; zero is a storage placeholder,
    /// NOT a verified awake day. The old qualified day is kept separately.
    func awaitingHeldWakeEvaluation() -> DayMetrics {
        DayMetrics(dateKey: dateKey, state: "sleep_pending", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: strain, steps: steps, sleepDurationReliable: false,
            zoneSeconds: zoneSeconds, awakeLnRMSSD: awakeLnRMSSD, awakeRestingHR: awakeRestingHR,
            zoneCoverageStartUnix: zoneCoverageStartUnix, zoneCoverageEndUnix: zoneCoverageEndUnix,
            stepValidSeconds: stepValidSeconds, stepMaxGapSeconds: stepMaxGapSeconds,
            stepCoverageSource: stepCoverageSource)
    }

    func withStrain(
        _ newStrain: Double?,
        zoneCoverageStartUnix newCoverageStart: Int? = nil,
        zoneCoverageEndUnix newCoverageEnd: Int? = nil
    ) -> DayMetrics {
        DayMetrics(
            dateKey: dateKey,
            state: state,
            restingHR: restingHR,
            lnRMSSD: lnRMSSD,
            hrvWindowSeconds: hrvWindowSeconds,
            sleepHours: sleepHours,
            sleepStartUnix: sleepStartUnix,
            sleepEndUnix: sleepEndUnix,
            strain: newStrain,
            steps: steps,
            sleepDurationReliable: sleepDurationReliable,
            respiratoryRate: respiratoryRate,
            sleepPerformancePct: sleepPerformancePct,
            zoneSeconds: zoneSeconds,
            awakeLnRMSSD: awakeLnRMSSD,
            awakeRestingHR: awakeRestingHR,
            restingHRWindowSeconds: restingHRWindowSeconds,
            respiratoryWindows: respiratoryWindows,
            respiratoryReason: respiratoryReason,
            rrCoverageSeconds: rrCoverageSeconds,
            skinTemperatureC: skinTemperatureC,
            skinTemperatureSeconds: skinTemperatureSeconds,
            skinTemperatureSource: skinTemperatureSource,
            oxygenCandidatePct: oxygenCandidatePct,
            oxygenCandidateRecipe: oxygenCandidateRecipe,
            zoneCoverageStartUnix: newCoverageStart ?? zoneCoverageStartUnix,
            zoneCoverageEndUnix: newCoverageEnd ?? zoneCoverageEndUnix,
            stepValidSeconds: stepValidSeconds,
            stepMaxGapSeconds: stepMaxGapSeconds,
            stepCoverageSource: stepCoverageSource
        )
    }

    /// The existing Health Monitor temperature gate, shared with same-night
    /// persistence so a legacy zero/insufficient coverage count cannot block
    /// a newly available reading. The nightly estimator is unchanged.
    var qualifiedSkinTemperature: Double? {
        guard sleepDurationReliable == true, (skinTemperatureSeconds ?? 0) >= 300,
              skinTemperatureSource == NightTemperature.source,
              let value = skinTemperatureC, value.isFinite,
              (20...43).contains(value) else { return nil }
        return value
    }

    var qualifiedOxygenCandidate: Double? {
        guard let recipe = oxygenCandidateRecipe,
              OxygenHighSignalEvidence.qualifiedRecipes.contains(recipe),
              let start = sleepStartUnix, let end = sleepEndUnix, start <= end,
              let value = oxygenCandidatePct, (70...100).contains(value) else { return nil }
        return value
    }

    mutating func removeStaleOxygenCandidate() {
        if qualifiedOxygenCandidate == nil {
            oxygenCandidatePct = nil
            oxygenCandidateRecipe = nil
        }
    }

    var reliableSleepHours: Double? {
        guard sleepDurationReliable == true, sleepHours.isFinite, sleepHours >= 0 else { return nil }
        return sleepHours
    }

    var night: NightSpan? {
        guard let start = sleepStartUnix, let end = sleepEndUnix else { return nil }
        return NightSpan(startUnix: start, endUnix: end + 1)
    }
}

import Foundation

import XCTest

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

struct Baseline: Codable, Equatable {
    let lnRMSSDMean: Double
    let lnRMSSDSD: Double
    let rhrMean: Double
    let rhrSD: Double
    let days: Int

    static func fromDaily(lnRMSSD: [Double], rhr: [Double]) -> Baseline? {
        guard lnRMSSD.count >= 2, rhr.count >= 2,
              let hrvSD = Stats.sampleStdev(lnRMSSD),
              let rhrSD = Stats.sampleStdev(rhr) else { return nil }
        return Baseline(
            lnRMSSDMean: Stats.mean(lnRMSSD),
            lnRMSSDSD: hrvSD,
            rhrMean: Stats.mean(rhr),
            rhrSD: rhrSD,
            days: min(lnRMSSD.count, rhr.count)
        )
    }
}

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
    /// Optional for legacy snapshots; never changes metric qualification.
    var respiratoryReason: String? = nil
    var skinTemperatureC: Double? = nil
    var skinTemperatureSeconds: Int? = nil
    var skinTemperatureSource: String? = nil
    var oxygenCandidatePct: Double? = nil
    var zoneCoverageStartUnix: Int? = nil
    var zoneCoverageEndUnix: Int? = nil

    var id: String { dateKey }

    var reliableSleepHours: Double? {
        guard sleepDurationReliable == true, sleepHours.isFinite, sleepHours >= 0 else { return nil }
        return sleepHours
    }

    var night: NightSpan? {
        guard let start = sleepStartUnix, let end = sleepEndUnix else { return nil }
        return NightSpan(startUnix: start, endUnix: end + 1)
    }
}

struct NightSpan: Codable, Equatable {
    let startUnix: Int
    let endUnix: Int
}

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

struct SleepStageSegment: Codable, Equatable, Identifiable {
    let startUnix: Int
    let endUnix: Int
    let stage: SleepStage

    var id: Int { startUnix }
    var durationS: Int { endUnix - startUnix }
    var minutes: Double { Double(durationS) / 60.0 }
}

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

import Foundation

/// Timestamped night-only HR. Empty minutes stay gaps rather than compressing time.
struct SleepHRPoint: Codable, Equatable, Identifiable {
    let unix: Int
    let bpm: Double
    var id: Int { unix }
}

/// The sole source of sleep durations on every screen. All ends here are exclusive.
/// A missing interval is unknown, never an awakening and never sleep debt.
struct SleepSession: Codable, Equatable {
    // v6 invalidates v5 sleep-stage estimates that could classify prolonged
    // V18 sleepState=3 ("up") as Deep/Light. The retained sensor archive and
    // authoritative manual bed/wake corrections are not modified.
    // v9: bounded, positively corroborated nocturnal resumption merge.
    // v10: distinguish missing motion from observed stillness during staging.
    // v11: include observed short nocturnal resumptions.
    // v13: corroborate low-motion overnight interruption with consecutive band-sleep evidence.
    // v15: let eligible short nocturnal fragments reach the existing merge
    // rules before applying the final minimum sleep duration.
    static let algorithmVersion = 15
    let version: Int
    let sourceStartUnix: Int
    let startUnix: Int
    let endUnix: Int
    let staging: SleepStaging
    let heartRate: [SleepHRPoint]
    let movementBouts: Int
    let isEdited: Bool
    /// Original detector wake (exclusive), retained even if an edit excludes its tail.
    var sourceEndUnix: Int? = nil
    /// Recorded evidence, rather than duration or inactivity, identifies a nap.
    var bandSleepConfirmed: Bool? = nil
    var timezoneIdentifier: String? = nil
    var resumptionWakeUnix: Int? = nil

    enum Classification { case overnight, nap, pendingCandidate }
    var classification: Classification {
        var calendar = Calendar.current
        if let timezoneIdentifier, let zone = TimeZone(identifier: timezoneIdentifier) { calendar.timeZone = zone }
        let hour = calendar.component(.hour, from: Date(timeIntervalSince1970: Double(startUnix)))
        guard (8..<18).contains(hour) else { return .overnight }
        return bandSleepConfirmed == true || isEdited ? .nap : .pendingCandidate
    }


    var sourcePeriod: SleepPeriod {
        SleepPeriod(startUnix: sourceStartUnix,
                    endUnix: max(sourceStartUnix + 1, sourceEndUnix ?? endUnix) - 1,
                    quietFraction: 0, meanHR: 0, wakeEvents: 0)
    }

    var timeInBedHours: Double { Double(endUnix - startUnix) / 3600 }
    var classifiedAsleepHours: Double { staging.asleepMinutes / 60 }
    var classifiedAwakeHours: Double { staging.wakeMinutes / 60 }
    var unclassifiedHours: Double {
        guard !isComplete else { return 0 }
        return max(0, timeInBedHours - classifiedAsleepHours - classifiedAwakeHours)
    }
    var isComplete: Bool {
        guard staging.stageable, timeInBedHours > 0 else { return false }
        let classified = classifiedAsleepHours + classifiedAwakeHours
        // Both missing epochs and over-counted epochs invalidate a duration.
        // Clamping a negative gap to zero must not turn bad staging into
        // a complete night or yield efficiency above 100%.
        return abs(timeInBedHours - classified) < 1.0 / 3600
    }
    /// Only a complete estimated night can drive need, Recovery or debt.
    var asleepHours: Double? { isComplete ? classifiedAsleepHours : nil }
    var awakeHours: Double? { isComplete ? classifiedAwakeHours : nil }

    /// Presentation only: show a labelled estimate when almost the entire
    /// confirmed window is classified. Never use this in Recovery, debt,
    /// efficiency or the production Sleep Performance calculation.
    var displayAsleepDuration: String? {
        if let hours = asleepHours, hours.isFinite, hours >= 0 {
            return CoachFormat.duration(hours)
        }
        return nearCompleteAsleepHours.map { "~" + CoachFormat.duration($0) }
    }

    var nearCompleteAsleepHours: Double? {
        guard !isComplete else { return nil }
        let asleep = classifiedAsleepHours
        let awake = classifiedAwakeHours
        let total = timeInBedHours
        let unknown = total - asleep - awake
        guard staging.stageable, staging.hrCoverage >= 0.95,
              total.isFinite, total > 0, asleep.isFinite, asleep > 0,
              awake.isFinite, awake >= 0, unknown > 0 else { return nil }
        let limit = min(120.0 / 3600, total * 0.01)
        // Converting classified minutes to hours and subtracting can put an
        // exact boundary a few ulps above its limit. Allow only arithmetic
        // roundoff; neither the 120-second nor the 1% policy is relaxed.
        let roundoff = 4 * (total.ulp + asleep.ulp + awake.ulp + limit.ulp)
        guard roundoff < 1.0 / 3600, unknown <= limit + roundoff else { return nil }
        return asleep
    }
    var efficiencyPct: Double? {
        guard let asleepHours, timeInBedHours > 0 else { return nil }
        return 100 * asleepHours / timeInBedHours
    }
    var lifecycleID: String { "\(sourceStartUnix)-\(endUnix)" }

}


enum CoachFormat {
    static func minutesSinceMidnight(_ date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// Minutes since midnight → "HH:mm", wrapped.
    static func clock(_ minutes: Int) -> String {
        let m = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    static func localClock(_ minutes: Int) -> String {
        let wrapped = ((minutes % 1440) + 1440) % 1440
        let utc = TimeZone(secondsFromGMT: 0)!
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = utc
        formatter.timeStyle = .short
        return formatter.string(from: Date(timeIntervalSince1970: Double(wrapped * 60)))
    }

    /// Hours → "h:mm" (rounded to the minute).
    static func duration(_ hours: Double) -> String {
        let m = Int((hours * 60.0).rounded())
        return String(format: "%d:%02d", m / 60, m % 60)
    }
}

enum JournalStore {
static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

enum SleepReliabilityV5 {
static func wakeDayCalendar(for session: SleepSession, fallback: Calendar = .current) -> Calendar {
        var calendar = fallback
        if let identifier = session.timezoneIdentifier, let zone = TimeZone(identifier: identifier) {
            calendar.timeZone = zone
        }
        return calendar
    }
}

enum Recovery {
static let minBaselineDays = 7
    static let hrvWeight = 0.5
    static let rhrWeight = 0.2
    static let sleepWeight = 0.3

    static let stressMax = 3.0
    static let stressElevatedSD = 1.0
    static let stressHighSD = 2.0

    static func score(
        lnRMSSD: Double?,
        rhr: Double?,
        sleepHours: Double?,
        sleepNeedHours: Double?,
        baseline: Baseline?,
        respiratoryRate: Double? = nil,
        respiratoryRateBaseline: Double? = nil,
        sleepPerformance: Double? = nil,
        nocturnalStress: Double? = nil
    ) -> RecoveryResult {
        guard let baseline, baseline.days >= minBaselineDays else {
            return RecoveryResult(
                score: nil,
                reason: "needs at least \(minBaselineDays) days of baseline",
                hrvComponent: nil, rhrComponent: nil, sleepComponent: nil
            )
        }
        guard let lnRMSSD, lnRMSSD.isFinite, let rhr, rhr.isFinite, rhr > 0,
              baseline.lnRMSSDMean.isFinite, baseline.lnRMSSDSD.isFinite,
              baseline.rhrMean.isFinite, baseline.rhrSD.isFinite,
              baseline.lnRMSSDSD >= 0, baseline.rhrSD >= 0 else {
            return RecoveryResult(
                score: nil,
                reason: "needs HRV and resting HR from a rest/sleep window",
                hrvComponent: nil, rhrComponent: nil, sleepComponent: nil
            )
        }

        let hrvZ = baseline.lnRMSSDSD > 0
            ? (lnRMSSD - baseline.lnRMSSDMean) / baseline.lnRMSSDSD
            : 0.0
        let rhrZ = baseline.rhrSD > 0
            ? -(rhr - baseline.rhrMean) / baseline.rhrSD
            : 0.0
        let hrvComponent = logistic(hrvZ)
        let rhrComponent = logistic(rhrZ)

        var weighted = hrvComponent * hrvWeight + rhrComponent * rhrWeight
        var weight = hrvWeight + rhrWeight
        var sleepComponent: Double?
        if let sleepPerformance, sleepPerformance.isFinite, sleepPerformance >= 0 {
            let sleep = min(100.0, sleepPerformance)
            sleepComponent = sleep
            weighted += sleep * sleepWeight
            weight += sleepWeight
        } else if let sleepHours, sleepHours.isFinite, sleepHours >= 0,
                  let sleepNeedHours, sleepNeedHours.isFinite, sleepNeedHours > 0 {
            let sleep = 100.0 * min(sleepHours / sleepNeedHours, 1.0)
            sleepComponent = sleep
            weighted += sleep * sleepWeight
            weight += sleepWeight
        }
        var score = weighted / weight
        if let respiratoryRate, let respiratoryRateBaseline,
           respiratoryRate.isFinite, respiratoryRateBaseline.isFinite, respiratoryRateBaseline > 0 {
            let delta = respiratoryRate - respiratoryRateBaseline
            if delta >= 1.2 {
                // WHOOP illness indicator: elevation of >= 1.2 rpm above baseline dampens recovery
                let excess = delta - 1.0
                let damping = max(0.0, min(0.25, 0.10 * excess))
                score *= (1.0 - damping)
            }
        }
        if let nocturnalStress, nocturnalStress.isFinite, nocturnalStress > 1.5 {
            // Elevated nocturnal stress (sympathetic overdrive) dampens recovery
            let excess = nocturnalStress - 1.5
            let stressDamping = max(0.0, min(0.15, 0.08 * excess))
            score *= (1.0 - stressDamping)
        }
        return RecoveryResult(
            score: Stats.rounded(score, 1),
            reason: nil,
            hrvComponent: Stats.rounded(hrvComponent, 1),
            rhrComponent: Stats.rounded(rhrComponent, 1),
            sleepComponent: sleepComponent.map { Stats.rounded($0, 1) }
        )
    }
static func logistic(_ z: Double) -> Double {
        100.0 / (1.0 + exp(-z))
    }
}

enum DailyAnalysis {
static let rollingBaselineDays = 28
static func recoveryDay(for session: SleepSession, in days: [DayMetrics],
                            calendar: Calendar = .current) -> DayMetrics? {
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        let recordedCalendar = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
        let key = JournalStore.dayKey(for: wake, calendar: recordedCalendar)
        let fallbackKey = JournalStore.dayKey(for: wake, calendar: calendar)
        let matching = days.filter {
            $0.state == "sleep" && $0.sleepStartUnix == session.startUnix
                && $0.sleepEndUnix == session.endUnix - 1
        }
        return matching.last { $0.dateKey == key }
            ?? matching.last { $0.dateKey == fallbackKey }
    }
static func baseline(from days: [DayMetrics]) -> Baseline? {
        let pairs = days.compactMap { day -> (lnRMSSD: Double, rhr: Double)? in
            guard let hrv = day.lnRMSSD, let rhr = day.restingHR else { return nil }
            return (hrv, rhr)
        }
        return Baseline.fromDaily(
            lnRMSSD: pairs.map { $0.lnRMSSD },
            rhr: pairs.map { $0.rhr }
        )
    }
static func recoveryAssessment(
        for session: SleepSession?, in days: [DayMetrics], immediateDay: DayMetrics? = nil,
        sleepNeedHours: Double, date: Date = Date(), calendar: Calendar = .current
    ) -> DatedRecovery {
        guard let session else {
            return DatedRecovery.evaluate(day: nil, priorDays: days, date: date,
                sleepNeedHours: sleepNeedHours, calendar: calendar)
        }
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        let recordedCalendar = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
        let selected = recoveryDay(for: session, in: days, calendar: calendar)
            ?? recoveryDay(for: session, in: immediateDay.map { [$0] } ?? [], calendar: calendar)
        let recordedKey = JournalStore.dayKey(for: wake, calendar: recordedCalendar)
        let scoreCalendar = selected?.dateKey == recordedKey ? recordedCalendar : calendar
        // A timezone alias of the current physical night is not a prior night.
        let prior = days.filter {
            !($0.sleepStartUnix == session.startUnix && $0.sleepEndUnix == session.endUnix - 1)
        }
        return DatedRecovery.evaluate(day: selected, priorDays: prior, date: wake,
            sleepNeedHours: sleepNeedHours, calendar: scoreCalendar)
    }
}

struct DatedRecovery: Encodable {
    let dateKey: String
    struct BaselineDay: Encodable {
        let dateKey: String
        let recordedState: String
        let hrvWindowSeconds: Int
        let restingHRWindowSeconds: Int?
        let lnRMSSD: Double
        let restingHR: Double
        let respiratoryRate: Double?
    }

    let day: DayMetrics?
    let baselineDays: [BaselineDay]
    let baseline: Baseline?
    let sleepNeedHours: Double
    let result: RecoveryResult

    static func evaluate(day: DayMetrics?, priorDays: [DayMetrics], date: Date,
                         sleepNeedHours: Double, calendar: Calendar = .current) -> DatedRecovery {
        let dateKey = JournalStore.dayKey(for: date, calendar: calendar)
        let prior = priorDays.filter { candidate in
            guard candidate.dateKey < dateKey else { return false }
            // A historical date-key alias must not let the assessed night
            // contribute to its own baseline. Legacy unknown bounds stay eligible.
            if let start = day?.sleepStartUnix, let end = day?.sleepEndUnix {
                return candidate.sleepStartUnix != start || candidate.sleepEndUnix != end
            }
            return true
        }
        let unique = Dictionary(prior
            .map { ($0.dateKey, $0) }, uniquingKeysWith: { _, latest in latest })
        let pairs = Array(unique.values.filter {
            $0.lnRMSSD?.isFinite == true && $0.restingHR.map { $0.isFinite && $0 > 0 } == true
        }.sorted { $0.dateKey < $1.dateKey }.suffix(DailyAnalysis.rollingBaselineDays))
        return assessment(day: day, dateKey: dateKey, baselineCandidates: pairs, sleepNeedHours: sleepNeedHours)
    }

    /// Replay the former Home row selection for the diagnostic export only.
    static func replayLegacyHome(day: DayMetrics?, priorDays: [DayMetrics], dateKey: String,
                                 sleepNeedHours: Double) -> DatedRecovery {
        let candidates = Array(priorDays.filter { $0.dateKey < dateKey }.suffix(DailyAnalysis.rollingBaselineDays))
        return assessment(day: day, dateKey: dateKey, baselineCandidates: candidates, sleepNeedHours: sleepNeedHours)
    }

    private static func assessment(day: DayMetrics?, dateKey: String, baselineCandidates: [DayMetrics],
                                   sleepNeedHours: Double) -> DatedRecovery {
        let baseline = DailyAnalysis.baseline(from: baselineCandidates)
        let matchedDay = day.flatMap { $0.dateKey == dateKey ? $0 : nil }
        let validRespRates = baselineCandidates.compactMap(\.respiratoryRate).filter { $0.isFinite && $0 > 0 }
        let respBaseline: Double? = validRespRates.count >= Recovery.minBaselineDays ? Stats.mean(validRespRates) : nil
        let result = Recovery.score(
            lnRMSSD: matchedDay?.lnRMSSD,
            rhr: matchedDay?.restingHR,
            sleepHours: matchedDay?.reliableSleepHours,
            sleepNeedHours: sleepNeedHours,
            baseline: baseline,
            respiratoryRate: matchedDay?.respiratoryRate,
            respiratoryRateBaseline: respBaseline,
            sleepPerformance: matchedDay?.sleepPerformancePct
        )
        let inputs = baselineCandidates.compactMap { day -> BaselineDay? in
            guard let lnRMSSD = day.lnRMSSD, let rhr = day.restingHR else { return nil }
            return BaselineDay(dateKey: day.dateKey, recordedState: day.state,
                               hrvWindowSeconds: day.hrvWindowSeconds,
                               restingHRWindowSeconds: day.restingHRWindowSeconds,
                               lnRMSSD: lnRMSSD, restingHR: rhr,
                               respiratoryRate: day.respiratoryRate)
        }
        return DatedRecovery(dateKey: dateKey, day: matchedDay,
                             baselineDays: inputs, baseline: baseline, sleepNeedHours: sleepNeedHours, result: result)
    }
}

struct BandLinkAdapter {
let days: [DayMetrics]
let immediateRecoveryDay: DayMetrics?
let needHours: Double
private func recoveryAssessment(for session: SleepSession?, date: Date = Date(),
                                    calendar: Calendar = .current) -> DatedRecovery {
        DailyAnalysis.recoveryAssessment(for: session, in: days, immediateDay: immediateRecoveryDay,
                                        sleepNeedHours: needHours, date: date, calendar: calendar)
    }
func invoke(_ session: SleepSession?, date: Date = Date(), calendar: Calendar) -> DatedRecovery { recoveryAssessment(for: session, date: date, calendar: calendar) }
}
import Foundation
import XCTest

/// Synthetic saved-night fixtures for exact-session Recovery selection.
/// No Recovery weights, physiological gates or baseline recipe are changed.

final class RecoveryNightBindingRegressionTests: XCTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: zone)!
        return value
    }
    private var india: Calendar { calendar("Asia/Kolkata") }
    private var travel: Calendar { calendar("America/Los_Angeles") }

    // Same physical-night fixture as HealthMonitorNightBindingRegressionTests.
    private func session(zone: String? = "Asia/Kolkata") -> SleepSession {
        let format = ISO8601DateFormatter()
        let start = Int(format.date(from: "2026-12-06T17:00:00Z")!.timeIntervalSince1970)
        let end = Int(format.date(from: "2026-12-07T01:00:00Z")!.timeIntervalSince1970)
        return session(start: start, end: end, zone: zone)
    }

    private func session(start: Int, end: Int, zone: String?) -> SleepSession {
        let segment = SleepStageSegment(startUnix: start, endUnix: end, stage: .light)
        let staging = SleepStaging(segments: [segment], deepMinutes: 0,
            lightMinutes: Double(end - start) / 60, remMinutes: 0, wakeMinutes: 0,
            epochs: (end - start) / 30, hrCoverage: 1, reason: nil)
        return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: staging, heartRate: [],
            movementBouts: 0, isEdited: false, timezoneIdentifier: zone)
    }

    private func day(_ key: String, night: SleepSession? = nil,
                     hrv: Double? = exp(4), rhr: Double? = 55) -> DayMetrics {
        DayMetrics(dateKey: key, state: "sleep", restingHR: rhr,
            lnRMSSD: hrv.map(log), hrvWindowSeconds: 300, sleepHours: 8,
            sleepStartUnix: night?.startUnix, sleepEndUnix: night.map { $0.endUnix - 1 },
            strain: nil, steps: nil, sleepDurationReliable: true,
            respiratoryRate: 15, sleepPerformancePct: 90,
            restingHRWindowSeconds: 300, respiratoryWindows: 3)
    }
    private func history(_ count: Int = 7) -> [DayMetrics] {
        (0..<count).map { day(String(format: "2026-11-%02d", 20 + $0)) }
    }
    private func assessment(_ night: SleepSession, _ rows: [DayMetrics],
                            immediate: DayMetrics? = nil, calendar: Calendar) -> DatedRecovery {
        BandLinkAdapter(days: rows, immediateRecoveryDay: immediate, needHours: 8).invoke(night, calendar: calendar)
    }

    func testExistingSuccessfulNightKeepsItsScore() {
        let night = session()
        let a = assessment(night, history() + [day("2026-12-07", night: night)], calendar: india)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertEqual(a.day?.dateKey, "2026-12-07")
        XCTAssertEqual(a.result.score, 62)
    }
    func testRecordedNightStillScoresAfterTravel() {
        let night = session()
        let rows = history() + [day("2026-12-07", night: night)]
        XCTAssertNotNil(DailyAnalysis.recoveryDay(for: night, in: rows, calendar: travel))
        let a = assessment(night, rows, calendar: travel)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertEqual(a.dateKey, "2026-12-07")
        XCTAssertEqual(a.day?.dateKey, "2026-12-07")
        XCTAssertEqual(a.result.score, 62)
    }
    func testLegacyCurrentCalendarRowRemainsAccepted() {
        let night = session()
        let a = assessment(night, history() + [day("2026-12-06", night: night)], calendar: travel)
        XCTAssertEqual(a.day?.dateKey, "2026-12-06")
        XCTAssertEqual(a.result.score, 62)
    }
    func testRecordedRowPreferredWhenLegacyAliasAlsoExists() {
        let night = session()
        let saved = day("2026-12-07", night: night)
        let alias = day("2026-12-06", night: night, hrv: 300, rhr: 200)
        for current in [[saved, alias], [alias, saved]] {
            let a = assessment(night, history() + current, calendar: travel)
            XCTAssertEqual(a.day, saved)
            XCTAssertEqual(a.baseline?.days, 7)
            XCTAssertEqual(a.result.score, 62)
        }
    }
    func testCurrentNightAliasCannotUnlockSixDayBaseline() {
        let night = session()
        let rows = history(6) + [day("2026-12-06", night: night), day("2026-12-07", night: night)]
        let a = assessment(night, rows, calendar: india)
        XCTAssertEqual(a.baseline?.days, 6)
        XCTAssertNil(a.result.score)
    }
    func testCurrentNightAliasCannotChangeReadyBaseline() {
        let night = session()
        let saved = day("2026-12-07", night: night)
        let clean = assessment(night, history() + [saved], calendar: india)
        let dirty = assessment(night, history() + [day("2026-12-06", night: night, hrv: 300, rhr: 200), saved], calendar: india)
        XCTAssertEqual(dirty.baseline, clean.baseline)
        XCTAssertEqual(dirty.result, clean.result)
    }
    func testMissingOrInvalidZonePreservesLegacyCalendar() {
        for zone in [nil, "invalid/zone"] as [String?] {
            let night = session(zone: zone)
            let a = assessment(night, history() + [day("2026-12-06", night: night)], calendar: travel)
            XCTAssertEqual(a.result.score, 62)
        }
    }
    func testDifferentNightBoundsCannotSupplyCurrentValues() {
        let night = session()
        let other = session(start: night.startUnix - 60, end: night.endUnix,
                            zone: night.timezoneIdentifier)
        let a = assessment(night, history() + [day("2026-12-07", night: other)], calendar: india)
        XCTAssertNil(a.day)
        XCTAssertNil(a.result.score)
    }
    func testImmediateExactNightUsesSameRecordedCalendar() {
        let night = session()
        let a = assessment(night, history(), immediate: day("2026-12-07", night: night), calendar: travel)
        XCTAssertEqual(a.day?.dateKey, "2026-12-07")
        XCTAssertEqual(a.result.score, 62)
    }
    func testOldPairedDaysSurviveRoundTripAndRecentMissingRows() throws {
        let night = session()
        let old = (1...7).map { day(String(format: "2026-10-%02d", $0)) }
        let recent = (1...30).map { day(String(format: "2026-11-%02d", $0), hrv: nil, rhr: nil) }
        let rows = old + recent + [day("2026-12-07", night: night)]
        let saved = try JSONDecoder().decode([DayMetrics].self, from: JSONEncoder().encode(rows))
        let a = assessment(night, saved, calendar: india)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertEqual(a.baselineDays.map(\.dateKey), old.map(\.dateKey))
        XCTAssertEqual(a.result.score, 62)
    }
    func testCurrentFutureAndDuplicateDatesDoNotUnlockBaseline() {
        let night = session()
        let sameDay = day("2026-12-07", hrv: 300, rhr: 200)
        let future = day("2026-12-08", hrv: 300, rhr: 200)
        let rows = history(6) + [history(6).last!, sameDay, future, day("2026-12-07", night: night)]
        let a = assessment(night, rows, calendar: india)
        XCTAssertEqual(a.baseline?.days, 6)
        XCTAssertNil(a.result.score)
    }
    func testMissingCurrentHRVCannotBeReplacedByHistoricalSuccess() {
        let night = session()
        let a = assessment(night, history() + [day("2026-12-07", night: night, hrv: nil)], calendar: india)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertNotNil(a.day)
        XCTAssertNil(a.result.score)
        XCTAssertEqual(a.result.reason, "needs HRV and resting HR from a rest/sleep window")
    }

    func testExclusiveMidnightWakeUsesTheLastObservedDay() throws {
        let midnight = try XCTUnwrap(india.date(from: DateComponents(
            year: 2026, month: 12, day: 7, hour: 0, minute: 0)))
        let end = Int(midnight.timeIntervalSince1970)
        let night = session(start: end - 8 * 3600, end: end, zone: "Asia/Kolkata")
        let saved = day("2026-12-06", night: night)
        XCTAssertEqual(JournalStore.dayKey(for: midnight, calendar: india), "2026-12-07")
        let a = assessment(night, history() + [saved], calendar: india)
        XCTAssertEqual(a.dateKey, "2026-12-06")
        XCTAssertEqual(a.day, saved)
        XCTAssertEqual(a.result.score, 62)
    }

    func testSavedExactRowKeepsPrecedenceOverConflictingImmediateAlias() {
        let night = session()
        // In particular, a saved legacy key must still outrank a transient
        // recorded-key alias. Combining both arrays would reverse this priority.
        for (savedKey, immediateKey) in [("2026-12-06", "2026-12-07"),
                                         ("2026-12-07", "2026-12-06")] {
            let saved = day(savedKey, night: night)
            let immediate = day(immediateKey, night: night, hrv: 300, rhr: 200)
            let a = assessment(night, history() + [saved], immediate: immediate, calendar: travel)
            XCTAssertEqual(a.day, saved)
            XCTAssertEqual(a.dateKey, savedKey)
            XCTAssertEqual(a.baseline?.days, 7)
            XCTAssertEqual(a.result.score, 62)
        }
    }

    func testDirectEvaluationCurrentNightAliasCannotUnlockSixDayBaseline() {
        let night = session()
        let current = day("2026-12-07", night: night)
        let alias = day("2026-12-06", night: night)
        let prior = history(6)
        let a = DatedRecovery.evaluate(day: current, priorDays: prior + [alias, current],
            date: Date(timeIntervalSince1970: Double(night.endUnix - 1)),
            sleepNeedHours: 8, calendar: india)
        XCTAssertEqual(a.day, current)
        XCTAssertEqual(a.baselineDays.map(\.dateKey), prior.map(\.dateKey))
        XCTAssertEqual(a.baseline?.days, 6)
        XCTAssertNil(a.result.score)
    }

    func testDirectEvaluationCurrentNightAliasCannotChangeReadyBaseline() {
        let night = session()
        let current = day("2026-12-07", night: night)
        let alias = day("2026-12-06", night: night, hrv: 300, rhr: 200)
        let date = Date(timeIntervalSince1970: Double(night.endUnix - 1))
        let clean = DatedRecovery.evaluate(day: current, priorDays: history(),
            date: date, sleepNeedHours: 8, calendar: india)
        let dirty = DatedRecovery.evaluate(day: current, priorDays: history() + [alias, current],
            date: date, sleepNeedHours: 8, calendar: india)
        XCTAssertEqual(dirty.baselineDays.map(\.dateKey), clean.baselineDays.map(\.dateKey))
        XCTAssertEqual(dirty.baseline, clean.baseline)
        XCTAssertEqual(dirty.result, clean.result)
    }

    func testDirectEvaluationUnknownCurrentBoundsPreserveLegacyHistory() {
        let night = session()
        let prior = history()
        let date = Date(timeIntervalSince1970: Double(night.endUnix - 1))
        // Unknown or partially known bounds do not establish that two rows
        // describe the same physical night. Keep the existing legacy baseline.
        for (start, end) in [(nil, nil), (night.startUnix, nil),
                             (nil, night.endUnix - 1)] as [(Int?, Int?)] {
            let current = DayMetrics(dateKey: "2026-12-07", state: "sleep", restingHR: 55,
                lnRMSSD: 4, hrvWindowSeconds: 300, sleepHours: 8,
                sleepStartUnix: start, sleepEndUnix: end, strain: nil, steps: nil,
                sleepDurationReliable: true, respiratoryRate: 15, sleepPerformancePct: 90,
                restingHRWindowSeconds: 300, respiratoryWindows: 3)
            let a = DatedRecovery.evaluate(day: current, priorDays: prior,
                date: date, sleepNeedHours: 8, calendar: india)
            XCTAssertEqual(a.day, current)
            XCTAssertEqual(a.baselineDays.map(\.dateKey), prior.map(\.dateKey))
            XCTAssertEqual(a.baseline?.days, 7)
            XCTAssertEqual(a.result.score, 62)
        }
        let missing = DatedRecovery.evaluate(day: nil, priorDays: prior,
            date: date, sleepNeedHours: 8, calendar: india)
        XCTAssertEqual(missing.baselineDays.map(\.dateKey), prior.map(\.dateKey))
        XCTAssertEqual(missing.baseline?.days, 7)
        XCTAssertNil(missing.result.score)
    }

    func testNilSessionFirstEligibleDayCountsBeforeBaselineExists() {
        let date = Date(timeIntervalSince1970: Double(session().endUnix - 1))
        let prior = history(1)
        let a = BandLinkAdapter(days: prior, immediateRecoveryDay: nil, needHours: 8).invoke(nil, date: date, calendar: india)
        XCTAssertEqual(a.dateKey, "2026-12-07")
        XCTAssertEqual(a.baselineDays.count, 1)
        XCTAssertEqual(a.baselineDays.map(\.dateKey), prior.map(\.dateKey))
        // Baseline statistics require two pairs; the readiness count must still
        // show the first eligible day rather than report zero progress.
        XCTAssertNil(a.baseline)
        XCTAssertNil(a.day)
        XCTAssertNil(a.result.score)
        XCTAssertEqual(a.result.reason, "needs at least 7 days of baseline")
    }

    func testNilSessionReadyHistoryReportsMissingCurrentValues() {
        let date = Date(timeIntervalSince1970: Double(session().endUnix - 1))
        let a = BandLinkAdapter(days: history(), immediateRecoveryDay: nil, needHours: 8).invoke(nil, date: date, calendar: india)
        XCTAssertEqual(a.baselineDays.count, 7)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertNil(a.day)
        XCTAssertNil(a.result.score)
        XCTAssertEqual(a.result.reason, "needs HRV and resting HR from a rest/sleep window")
    }

    func testNilSessionRetainsOlderPairsBehindRecentMissingRows() {
        let date = Date(timeIntervalSince1970: Double(session().endUnix - 1))
        let old = (1...7).map { day(String(format: "2026-10-%02d", $0)) }
        let recent = (1...30).map { day(String(format: "2026-11-%02d", $0), hrv: nil, rhr: nil) }
        let a = BandLinkAdapter(days: old + recent, immediateRecoveryDay: nil, needHours: 8).invoke(nil, date: date, calendar: india)
        XCTAssertEqual(a.baselineDays.map(\.dateKey), old.map(\.dateKey))
        XCTAssertEqual(a.baselineDays.count, 7)
        XCTAssertEqual(a.baseline?.days, 7)
        XCTAssertNil(a.day)
        XCTAssertNil(a.result.score)
        XCTAssertEqual(a.result.reason, "needs HRV and resting HR from a rest/sleep window")
    }

    func testNilSessionReadinessExcludesCurrentFutureDuplicateAndUnpairedRows() {
        let date = Date(timeIntervalSince1970: Double(session().endUnix - 1))
        let prior = history(6)
        let extra = [prior.last!, day("2026-12-07"), day("2026-12-08"),
                     day("2026-12-02", hrv: nil), day("2026-12-03", rhr: nil)]
        let a = BandLinkAdapter(days: prior + extra, immediateRecoveryDay: nil, needHours: 8).invoke(nil, date: date, calendar: india)
        XCTAssertEqual(a.dateKey, "2026-12-07")
        XCTAssertEqual(a.baselineDays.map(\.dateKey), prior.map(\.dateKey))
        XCTAssertEqual(a.baselineDays.count, 6)
        XCTAssertEqual(a.baseline?.days, 6)
        XCTAssertNil(a.day)
        XCTAssertNil(a.result.score)
        XCTAssertEqual(a.result.reason, "needs at least 7 days of baseline")
    }
}

XCTMain([testCase([
("testExistingSuccessfulNightKeepsItsScore", RecoveryNightBindingRegressionTests.testExistingSuccessfulNightKeepsItsScore),
("testRecordedNightStillScoresAfterTravel", RecoveryNightBindingRegressionTests.testRecordedNightStillScoresAfterTravel),
("testLegacyCurrentCalendarRowRemainsAccepted", RecoveryNightBindingRegressionTests.testLegacyCurrentCalendarRowRemainsAccepted),
("testRecordedRowPreferredWhenLegacyAliasAlsoExists", RecoveryNightBindingRegressionTests.testRecordedRowPreferredWhenLegacyAliasAlsoExists),
("testCurrentNightAliasCannotUnlockSixDayBaseline", RecoveryNightBindingRegressionTests.testCurrentNightAliasCannotUnlockSixDayBaseline),
("testCurrentNightAliasCannotChangeReadyBaseline", RecoveryNightBindingRegressionTests.testCurrentNightAliasCannotChangeReadyBaseline),
("testMissingOrInvalidZonePreservesLegacyCalendar", RecoveryNightBindingRegressionTests.testMissingOrInvalidZonePreservesLegacyCalendar),
("testDifferentNightBoundsCannotSupplyCurrentValues", RecoveryNightBindingRegressionTests.testDifferentNightBoundsCannotSupplyCurrentValues),
("testImmediateExactNightUsesSameRecordedCalendar", RecoveryNightBindingRegressionTests.testImmediateExactNightUsesSameRecordedCalendar),
("testOldPairedDaysSurviveRoundTripAndRecentMissingRows", RecoveryNightBindingRegressionTests.testOldPairedDaysSurviveRoundTripAndRecentMissingRows),
("testCurrentFutureAndDuplicateDatesDoNotUnlockBaseline", RecoveryNightBindingRegressionTests.testCurrentFutureAndDuplicateDatesDoNotUnlockBaseline),
("testMissingCurrentHRVCannotBeReplacedByHistoricalSuccess", RecoveryNightBindingRegressionTests.testMissingCurrentHRVCannotBeReplacedByHistoricalSuccess),
("testExclusiveMidnightWakeUsesTheLastObservedDay", RecoveryNightBindingRegressionTests.testExclusiveMidnightWakeUsesTheLastObservedDay),
("testSavedExactRowKeepsPrecedenceOverConflictingImmediateAlias", RecoveryNightBindingRegressionTests.testSavedExactRowKeepsPrecedenceOverConflictingImmediateAlias),
("testDirectEvaluationCurrentNightAliasCannotUnlockSixDayBaseline", RecoveryNightBindingRegressionTests.testDirectEvaluationCurrentNightAliasCannotUnlockSixDayBaseline),
("testDirectEvaluationCurrentNightAliasCannotChangeReadyBaseline", RecoveryNightBindingRegressionTests.testDirectEvaluationCurrentNightAliasCannotChangeReadyBaseline),
("testDirectEvaluationUnknownCurrentBoundsPreserveLegacyHistory", RecoveryNightBindingRegressionTests.testDirectEvaluationUnknownCurrentBoundsPreserveLegacyHistory),
("testNilSessionFirstEligibleDayCountsBeforeBaselineExists", RecoveryNightBindingRegressionTests.testNilSessionFirstEligibleDayCountsBeforeBaselineExists),
("testNilSessionReadyHistoryReportsMissingCurrentValues", RecoveryNightBindingRegressionTests.testNilSessionReadyHistoryReportsMissingCurrentValues),
("testNilSessionRetainsOlderPairsBehindRecentMissingRows", RecoveryNightBindingRegressionTests.testNilSessionRetainsOlderPairsBehindRecentMissingRows),
("testNilSessionReadinessExcludesCurrentFutureDuplicateAndUnpairedRows", RecoveryNightBindingRegressionTests.testNilSessionReadinessExcludesCurrentFutureDuplicateAndUnpairedRows)
])])

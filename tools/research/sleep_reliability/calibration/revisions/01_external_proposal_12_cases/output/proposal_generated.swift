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

struct SleepSession { let startUnix: Int; let endUnix: Int; let timezoneIdentifier: String? }

enum JournalStore {static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }}

enum SleepReliabilityV5 {static func wakeDayCalendar(for session: SleepSession, fallback: Calendar = .current) -> Calendar {
        var calendar = fallback
        if let identifier = session.timezoneIdentifier, let zone = TimeZone(identifier: identifier) {
            calendar.timeZone = zone
        }
        return calendar
    }}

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

enum DailyAnalysis { static let rollingBaselineDays = 28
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
        let unique = Dictionary(priorDays.filter { $0.dateKey < dateKey }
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
// Proposed integration only. This file does not modify the app checkout.
import Foundation

extension DailyAnalysis {
    static func recoveryAssessment(
        for session: SleepSession, in days: [DayMetrics], immediateDay: DayMetrics? = nil,
        sleepNeedHours: Double, calendar: Calendar = .current
    ) -> DatedRecovery {
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        let recordedCalendar = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
        let selected = recoveryDay(for: session, in: days, calendar: calendar)
            ?? recoveryDay(for: session, in: immediateDay.map { [$0] } ?? [], calendar: calendar)
        let recordedKey = JournalStore.dayKey(for: wake, calendar: recordedCalendar)
        // recoveryDay allows a legacy current-calendar key only for exact bounds.
        let scoreCalendar = selected?.dateKey == recordedKey ? recordedCalendar : calendar
        // A timezone alias of this physical night cannot supply its own baseline.
        let prior = days.filter {
            !($0.sleepStartUnix == session.startUnix && $0.sleepEndUnix == session.endUnix - 1)
        }
        return DatedRecovery.evaluate(day: selected, priorDays: prior, date: wake,
            sleepNeedHours: sleepNeedHours, calendar: scoreCalendar)
    }
}

import Foundation
import XCTest
// The portable runner supplies source-extracted app types. In StrapTests use:
// @testable import Strap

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
        return SleepSession(startUnix: start, endUnix: end, timezoneIdentifier: zone)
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
        // Root's proposed API; the runner's baseline adapter invokes the exact
        // current BandLink.recoveryAssessment body instead.
        DailyAnalysis.recoveryAssessment(for: night, in: rows, immediateDay: immediate,
            sleepNeedHours: 8, calendar: calendar)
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
        let other = SleepSession(startUnix: night.startUnix - 60, endUnix: night.endUnix,
                                 timezoneIdentifier: night.timezoneIdentifier)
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
("testMissingCurrentHRVCannotBeReplacedByHistoricalSuccess", RecoveryNightBindingRegressionTests.testMissingCurrentHRVCannotBeReplacedByHistoricalSuccess)
])])

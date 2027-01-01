import Foundation

/// Independent fitness-age comparison, NOT WHOOP Healthspan / WHOOP Age and
/// not a clinical or biological-age measurement.
///
/// The age/RHR/activity coefficients are from the published Nes et al. 2011
/// HUNT non-exercise fitness model, described in NOOP's public FITNESS_AGE.md.
/// This implementation was written for Strap; no NOOP/Aura code is copied.
/// The PA index is an APPROXIMATION derived from captured workouts, not the
/// validated HUNT questionnaire. Display only with sufficient measured data.
struct FitnessAgeSnapshot: Equatable {
    let years: Double
    let chronologicalYears: Int
    let restingHeartRate: Double
    let physicalActivityIndex: Double
    let restingNights: Int
    let capturedDays: Int
    let exerciseDays: Int
    let confidenceNote: String
    var impact: FitnessAgeModel.Impact? = nil
    var fractionalChronologicalAge: Double? = nil
    var comparisonAge: Double { fractionalChronologicalAge ?? Double(chronologicalYears) }
}

enum FitnessAgeModel {
    static let minRestingNights = 4
    static let minCapturedDays = 4

    /// Comparison reference, not a population-level clinical standard.
    static let referenceRHR = 65.0
    static let referencePA = 5.0

    struct Impact: Equatable {
        let restingHeartRate: Double
        let activity: Double
        let boundaryAdjustment: Double
    }

    static func calculate(age: Int, sex: Sex, restingHR: Double,
                          activityIndex: Double) -> Double? {
        impact(age: age, sex: sex, restingHR: restingHR, activityIndex: activityIndex)
            .map { Double(age) + $0.restingHeartRate + $0.activity + $0.boundaryAdjustment }
    }

    static func impact(age: Int, sex: Sex, restingHR: Double, activityIndex: Double) -> Impact? {
        impact(continuousAge: Double(age), sex: sex, restingHR: restingHR, activityIndex: activityIndex)
    }

    private static func impact(continuousAge age: Double, sex: Sex, restingHR: Double, activityIndex: Double) -> Impact? {
        guard age.isFinite, (20..<81).contains(age), restingHR.isFinite,
              (35...110).contains(restingHR), activityIndex.isFinite,
              (0...15).contains(activityIndex) else { return nil }
        let ageCoeff: Double
        let rhrCoeff: Double
        let activityCoeff: Double
        switch sex {
        case .male:
            ageCoeff = 0.296
            rhrCoeff = 0.155
            activityCoeff = 0.226
        case .female:
            ageCoeff = 0.247
            rhrCoeff = 0.114
            activityCoeff = 0.198
        case .unspecified:
            return nil
        }
        let heartRateYears = rhrCoeff * (restingHR - referenceRHR) / ageCoeff
        let activityYears = -activityCoeff * (activityIndex - referencePA) / ageCoeff
        let estimate = Double(age) + heartRateYears + activityYears
        return Impact(restingHeartRate: heartRateYears, activity: activityYears,
                      boundaryAdjustment: max(20, min(80, estimate)) - estimate)
    }

    /// HUNT-like frequency × intensity × duration buckets derived from
    /// observed sessions. NOT the original HUNT questionnaire.
    static func activityIndex(activeDays: Int, averageMinutes: Double,
                              highIntensityFraction: Double) -> Double? {
        guard (0...7).contains(activeDays), averageMinutes.isFinite,
              averageMinutes >= 0, highIntensityFraction.isFinite,
              (0...1).contains(highIntensityFraction) else { return nil }
        let frequency: Double
        switch activeDays {
        case 0: frequency = 0
        case 1: frequency = 0.5
        case 2: frequency = 1
        case 3...4: frequency = 2.5
        default: frequency = 5
        }
        let intensity: Double =
            highIntensityFraction < 0.15 ? 1 :
            (highIntensityFraction < 0.5 ? 2 : 3)
        let duration: Double =
            averageMinutes < 15 ? 0.10 :
            (averageMinutes < 30 ? 0.38 :
             (averageMinutes < 60 ? 0.75 : 1))
        return frequency * intensity * duration
    }

    struct CoverageBreakdown: Equatable {
        let recordedDaysCount: Int
        let restingNights: Int
        let dedicatedWindowRestingNights: Int
        let legacyWindowRestingNights: Int
        let unqualifiedRestingNights: Int
        let stepDays: Int
        let completeStepDays: Int
        let legacyUnknownStepDays: Int
        let partialStepDays: Int
        let unavailableStepDays: Int
    }

    static func baselineCoverage(days: [DayMetrics], asOf: Date = Date()) -> (restingNights: Int, stepDays: Int) {
        let breakdown = coverageBreakdown(days: days, asOf: asOf)
        return (breakdown.restingNights, breakdown.stepDays)
    }

    static func coverageBreakdown(days: [DayMetrics], asOf: Date = Date()) -> CoverageBreakdown {
        guard let window = measurementWindow(ending: asOf) else {
            return CoverageBreakdown(
                recordedDaysCount: 0, restingNights: 0,
                dedicatedWindowRestingNights: 0, legacyWindowRestingNights: 0,
                unqualifiedRestingNights: 0, stepDays: 0,
                completeStepDays: 0, legacyUnknownStepDays: 0,
                partialStepDays: 0, unavailableStepDays: 0
            )
        }
        return measuredCoverage(days: days, from: window.startKey, through: window.endKey).breakdown
    }

    private static func measuredCoverage(days: [DayMetrics], from startKey: String, through endKey: String)
        -> (resting: [Double], stepDays: Int, breakdown: CoverageBreakdown) {
        let inWindow = days.filter { $0.dateKey >= startKey && $0.dateKey <= endKey }
        let captured = Dictionary(inWindow.map { ($0.dateKey, $0) },
                                  uniquingKeysWith: { _, latest in latest }).values

        var resting: [Double] = []
        var dedicatedRHR = 0
        var legacyRHR = 0
        var unqualifiedRHR = 0

        var completeSteps = 0
        var unknownSteps = 0
        var partialSteps = 0
        var unavailableSteps = 0

        for day in captured {
            if let hr = DailyMetricPresentation.qualifiedRHR(day), (35...110).contains(hr) {
                resting.append(hr)
                if day.restingHRWindowSeconds != nil {
                    dedicatedRHR += 1
                } else {
                    legacyRHR += 1
                }
            } else if day.state == "sleep", let hr = day.restingHR, hr.isFinite, (35...110).contains(hr) {
                unqualifiedRHR += 1
            }

            if let steps = day.steps, steps >= 0 {
                switch day.stepCoverageClassification {
                case .complete:
                    completeSteps += 1
                case .unknown:
                    unknownSteps += 1
                case .partial:
                    partialSteps += 1
                }
            } else {
                unavailableSteps += 1
            }
        }

        let admittedStepDays = completeSteps + unknownSteps
        let breakdown = CoverageBreakdown(
            recordedDaysCount: captured.count,
            restingNights: resting.count,
            dedicatedWindowRestingNights: dedicatedRHR,
            legacyWindowRestingNights: legacyRHR,
            unqualifiedRestingNights: unqualifiedRHR,
            stepDays: admittedStepDays,
            completeStepDays: completeSteps,
            legacyUnknownStepDays: unknownSteps,
            partialStepDays: partialSteps,
            unavailableStepDays: unavailableSteps
        )
        return (resting, admittedStepDays, breakdown)
    }

    private static func measurementWindow(ending asOf: Date)
        -> (firstDay: Date, today: Date, startKey: String, endKey: String, formatter: DateFormatter)? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: asOf)
        guard let firstDay = calendar.date(byAdding: .day, value: -6, to: today) else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return (firstDay, today, formatter.string(from: firstDay), formatter.string(from: today), formatter)
    }

    enum Blocker: Equatable {
        case missingProfile, unsupportedAge, invalidWindow
        case insufficientCoverage(restingNights: Int, stepDays: Int)
        case heartRateOutsideModel, missingWorkout, unusableWorkoutData
    }

    enum Evaluation: Equatable {
        case ready(FitnessAgeSnapshot)
        case blocked(Blocker)

        var snapshot: FitnessAgeSnapshot? {
            if case let .ready(value) = self { return value }
            return nil
        }
    }

    /// Require a populated 7-day window rather than confusing a failed band
    /// sync with a sedentary week. Only measured RHR is accepted; overrides
    /// and design-preview samples never feed this calculation.
    static func snapshot(
        age: Int,
        sex: Sex,
        ageConfirmed: Bool,
        days: [DayMetrics],
        detected: [ActivitySession],
        live: [LiveActivityRecord],
        asOf: Date = Date(),
        birthDate: ProfileBirthDate? = nil
    ) -> FitnessAgeSnapshot? {
        evaluate(age: age, sex: sex, ageConfirmed: ageConfirmed, days: days,
                 detected: detected, live: live, asOf: asOf, birthDate: birthDate).snapshot
    }

    static func evaluate(
        age: Int, sex: Sex, ageConfirmed: Bool, days: [DayMetrics],
        detected: [ActivitySession], live: [LiveActivityRecord], asOf: Date,
        birthDate: ProfileBirthDate? = nil
    ) -> Evaluation {
        let fractionalAge = birthDate?.age(on: asOf)
        guard (ageConfirmed || fractionalAge != nil), sex != .unspecified else { return .blocked(.missingProfile) }
        let comparisonAge = fractionalAge ?? Double(age)
        guard comparisonAge.isFinite, (20..<81).contains(comparisonAge) else { return .blocked(.unsupportedAge) }
        guard let window = measurementWindow(ending: asOf) else { return .blocked(.invalidWindow) }
        let coverage = measuredCoverage(days: days, from: window.startKey, through: window.endKey)
        let resting = coverage.resting
        let capturedSteps = coverage.stepDays
        guard resting.count >= minRestingNights, capturedSteps >= minCapturedDays else {
            return .blocked(.insufficientCoverage(restingNights: resting.count, stepDays: capturedSteps))
        }
        let medianRHR = Stats.median(resting)
        let predictedMaxHR = 208.0 - 0.7 * comparisonAge
        guard predictedMaxHR > medianRHR + 30 else { return .blocked(.heartRateOutsideModel) }
        let cutoff = Int(window.firstDay.timeIntervalSince1970)
        let end = min(Int(Date().timeIntervalSince1970) + 1,
                      Int((Calendar.current.date(byAdding: .day, value: 1, to: window.today)
                           ?? asOf).timeIntervalSince1970))
        var unusable = false
        var sessions: [(start: Int, minutes: Double, highMinutes: Double)] = []
        let acceptedDetected = detected.filter { item in
            guard item.startUnix >= cutoff, item.startUnix < end,
                  item.endUnix >= item.startUnix, item.endUnix < end,
                  item.durationS >= 600, let hr = item.meanHR else { return false }
            guard (35...220).contains(hr) else {
                unusable = true
                return false
            }
            return true
        }
        for item in acceptedDetected {
            guard let hr = item.meanHR else { continue }
            let high = (hr - medianRHR) / (predictedMaxHR - medianRHR) >= 0.75
            sessions.append((item.startUnix, item.minutes, high ? item.minutes : 0))
        }
        for item in live {
            guard item.startedUnix >= cutoff, item.startedUnix < end,
                  item.endedUnix >= item.startedUnix, item.endedUnix < end,
                  item.seconds >= 600, let hr = item.meanHR else { continue }
            // LiveZones counts the final HR second. Empty buckets mean no zone data.
            let zones = item.zoneSeconds
            guard (35...220).contains(hr),
                  zones.isEmpty || (zones.count == 5 && zones.allSatisfy { $0 >= 0 }
                    && zones.reduce(0.0) { $0 + Double($1) } <= Double(item.seconds) + 1) else {
                unusable = true
                continue
            }
            // Live recording and stored-band detection can describe the same
            // workout. Never count both in the weekly activity index.
            let duplicated = acceptedDetected.contains { detected in
                let overlap = min(detected.endUnix, item.endedUnix)
                    - max(detected.startUnix, item.startedUnix)
                return Double(max(0, overlap))
                    >= 0.5 * Double(min(detected.durationS, item.seconds))
            }
            if duplicated { continue }
            let highMinutes: Double
            if item.zoneSeconds.count >= 5 {
                highMinutes = Double(item.zoneSeconds[3] + item.zoneSeconds[4]) / 60.0
            } else {
                highMinutes = (hr - medianRHR) / (predictedMaxHR - medianRHR) >= 0.75
                    ? item.minutes : 0
            }
            sessions.append((item.startedUnix, item.minutes, highMinutes))
        }
        guard !sessions.isEmpty else { return .blocked(unusable ? .unusableWorkoutData : .missingWorkout) }
        let exerciseDays = Set(sessions.map {
            window.formatter.string(from: Date(timeIntervalSince1970: TimeInterval($0.start)))
        }).count
        let totalMinutes = sessions.reduce(0.0) { $0 + $1.minutes }
        guard totalMinutes > 0 else { return .blocked(.unusableWorkoutData) }
        let highMinutes = sessions.reduce(0.0) { $0 + $1.highMinutes }
        guard let pa = activityIndex(
            activeDays: exerciseDays,
            averageMinutes: totalMinutes / Double(exerciseDays),
            highIntensityFraction: min(1, highMinutes / totalMinutes)
        ), let impact = impact(continuousAge: comparisonAge, sex: sex,
                              restingHR: medianRHR, activityIndex: pa) else {
            return .blocked(.unusableWorkoutData)
        }
        return .ready(FitnessAgeSnapshot(
            years: comparisonAge + impact.restingHeartRate + impact.activity + impact.boundaryAdjustment,
            chronologicalYears: Int(comparisonAge),
            restingHeartRate: medianRHR,
            physicalActivityIndex: pa,
            restingNights: resting.count,
            capturedDays: capturedSteps,
            exerciseDays: exerciseDays,
            confidenceNote: "Exploratory fitness comparison · ±5 years is a display band, not a validated confidence interval.",
            impact: impact,
            fractionalChronologicalAge: fractionalAge
        ))
    }
}

extension FitnessAgeModel.Blocker {
    var detail: String {
        switch self {
        case .missingProfile:
            return "Confirm your age or date of birth and select your sex in Profile."
        case .unsupportedAge:
            return "The STRAP Fitness Age model currently supports ages 20 through 80."
        case let .insufficientCoverage(nights, steps):
            var missing: [String] = []
            if nights < FitnessAgeModel.minRestingNights {
                missing.append("resting heart rate on \(nights) of \(FitnessAgeModel.minRestingNights) required nights")
            }
            if steps < FitnessAgeModel.minCapturedDays {
                missing.append("steps on \(steps) of \(FitnessAgeModel.minCapturedDays) required days")
            }
            return "In the selected seven days, STRAP recorded " + missing.joined(separator: " and ") + "."
        case .missingWorkout:
            return "No detected or live workout of at least 10 minutes with recorded heart rate started in the selected seven days."
        case .heartRateOutsideModel:
            return "The recorded resting heart rate is outside the model’s usable range for this profile."
        case .unusableWorkoutData:
            return "Check workout heart rate and zone durations for the selected seven days."
        case .invalidWindow:
            return "STRAP could not read the selected date range."
        }
    }
}

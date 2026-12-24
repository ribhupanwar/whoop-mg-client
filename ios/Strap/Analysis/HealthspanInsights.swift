import Foundation

struct HealthspanInsights {
    struct Reading: Identifiable {
        let id: String
        let unit: String
        let value: Double?
        let prior: Double?
        let observed: Int
        let source: String
        var observedReference: ClosedRange<Double>? = nil
        var referenceObserved: Int = 0
    }

    let sleep: [Reading]
    let activity: [Reading]
    let fitness: [Reading]

    /// Include seven local dates through the selected day, excluding future timestamps.
    static func recentLeanMass(_ measurement: ProfileBodyMeasurement?,
                               endingOn date: Date, now: Date,
                               calendar: Calendar = .current) -> ProfileBodyMeasurement? {
        let day = calendar.startOfDay(for: date)
        guard let measurement, measurement.date <= now,
              let first = calendar.date(byAdding: .day, value: -6, to: day),
              let end = calendar.date(byAdding: .day, value: 1, to: day),
              (first..<end).contains(measurement.date) else { return nil }
        return measurement
    }

    struct WindowComparison {
        let insights: HealthspanInsights
        let referenceDays: Int
    }

    // Half-open local dates: the selected day is included, and the six-month
    // reference includes the last 30 days. This is not a trend slope.
    static func comparisonRanges(endingOn day: Date, calendar: Calendar)
        -> (recent: Range<Date>, reference: Range<Date>, referenceDays: Int)? {
        let startOfDay = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: startOfDay),
              let recent = calendar.date(byAdding: .day, value: -30, to: end),
              let reference = calendar.date(byAdding: .month, value: -6, to: end),
              let referenceDays = calendar.dateComponents([.day], from: reference, to: end).day,
              (170...190).contains(referenceDays) else { return nil }
        return (recent..<end, reference..<end, referenceDays)
    }

    static func comparison(days: [MetricDay], endingOn day: Date, now: Date,
                           leanMass: ProfileBodyMeasurement?, runningVO2Observations: [RunningVO2Observation],
                           calendar: Calendar) -> WindowComparison? {
        guard calendar.startOfDay(for: day) <= calendar.startOfDay(for: now),
              let ranges = comparisonRanges(endingOn: day, calendar: calendar) else { return nil }
        // Timeline provides one slot per local date. Refuse duplicate dates
        // rather than letting duplicate rows increase denominators.
        let reference = days.filter { ranges.reference.contains($0.date) && $0.date <= now }
        guard Set(reference.map { calendar.startOfDay(for: $0.date) }).count == reference.count else { return nil }
        let recent = reference.filter { ranges.recent.contains($0.date) }
        // One stored sample is not a six-month mean. Display it as a dated
        // reading only, without a comparison value derived from this sample.
        let measurement = leanMass.flatMap {
            $0.kilograms.isFinite && $0.kilograms > 0 &&
            $0.date <= now && ranges.recent.contains($0.date) ? $0 : nil
        }
        let vo2 = runningVO2Observations.filter { Date(timeIntervalSince1970: Double($0.unix)) <= now }
        let insights = HealthspanInsights(current: recent, prior: reference, leanMass: measurement,
                                        runningVO2Observations: vo2, calendar: calendar,
                                        compareObservedDayMeans: true)
        return WindowComparison(insights: insights, referenceDays: ranges.referenceDays)
    }

    static let paceExplanation = "A validated rate needs independent long-term measurements and a calibrated trend model. Rolling fitness-age estimates overlap and cannot establish an aging rate."

    init(days: [MetricDay], leanMass: ProfileBodyMeasurement? = nil,
         runningVO2Observations: [RunningVO2Observation] = [],
         calendar: Calendar = .current) {
        let current = Array(days.suffix(7))
        let prior = Array(days.dropLast(min(7, days.count)).suffix(7))
        self.init(current: current, prior: prior, leanMass: leanMass,
                  runningVO2Observations: runningVO2Observations, calendar: calendar,
                  compareObservedDayMeans: false)
    }

    private init(current: [MetricDay], prior: [MetricDay], leanMass: ProfileBodyMeasurement?,
                 runningVO2Observations: [RunningVO2Observation], calendar: Calendar,
                 compareObservedDayMeans: Bool) {
        func reading(_ name: String, _ unit: String, _ source: String, sum: Bool = false,
                     value: (MetricDay) -> Double?) -> Reading {
            func aggregate(_ values: [Double]) -> Double? {
                guard !values.isEmpty else { return nil }
                return sum ? values.reduce(0, +) : Stats.mean(values)
            }
            let observed = current.compactMap(value)
            let previous = prior.compactMap(value)
            let reference = sum ? nil : previous.min().flatMap { low in previous.max().map { low...$0 } }
            return Reading(id: name, unit: unit, value: aggregate(observed),
                           prior: aggregate(previous), observed: observed.count, source: source,
                           observedReference: reference, referenceObserved: previous.count)
        }
        func consistency(_ days: [MetricDay]) -> (pct: Double?, nights: Int) {
            SleepReport.consistency(nights: days.compactMap { day in
                guard let recorded = day.recorded, recorded.reliableSleepHours != nil else { return nil }
                return recorded.night
            }, calendar: calendar)
        }
        let regularity = consistency(current)
        let priorRegularity = consistency(prior)
        let sleepPerformance = compareObservedDayMeans ? [] : [
            reading("Sleep performance", "%", "STRAP nightly scores") {
                $0.usesWHOOP(.sleepPerformance) ? nil : $0.value(.sleepPerformance)
            }
        ]
        sleep = sleepPerformance + [
            Reading(id: "Sleep consistency", unit: "%", value: regularity.pct,
                    prior: priorRegularity.pct, observed: regularity.nights,
                    source: compareObservedDayMeans ? "Local bed and wake times within 60 minutes of each window’s medians"
                        : "Local bed and wake times within 60 minutes of the week's medians",
                    referenceObserved: priorRegularity.nights),
            reading("Hours of sleep", "h", "Complete staged STRAP nights") { $0.recorded?.reliableSleepHours }
        ]
        let timeUnit = compareObservedDayMeans ? "min / observed day" : "min"
        activity = [
            reading("HR zones 1–3", timeUnit, "Recorded awake HR and nonoverlapping live sessions", sum: !compareObservedDayMeans) { $0.value(.zonesLow) },
            reading("HR zones 4–5", timeUnit, "Recorded awake HR and nonoverlapping live sessions", sum: !compareObservedDayMeans) { $0.value(.zonesHigh) },
            reading("Strength activity", timeUnit, "Dated strength logs with known duration", sum: !compareObservedDayMeans) { $0.value(.strength) },
            reading("Daily steps", "steps",
                    current.contains(where: { $0.resolvedStepProvenance?.hasPrefix("apple_health") == true || ($0.recorded?.steps == nil && $0.stepBackfill != nil) })
                        ? "Mean across recorded days (band + deduplicated Apple Health)"
                        : "Mean across available recorded days") { $0.value(.steps) }
        ]
        let currentKeys = Set(current.map(\.key))
        let windowRunningVO2Count = runningVO2Observations.filter { obs in
            currentKeys.contains(JournalStore.dayKey(for: Date(timeIntervalSince1970: TimeInterval(obs.unix)), calendar: calendar))
        }.count
        let vo2SourceLabel = compareObservedDayMeans
            ? "Local VO₂ estimates · qualified GPS + HR where available, overnight HR fallback"
            : windowRunningVO2Count > 0
            ? "ACSM + HRR from \(windowRunningVO2Count) qualified GPS + HR \(windowRunningVO2Count == 1 ? "run" : "runs") (fallback: Uth overnight RHR ratio)"
            : "Uth heart-rate ratio from saved overnight RHR and current max-HR settings"
        fitness = [
            reading("VO₂ max estimate", "ml/kg/min", vo2SourceLabel) { $0.value(.vo2) },
            reading("Resting heart rate", "bpm", "Mean of STRAP overnight measurements") {
                $0.recorded?.state == "sleep" && !$0.usesWHOOP(.rhr) ? $0.value(.rhr) : nil
            },
            Reading(id: "Lean body mass", unit: "kg", value: leanMass?.kilograms, prior: nil,
                    observed: leanMass == nil ? 0 : 1, source: leanMass.map {
                        "Apple Health · " + $0.source + " · " + $0.date.formatted(date: .abbreviated, time: .omitted)
                    } ?? "Needs a sourced lean-mass measurement")
        ]
    }
}

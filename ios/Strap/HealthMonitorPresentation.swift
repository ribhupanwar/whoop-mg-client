import Foundation

/// Presentation only. Never changes the selected-night value, personal range,
/// qualification, or scoring. A favorable departure is still outside its
/// personal interval, and an estimate is not a qualified range comparison.
enum HealthMonitorPresentationTone: Equatable {
    case positive, caution, neutral
}

enum HealthMonitorPresentationCategory: CaseIterable, Equatable {
    case withinRange, favorableDeparture, otherDeparture, estimate, baselinePending, unavailable

    var tone: HealthMonitorPresentationTone {
        switch self {
        case .withinRange, .favorableDeparture: return .positive
        case .otherDeparture: return .caution
        case .estimate, .baselinePending, .unavailable: return .neutral
        }
    }

    var symbol: String {
        switch self {
        case .withinRange: return "checkmark.circle.fill"
        case .favorableDeparture: return "checkmark.circle"
        case .otherDeparture: return "exclamationmark.circle"
        case .estimate: return "waveform.circle"
        case .baselinePending: return "clock"
        case .unavailable: return "minus.circle"
        }
    }

    var isPresent: Bool { self != .unavailable }
}

struct HealthMonitorReadingPresentation {
    let category: HealthMonitorPresentationCategory
    let status: String
    let valueText: String?
    let rangeText: String?
    let baselineText: String?

    init(_ reading: HealthReading) {
        let finiteValue = reading.value.flatMap { $0.isFinite ? $0 : nil }
        let range = reading.reference.flatMap {
            $0.lowerBound.isFinite && $0.upperBound.isFinite ? $0 : nil
        }
        let enoughBaseline = reading.baselineDays >= 7

        if reading.vital == .oxygen {
            if let estimate = reading.roundedOxygenCandidateDisplayText {
                category = .estimate
                status = "Band estimate · unverified"
                valueText = estimate
            } else {
                category = .unavailable
                status = "Unavailable"
                valueText = nil
            }
        } else if reading.vital == .temperature {
            if (reading.status == .candidate || reading.status == .calibrating),
               let nightly = reading.nightlyTemperatureCandidate, nightly.isFinite,
               (20...43).contains(nightly) {
                category = .estimate
                if let delta = reading.temperatureDeltaDisplayText {
                    valueText = delta
                    if reading.monitorTemperatureWithinRange {
                        status = "Band estimate · within range"
                    } else {
                        status = "Band estimate · " + reading.monitorStatusText
                    }
                } else {
                    valueText = String(format: "%.1f", nightly)
                    status = "Nightly band estimate"
                }
            } else {
                category = .unavailable
                status = "Unavailable"
                valueText = nil
            }
        } else if enoughBaseline, let value = finiteValue, let range,
                  reading.status == .withinRange, range.contains(value) {
            category = .withinRange
            status = "Within personal range"
            valueText = reading.monitorValueText
        } else if enoughBaseline, let value = finiteValue, let range,
                  reading.status == .outsideRange, !range.contains(value) {
            if reading.monitorShowsPositiveDirection {
                category = .favorableDeparture
                status = reading.vital == .rhr
                    ? "Lower · favorable outside range" : "Higher · favorable outside range"
            } else {
                category = .otherDeparture
                status = value < range.lowerBound ? "Below personal range" : "Above personal range"
            }
            valueText = reading.monitorValueText
        } else if reading.status == .calibrating, finiteValue != nil {
            category = .baselinePending
            status = "Building baseline"
            valueText = reading.monitorValueText
        } else {
            category = .unavailable
            status = "Unavailable"
            valueText = nil
        }

        // An unavailable current reading can still have an observed prior
        // reference. Show that independently, never as a current measurement.
        // Oxygen's candidate has no validated reference in the source model.
        if reading.vital != .oxygen, enoughBaseline, let range {
            rangeText = Self.rangeLabel(range, reading: reading)
        } else {
            rangeText = nil
        }
        if reading.vital == .oxygen {
            baselineText = nil
        } else {
            let label = reading.vital == .temperature ? "Estimate baseline" : "Baseline"
            baselineText = enoughBaseline
                ? "\(label): \(reading.baselineDays) prior nights"
                : "\(label): \(reading.baselineDays)/7 prior nights"
        }
    }

    private static func rangeLabel(_ range: ClosedRange<Double>, reading: HealthReading) -> String {
        let unit: String
        switch reading.vital {
        case .respiration: unit = "rpm"
        case .rhr: unit = "bpm"
        case .hrv: unit = "ms"
        case .temperature: unit = "°C"
        case .oxygen: return "" // Caller excludes the unvalidated candidate.
        }

        // Match the existing value's display precision. Do not round before
        // classification, or print two identical bounds for a nonpoint range.
        let defaultDigits = reading.vital == .respiration || reading.vital == .temperature ? 1 : 0
        let digits = reading.vital == .temperature ? 1 :
            (reading.monitorValueText?.split(separator: ".").dropFirst().first?.count ?? defaultDigits)
        let format = reading.vital == .temperature ? "%+.1f" : "%." + String(digits) + "f"
        func number(_ value: Double) -> String {
            String(format: format, reading.vital == .temperature && abs(value) < 0.05 ? 0.0 : value)
        }
        var low = number(range.lowerBound)
        var high = number(range.upperBound)
        if range.lowerBound != range.upperBound && low == high {
            func full(_ value: Double) -> String {
                (reading.vital == .temperature && value >= 0 ? "+" : "") + String(value)
            }
            low = full(range.lowerBound)
            high = full(range.upperBound)
        }
        return "Personal range: \(low) to \(high) \(unit)"
    }
}

struct HealthMonitorPresentationSummary {
    let freshness: HealthMonitorSnapshot.Freshness
    let categories: [HealthMonitorPresentationCategory]
    let total: Int

    init(_ snapshot: HealthMonitorSnapshot) {
        freshness = snapshot.freshness
        total = HealthVital.allCases.count
        categories = HealthVital.allCases.map { vital in
            let matches = snapshot.readings.filter { $0.vital == vital }
            guard matches.count == 1, let reading = matches.first else { return .unavailable }
            return HealthMonitorReadingPresentation(reading).category
        }
    }

    private func count(_ category: HealthMonitorPresentationCategory) -> Int {
        categories.filter { $0 == category }.count
    }

    var within: Int { count(.withinRange) }
    var favorableOutside: Int { count(.favorableDeparture) }
    var otherOutside: Int { count(.otherDeparture) }
    var compared: Int { within + favorableOutside + otherOutside }
    var mathematicalOutside: Int { favorableOutside + otherOutside }
    var estimates: Int { count(.estimate) }
    var baselinePending: Int { count(.baselinePending) }
    var unavailable: Int { count(.unavailable) }

    var comparedText: String { "\(compared)/\(total) compared" }

    var headline: String {
        if freshness == .recalculating { return "UPDATING…" }
        if otherOutside > 0 { return "\(otherOutside) OTHER OUTSIDE" }
        if favorableOutside > 0 { return "\(favorableOutside) FAVORABLE" }
        if within > 0 { return "\(within) IN RANGE" }
        if estimates > 0 { return "ESTIMATES AVAILABLE" }
        if baselinePending > 0 { return "BASELINE PENDING" }
        return "UNAVAILABLE"
    }

    var tone: HealthMonitorPresentationTone {
        if freshness == .recalculating { return .neutral }
        if otherOutside > 0 { return .caution }
        return compared > 0 ? .positive : .neutral
    }

    var comparisonText: String? {
        guard compared > 0 else { return nil }
        return "\(within) in range · \(favorableOutside) favorable outside · \(otherOutside) other outside"
    }

    var availabilityText: String? {
        var parts: [String] = []
        if estimates > 0 { parts.append("\(estimates) estimates") }
        if baselinePending > 0 { parts.append("\(baselinePending) baseline pending") }
        if unavailable > 0 { parts.append("\(unavailable) unavailable") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var accessibilityText: String {
        let updating = freshness == .recalculating ? "Updating health metrics. " : ""
        return updating + "\(compared) of \(total) metrics compared. \(within) within personal range, "
            + "\(favorableOutside) favorable outside range, \(otherOutside) other outside range, "
            + "\(estimates) unverified estimates, \(baselinePending) awaiting baseline, \(unavailable) unavailable."
    }
}

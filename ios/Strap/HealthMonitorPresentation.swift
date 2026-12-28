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
    let observation: HealthMonitorObservationPresentation
    let categories: [HealthMonitorPresentationCategory]
    let total: Int

    init(_ snapshot: HealthMonitorSnapshot) {
        freshness = snapshot.freshness
        observation = HealthMonitorObservationPresentation(snapshot)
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
            + "\(estimates) unverified estimates, \(baselinePending) awaiting baseline, \(unavailable) unavailable. "
            + observation.windowText + (observation.publicationText.map { ". " + $0 } ?? "")
    }
}


/// The immutable selected window and the publication timestamp are different
/// things. Neither is presented as a per-sample sensor measurement time.
struct HealthMonitorObservationPresentation {
    let compactText: String
    let windowText: String
    let publicationText: String?
    let analysisText: String

    init(_ snapshot: HealthMonitorSnapshot, locale: Locale = .current,
         localZone: TimeZone = .current) {
        let formatter = DateFormatter()
        formatter.locale = locale
        func dateText(_ date: Date, zone: TimeZone, compact: Bool = false) -> String {
            formatter.timeZone = zone
            formatter.dateStyle = compact ? .short : .medium
            formatter.timeStyle = .short
            return formatter.string(from: date)
        }
        switch snapshot.observation.night {
        case .selected(let start, let end, let identifier, let recordedZone):
            if start > 0, end > start, end <= Int(UInt32.max) + 1,
               let zone = TimeZone(identifier: identifier) {
                let first = Date(timeIntervalSince1970: Double(start))
                let last = Date(timeIntervalSince1970: Double(end))
                compactText = "Night ended " + dateText(last, zone: zone, compact: true)
                windowText = "Selected sleep window: " + dateText(first, zone: zone) + " – " + dateText(last, zone: zone)
                    + " (" + identifier + (recordedZone ? ", recorded zone)" : ", display-zone fallback)")
            } else {
                compactText = "Night window not recorded"
                windowText = "Selected sleep window: not recorded"
            }
        case .awaitingAnalysis:
            compactText = "Night analysis pending"
            windowText = "Awaiting the current night's qualified analysis."
        case .noCurrentNight:
            compactText = "Awaiting current night"
            windowText = "No confirmed sleep analysis for the current night is available."
        case .notRecorded:
            compactText = "Night window not recorded"
            windowText = "Selected sleep window: not recorded"
        }

        if let published = snapshot.observation.publishedAt,
           published.timeIntervalSince1970.isFinite {
            publicationText = "Snapshot assembled: " + dateText(published, zone: localZone) + " (" + localZone.identifier + ")"
        } else {
            publicationText = nil
        }
        if snapshot.freshness == .recalculating {
            analysisText = "Updating health metrics; some readings may remain unavailable."
        } else {
            switch snapshot.observation.night {
            case .selected: analysisText = "Saved selected-night snapshot."
            case .awaitingAnalysis: analysisText = "Waiting for qualified night analysis."
            case .noCurrentNight, .notRecorded: analysisText = "Current-night evidence is not available."
            }
        }
    }
}

/// Detail and share use the same applicable reason and preserve any genuine
/// prior personal range. The legacy model's unavailableReason may describe a
/// different exact-bounds row than the selected daily override.
struct HealthMonitorDetailEvidencePresentation {
    let referenceText: String
    let supplementalReason: String?

    init(_ reading: HealthReading, presentation: HealthMonitorReadingPresentation) {
        let reason: String?
        if let evidence = reading.signalEvidence {
            reason = evidence.reason
        } else {
            // Compatibility for older/synthetic readings without linked metadata.
            reason = reading.unavailableReason
        }
        if let range = presentation.rangeText {
            referenceText = range
        } else if reading.vital != .oxygen, reading.value == nil,
                  reading.signalEvidence != nil {
            referenceText = reason ?? presentation.baselineText ?? "Current measurement unavailable."
        } else {
            referenceText = reading.referenceText
        }
        supplementalReason = reason == referenceText ? nil : reason
    }
}

/// The user-directed share sheet consumes one captured snapshot, including its
/// own observation window, not a later independently mutable sleep selection.
/// The unverified optical candidate stays omitted from the exported text.
enum HealthMonitorSharePresentation {
    static func text(_ snapshot: HealthMonitorSnapshot, generatedAt: Date,
                     locale: Locale = .current, localZone: TimeZone = .current) -> String {
        let observation = HealthMonitorObservationPresentation(snapshot, locale: locale, localZone: localZone)
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = localZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        var lines = ["STRAP health summary",
                     "Generated: " + formatter.string(from: generatedAt) + " (" + localZone.identifier + ")",
                     observation.windowText,
                     "Analysis: " + observation.analysisText]
        if let publication = observation.publicationText { lines.append(publication) }
        lines.append("Source: STRAP Health Monitor's captured snapshot.")
        for vital in HealthVital.allCases {
            let matches = snapshot.readings.filter { $0.vital == vital }
            let reading = matches.count == 1 ? matches[0] :
                HealthReading(vital: vital, value: nil, status: .unavailable, baselineDays: 0, reference: nil)
            let presentation = HealthMonitorReadingPresentation(reading)
            let value: String
            let name: String
            switch vital {
            case .oxygen:
                name = "Blood oxygen"
                value = "—"
            case .temperature:
                name = "Skin temperature"
                let basis = reading.temperatureDeltaDisplayText != nil
                    ? "from personal baseline; band estimate" : "nightly band estimate"
                value = presentation.valueText.map { $0 + " °C (" + basis + ")" } ?? "—"
            case .respiration, .rhr, .hrv:
                name = vital == .respiration ? "Respiratory rate" : (vital == .rhr ? "Resting heart rate" : "Heart rate variability")
                let unit = vital == .respiration ? "rpm" : (vital == .rhr ? "bpm" : "ms")
                value = presentation.valueText.map { $0 + " " + unit } ?? "—"
            }
            lines.append("")
            lines.append("\(name): \(value)")
            lines.append("Status: " + presentation.status)
            let evidence = HealthMonitorDetailEvidencePresentation(reading, presentation: presentation)
            lines.append(evidence.referenceText)
            if let baseline = presentation.baselineText, baseline != evidence.referenceText { lines.append(baseline) }
            // Do not export the oxygen estimate or its raw diagnostic census.
            // The user can inspect those explicitly in the local detail view.
            if vital != .oxygen {
                if let source = reading.signalEvidence?.source { lines.append(source) }
                lines.append(contentsOf: reading.signalEvidence?.facts ?? [])
                if let reason = evidence.supplementalReason { lines.append(reason) }
            }
        }
        lines.append("")
        lines.append("Respiratory rate is an estimate from R–R timing. SpO₂ has no validated percentage here; temperature remains an unverified sensor estimate. Personal ranges describe recorded history, not clinical limits.")
        lines.append("This text summary is not a clinical report or a PDF.")
        return lines.joined(separator: "\n")
    }
}

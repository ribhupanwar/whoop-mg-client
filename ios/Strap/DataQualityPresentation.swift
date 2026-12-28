import Foundation

/// Evidence admission for the quality screen only. This never changes the
/// measurement, the published score or the underlying analysis state.
enum DataQualityNightPublication {
    enum Withheld: Equatable {
        case unpublished, previousDay, supersededSourceOrArchive, supersededSleep, supersededEvidenceEpoch, boundaryPending, unknownSourceAssociation, changedFallbackZone

        var reason: String {
            switch self {
            case .unpublished: return "No Health Monitor snapshot has been assembled."
            case .previousDay: return "The saved snapshot is for a previous display day."
            case .supersededSourceOrArchive: return "The saved snapshot no longer matches the current source and archive revision."
            case .supersededSleep: return "The saved snapshot no longer matches the current sleep evaluation."
            case .supersededEvidenceEpoch: return "The current revision-evidence scope changed since this snapshot was assembled."
            case .boundaryPending: return "Current sleep onset, wake or staging evidence is pending."
            case .unknownSourceAssociation: return "The current band association is unverified. Saved readings may remain visible in Health Monitor, but their current source cannot be certified here."
            case .changedFallbackZone: return "The saved window uses an earlier display-zone fallback; the current window has not been linked."
            }
        }

        var pending: Bool { self != .unpublished && self != .unknownSourceAssociation }
    }

    case withheld(Withheld)
    case scoped(HealthMonitorSnapshot, updating: Bool)

    static func resolve(snapshot: HealthMonitorSnapshot?, sameDay: Bool,
                        sameSourceAndArchive: Bool, sameSleepGeneration: Bool,
                        sameRevisionHydrationGeneration: Bool,
                        boundaryPending: Bool, updating: Bool, sourceAssociationKnown: Bool,
                        currentZoneIdentifier: String) -> Self {
        if boundaryPending { return .withheld(.boundaryPending) }
        guard let snapshot else { return .withheld(.unpublished) }
        guard sameDay else { return .withheld(.previousDay) }
        guard sameSourceAndArchive else { return .withheld(.supersededSourceOrArchive) }
        guard sameSleepGeneration else { return .withheld(.supersededSleep) }
        guard sameRevisionHydrationGeneration else { return .withheld(.supersededEvidenceEpoch) }
        guard sourceAssociationKnown else { return .withheld(.unknownSourceAssociation) }
        // Recorded time zones survive travel. A legacy display-zone fallback
        // must be rebuilt if that fallback changed, even on the same day.
        if case .selected(_, _, let zone, false) = snapshot.observation.night,
           zone != currentZoneIdentifier { return .withheld(.changedFallbackZone) }
        return .scoped(snapshot, updating: updating || snapshot.freshness == .recalculating)
    }
}

/// Qualitative, nonclinical evidence categories, deliberately independent of
/// whether a reading falls inside its personal range.
struct DataQualityMetricRow: Identifiable, Equatable {
    enum Evidence: String, Equatable {
        case qualified = "Qualified saved analysis"
        case qualifiedEstimate = "Qualified estimate"
        case provisionalEstimate = "Provisional estimate"
        case retainedEstimate = "Retained estimate"
        case estimateUnknownConfidence = "Estimate · confidence not recorded"
        case unverifiedEstimate = "Unverified sensor estimate"
        case liveReceipt = "Fresh live receipt"
        case unlinked = "Evidence link unavailable"
        case pending = "Pending"
        case unavailable = "Unavailable"
    }

    let id: String
    let name: String
    let evidence: Evidence
    let freshness: String
    let source: String
    let coverage: [String]
    let comparison: String?
    let explanation: String?
    /// This is only evidence availability, not a normality/accuracy verdict.
    let hasCurrentQualifiedEvidence: Bool

    var accessibilityText: String {
        ([name, evidence.rawValue, freshness, source] + coverage
            + [comparison, explanation].compactMap { $0 }).joined(separator: ". ")
    }
}

struct DataQualityNightPresentation {
    let context: String
    let publication: String?
    let rows: [DataQualityMetricRow]

    init(_ input: DataQualityNightPublication, now: Date, locale: Locale = .current,
         localZone: TimeZone = .current) {
        let selected: HealthMonitorSnapshot
        let updating: Bool
        switch input {
        case .withheld(let reason):
            context = reason.reason
            publication = nil
            rows = HealthVital.allCases.map { vital in
                Self.missing(vital, reason: reason.reason, pending: reason.pending)
            }
            return
        case .scoped(let snapshot, let pending):
            selected = snapshot
            updating = pending
        }

        // The existing publisher records when the snapshot was assembled, not
        // an individual's reading time. Reject a future/invalid timestamp for
        // positive evidence; legacy snapshots remain visibly unverified.
        let publishValid: Bool
        let validWindow: Bool
        switch selected.observation.night {
        case .selected(let start, let end, let identifier, _):
            validWindow = start > 0 && end > start && end <= Int(UInt32.max) + 1
                && TimeZone(identifier: identifier) != nil
                && Self.validDate(Date(timeIntervalSince1970: Double(end)), now: now)
            publishValid = selected.observation.publishedAt.map {
                Self.validDate($0, now: now) && $0.timeIntervalSince1970 >= Double(end)
            } ?? false
        default:
            validWindow = false
            publishValid = selected.observation.publishedAt.map {
                Self.validDate($0, now: now)
            } ?? false
        }
        var visibleObservation = selected
        if !publishValid { visibleObservation.observation.publishedAt = nil }
        let observation = HealthMonitorObservationPresentation(visibleObservation, locale: locale, localZone: localZone)
        context = observation.windowText
        publication = observation.publicationText
        rows = HealthVital.allCases.map { vital in
            let matches = selected.readings.filter { $0.vital == vital }
            guard matches.count == 1, let reading = matches.first else {
                return Self.missing(vital,
                    reason: matches.isEmpty ? "This snapshot has no reading for the metric."
                        : "The snapshot contains conflicting entries for this metric.",
                    pending: updating)
            }
            let presentation = HealthMonitorReadingPresentation(reading)
            let available = presentation.category.isPresent
            let evidence = reading.signalEvidence
            let linked = validWindow && evidence?.exactNightValueLinked == true
                && evidence?.source != nil
            let source = validWindow ? (evidence?.source ?? "Source not recorded for this reading.")
                : "Source not verified for the current window."
            let facts = validWindow ? (evidence?.facts ?? []) : []
            let reason = validWindow ? (evidence?.reason ?? (evidence == nil ? reading.unavailableReason : nil))
                : (updating ? "Waiting for current qualified night analysis." : "No verified selected-night window is available.")
            let freshness: String
            if updating {
                freshness = validWindow ? observation.compactText + " · analysis pending"
                    : "Waiting for current analysis"
            } else if !validWindow {
                freshness = "No verified selected-night window"
            } else if !publishValid {
                freshness = observation.compactText + " · publication time unverified"
            } else {
                freshness = observation.compactText + " · saved night"
            }

            let category: DataQualityMetricRow.Evidence
            let explanation: String?
            if !available {
                category = updating ? .pending : .unavailable
                explanation = reason ?? "No qualifying value is available in the selected snapshot."
            } else if !linked {
                category = .unlinked
                explanation = reason ?? "This value is not linked to evidence for the selected night."
            } else {
                switch vital {
                case .oxygen, .temperature:
                    category = .unverifiedEstimate
                    explanation = reason ?? "Band-derived estimate; independent physiological accuracy has not been validated."
                case .respiration:
                    category = reason == nil ? .qualifiedEstimate : .unlinked
                    explanation = reason ?? "Qualified by the existing R–R timing checks; not a directly measured respiratory signal."
                case .rhr, .hrv:
                    // Any positive evidence contradicting its qualification is
                    // withheld from the green evidence state.
                    if reason == nil {
                        category = .qualified
                        explanation = "Passed the existing selected-night app qualification checks, not a clinical accuracy guarantee or verified per-record band attribution."
                    } else {
                        category = .unlinked
                        explanation = reason
                    }
                }
            }

            return DataQualityMetricRow(id: vital.rawValue, name: Self.name(vital),
                evidence: category, freshness: freshness, source: source,
                coverage: facts.isEmpty ? ["Signal coverage not recorded for this reading."] : facts,
                comparison: available && linked ? presentation.status : nil,
                explanation: explanation,
                hasCurrentQualifiedEvidence: category == .qualified && validWindow && publishValid
                    && !updating)
        }
    }

    private static func missing(_ vital: HealthVital, reason: String, pending: Bool) -> DataQualityMetricRow {
        .init(id: vital.rawValue, name: name(vital), evidence: pending ? .pending : .unavailable,
              freshness: "No current reading linked", source: "Source not verified.",
              coverage: ["Signal coverage not available."], comparison: nil, explanation: reason,
              hasCurrentQualifiedEvidence: false)
    }

    private static func name(_ vital: HealthVital) -> String {
        switch vital {
        case .respiration: return "Respiratory rate"
        case .oxygen: return "Blood oxygen"
        case .rhr: return "Resting heart rate"
        case .hrv: return "Heart rate variability"
        case .temperature: return "Skin temperature"
        }
    }

    fileprivate static func validDate(_ date: Date, now: Date) -> Bool {
        let unix = date.timeIntervalSince1970
        let current = now.timeIntervalSince1970
        return unix.isFinite && current.isFinite && unix > 0
            && unix <= Double(UInt32.max) + 1 && unix <= current
    }
}

/// Existing current-link receipt metadata. This is not a new transport
/// identity, and none of these fields are persisted or sent externally.
struct DataQualityLiveHeartRateEvidence {
    let bpm: Int?
    let receivedAt: Date?
    let connected: Bool
    let authenticatedAssociation: Bool
    let linkStartedAt: Date?
    let notificationCount: Int
}

/// Use the existing live admission and Stress Monitor selection, without
/// turning either a plausible receipt or an estimated index into a clinical
/// measurement or invoking any of the BLE recovery/sync machinery.
enum DataQualityLivePresentation {
    static func heartRate(_ evidence: DataQualityLiveHeartRateEvidence, now: Date) -> DataQualityMetricRow {
        let validReceiptTime = evidence.receivedAt.map {
            DataQualityNightPresentation.validDate($0, now: now)
        } ?? false
        let linkTimeValid = evidence.linkStartedAt.map {
            DataQualityNightPresentation.validDate($0, now: now)
        } ?? false
        let withinLink: Bool
        if let received = evidence.receivedAt, let started = evidence.linkStartedAt {
            withinLink = validReceiptTime && linkTimeValid && received >= started
        } else {
            withinLink = false
        }
        let currentReceipt = evidence.connected && evidence.authenticatedAssociation
            && evidence.notificationCount > 0 && withinLink
        let fresh = currentReceipt && LiveHeartRateState.fresh(evidence.bpm,
            receivedAt: evidence.receivedAt, connected: evidence.connected, now: now) != nil
        let reason: String
        if !evidence.connected {
            reason = "Band disconnected; live heart-rate evidence is unavailable."
        } else if !evidence.authenticatedAssociation {
            reason = "The current band association, authentication or clock is not verified."
        } else if !linkTimeValid {
            reason = "The current connection start time cannot be verified."
        } else if evidence.notificationCount <= 0 {
            reason = "No valid heart-rate notification has been observed on the current connection."
        } else if !validReceiptTime {
            reason = "Live HR receipt time cannot be verified against the current clock."
        } else if !withinLink {
            reason = "The retained heart-rate receipt predates the current connection."
        } else if evidence.bpm == nil {
            reason = "No eligible live heart-rate value is available."
        } else if fresh {
            reason = "Recent notification from the verified current app connection passed the existing HR display gate; optical measurement accuracy is not independently established."
        } else if let received = evidence.receivedAt,
                  now.timeIntervalSince(received) > LiveHeartRateState.freshnessSeconds {
            reason = "The live HR receipt has aged out of the existing \(Int(LiveHeartRateState.freshnessSeconds))-second freshness window."
        } else {
            reason = "The live heart-rate value did not pass the existing display gate."
        }

        // A previous/unverified connection's packet must not lend a
        // 'received' timestamp to today's live state after a fast reconnect.
        let receipt = currentReceipt ? evidence.receivedAt.map {
            "Received " + $0.formatted(date: .abbreviated, time: .standard)
        } : nil
        return .init(id: "liveHR", name: "Live heart rate",
            evidence: fresh ? .liveReceipt : .unavailable,
            freshness: receipt ?? "No current receipt time verified",
            source: fresh ? "Source: current verified band-link HR notification" : "Current live source not verified.",
            coverage: ["Receipt freshness is not measurement coverage."],
            comparison: nil, explanation: reason, hasCurrentQualifiedEvidence: false)
    }

    static func stress(_ display: StressMonitorPresentation, now: Date) -> DataQualityMetricRow {
        let pointTime = display.lastUnix.map { Date(timeIntervalSince1970: Double($0)) }
        let timeValid = pointTime.map { DataQualityNightPresentation.validDate($0, now: now) } ?? false
        let available = display.index.map { $0.isFinite } == true && timeValid
        let category: DataQualityMetricRow.Evidence
        let freshness: String
        let source: String
        let explanation: String
        if available, let pointTime {
            switch display.publicationStatus {
            case .provisionalLive: category = .provisionalEstimate
            case .staleRetained: category = .retainedEstimate
            default: category = display.confidence == nil ? .estimateUnknownConfidence : .qualifiedEstimate
            }
            let time = pointTime.formatted(date: .abbreviated, time: .shortened)
            let ageState: String
            switch display.publicationStatus {
            case .provisionalLive: ageState = "Provisional live estimate"
            case .canonicalRecent: ageState = "Recent saved estimate"
            default: ageState = "Retained estimate, not live"
            }
            freshness = ageState + " at " + time + (display.metricsPending ? " · analysis pending" : "")
            if display.isProvisionalLive {
                source = "Source: current live R–R estimate; low confidence, motion unverified."
            } else if display.usesV2 {
                source = "Source: saved Stress V2" +
                    (display.method.map { " · " + $0.rawValue } ?? "") +
                    (display.confidence.map { " · " + $0.rawValue + " confidence" } ?? " · confidence not recorded")
            } else { source = "Source: legacy R–R fallback estimate." }
            explanation = display.status
        } else {
            category = display.metricsPending || display.publicationStatus == .calibrating ? .pending : .unavailable
            freshness = display.metricsPending ? "Waiting for metrics publication" :
                (display.publicationStatus == .calibrating ? "Building stress reference" : "No current stress estimate")
            source = "No qualifying estimate source verified."
            explanation = display.index != nil && !timeValid
                ? "The estimate's observation time cannot be verified." : display.status
        }
        // These live counters are contextual, not the evidence coverage of a
        // historical/retained estimate. 0 can mean the source is not verified.
        var coverage: [String] = []
        if display.verifiedLiveCoverageSeconds > 0 {
            coverage.append("Current verified live R–R coverage: \(display.verifiedLiveCoverageSeconds) s")
        }
        if display.generalLiveCoverageSeconds > 0 {
            coverage.append("Current general live R–R coverage: \(display.generalLiveCoverageSeconds) s")
        }
        if coverage.isEmpty { coverage.append("Current live R–R coverage not established.") }
        coverage.append("Live coverage does not establish coverage of the saved estimate.")
        return .init(id: "stress", name: "Stress monitor", evidence: category,
            freshness: freshness, source: source, coverage: coverage, comparison: nil,
            explanation: explanation, hasCurrentQualifiedEvidence: false)
    }
}

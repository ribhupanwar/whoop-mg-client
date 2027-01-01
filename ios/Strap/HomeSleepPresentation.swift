import Foundation

/// Chooses a Home banner from existing detector/lifecycle evidence. This never
/// starts, ends, stages or persists a sleep session.
enum HomeSleepPresentation: Equatable {
    case none, detected, wakePending, onsetPending

    static func resolve(isCurrentDay: Bool, isPreview: Bool,
                        phase: SleepLifecyclePhase, wakePending: Bool,
                        onsetPending: Bool) -> Self {
        guard isCurrentDay, !isPreview else { return .none }
        // Ongoing confirmed sleep also has an unconfirmed wake boundary. Its
        // specific card must precede the general pending-boundary notice.
        if phase == .detected, wakePending { return .detected }
        if wakePending { return .wakePending }
        if onsetPending { return .onsetPending }
        return .none
    }

    /// Onset may still need evidence after a user has confirmed wake. In
    /// that state the pending notice remains, but End Sleep is not an action.
    static func shouldOfferEndSleep(session: SleepSession?, wakePending: Bool,
                                    manualWakeSessionID: String? = nil, manualWakeAtUnix: Int? = nil) -> Bool {
        guard let session, !session.isEdited, wakePending else { return false }
        // The persisted receipt may already be ahead of an older presented
        // summary. Respect it without claiming an onset or score publication.
        return !session.matchesManualWake(sessionID: manualWakeSessionID, confirmedAtUnix: manualWakeAtUnix)
    }

    /// Acknowledging an action does not certify later sensor-derived sleep.
    /// This receipt is used by presentation only, never by sleep publication,
    /// the detector, scoring, history sync, or the physiological wake receipt.
    struct ManualWakeActionReceipt: Codable, Equatable {
        static let defaultsKey = "strap.sleep.manualWakeAction.v1"

        let sourceStartUnix: Int
        let acknowledgedEndUnix: Int
        let confirmedAtUnix: Int
        let sessionVersion: Int
        let recordedTimezone: String
        let wakeDayKey: String
        let sourceToken: String
        let resumptionWakeUnix: Int?

        private var sessionID: String { "\(sourceStartUnix)-\(acknowledgedEndUnix)" }

        // Historical row timestamps are UInt32 Unix seconds; the exclusive
        // interval end may be one second beyond the last representable row.
        private static func validUnix(_ unix: Int) -> Bool {
            guard let value = UInt64(exactly: unix) else { return false }
            return value > 0 && value <= UInt64(UInt32.max) + 1
        }

        private static func validCurrentBounds(_ session: SleepSession) -> Bool {
            !session.isEdited && validUnix(session.sourceStartUnix) &&
            session.startUnix == session.sourceStartUnix &&
            validUnix(session.endUnix) && session.endUnix > session.startUnix &&
            session.endUnix - session.startUnix <= 24 * 3600
        }

        private static func calendar(for session: SleepSession) -> Calendar? {
            guard validCurrentBounds(session),
                  let identifier = session.timezoneIdentifier,
                  let zone = TimeZone(identifier: identifier) else { return nil }
            if let resumed = session.resumptionWakeUnix,
               !(session.startUnix < resumed && resumed < session.endUnix) { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar
        }

        private static func day(at unix: Int, calendar: Calendar) -> String {
            JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(unix)), calendar: calendar)
        }

        static func make(session: SleepSession, confirmedAtUnix: Int,
                         sourceToken: String?) -> Self? {
            guard let sourceToken, !sourceToken.isEmpty,
                  let calendar = calendar(for: session),
                  let timezone = session.timezoneIdentifier,
                  validUnix(confirmedAtUnix), session.endUnix <= confirmedAtUnix else { return nil }
            let wakeDay = day(at: session.endUnix - 1, calendar: calendar)
            guard day(at: confirmedAtUnix, calendar: calendar) == wakeDay else { return nil }
            return .init(sourceStartUnix: session.sourceStartUnix, acknowledgedEndUnix: session.endUnix,
                         confirmedAtUnix: confirmedAtUnix, sessionVersion: session.version,
                         recordedTimezone: timezone, wakeDayKey: wakeDay, sourceToken: sourceToken,
                         resumptionWakeUnix: session.resumptionWakeUnix)
        }

        static func load(from defaults: UserDefaults) -> Self? {
            decode(defaults.data(forKey: defaultsKey))
        }

        private static func decode(_ data: Data?) -> Self? {
            guard let data, data.count <= 4096 else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }

        /// Publication-only classification; the UI retains the original
        /// bounded load and does not do a second preferences lookup.
        static func loadForDiagnostic(from defaults: UserDefaults) -> (receipt: Self?, reason: ManualWakeActionReason?) {
            guard let data = defaults.data(forKey: defaultsKey) else {
                return (nil, defaults.object(forKey: defaultsKey) == nil ? .receiptAbsent : .receiptMalformed)
            }
            guard data.count <= 4096 else { return (nil, .receiptOversized) }
            guard let receipt = decode(data) else { return (nil, .receiptMalformed) }
            return (receipt, nil)
        }

        /// One bounded value, recorded only by the existing accepted manual
        /// action. The old wake receipt still owns publication eligibility.
        static func record(session: SleepSession, confirmedAtUnix: Int,
                           sourceToken: String?, defaults: UserDefaults) {
            guard let receipt = make(session: session, confirmedAtUnix: confirmedAtUnix,
                                     sourceToken: sourceToken),
                  let data = try? JSONEncoder().encode(receipt) else {
                defaults.removeObject(forKey: defaultsKey)
                return
            }
            defaults.set(data, forKey: defaultsKey)
        }

        /// Fail closed on legacy/mismatched/torn receipts, unknown identity,
        /// another wake day or onset, and changed corroborated resumption.
        /// A same-onset frontier extension alone need not demand a repeated
        /// action. Wake confirmation and score eligibility still remain pending.
        func coversExpandedPrompt(_ session: SleepSession, sourceToken: String?,
                                  savedWakeSessionID: String?, savedWakeAtUnix: Int?) -> Bool {
            expandedPromptRejection(session, sourceToken: sourceToken,
                                    savedWakeSessionID: savedWakeSessionID,
                                    savedWakeAtUnix: savedWakeAtUnix) == nil
        }

        /// Same short-circuit admission as coversExpandedPrompt. The optional
        /// reason contains no sensor values or device identifiers.
        func expandedPromptRejection(_ session: SleepSession, sourceToken: String?,
                                     savedWakeSessionID: String?, savedWakeAtUnix: Int?) -> ManualWakeActionReason? {
            guard let calendar = Self.calendar(for: session) else {
                if !Self.validCurrentBounds(session) { return .currentBoundsInvalid }
                if session.timezoneIdentifier.flatMap({ TimeZone(identifier: $0) }) == nil {
                    return .currentTimezoneUnavailable
                }
                return .currentResumptionInvalid
            }
            guard let sourceToken, !sourceToken.isEmpty else { return .sourceUnavailable }
            guard sourceToken == self.sourceToken else { return .sourceMismatch }
            guard savedWakeSessionID == sessionID, savedWakeAtUnix == confirmedAtUnix else {
                return .legacyReceiptMismatch
            }
            guard Self.validUnix(sourceStartUnix), Self.validUnix(acknowledgedEndUnix),
                  Self.validUnix(confirmedAtUnix), sourceStartUnix < acknowledgedEndUnix,
                  acknowledgedEndUnix <= confirmedAtUnix else { return .originalBoundsInvalid }
            guard session.sourceStartUnix == sourceStartUnix else { return .onsetMismatch }
            guard session.version == sessionVersion else { return .versionMismatch }
            guard session.timezoneIdentifier == recordedTimezone else { return .timezoneMismatch }
            guard session.resumptionWakeUnix == resumptionWakeUnix else { return .resumptionMismatch }
            guard session.endUnix > confirmedAtUnix else { return .notExpandedAfterTap }
            // A decoded receipt must also be valid for the original window,
            // not just the longer current one. Impossible markers at or after
            // its acknowledged end cannot suppress a genuine return-to-sleep.
            if let resumed = resumptionWakeUnix,
               !(sourceStartUnix < resumed && resumed < acknowledgedEndUnix) { return .originalResumptionInvalid }
            guard Self.day(at: acknowledgedEndUnix - 1, calendar: calendar) == wakeDayKey,
                  Self.day(at: confirmedAtUnix, calendar: calendar) == wakeDayKey,
                  Self.day(at: session.endUnix - 1, calendar: calendar) == wakeDayKey else { return .wakeDayMismatch }
            return nil
        }
    }

    enum ManualWakeActionState: String, Equatable {
        case unavailable, offerConfirmation, acknowledgedAwaitingEvidence
    }

    enum ManualWakeActionReason: String, Equatable {
        case noSession, edited, wakeNotPending, legacyWakeMatches, receiptUnavailable
        case receiptAbsent, receiptMalformed, receiptOversized
        case currentBoundsInvalid, currentTimezoneUnavailable, currentResumptionInvalid
        case sourceUnavailable, sourceMismatch, legacyReceiptMismatch, originalBoundsInvalid
        case onsetMismatch, versionMismatch, timezoneMismatch, resumptionMismatch
        case notExpandedAfterTap, originalResumptionInvalid, wakeDayMismatch, acknowledged
    }

    struct ManualWakeActionDecision: Equatable {
        let state: ManualWakeActionState
        let reason: ManualWakeActionReason
        var primaryActionEligible: Bool { state == .offerConfirmation }
        var explicitActionEligible: Bool { state != .unavailable }
    }

    static func manualWakeActionDecision(session: SleepSession?, wakePending: Bool,
                                        manualWakeSessionID: String?, manualWakeAtUnix: Int?,
                                        actionReceipt: ManualWakeActionReceipt?,
                                        sourceToken: String?,
                                        receiptUnavailableReason: ManualWakeActionReason = .receiptUnavailable) -> ManualWakeActionDecision {
        guard shouldOfferEndSleep(session: session, wakePending: wakePending,
                                  manualWakeSessionID: manualWakeSessionID,
                                  manualWakeAtUnix: manualWakeAtUnix), let session else {
            let reason: ManualWakeActionReason
            if session == nil { reason = .noSession }
            else if session?.isEdited == true { reason = .edited }
            else if !wakePending { reason = .wakeNotPending }
            else { reason = .legacyWakeMatches }
            return .init(state: .unavailable, reason: reason)
        }
        guard let actionReceipt else {
            return .init(state: .offerConfirmation, reason: receiptUnavailableReason)
        }
        if let rejection = actionReceipt.expandedPromptRejection(session, sourceToken: sourceToken,
                                                                 savedWakeSessionID: manualWakeSessionID,
                                                                 savedWakeAtUnix: manualWakeAtUnix) {
            return .init(state: .offerConfirmation, reason: rejection)
        }
        return .init(state: .acknowledgedAwaitingEvidence, reason: .acknowledged)
    }

    static func manualWakeActionState(session: SleepSession?, wakePending: Bool,
                                      manualWakeSessionID: String?, manualWakeAtUnix: Int?,
                                      actionReceipt: ManualWakeActionReceipt?,
                                      sourceToken: String?) -> ManualWakeActionState {
        manualWakeActionDecision(session: session, wakePending: wakePending,
                                 manualWakeSessionID: manualWakeSessionID,
                                 manualWakeAtUnix: manualWakeAtUnix,
                                 actionReceipt: actionReceipt, sourceToken: sourceToken).state
    }

    /// Diagnostic admission is independent of view rendering. Identical
    /// decisions across canonical/morning publications produce one breadcrumb.
    struct WakeActionPublicationSignature: Equatable {
        let decision: ManualWakeActionDecision
        let wakePending: Bool
        let onsetPending: Bool
    }

    enum WakeActionPublicationLane: String {
        case restored, canonical, morningProvisional, morningFinal, manualWake, correction, savedWindow
    }

    struct WakeActionPublicationLogGate {
        enum Admission: Equatable { case suppress, transition, capReached }
        static let limit = 32
        private var lastSignature: WakeActionPublicationSignature?
        private var emitted = 0
        private var capReported = false

        mutating func observe(_ signature: WakeActionPublicationSignature) -> Admission {
            guard signature != lastSignature else { return .suppress }
            lastSignature = signature
            if emitted < Self.limit {
                emitted += 1
                return .transition
            }
            guard !capReported else { return .suppress }
            capReported = true
            return .capReached
        }
    }

    /// Quick-mode bedtime is an intent marker, not a detected sleep boundary.
    /// Only an overlapping current, eligible session can be acknowledged by
    /// that explicit wake action; never choose an unrelated cached night.
    static func quickWakeTarget(_ resolution: LiveSleepResolution, session: SleepSession?,
                                eligible: Bool, isPreview: Bool, calendar: Calendar = .current) -> String? {
        guard !isPreview, eligible, resolution.verdict == .ok, let session, !session.isEdited,
              resolution.startUnix > 0, resolution.wakeUnix > resolution.startUnix,
              session.startUnix > 0, session.startUnix < resolution.wakeUnix,
              session.endUnix > resolution.startUnix, session.endUnix > session.startUnix,
              session.endUnix - 1 <= resolution.wakeUnix else { return nil }

        // The marker identifies an intent interval, not a sensor observation.
        // Require a meaningful overlap of both intervals before implicitly
        // choosing a measured session. Touching an old cached night is not
        // evidence of identity; ambiguous cases retain the explicit End action.
        let overlap = min(session.endUnix, resolution.wakeUnix) - max(session.startUnix, resolution.startUnix)
        let intended = resolution.wakeUnix - resolution.startUnix
        let observed = session.endUnix - session.startUnix
        guard overlap >= SleepDetect.minSleepS,
              overlap >= intended / 2 + intended % 2,
              overlap >= observed / 2 + observed % 2 else { return nil }

        // Use the explicit wake's current local-day context. A session's
        // exclusive end at the exact midnight tap still has its last sample
        // on the previous day, so preserve that precise boundary case only.
        let wakeDay = Date(timeIntervalSince1970: Double(resolution.wakeUnix))
        guard JournalStore.dayKey(for: wakeDay, calendar: calendar) == resolution.dayKey,
              belongsToDay(endUnix: session.endUnix, selectedDay: wakeDay, calendar: calendar)
                || session.endUnix == resolution.wakeUnix else { return nil }
        return session.lifecycleID
    }

    static func quickWakeFeedback(verdict: LiveSleepVerdict, accepted: Bool, isPreview: Bool) -> String {
        if verdict == .tooShort { return "Under 10 minutes — treated as a mistap without saving." }
        let outcome: String
        if isPreview {
            outcome = "Bedtime marker cleared; no measured sleep confirmation in preview."
        } else if accepted {
            outcome = "Wake acknowledged. Sleep metrics will update when qualified history is available."
        } else {
            outcome = "Bedtime marker cleared; no new sleep confirmation recorded. Sync history if needed."
        }
        return verdict == .tooLong ? "Over 16 hours — review exact bedtime/wake times. " + outcome : outcome
    }

    static func belongsToDay(endUnix: Int, selectedDay: Date,
                             calendar: Calendar = .current) -> Bool {
        guard endUnix > 0 else { return false }
        // SleepSession end is exclusive; a midnight end belongs to the day
        // containing its last observed second, matching existing nap behavior.
        return calendar.isDate(Date(timeIntervalSince1970: Double(endUnix - 1)),
                               inSameDayAs: selectedDay)
    }
}

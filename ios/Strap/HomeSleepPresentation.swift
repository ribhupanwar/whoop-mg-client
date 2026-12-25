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

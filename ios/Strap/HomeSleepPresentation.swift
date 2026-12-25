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
    static func shouldOfferEndSleep(session: SleepSession?, wakePending: Bool) -> Bool {
        guard let session, !session.isEdited else { return false }
        return wakePending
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

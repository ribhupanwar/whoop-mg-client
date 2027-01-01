import Foundation

/// Sleep Intelligence V5 state-machine mapping and morning latency policy.
/// Coordinates lifecycle phases, bounded morning refreshes, provisional UI
/// visibility, and manual End Sleep validation without modifying protected
/// biomedical algorithms (`SleepDetect`, `SleepStager`, `Hrv`, `Recovery`,
/// `Respiration`, `WhoopDerivedStrain`, or `SleepPerformanceSPC2`).
enum SleepReliabilityV5 {

    /// P1 unified sleep state machine across capture, confirmation, and scoring.
    enum ObservationStage: String, Codable, Equatable {
        case observing = "OBSERVING"
        case candidate = "CANDIDATE"
        case confirmed = "CONFIRMED"
        case processing = "PROCESSING"
        case finalized = "FINALIZED"
    }

    enum ManualEndVerdict: Equatable {
        case accepted(sessionID: String)
        case alreadyEdited
        case noActiveSession
        case sessionChanged(currentID: String)

        var userFeedback: String? {
            switch self {
            case .accepted:
                return nil
            case .alreadyEdited:
                return "Sleep end already saved as a manual edit. Use Sleep Analysis to adjust or reset times."
            case .noActiveSession:
                return "No active sleep session yet. Sync band history and retry End Sleep."
            case .sessionChanged:
                return "Sleep window updated while confirming. Review the updated sleep card and tap End Sleep again."
            }
        }
    }

    /// Maps STRAP's lifecycle snapshot + boundary confirmation flags onto the
    /// canonical V5 five-stage sleep state machine.
    static func observationStage(
        phase: SleepLifecyclePhase,
        session: SleepSession?,
        wakePending: Bool,
        onsetPending: Bool,
        isAnalyzing: Bool
    ) -> ObservationStage {
        guard session != nil else { return .observing }
        switch phase {
        case .idle:
            if wakePending || onsetPending { return .candidate }
            return isAnalyzing ? .processing : .confirmed
        case .detected, .provisionalWake:
            return (wakePending || onsetPending) ? .candidate : .confirmed
        case .processing:
            return wakePending ? .candidate : .processing
        case .journalPending, .completed:
            return wakePending ? .candidate : .finalized
        }
    }

    /// Urgent morning triggers (`durable_chunk`, `checkpoint_persisted`) may
    /// bypass the normal 15-second cooldown after 5 seconds whenever today's
    /// sleep duration, score, or morning recovery is still missing or pending.
    static func shouldRunBoundedMorningPass(
        reason: String,
        force: Bool,
        now: Date,
        lastPassAt: Date,
        cachedToday: Bool,
        publicationPending: Bool,
        hasSleepAnalysis: Bool,
        hasRecoveryNight: Bool
    ) -> Bool {
        if force { return true }
        if cachedToday && !publicationPending && hasSleepAnalysis && hasRecoveryNight {
            return false
        }
        let elapsed = now.timeIntervalSince(lastPassAt)
        let needsUrgentMorningPublish = !cachedToday || publicationPending || !hasSleepAnalysis || !hasRecoveryNight
        let minCooldown: TimeInterval = (needsUrgentMorningPublish && (reason == "durable_chunk" || reason == "checkpoint_persisted")) ? 5 : 15
        return elapsed >= minCooldown
    }

    /// Prevents `scheduleMorningMetrics` from locking onto an earlier truncated
    /// session once newer durable rows arrive inside the morning resumption
    /// horizon, while avoiding repeated full re-detection hours later or on
    /// unchanged SQLite tails.
    static func shouldReDetectMorningSession(
        cached: SleepSession?,
        rows: [V18Sample],
        nowUnix: Int,
        lastEvaluatedTailUnix: Int? = nil,
        upgradeReconciling: Bool = false,
        hasSavedCorrection: Bool? = nil,
        publicationPending: Bool = false
    ) -> Bool {
        guard let cached else { return true }
        let protectedEdit = hasSavedCorrection ?? cached.isEdited
        guard !protectedEdit else { return false }
        guard !rows.isEmpty, let lastRowUnix = rows.last?.unix else { return false }
        if upgradeReconciling {
            return true
        }
        // If nothing newer has landed in SQLite since the last evaluation and
        // staging is already complete (or already attempted on this tail), skip.
        if let lastEvaluatedTailUnix, lastRowUnix <= lastEvaluatedTailUnix {
            return false
        }
        if !cached.isComplete || publicationPending {
            return true
        }
        // Only re-detect a complete session while new durable samples land near
        // its wake boundary (up to the 70-minute nocturnal resumption horizon)
        // or when the cached window was shorter than minimum sleep.
        let resumptionHorizonUnix = cached.endUnix + 75 * 60
        if lastRowUnix >= cached.endUnix && lastRowUnix <= resumptionHorizonUnix {
            return true
        }
        return nowUnix >= cached.endUnix && (cached.endUnix - cached.startUnix) < SleepDetect.minSleepS
    }

    /// Morning HRV, RHR, skin temperature, SpO2, and respiration are sensor
    /// readings over valid worn minutes; minor staging/epoch dropouts should not
    /// withhold them from `immediateRecoveryDay`, whereas sparse fragments
    /// (< 80% HR coverage or < 30 min worn) must NEVER masquerade as full-night recovery.
    static func canPublishBoundedDayMetrics(
        session: SleepSession,
        sameDaySessionCount: Int,
        validNightWornSeconds: Int
    ) -> Bool {
        guard sameDaySessionCount == 1 else { return false }
        if session.isComplete || session.nearCompleteAsleepHours != nil { return true }
        return session.staging.stageable
            && session.staging.hrCoverage >= 0.80
            && validNightWornSeconds >= 1800
    }

    /// Preserves high-priority user-initiated morning pass reasons across coalescing.
    static func prioritizedMorningReason(existing: String?, incoming: String) -> String {
        func priority(_ reason: String) -> Int {
            switch reason {
            case "manual_end": return 4
            case "manual_correction": return 3
            case "drain_complete", "foreground": return 2
            default: return 1
            }
        }
        guard let existing else { return incoming }
        return priority(incoming) >= priority(existing) ? incoming : existing
    }

    /// Validates an End Sleep tap against the latest canonical session without
    /// silently swallowing genuine state changes.
    static func validateManualEnd(
        expectedSessionID: String?,
        latestSession: SleepSession?
    ) -> ManualEndVerdict {
        guard let session = latestSession else { return .noActiveSession }
        guard !session.isEdited else { return .alreadyEdited }
        if let expectedSessionID, !session.matchesSameLogicalNight(expectedSessionID: expectedSessionID) {
            return .sessionChanged(currentID: session.lifecycleID)
        }
        return .accepted(sessionID: session.lifecycleID)
    }

    /// A bounded result was computed from the captured sleep history. An equal
    /// latest ID alone cannot protect unrelated or corrected historical sessions.
    static func morningSnapshotMatches(captured: CaptureSummary?, current: CaptureSummary?) -> Bool {
        captured?.sleepSessions == current?.sleepSessions &&
        captured?.confirmedWakeSessionID == current?.confirmedWakeSessionID &&
        captured?.confirmedOnsetSessionID == current?.confirmedOnsetSessionID &&
        captured?.retainedPendingSleepIDs == current?.retainedPendingSleepIDs &&
        captured?.provisionalHeldWakeEvaluations == current?.provisionalHeldWakeEvaluations
    }

    /// Match the detector's verified-window RTC safety bound. This is not a
    /// relaxation of sleep evidence or staging coverage requirements.
    static func canPublishMorningWindow(_ session: SleepSession) -> Bool {
        session.endUnix > session.startUnix && session.endUnix - session.startUnix <= 24 * 3600
    }

    /// A full-history calculation must not overwrite a morning pass based on newer rows.
    /// The morning path may update sleepSessions without updating summary.lastUnix,
    /// so both published and evaluated sample tails are needed.
    static func isStaleRecalculation(resultTail: Int, shownTail: Int?, morningTail: Int?) -> Bool {
        let newestPublishedTail = max(shownTail ?? Int.min, morningTail ?? Int.min)
        return newestPublishedTail > resultTail
    }

    /// Resolves calendar grouping using the session's recorded timezone first so
    /// travel or midnight crossings stay consistent with `SleepSession.classification`.
    static func wakeDayCalendar(for session: SleepSession, fallback: Calendar = .current) -> Calendar {
        var calendar = fallback
        if let identifier = session.timezoneIdentifier, let zone = TimeZone(identifier: identifier) {
            calendar.timeZone = zone
        }
        return calendar
    }
}

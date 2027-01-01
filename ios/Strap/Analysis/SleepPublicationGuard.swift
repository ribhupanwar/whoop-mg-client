import Foundation

/// Pure publication-ordering decisions for sleep results. These functions hold
/// no state and read no detector inputs. SleepDetect thresholds, SleepStager
/// staging, the 21:37 daytime classification and the 12h/24h window policy are
/// not touched by this file.
enum SleepPublicationGuard: Sendable {
    /// Automatic morning reruns allowed per trigger episode.
    static let maxAutomaticMorningRetries = 3
    /// User-initiated reruns (End Sleep, manual correction) get a higher bound.
    /// The End Sleep confirmation itself is persisted separately and is not lost when
    /// publication retries are capped.
    static let maxManualMorningRetries = 6
    /// Full-history reruns allowed per episode after a stale or same-tail rejection.
    static let maxFullRecalcRetries = 3
    /// Scheduled recovery passes armed after a morning retry budget is exhausted.
    /// Reset only by an external trigger or an accepted publication.
    static let maxRecoveryEpisodes = 3
    /// Reason label for recovery-initiated passes. Not a manual reason.
    static let recoveryReason = "capped_recovery"

    static func isManualReason(_ reason: String) -> Bool {
        reason == "manual_end" || reason == "manual_correction"
    }

    /// True for a fresh external trigger (automatic or manual), false for internal
    /// retries (`retryAttempt > 0`) and recovery-timer passes (`capped_recovery`).
    static func isExternalTrigger(reason: String, retryAttempt: Int) -> Bool {
        retryAttempt == 0 && reason != recoveryReason
    }

    static func recoveryAllowed(episodes: Int) -> Bool {
        episodes < maxRecoveryEpisodes
    }

    /// Backoff before recovery episode N (0-based): 30 s, 60 s, then 120 s.
    static func recoveryDelaySeconds(episode: Int) -> Double {
        let schedule: [Double] = [30, 60, 120]
        return schedule[min(max(episode, 0), schedule.count - 1)]
    }

    /// True only when retained history has advanced beyond the calculation's
    /// captured tail AND reached at least the newest shown/morning tail so a
    /// full recalculation can actually pass the staleness check.
    static func retainedTailCanResolveStaleResult(resultTail: Int, retainedTail: Int,
                                                  shownTail: Int?, morningTail: Int?) -> Bool {
        guard retainedTail > resultTail else { return false }
        let requiredTail = max(shownTail ?? Int.min, morningTail ?? Int.min)
        return retainedTail >= requiredTail
    }

    static func calendarChanged(captured: Calendar, current: Calendar) -> Bool {
        captured.identifier != current.identifier || captured.timeZone != current.timeZone
    }

    enum FullResultDecision: Equatable, Sendable {
        case publish
        case retryFromFreshSnapshot
        case deferToNextTrigger
    }

    /// Decides what a completed full-history calculation may do at publish time.
    /// - sleepGenerationChanged: a morning or correction publication changed sleep
    ///   state after this calculation captured its snapshot. Catches same-tail changes.
    /// - tailStale: a newer sample tail is already shown or evaluated.
    /// - retainedAdvanced: retained history has rows sufficient to resolve a stale tail.
    static func fullResultDecision(sleepGenerationChanged: Bool, tailStale: Bool,
                                   retainedAdvanced: Bool, retryAttempts: Int) -> FullResultDecision {
        guard sleepGenerationChanged || tailStale else { return .publish }
        guard retryAttempts < maxFullRecalcRetries else { return .deferToNextTrigger }
        // When the tail is already stale, retrying cannot resolve staleness until
        // retained history has advanced enough to cover the newer tail.
        let canMakeProgress = tailStale ? retainedAdvanced : sleepGenerationChanged
        return canMakeProgress ? .retryFromFreshSnapshot : .deferToNextTrigger
    }

    /// Resets the full-recalculation retry budget between independent external
    /// episodes while preserving the counter for immediate internal retries.
    static func initialFullRecalcRetryAttempts(isInternalRetry: Bool, currentAttempts: Int) -> Int {
        isInternalRetry ? currentAttempts : 0
    }

    /// Generation advances only after a meaningful change to published summary,
    /// sleep analysis, estimated sleep performance, or immediate recovery state.
    static func shouldAdvanceSleepGeneration(summaryChanged: Bool,
                                             scoreOrRecoveryChanged: Bool) -> Bool {
        summaryChanged || scoreOrRecoveryChanged
    }

    enum MorningTriggerAction: Equatable, Sendable {
        case start
        case coalesce
        case drop
    }

    /// Classifies a morning trigger. A trigger arriving while a pass runs is
    /// coalesced when the published state still needs the pass, regardless of the
    /// cooldown measured from that pass's start.
    static func morningTriggerAction(running: Bool, force: Bool, needed: Bool, cooldownOpen: Bool) -> MorningTriggerAction {
        if running { return (force || needed) ? .coalesce : .drop }
        if force { return .start }
        return (needed && cooldownOpen) ? .start : .drop
    }

    /// False only when today's sleep, score and morning recovery are already
    /// published and nothing is pending. Mirrors the first clause of
    /// SleepReliabilityV5.shouldRunBoundedMorningPass.
    static func morningPassStillNeeded(cachedToday: Bool, publicationPending: Bool,
                                       hasSleepAnalysis: Bool, hasRecoveryNight: Bool) -> Bool {
        !(cachedToday && !publicationPending && hasSleepAnalysis && hasRecoveryNight)
    }

    enum MorningRetryDecision: Equatable, Sendable {
        case rerun
        case capped
    }

    /// Bounds consecutive reruns triggered by invalidated morning results.
    static func morningRetryDecision(reason: String, attempts: Int) -> MorningRetryDecision {
        let limit = isManualReason(reason) ? maxManualMorningRetries : maxAutomaticMorningRetries
        return attempts < limit ? .rerun : .capped
    }

    /// Preserves forced, manual, retry, or recovery triggers arriving while the
    /// app is backgrounded so they execute upon foreground return instead of dropping.
    static func shouldPreserveWhenBackgrounded(reason: String, force: Bool, retryAttempt: Int) -> Bool {
        force || retryAttempt > 0 || reason == recoveryReason || isManualReason(reason)
    }

    struct MergedMorningTrigger: Equatable, Sendable {
        let reason: String
        let force: Bool
        let retryAttempt: Int
        let isExternal: Bool
    }

    /// Merges morning work preserved across background suspension with an incoming
    /// foreground trigger. Preserved work bypasses cooldown (`force: true`), keeps
    /// the highest-priority reason, and starts a fresh episode when either side is external.
    static func mergePreservedMorningTrigger(
        hasPendingPreserved: Bool,
        prioritizedPreservedReason: String?,
        preservedIsExternal: Bool,
        incomingReason: String,
        incomingForce: Bool,
        incomingRetryAttempt: Int
    ) -> MergedMorningTrigger {
        let incomingExternal = isExternalTrigger(reason: incomingReason, retryAttempt: incomingRetryAttempt)
        guard hasPendingPreserved else {
            return MergedMorningTrigger(
                reason: incomingReason,
                force: incomingForce,
                retryAttempt: incomingRetryAttempt,
                isExternal: incomingExternal
            )
        }
        let mergedReason = prioritizedPreservedReason ?? incomingReason
        let mergedExternal = preservedIsExternal || incomingExternal
        let mergedAttempt = mergedExternal ? 0 : incomingRetryAttempt
        return MergedMorningTrigger(
            reason: mergedReason,
            force: true,
            retryAttempt: mergedAttempt,
            isExternal: mergedExternal
        )
    }

    enum MorningDeferredAction: Equatable, Sendable {
        /// Keep pending state intact until foreground becomes active.
        case preserveForForeground
        /// Start a fresh external episode (retryAttempt = 0, resets recovery budget).
        case startFreshExternal(reason: String)
        /// Continue internal invalidation retries within the current episode budget.
        case rerun(reason: String, nextAttempt: Int)
        /// Retry budget exhausted; log and arm bounded 30/60/120 s recovery.
        case capAndRecover(reason: String)
    }

    /// Resolves pending morning work when a running pass ends (or in the defensive
    /// idle retry path). Separates external coalesced triggers from internal retries
    /// and preserves pending work across background suspension.
    static func deferredMorningAction(foregroundActive: Bool,
                                      pendingReason: String,
                                      pendingIsExternal: Bool,
                                      currentAttempts: Int) -> MorningDeferredAction {
        guard foregroundActive else { return .preserveForForeground }
        if pendingIsExternal && pendingReason != recoveryReason {
            return .startFreshExternal(reason: pendingReason)
        }
        switch morningRetryDecision(reason: pendingReason, attempts: currentAttempts) {
        case .rerun:
            return .rerun(reason: pendingReason, nextAttempt: currentAttempts + 1)
        case .capped:
            return .capAndRecover(reason: pendingReason)
        }
    }

    enum MorningGuardFailure: Equatable, Sendable {
        /// Concurrent state changed mid-query (request, revision, lifecycle, snapshot).
        case transientInvalidation
        /// Session-protection invariant deterministically rejected the candidate session.
        case sessionProtectionRejected
    }

    enum MorningFailureAction: Equatable, Sendable {
        case requestRetry
        case stopWithoutRetry
    }

    /// Retries transient mid-query invalidations, but stops immediately on deterministic
    /// session-protection rejections so they cannot trigger 16-19 pass retry storms.
    static func morningFailureAction(for failure: MorningGuardFailure) -> MorningFailureAction {
        switch failure {
        case .transientInvalidation:
            return .requestRetry
        case .sessionProtectionRejected:
            return .stopWithoutRetry
        }
    }
}

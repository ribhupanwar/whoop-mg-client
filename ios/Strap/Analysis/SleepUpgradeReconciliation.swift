import Foundation

/// Detects IPA/algorithm upgrades on launch and coordinates automatic
/// reconciliation against durable SQLite history without deleting existing
/// sleep records, BLE archives, or manual corrections in `SleepCorrectionStore`.
enum SleepUpgradeReconciliation {

    struct BuildStamp: Codable, Equatable {
        let buildRevision: String
        let bundleVersion: String
        let sleepAlgorithmVersion: Int
        let historyCacheRecipe: Int

        static func current(bundle: Bundle = .main, infoRevisionOverride: String? = nil) -> BuildStamp {
            let revision = resolvedRevision(bundle: bundle, override: infoRevisionOverride)
            let short = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
            let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
            return BuildStamp(
                buildRevision: revision,
                bundleVersion: "\(short)-\(build)",
                sleepAlgorithmVersion: SleepSession.algorithmVersion,
                historyCacheRecipe: HistoryAnalysisCache.recipe
            )
        }

        static func resolvedRevision(bundle: Bundle = .main, override: String? = nil) -> String {
            let candidate = (override ?? (bundle.object(forInfoDictionaryKey: "StrapBuildRevision") as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let candidate, !candidate.isEmpty, !candidate.contains("$(") {
                return candidate
            }
            return BuildInfo.revision
        }
    }

    enum Decision: Equatable {
        case upToDate
        case reconcileNeeded(reason: String)

        var needsReconciliation: Bool {
            if case .reconcileNeeded = self { return true }
            return false
        }
    }

    /// Determines on app launch whether retained sleep state must be reconciled
    /// automatically against durable SQLite history.
    static func evaluateLaunch(
        previousStamp: BuildStamp?,
        currentStamp: BuildStamp,
        savedSummary: CaptureSummary?,
        savedDays: [DayMetrics],
        savedSleepAnalysis: SleepAnalysis?,
        savedEstimatedPerformance: Double?
    ) -> Decision {
        if let previousStamp {
            if previousStamp.sleepAlgorithmVersion != currentStamp.sleepAlgorithmVersion {
                return .reconcileNeeded(reason: "algorithm_version_changed")
            }
            if previousStamp.historyCacheRecipe != currentStamp.historyCacheRecipe {
                return .reconcileNeeded(reason: "cache_recipe_changed")
            }
            if previousStamp.buildRevision != currentStamp.buildRevision {
                return .reconcileNeeded(reason: "build_revision_changed")
            }
            if previousStamp.bundleVersion != currentStamp.bundleVersion {
                return .reconcileNeeded(reason: "bundle_version_changed")
            }
        } else if savedSummary != nil || !savedDays.isEmpty {
            // First launch onto an IPA that tracks build stamps over an existing
            // install: treat cached metrics as potentially stale until re-verified.
            return .reconcileNeeded(reason: "legacy_install_without_stamp")
        }

        let sessions = savedSummary?.sleepSessions ?? []
        if sessions.contains(where: { $0.version < currentStamp.sleepAlgorithmVersion }) {
            return .reconcileNeeded(reason: "stale_session_version")
        }
        if let latest = savedSummary?.latestSleepSession {
            if !latest.isComplete || savedSummary?.latestSleepPublicationPending == true {
                return .reconcileNeeded(reason: "incomplete_or_pending_latest_sleep")
            }
            if hasStaleCanonicalSleepDay(summary: savedSummary, days: savedDays) {
                return .reconcileNeeded(reason: "mismatched_saved_sleep_day")
            }
            if savedSleepAnalysis == nil && savedEstimatedPerformance == nil {
                return .reconcileNeeded(reason: "missing_sleep_performance")
            }
        }
        return .upToDate
    }

    /// A bounded morning pass can publish a corrected SleepSession before
    /// the full-history pass writes or updates the saved DayMetrics for each
    /// wake day. Both missing and stale wake-day rows indicate that canonical
    /// DayMetrics reconciliation has not completed yet.
    static func hasStaleCanonicalSleepDay(summary: CaptureSummary?, days: [DayMetrics],
                                          calendar: Calendar = .current) -> Bool {
        guard let summary else { return false }
        if !summary.latestSleepPublicationPending,
           let latest = summary.latestSleepSession, latest.isComplete,
           DailyAnalysis.recoveryDay(for: latest, in: days, calendar: calendar) == nil {
            return true
        }
        let excluded = summary.unscoredSleepSessionIDs
        let pendingLatestID = summary.latestSleepPublicationPending ? summary.latestSleepSession?.lifecycleID : nil
        let scored = (summary.sleepSessions ?? []).filter { session in
            session.endUnix > session.startUnix
                && !excluded.contains(session.lifecycleID)
                && session.lifecycleID != pendingLatestID
        }
        guard !scored.isEmpty else { return false }
        let byWakeDay = Dictionary(grouping: scored) { session in
            JournalStore.dayKey(
                for: Date(timeIntervalSince1970: Double(session.endUnix - 1)),
                calendar: calendar
            )
        }
        for group in byWakeDay.values {
            guard let primary = DailyAnalysis.primaryNight(group), primary.isComplete else { continue }
            if DailyAnalysis.recoveryDay(for: primary, in: days, calendar: calendar) == nil {
                return true
            }
        }
        return false
    }

    /// Fixed diagnostic categories only. No sensor values, dates, or session
    /// identifiers are carried by a settlement rejection.
    enum SettlementBlocker: String {
        case localWorkPending, canonicalStampStale
        case unsavedArchiveRecords, incompleteHistory, missingSummary
        case latestSleepPending, staleCanonicalDay, coveredOlderUneditedSession
        case latestIncompleteUnqualified
    }

    /// Only persist the current build stamp once durable SQLite reconciliation
    /// has settled without pending writes or unfinalized sleep publication.
    /// If the user force-closes mid-sync, the next launch will keep reconciling
    /// automatically until a validated canonical state is persisted.
    static func shouldPersistReconciledStamp(
        summary: CaptureSummary?,
        days: [DayMetrics],
        samples: [V18Sample],
        hasUnsavedArchiveRecords: Bool,
        hasIncompleteHistory: Bool,
        onBlocker: ((SettlementBlocker) -> Void)? = nil
    ) -> Bool {
        guard !hasUnsavedArchiveRecords else {
            onBlocker?(.unsavedArchiveRecords)
            return false
        }
        guard !hasIncompleteHistory else {
            onBlocker?(.incompleteHistory)
            return false
        }
        if summary == nil && days.isEmpty && samples.isEmpty {
            return true
        }
        guard let summary else {
            let eligible = samples.isEmpty && !days.isEmpty
            if !eligible { onBlocker?(.missingSummary) }
            return eligible
        }
        if summary.latestSleepPublicationPending {
            onBlocker?(.latestSleepPending)
            return false
        }
        if hasStaleCanonicalSleepDay(summary: summary, days: days) {
            onBlocker?(.staleCanonicalDay)
            return false
        }
        if let firstUnix = samples.first?.unix, let lastUnix = samples.last?.unix {
            let hasUnreconciledCoveredSession = (summary.sleepSessions ?? []).contains { session in
                !session.isEdited
                    && session.version < SleepSession.algorithmVersion
                    && firstUnix <= session.startUnix
                    && lastUnix >= session.endUnix - 1
            }
            if hasUnreconciledCoveredSession {
                onBlocker?(.coveredOlderUneditedSession)
                return false
            }
        }
        if let latest = summary.latestSleepSession {
            if latest.isComplete || latest.isEdited { return true }
            // An indefinitely unstageable finalized night (e.g. authentic mid-night
            // sensor gap) on a completely synced archive (`!hasIncompleteHistory`)
            // that has already been evaluated at the current algorithm version must
            // not trap durable upgrade settlement forever.
            if latest.version >= SleepSession.algorithmVersion,
               let firstUnix = samples.first?.unix,
               let lastUnix = samples.last?.unix,
               firstUnix <= latest.startUnix,
               lastUnix >= latest.endUnix - 1 {
                return true
            }
            onBlocker?(.latestIncompleteUnqualified)
            return false
        }
        return true
    }

    /// Returns true during an IPA upgrade when durable SQLite rows supply an
    /// authoritative complete session overlapping or replacing an older
    /// unedited cached session (including stale legacy `isEdited` without
    /// a backing entry in `SleepCorrectionStore`).
    static func shouldReplaceCachedSessionDuringUpgrade(
        old: SleepSession,
        savedEdit: [Int]?,
        fresh: [SleepSession],
        coverageStart: Int?,
        coverageEnd: Int?,
        classificationCalendar: Calendar = .current
    ) -> Bool {
        guard savedEdit == nil, let first = coverageStart, let last = coverageEnd else {
            return false
        }
        return fresh.contains { candidate in
            guard candidate.isComplete,
                  first <= candidate.startUnix,
                  last >= candidate.endUnix - 1 else {
                return false
            }
            let overlaps = max(candidate.startUnix, old.startUnix) < min(candidate.endUnix, old.endUnix)
            if overlaps { return true }
            let cal = SleepReliabilityV5.wakeDayCalendar(for: candidate, fallback: classificationCalendar)
            let oldDay = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(old.endUnix - 1)), calendar: cal)
            let freshDay = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(candidate.endUnix - 1)), calendar: cal)
            return oldDay == freshDay && candidate.classification(in: classificationCalendar) == .overnight
        }
    }

    /// Prevents an older cached / provisional morning pass from overwriting a
    /// newer canonical reconciliation or manual adjustment.
    static func shouldCommitMorningPass(
        capturedCanonicalGeneration: Int,
        currentCanonicalGeneration: Int,
        capturedCorrectionRevision: Int,
        currentCorrectionRevision: Int,
        capturedWakeRevision: Int,
        currentWakeRevision: Int,
        capturedUpgradePending: Bool,
        currentUpgradePending: Bool
    ) -> Bool {
        if capturedUpgradePending && !currentUpgradePending { return false }
        return capturedCanonicalGeneration == currentCanonicalGeneration
            && capturedCorrectionRevision == currentCorrectionRevision
            && capturedWakeRevision == currentWakeRevision
    }

    /// True when an unedited stale session from an earlier algorithm version has
    /// dense overlapping SQLite coverage that nevertheless produced an incomplete
    /// replacement (insufficient HR/RR/motion). Sparse endpoint archives (`count < 300`)
    /// return false so historical sessions are never erased by sparse replays.
    static func shouldDemoteStaleIncompleteSession(
        old: SleepSession,
        savedEdit: [Int]?,
        fresh: [SleepSession],
        samples: [V18Sample]
    ) -> SleepSession? {
        guard savedEdit == nil, old.version < SleepSession.algorithmVersion else { return nil }
        guard let incomplete = fresh.first(where: { candidate in
            !candidate.isEdited && !candidate.isComplete
                && max(candidate.startUnix, old.startUnix) < min(candidate.endUnix, old.endUnix)
        }) else { return nil }
        let overlapCount = samples.reduce(into: 0) { count, sample in
            if sample.unix >= old.startUnix && sample.unix < old.endUnix { count += 1 }
        }
        return overlapCount >= 300 ? incomplete : nil
    }

    struct UpgradeSettlement: Equatable {
        let persistReconciledStamp: Bool
        let clearUpgradePending: Bool
        let clearReconcilingFlag: Bool
    }

    /// Lower unix timestamp for bounded morning SQLite reads. Always includes enough
    /// preceding active-waking context and early-evening bedtimes even when a stale
    /// cached session started late (e.g. 22:41 when true onset was 21:37) or when the
    /// app is opened many hours later the next day.
    static func morningSQLiteQueryLowerUnix(currentSession: SleepSession?, nowUnix: Int) -> Int {
        let lookbackWindow = max(1, nowUnix - 24 * 3600)
        guard let currentSession else { return lookbackWindow }
        let sessionAnchored = min(currentSession.startUnix - 6 * 3600, currentSession.endUnix - 20 * 3600)
        return max(1, min(lookbackWindow, sessionAnchored))
    }

    static let steadyHydrationWindowSeconds = 72 * 3600
    static let maxUpgradeHydrationWindowSeconds = 14 * 24 * 3600
    /// A missing calendar day may have no saved session or DayMetrics at all.
    /// Audit the entire bounded archive horizon on an actual upgrade, rather
    /// than deriving coverage from the very cache that is being repaired.
    /// The SQLite query anchors this duration to its durable newest timestamp.
    /// Never interpret absence of rows as a recovered night.
    static func hydrationWindowSeconds(
        upgradePending: Bool,
        summary: CaptureSummary?,
        days: [DayMetrics],
        referenceUnix: Int = Int(Date().timeIntervalSince1970),
        calendar: Calendar = .current
    ) -> Int {
        upgradePending ? maxUpgradeHydrationWindowSeconds : steadyHydrationWindowSeconds
    }

    /// Presentation and publication share the same nil fallback and validity
    /// rule. A present but invalid primary score must not become a fake 0/100
    /// or silently borrow an older estimate.
    static func displaySleepPerformance(
        report: Double?, estimated: Double?, pending: Bool
    ) -> Double? {
        guard !pending, let score = report ?? estimated,
              score.isFinite, (0...100).contains(score) else { return nil }
        return score
    }

    /// Only genuine upgrade or cross-store mismatch reasons arm score
    /// withholding on launch before current-night re-validation runs.
    /// Normal ongoing/provisional sleep (`incomplete_or_pending_latest_sleep`)
    /// is already governed by `latestSleepPublicationPending`, preserving
    /// provisional duration display and immediate End Sleep score publication.
    static func shouldWithholdScoresDuringReconciliation(reason: String) -> Bool {
        reason != "incomplete_or_pending_latest_sleep"
    }

    /// True when the in-memory current night's Sleep and Recovery come from a
    /// complete (or explicitly edited), non-pending, current-algorithm session
    /// whose Sleep score and exact-bounds DayMetrics (canonical `days` or
    /// bounded `immediateRecoveryDay`) are both present and finite.
    static func isCurrentNightPublicationValid(
        summary: CaptureSummary?,
        days: [DayMetrics],
        immediateRecoveryDay: DayMetrics?,
        sleepAnalysis: SleepAnalysis?,
        estimatedSleepPerformance: Double?,
        calendar: Calendar = .current,
        classificationCalendar: Calendar = .current
    ) -> Bool {
        guard let summary,
              !summary.latestSleepPublicationPending(calendar: classificationCalendar),
              let session = summary.latestSleepSession(calendar: classificationCalendar),
              session.version >= SleepSession.algorithmVersion,
              session.isComplete || session.isEdited || session.nearCompleteAsleepHours != nil else {
            return false
        }
        guard displaySleepPerformance(report: sleepAnalysis?.performancePct,
                                      estimated: estimatedSleepPerformance,
                                      pending: false) != nil else {
            return false
        }
        let matchedDay = DailyAnalysis.recoveryDay(for: session, in: days, calendar: calendar)
            ?? DailyAnalysis.recoveryDay(
                for: session,
                in: immediateRecoveryDay.map { [$0] } ?? [],
                calendar: calendar
            )
        guard let matchedDay else { return false }
        if session.isComplete && matchedDay.sleepDurationReliable != true {
            return false
        }
        return true
    }

    /// Validates that the current night was computed in the current runtime
    /// execution at the exact current `sleepPublicationGeneration` (never a
    /// stale pre-upgrade snapshot loaded from preferences and never a night
    /// superseded by a subsequent sleep edit, reset or wake mutation).
    static func hasValidatedCurrentNightPublication(
        summary: CaptureSummary?,
        days: [DayMetrics],
        immediateRecoveryDay: DayMetrics?,
        sleepAnalysis: SleepAnalysis?,
        estimatedSleepPerformance: Double?,
        currentRuntimeValidatedGeneration: Int?,
        currentSleepGeneration: Int,
        calendar: Calendar = .current
    ) -> Bool {
        guard let currentRuntimeValidatedGeneration,
              currentRuntimeValidatedGeneration == currentSleepGeneration else {
            return false
        }
        return isCurrentNightPublicationValid(
            summary: summary,
            days: days,
            immediateRecoveryDay: immediateRecoveryDay,
            sleepAnalysis: sleepAnalysis,
            estimatedSleepPerformance: estimatedSleepPerformance,
            calendar: calendar
        )
    }

    /// Separates current-night Sleep/Recovery presentation from background
    /// historical reconciliation and durable upgrade settlement. Current-night
    /// scores are withheld while an upgrade is pending ONLY until a validated,
    /// current-generation, correctly dated current-night result is published,
    /// OR local canonical full-history reconciliation has finished evaluating
    /// all retained rows (so a permanently unstageable night never traps the UI
    /// in `Updating…`).
    static func shouldWithholdCurrentNightScores(
        upgradePending: Bool,
        withholdArmedAtLaunch: Bool,
        hasValidatedCurrentNight: Bool,
        canonicalReconciliationSettledLocally: Bool = false
    ) -> Bool {
        upgradePending && withholdArmedAtLaunch && !hasValidatedCurrentNight && !canonicalReconciliationSettledLocally
    }

    /// Historical score withholding clears once local canonical full-history
    /// reconciliation has evaluated all retained rows without pending local work,
    /// even if durable build-stamp persistence remains withheld for missing BLE
    /// history (`hasIncompleteHistory == true`) or an unstageable night.
    static func shouldWithholdHistoricalScores(
        upgradePending: Bool,
        withholdArmedAtLaunch: Bool,
        canonicalReconciliationSettledLocally: Bool = false
    ) -> Bool {
        upgradePending && withholdArmedAtLaunch && !canonicalReconciliationSettledLocally
    }

    /// Associates a completed canonical full-history reconciliation with the
    /// exact sleep mutation revisions and retained-history revision/bounds from
    /// which it was computed. Any subsequent sleep mutation or newly committed
    /// history invalidates settlement eligibility immediately.
    struct CanonicalReconciliationStamp: Equatable, Sendable {
        let sleepPublicationGeneration: Int
        let sleepCorrectionRevision: Int
        let manualWakeRevision: Int
        let retainedHistoryRevision: Int
        let analyzedFirstUnix: Int?
        let analyzedLastUnix: Int?
    }

    static func isCanonicalReconciliationCurrent(
        stamp: CanonicalReconciliationStamp?,
        currentSleepGeneration: Int,
        currentCorrectionRevision: Int,
        currentWakeRevision: Int,
        currentHistoryRevision: Int,
        retainedFirstUnix: Int?,
        retainedLastUnix: Int?
    ) -> Bool {
        guard let stamp else { return false }
        return stamp.sleepPublicationGeneration == currentSleepGeneration
            && stamp.sleepCorrectionRevision == currentCorrectionRevision
            && stamp.manualWakeRevision == currentWakeRevision
            && stamp.retainedHistoryRevision == currentHistoryRevision
            && stamp.analyzedFirstUnix == retainedFirstUnix
            && stamp.analyzedLastUnix == retainedLastUnix
    }

    /// A bounded morning publication is transient and never rewrites canonical
    /// DayMetrics. An upgrade may settle only when a canonical full-history
    /// publication exists and no later sleep publication has superseded it.
    static func canonicalPublicationIsCurrent(
        canonicalPublicationGeneration: Int?,
        currentPublicationGeneration: Int
    ) -> Bool {
        guard let canonicalPublicationGeneration else { return false }
        return canonicalPublicationGeneration == currentPublicationGeneration
    }

    enum PostMorningUpgradeAction: Equatable {
        case none
        case reconcileCanonicalHistory
        case attemptSettlement
    }

    /// Decides what follows a completed bounded morning pass while an upgrade
    /// is pending. A bounded result must hand off to the canonical full-history
    /// queue rather than settle the upgrade on its own transient publication.
    static func postMorningUpgradeAction(
        upgradePending: Bool,
        morningPassPending: Bool,
        analyzingHistory: Bool,
        staleCanonicalSleepDay: Bool,
        canonicalPublicationCurrent: Bool
    ) -> PostMorningUpgradeAction {
        guard upgradePending, !morningPassPending, !analyzingHistory else { return .none }
        if staleCanonicalSleepDay || !canonicalPublicationCurrent {
            return .reconcileCanonicalHistory
        }
        return .attemptSettlement
    }

    /// Eligibility is not persistence. An asynchronous write must succeed
    /// and the settlement must still be eligible at callback time.
    static func canFinalizeSettlement(snapshotSaved: Bool, initial: UpgradeSettlement,
                                      final: UpgradeSettlement) -> Bool {
        snapshotSaved && initial.persistReconciledStamp && final.persistReconciledStamp
    }

    /// Determines whether upgrade reconciliation has genuinely settled and is safe
    /// to acknowledge alongside persisted snapshot durability.
    static func evaluateSettlement(
        summary: CaptureSummary?,
        days: [DayMetrics],
        samples: [V18Sample],
        hasUnsavedArchiveRecords: Bool,
        hasIncompleteHistory: Bool,
        hasPendingLocalWork: Bool,
        canonicalPublicationCurrent: Bool = true,
        onBlocker: ((SettlementBlocker) -> Void)? = nil
    ) -> UpgradeSettlement {
        // Keep the original short-circuit order and perform the eligibility
        // scan at most once. Diagnostics must not turn a deferred check into
        // additional sleep/archive work.
        if hasPendingLocalWork {
            onBlocker?(.localWorkPending)
        } else if !canonicalPublicationCurrent {
            onBlocker?(.canonicalStampStale)
        }
        let settled = !hasPendingLocalWork && canonicalPublicationCurrent && shouldPersistReconciledStamp(
            summary: summary,
            days: days,
            samples: samples,
            hasUnsavedArchiveRecords: hasUnsavedArchiveRecords,
            hasIncompleteHistory: hasIncompleteHistory,
            onBlocker: onBlocker
        )
        return UpgradeSettlement(
            persistReconciledStamp: settled,
            clearUpgradePending: settled,
            clearReconcilingFlag: settled
        )
    }
}

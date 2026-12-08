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
    /// the full-history pass updates the saved DayMetrics for that wake day.
    /// Never mark that inconsistent snapshot as a completed upgrade. An
    /// empty/older-only day archive is not itself a conflicting saved score.
    static func hasStaleCanonicalSleepDay(summary: CaptureSummary?, days: [DayMetrics],
                                          calendar: Calendar = .current) -> Bool {
        guard let latest = summary?.latestSleepSession, latest.isComplete else { return false }
        let wake = Date(timeIntervalSince1970: Double(latest.endUnix - 1))
        let recorded = SleepReliabilityV5.wakeDayCalendar(for: latest, fallback: calendar)
        let key = JournalStore.dayKey(for: wake, calendar: recorded)
        let fallback = JournalStore.dayKey(for: wake, calendar: calendar)
        let current = days.filter { $0.dateKey == key || $0.dateKey == fallback }
        guard !current.isEmpty else { return false }
        return DailyAnalysis.recoveryDay(for: latest, in: current, calendar: calendar) == nil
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
        hasIncompleteHistory: Bool
    ) -> Bool {
        guard !hasUnsavedArchiveRecords, !hasIncompleteHistory else { return false }
        if summary == nil && days.isEmpty && samples.isEmpty {
            return true
        }
        guard let summary else { return samples.isEmpty && !days.isEmpty }
        if summary.latestSleepPublicationPending { return false }
        if hasStaleCanonicalSleepDay(summary: summary, days: days) { return false }
        if let latest = summary.latestSleepSession {
            return latest.isComplete || latest.isEdited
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
        coverageEnd: Int?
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
            let cal = SleepReliabilityV5.wakeDayCalendar(for: candidate)
            let oldDay = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(old.endUnix - 1)), calendar: cal)
            let freshDay = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(candidate.endUnix - 1)), calendar: cal)
            return oldDay == freshDay && candidate.classification == .overnight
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

    /// Determines whether upgrade reconciliation has genuinely settled and is safe
    /// to acknowledge alongside persisted snapshot durability.
    /// Bounded morning calculations must never mark historical reconciliation
    /// complete, so settlement requires `fullHistoryReconciled == true`.
    static func evaluateSettlement(
        summary: CaptureSummary?,
        days: [DayMetrics],
        samples: [V18Sample],
        hasUnsavedArchiveRecords: Bool,
        hasIncompleteHistory: Bool,
        hasPendingLocalWork: Bool,
        fullHistoryReconciled: Bool
    ) -> UpgradeSettlement {
        let settled = fullHistoryReconciled && !hasPendingLocalWork && shouldPersistReconciledStamp(
            summary: summary,
            days: days,
            samples: samples,
            hasUnsavedArchiveRecords: hasUnsavedArchiveRecords,
            hasIncompleteHistory: hasIncompleteHistory
        )
        return UpgradeSettlement(
            persistReconciledStamp: settled,
            clearUpgradePending: settled,
            clearReconcilingFlag: settled
        )
    }
}

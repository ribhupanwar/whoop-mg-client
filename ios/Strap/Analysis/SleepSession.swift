import Foundation

/// Timestamped night-only HR. Empty minutes stay gaps rather than compressing time.
struct SleepHRPoint: Codable, Equatable, Identifiable {
    let unix: Int
    let bpm: Double
    var id: Int { unix }
}

/// The sole source of sleep durations on every screen. All ends here are exclusive.
/// A missing interval is unknown, never an awakening and never sleep debt.
struct SleepSession: Codable, Equatable {
    // v6 invalidates v5 sleep-stage estimates that could classify prolonged
    // V18 sleepState=3 ("up") as Deep/Light. The retained sensor archive and
    // authoritative manual bed/wake corrections are not modified.
    // v9: bounded, positively corroborated nocturnal resumption merge.
    // v10: distinguish missing motion from observed stillness during staging.
    // v11: include observed short nocturnal resumptions.
    // v13: corroborate low-motion overnight interruption with consecutive band-sleep evidence.
    // v15: let eligible short nocturnal fragments reach the existing merge
    // rules before applying the final minimum sleep duration.
    // v16: reject wake-dominated earlier fragments and protect corroborated onset on replay.
    // v17: onset protection is independent of modest wake contractions.
    // v18: repair unsplit wake-heavy preludes independently of the saved sleep cache.
    // V4 remains a native-replay candidate until independently qualified.
    // Do not invalidate a confirmed night for an unqualified staging change.
    static let algorithmVersion = 18
    let version: Int
    let sourceStartUnix: Int
    let startUnix: Int
    let endUnix: Int
    let staging: SleepStaging
    let heartRate: [SleepHRPoint]
    let movementBouts: Int
    let isEdited: Bool
    /// Original detector wake (exclusive), retained even if an edit excludes its tail.
    var sourceEndUnix: Int? = nil
    /// Recorded evidence, rather than duration or inactivity, identifies a nap.
    var bandSleepConfirmed: Bool? = nil
    var timezoneIdentifier: String? = nil
    var resumptionWakeUnix: Int? = nil

    enum Classification { case overnight, nap, pendingCandidate }
    var classification: Classification { classification(in: .current) }

    /// Classification uses the recorded zone first, with the caller's
    /// captured calendar as its exact fallback for legacy sessions.
    func classification(in fallback: Calendar) -> Classification {
        var calendar = fallback
        if let timezoneIdentifier, let zone = TimeZone(identifier: timezoneIdentifier) { calendar.timeZone = zone }
        let hour = calendar.component(.hour, from: Date(timeIntervalSince1970: Double(startUnix)))
        guard (8..<18).contains(hour) else { return .overnight }
        return bandSleepConfirmed == true || isEdited ? .nap : .pendingCandidate
    }


    var sourcePeriod: SleepPeriod {
        SleepPeriod(startUnix: sourceStartUnix,
                    endUnix: max(sourceStartUnix + 1, sourceEndUnix ?? endUnix) - 1,
                    quietFraction: 0, meanHR: 0, wakeEvents: 0)
    }

    var timeInBedHours: Double { Double(endUnix - startUnix) / 3600 }
    var classifiedAsleepHours: Double { staging.asleepMinutes / 60 }
    var classifiedAwakeHours: Double { staging.wakeMinutes / 60 }
    var unclassifiedHours: Double {
        guard !isComplete else { return 0 }
        return max(0, timeInBedHours - classifiedAsleepHours - classifiedAwakeHours)
    }
    var isComplete: Bool {
        guard staging.stageable, timeInBedHours > 0 else { return false }
        let classified = classifiedAsleepHours + classifiedAwakeHours
        // Both missing epochs and over-counted epochs invalidate a duration.
        // Clamping a negative gap to zero must not turn bad staging into
        // a complete night or yield efficiency above 100%.
        return abs(timeInBedHours - classified) < 1.0 / 3600
    }
    /// Only a complete estimated night can drive need, Recovery or debt.
    var asleepHours: Double? { isComplete ? classifiedAsleepHours : nil }
    var awakeHours: Double? { isComplete ? classifiedAwakeHours : nil }

    /// Presentation only: show a labelled estimate when almost the entire
    /// confirmed window is classified. Never use this in Recovery, debt,
    /// efficiency or the production Sleep Performance calculation.
    var displayAsleepDuration: String? {
        if let hours = asleepHours, hours.isFinite, hours >= 0 {
            return CoachFormat.duration(hours)
        }
        return nearCompleteAsleepHours.map { "~" + CoachFormat.duration($0) }
    }

    var nearCompleteAsleepHours: Double? {
        guard !isComplete else { return nil }
        let asleep = classifiedAsleepHours
        let awake = classifiedAwakeHours
        let total = timeInBedHours
        let unknown = total - asleep - awake
        guard staging.stageable, staging.hrCoverage >= 0.95,
              total.isFinite, total > 0, asleep.isFinite, asleep > 0,
              awake.isFinite, awake >= 0, unknown > 0 else { return nil }
        let limit = min(120.0 / 3600, total * 0.01)
        // Converting classified minutes to hours and subtracting can put an
        // exact boundary a few ulps above its limit. Allow only arithmetic
        // roundoff; neither the 120-second nor the 1% policy is relaxed.
        let roundoff = 4 * (total.ulp + asleep.ulp + awake.ulp + limit.ulp)
        guard roundoff < 1.0 / 3600, unknown <= limit + roundoff else { return nil }
        return asleep
    }
    var efficiencyPct: Double? {
        guard let asleepHours, timeInBedHours > 0 else { return nil }
        return 100 * asleepHours / timeInBedHours
    }
    var lifecycleID: String { "\(sourceStartUnix)-\(endUnix)" }

    /// Match only overlapping refinements of the same night. The mutable
    /// detector ID remains compatible with persisted history and old builds.
    func matchesSameLogicalNight(expectedSessionID: String?) -> Bool {
        guard let expectedSessionID, endUnix > startUnix else { return false }
        if lifecycleID == expectedSessionID { return true }
        let parts = expectedSessionID.split(separator: "-")
        guard parts.count == 2, let oldStart = Int(parts[0]), let oldEnd = Int(parts[1]),
              oldStart > 0, oldEnd > oldStart,
              SleepCorrectionStore.sourceDistance(oldStart, sourceStartUnix, toleranceS: 2 * 3600) != nil,
              startUnix < oldEnd, oldStart < endUnix else { return false }
        // Require substantial overlap, not just adjacent fragments/naps.
        let overlap = min(oldEnd, endUnix) - max(oldStart, startUnix)
        return overlap >= min(30 * 60, min(oldEnd - oldStart, endUnix - startUnix) / 2)
    }

    /// A user wake acknowledgement survives refinements, but does not
    /// authorize a later night or physiological sleep beyond the user's tap.
    func matchesManualWake(sessionID: String?, confirmedAtUnix: Int?) -> Bool {
        guard !isEdited, let sessionID, endUnix > startUnix else { return false }
        if lifecycleID == sessionID { return true }
        let parts = sessionID.split(separator: "-")
        guard parts.count == 2, let previousStart = Int(parts[0]), let previousEnd = Int(parts[1]),
              previousStart > 0, previousEnd > previousStart else { return false }
        // Acknowledging a wake never confirms new sleep after the actual tap.
        // Legacy records without a tap timestamp may contract, never extend.
        guard endUnix <= (confirmedAtUnix ?? previousEnd) else { return false }
        if matchesSameLogicalNight(expectedSessionID: sessionID) { return true }

        // An explicit wake can be acknowledged against a partial archive.
        // Late backfill may add an earlier onset by more than the ordinary
        // 2-hour identity tolerance while retaining the entire exact period
        // the user saw. This is a stronger, *containment-only* identity
        // witness, not a same-day/overlap heuristic or an onset correction.
        // Keep both original receipt and tap bound; do not chain receipts or
        // authorize later sleep, ambiguous fragments, or a missing tap.
        guard let confirmedAtUnix, previousEnd <= confirmedAtUnix,
              startUnix > 0, sourceStartUnix > 0,
              previousStart >= startUnix, previousStart >= sourceStartUnix,
              previousEnd <= endUnix,
              previousEnd - previousStart >= SleepDetect.minSleepS,
              endUnix - startUnix <= 24 * 3600 else { return false }
        return true
    }

    /// End-only refinements must not invalidate an already observed onset.
    /// Material onset changes still require direct sensor evidence.
    func matchesPreviouslyObservedOnset(_ priorID: String?) -> Bool {
        guard let priorID, matchesSameLogicalNight(expectedSessionID: priorID) else { return false }
        let parts = priorID.split(separator: "-")
        guard parts.count == 2, let oldStart = Int(parts[0]) else { return false }
        return SleepCorrectionStore.sourceDistance(oldStart, sourceStartUnix, toleranceS: 60) != nil
    }

    /// A manual end action belongs to a current window at the archive frontier.
    /// A detector window with newer observations has already ended.
    func canEndNow(lastObservedUnix: Int?, nowUnix: Int) -> Bool {
        guard !isEdited, let lastObservedUnix, endUnix > startUnix,
              endUnix - 1 == lastObservedUnix, nowUnix >= lastObservedUnix,
              nowUnix - lastObservedUnix <= 15 * 60,
              nowUnix > startUnix, nowUnix - startUnix <= 86_400 else { return false }
        return true
    }

    var durationReason: String? {
        if let reason = staging.reason { return reason }
        if !isComplete { return "Part of this window has no usable HR; the full sleep duration is unknown." }
        return nil
    }

    /// Explicit user reset restores the detector source window provisionally.
    /// Old edited stages cannot be reused for the automatic window.
    func resettingCorrection() -> SleepSession {
        let period = sourcePeriod
        return SleepSession(version: Self.algorithmVersion, sourceStartUnix: period.startUnix,
            startUnix: period.startUnix, endUnix: period.endUnix + 1,
            staging: .unavailable, heartRate: [], movementBouts: 0, isEdited: false,
            sourceEndUnix: period.endUnix + 1, bandSleepConfirmed: nil,
            timezoneIdentifier: timezoneIdentifier)
    }

    /// Apply authoritative saved bounds immediately, without doing staging on
    /// the UI thread or briefly restoring an older persisted score on relaunch.
    func applyingSavedBounds(_ overrides: [String: [Int]]) -> SleepSession {
        guard let times = SleepCorrectionStore.times(for: sourcePeriod, overrides: overrides) else { return self }
        let changed = times[0] != startUnix || times[1] != endUnix
        let pending = SleepStaging(segments: [], deepMinutes: 0, lightMinutes: 0,
            remMinutes: 0, wakeMinutes: 0, epochs: 0, hrCoverage: 0,
            reason: "Recalculating the saved sleep window from recorded sensor data.")
        // The saved correction is authoritative even when it happens to
        // equal the current detector bounds; isEdited must not be inferred
        // from quietness or from a legacy cached session alone.
        return SleepSession(version: version, sourceStartUnix: sourceStartUnix,
            startUnix: times[0], endUnix: times[1], staging: changed ? pending : staging,
            heartRate: changed ? heartRate.filter { times[0] <= $0.unix && $0.unix < times[1] } : heartRate,
            movementBouts: changed ? 0 : movementBouts, isEdited: true, sourceEndUnix: sourceEndUnix ?? endUnix,
            bandSleepConfirmed: bandSleepConfirmed, timezoneIdentifier: timezoneIdentifier)
    }

    /// Preserve known provenance only for an unambiguous source-window match.
    static func recordedTimezone(for period: SleepPeriod, previous: [SleepSession],
                                 fallback: String?) -> String? {
        let exact = previous.filter { $0.sourceStartUnix == period.startUnix }
        if exact.count == 1 { return exact[0].timezoneIdentifier }
        if !exact.isEmpty { return nil }
        let overlapping = previous.filter { old in
            let source = old.sourcePeriod
            let overlap = min(source.endUnix, period.endUnix) - max(source.startUnix, period.startUnix) + 1
            return SleepCorrectionStore.sourceDistance(source.startUnix, period.startUnix, toleranceS: 2 * 3600) != nil
                && overlap > 0 && overlap >= min(30 * 60, min(source.durationS, period.durationS) / 2)
        }
        if overlapping.count == 1 { return overlapping[0].timezoneIdentifier }
        return overlapping.isEmpty ? fallback : nil
    }

    /// Protect a previously complete, independently band-corroborated night
    /// from a new earlier onset that is contradicted by dense wake telemetry,
    /// or from sub-3-minute settling-grid jitter across bounded vs multi-day windows.
    /// Do not freeze automatic boundaries: a genuinely corroborated earlier
    /// sleep period, missing/unknown telemetry, and explicit edits retain
    /// the existing behavior. This is shared by full and morning analysis.
    static func protectingObservedOnset(_ period: SleepPeriod,
                                       previous: [SleepSession],
                                       samples: [V18Sample], classificationCalendar: Calendar = .current) -> SleepPeriod {
        let candidates = previous.filter { old in
            guard !old.isEdited && old.isComplete && old.bandSleepConfirmed == true
                    && old.classification(in: classificationCalendar) == .overnight
                    && period.startUnix != old.startUnix
                    && period.endUnix >= old.startUnix else {
                return false
            }
            // Detector periods are inclusive; saved sessions are exclusive.
            // A slightly earlier observed wake must not remove independent
            // onset evidence. Require substantial retained sleep overlap
            // (at least half the old window and the normal minimum night).
            let overlap = min(period.endUnix + 1, old.endUnix) - max(period.startUnix, old.startUnix)
            guard overlap >= max(SleepDetect.minSleepS, (old.endUnix - old.startUnix) / 2) else {
                return false
            }
            if period.startUnix < old.startUnix,
               SleepDetect.hasWakeDominatedPrefix(from: period.startUnix,
                                                  to: old.startUnix, samples: samples) {
                return true
            }
            // Preserve exact confirmed onset across <= 180s settling-stride jitter.
            // An earlier proposal is rejected by independent firmware sleep (2) or
            // upright activity (3) before the saved onset; a later proposal only by
            // upright activity (3), since sleep after the saved onset confirms it.
            if abs(period.startUnix - old.startUnix) <= 180 {
                let lo = min(period.startUnix, old.startUnix)
                let hi = max(period.startUnix, old.startUnix)
                let earlier = period.startUnix < old.startUnix
                let hasConflictingState = samples.contains { row in
                    lo <= row.unix && row.unix < hi
                        && (row.sleepState == 3 || (earlier && row.sleepState == 2))
                }
                let hasQuietSettledAnchor = samples.contains { row in
                    row.unix == old.startUnix
                        && row.wearing
                        && (35...220).contains(row.heartRate)
                        && row.dynamicAccelG.map { $0.isFinite && (0...0.02).contains($0) } == true
                }
                if !hasConflictingState && hasQuietSettledAnchor {
                    return true
                }
            }
            return false
        }
        guard let old = candidates.max(by: { $0.timeInBedHours < $1.timeInBedHours }) else {
            return period
        }
        guard period.endUnix - old.startUnix + 1 >= SleepDetect.minSleepS else {
            return period
        }
        // Rebuild from sensor samples over the corrected automatic window.
        // Do not carry stages or a fabricated manual correction forward.
        return SleepPeriod(startUnix: old.startUnix, endUnix: period.endUnix,
                           quietFraction: 0, meanHR: 0, wakeEvents: 0,
                           resumptionWakeUnix: period.resumptionWakeUnix.flatMap {
                               $0 >= old.startUnix ? $0 : nil
                           })
    }

    /// Resolve each edit once, replacing overlapping detector fragments rather
    /// than summing the same corrected night twice.
    static func makeAll(
        samples: [V18Sample], periods: [SleepPeriod], overrides: [String: [Int]],
        cache: HistoryAnalysisCache? = nil, progress: ((Int, Int, Bool) -> Void)? = nil,
        previous: [SleepSession] = [], calendar: Calendar = .current,
        classificationCalendar: Calendar = .current
    ) -> [SleepSession] {
        let ordered = periods.sorted { $0.endUnix < $1.endUnix }
        var assigned: [Int: (distance: Int, times: [Int])] = [:]
        for key in overrides.keys.sorted() {
            guard let source = Int(key), let times = SleepCorrectionStore.validated(overrides[key]) else { continue }
            // Reuse the same overflow-safe alias distance as saved correction
            // lookup. A corrupt extreme source key must not crash makeAll.
            let candidates = ordered.enumerated().compactMap { index, period -> (index: Int, distance: Int)? in
                SleepCorrectionStore.matchDistance(source: source, times: times, period: period)
                    .map { (index, $0) }
            }
            guard let candidate = candidates.min(by: { $0.distance < $1.distance }) else { continue }
            let distance = candidate.distance
            if let previous = assigned[candidate.index], previous.distance <= distance { continue }
            assigned[candidate.index] = (distance, times)
        }
        // Old caches can contain multiple edits recovered onto different fragments.
        // Prefer the closest source (then latest source), and never count overlapping edits twice.
        var accepted: [Int: (distance: Int, times: [Int])] = [:]
        for index in assigned.keys.sorted(by: {
            guard let lhs = assigned[$0], let rhs = assigned[$1] else { return false }
            return lhs.distance == rhs.distance
                ? ordered[$0].startUnix > ordered[$1].startUnix
                : lhs.distance < rhs.distance
        }) {
            guard let candidate = assigned[index] else { continue }
            guard !accepted.values.contains(where: {
                max($0.times[0], candidate.times[0]) < min($0.times[1], candidate.times[1])
            }) else { continue }
            accepted[index] = candidate
        }
        assigned = accepted
        let windows = assigned.values.map(\.times)
        var seen = Set<String>()
        var results: [SleepSession] = []
        for (index, proposedPeriod) in ordered.enumerated() {
            let edit = assigned[index]?.times
            if edit == nil && windows.contains(where: {
                max(proposedPeriod.startUnix, $0[0]) < min(proposedPeriod.endUnix + 1, $0[1])
            }) { continue }
            let period = edit == nil
                ? protectingObservedOnset(proposedPeriod, previous: previous, samples: samples,
                    classificationCalendar: classificationCalendar)
                : proposedPeriod
            let start = edit?.first ?? period.startUnix
            let end = edit?.last ?? (period.endUnix + 1)
            guard seen.insert("\(start):\(end)").inserted else { continue }
            let zone = recordedTimezone(for: period, previous: previous, fallback: calendar.timeZone.identifier)
            let resolved = cache?.night(samples: samples, period: period, correctedTimes: edit, timezoneIdentifier: zone)
            results.append(resolved?.0 ?? make(samples: samples, period: period, correctedTimes: edit, timezoneIdentifier: zone))
            progress?(results.count, ordered.count, resolved?.1 ?? false)
        }
        return results.sorted { $0.endUnix < $1.endUnix }
    }

    /// Source authority is admitted by BandLink, not inferred from a cached
    /// confirmed ID. This helper only changes an exact, completely restageable
    /// same-onset window. No detector threshold, stage recipe or edit is changed.
    enum ConfirmedWakeRestage {
        case unchanged
        case restaged(SleepSession)
        case provisional(SleepSession)
        case insufficientCurrentEvidence
    }

    static func validConfirmedWakeBounds(_ session: SleepSession) -> Bool {
        guard session.version == algorithmVersion, !session.isEdited,
              session.sourceStartUnix == session.startUnix,
              session.sourceEndUnix == session.endUnix,
              session.startUnix > 0, session.endUnix > session.startUnix,
              session.endUnix <= Int(UInt32.max) + 1,
              session.endUnix - session.startUnix <= 24 * 3600,
              let zone = session.timezoneIdentifier, TimeZone(identifier: zone) != nil else {
            return false
        }
        if let wake = session.resumptionWakeUnix {
            return session.startUnix < wake && wake < session.endUnix
        }
        return true
    }

    static func sameConfirmedWakeBounds(_ a: SleepSession, _ b: SleepSession) -> Bool {
        validConfirmedWakeBounds(a) && validConfirmedWakeBounds(b)
            && a.startUnix == b.startUnix && a.endUnix == b.endUnix
            && a.sourceStartUnix == b.sourceStartUnix && a.sourceEndUnix == b.sourceEndUnix
            && a.timezoneIdentifier == b.timezoneIdentifier && a.resumptionWakeUnix == b.resumptionWakeUnix
    }

    static func restagingConfirmedWake(
        authority old: SleepSession?, previous: [SleepSession], fresh: [SleepSession],
        samples: [V18Sample], overrides: [String: [Int]],
        classificationCalendar: Calendar = .current
    ) -> ConfirmedWakeRestage {
        guard let old, validConfirmedWakeBounds(old), old.isComplete,
              old.classification(in: classificationCalendar) == .overnight,
              SleepCorrectionStore.times(for: old.sourcePeriod, overrides: overrides) == nil else {
            return .unchanged
        }
        let overlapping = fresh.filter {
            max($0.startUnix, old.startUnix) < min($0.endUnix, old.endUnix)
        }
        guard overlapping.count == 1, let proposed = overlapping.first,
              !proposed.isEdited, proposed.endUnix >= old.endUnix else { return .unchanged }
        guard validConfirmedWakeBounds(proposed),
              SleepCorrectionStore.times(for: proposed.sourcePeriod, overrides: overrides) == nil,
              proposed.startUnix == old.startUnix, proposed.sourceStartUnix == old.sourceStartUnix,
              proposed.timezoneIdentifier == old.timezoneIdentifier,
              let first = samples.first?.unix, let last = samples.last?.unix,
              zip(samples, samples.dropFirst()).allSatisfy({ $0.0.unix < $0.1.unix })
        else { return .insufficientCurrentEvidence }
        let cal = SleepReliabilityV5.wakeDayCalendar(for: old, fallback: classificationCalendar)
        guard cal.isDate(Date(timeIntervalSince1970: Double(old.endUnix - 1)),
                         inSameDayAs: Date(timeIntervalSince1970: Double(proposed.endUnix - 1))) else {
            return .insufficientCurrentEvidence
        }
        // Exactly the existing canonical positive tail evidence. A new
        // corroborated resumption near the old wake is not a rejected tail.
        let tail = samples.filter {
            $0.unix >= old.endUnix && $0.unix < proposed.endUnix
                && $0.wearing && $0.sleepState == 2
                && (35...220).contains($0.heartRate)
                && ($0.dynamicAccelG.map { $0.isFinite && $0 >= 0 && $0 <= 0.015 } ?? false)
        }
        if Hrv.contiguousRuns(tail).contains(where: { $0.count >= 300 }) {
            return .unchanged
        }
        if proposed.startUnix <= old.endUnix - 20 * 60,
           let wake = proposed.resumptionWakeUnix,
           SleepCorrectionStore.sourceDistance(wake, old.endUnix, toleranceS: 3 * 60) != nil {
            return .unchanged
        }
        // Do not choose between competing prior nights, source windows or an
        // unrelated resumption. The legacy lane remains independently gated.
        let overlappingPrior = previous.filter {
            max($0.startUnix, old.startUnix) < min($0.endUnix, old.endUnix)
            || max($0.sourceStartUnix, old.startUnix) < min($0.sourceEndUnix ?? $0.endUnix, old.endUnix)
        }
        guard proposed.resumptionWakeUnix == old.resumptionWakeUnix,
              overlappingPrior.count == 1, let prior = overlappingPrior.first,
              sameConfirmedWakeBounds(prior, old) else {
            return .insufficientCurrentEvidence
        }
        // A genuinely fresh same-bound complete evaluation already took the
        // ordinary lane; no new hold is needed. Incomplete same-bound inputs
        // must not masquerade as previously validated stages via retention.
        if proposed.endUnix == old.endUnix, proposed.isComplete,
           first <= old.startUnix, last >= old.endUnix - 1 { return .unchanged }
        var period = old.sourcePeriod
        period.resumptionWakeUnix = old.resumptionWakeUnix
        let refreshed = make(samples: samples, period: period, timezoneIdentifier: old.timezoneIdentifier)
        guard validConfirmedWakeBounds(refreshed),
              refreshed.lifecycleID == old.lifecycleID,
              refreshed.startUnix == old.startUnix, refreshed.endUnix == old.endUnix,
              refreshed.resumptionWakeUnix == old.resumptionWakeUnix else {
            return .insufficientCurrentEvidence
        }
        // Missing current coverage or an unstageable evaluation never returns
        // stale stages or lets the confirmed wake expand just because its tail
        // is quiet. Keep the actual fresh value separate and explicitly pending.
        guard proposed.isComplete, first <= old.startUnix, last >= proposed.endUnix - 1,
              refreshed.isComplete else { return .provisional(refreshed) }
        return .restaged(refreshed)
    }

    /// The accepted worker's current evaluation may be incomplete. Generic
    /// retention can preserve an old complete result, but the held evaluation
    /// lane must publish the freshly evaluated value and keep the validated
    /// stages separately. Ambiguous overlapping sessions remain a rejection.
    static func retainingHeldEvaluation(_ retained: [SleepSession], held: SleepSession,
                                        requiresPending: Bool) -> [SleepSession]? {
        guard validConfirmedWakeBounds(held) else { return nil }
        let overlaps = retained.indices.filter {
            max(retained[$0].startUnix, held.startUnix) < min(retained[$0].endUnix, held.endUnix)
        }
        guard overlaps.count == 1, let index = overlaps.first else { return nil }
        if retained[index] == held { return retained }
        guard requiresPending, sameConfirmedWakeBounds(retained[index], held) else { return nil }
        var corrected = retained
        corrected[index] = held
        return corrected
    }

    /// A complete-looking retained tail is not a newly measured full night.
    /// Preserve the saved canonical window/result unless all of it can be reanalyzed,
    /// or the user explicitly changed its bounds.
    static func retainingUncovered(
        previous: [SleepSession], fresh: [SleepSession], coverageStart: Int?, coverageEnd: Int?,
        samples: [V18Sample] = [], overrides: [String: [Int]] = [:],
        cache: HistoryAnalysisCache? = nil,
        upgradeReconcile: Bool = false,
        classificationCalendar: Calendar = .current
    ) -> [SleepSession] {
        // No archive coverage must not erase a previously saved canonical night.
        guard let first = coverageStart, let last = coverageEnd else {
            // Preserve saved nights while accepting genuinely new, non-overlapping
            // sessions. No coverage is not evidence that either night vanished.
            var retained = previous.map { old -> SleepSession in
                let corrected = SleepCorrectionStore.times(for: old.sourcePeriod, overrides: overrides)
                guard let corrected,
                      corrected[0] != old.startUnix || corrected[1] != old.endUnix else { return old }
                // A new manual correction must take effect even if the archive
                // has no samples. The resulting stages remain explicitly unknown.
                return make(samples: samples, period: old.sourcePeriod, correctedTimes: corrected, timezoneIdentifier: old.timezoneIdentifier)
            }
            for candidate in fresh where !retained.contains(where: {
                max($0.startUnix, candidate.startUnix) < min($0.endUnix, candidate.endUnix)
            }) {
                retained.append(candidate)
            }
            return retained.sorted { $0.endUnix < $1.endUnix }
        }
        var result = fresh
        let latestPrevious = previous.max { $0.endUnix < $1.endUnix }
        // Algorithm upgrades invalidate calculation caches, not saved history.
        // Keep older canonical windows/edits until their full data can be staged.
        for old in previous {
            let source = old.sourcePeriod
            let sourceEnd = source.endUnix + 1
            let savedEdit = SleepCorrectionStore.times(for: source, overrides: overrides)
            let editedBoundsChanged = savedEdit.map { $0[0] != old.startUnix || $0[1] != old.endUnix } ?? false
            if upgradeReconcile {
                if SleepUpgradeReconciliation.shouldReplaceCachedSessionDuringUpgrade(
                    old: old, savedEdit: savedEdit, fresh: fresh,
                    coverageStart: first, coverageEnd: last, classificationCalendar: classificationCalendar
                ) {
                    continue
                }
                if SleepUpgradeReconciliation.shouldDemoteStaleIncompleteSession(
                    old: old, savedEdit: savedEdit, fresh: fresh, samples: samples
                ) != nil {
                    continue
                }
            }
            // A manually edited canonical night is authoritative even when
            // a later BLE replay covers the entire old interval. Only an
            // explicit newly saved correction may change its bounds.
            let unsupportedExtension = fresh.contains { candidate in
                guard candidate.startUnix < old.endUnix, old.startUnix < candidate.endUnix,
                      candidate.endUnix > old.endUnix, !candidate.isEdited else { return false }
                // A quiet or unknown-state tail is not proof of resumed sleep.
                // Require five continuous minutes of positive band sleep(2)
                // evidence before changing a previously saved wake boundary.
                // This prevents algorithm upgrades and BLE replays from
                // silently extending the canonical session on relaunch.
                let tail = samples.filter {
                    $0.unix >= old.endUnix && $0.unix < candidate.endUnix
                        && $0.wearing && $0.sleepState == 2
                        && (35...220).contains($0.heartRate)
                        && ($0.dynamicAccelG.map { $0.isFinite && $0 >= 0 && $0 <= 0.015 } ?? false)
                }
                if Hrv.contiguousRuns(tail).contains(where: { $0.count >= 300 }) { return false }
                // Late packets may shift the provisional wake within the
                // observed interruption. Match the detector's corroborated
                // interruption, rather than re-anchoring its minute grid to the old end.
                guard first <= old.startUnix, last >= candidate.endUnix - 1,
                      candidate.startUnix <= old.endUnix - 20 * 60,
                      let wake = candidate.resumptionWakeUnix else { return true }
                return SleepCorrectionStore.sourceDistance(wake, old.endUnix, toleranceS: 3 * 60) == nil
            }
            // An upgrade can measure a later onset even when we cannot move
            // the saved wake. Restage the intersection instead of letting an
            // unsupported short wake extension restore the entire old prefix.
            if unsupportedExtension, old.version < algorithmVersion,
               !old.isEdited, savedEdit == nil, first <= old.startUnix, last >= old.endUnix - 1,
               let candidate = fresh.first(where: {
                   !$0.isEdited && $0.isComplete && $0.startUnix > old.startUnix
                       && old.endUnix - $0.startUnix >= SleepDetect.minSleepS
                       && $0.endUnix > old.endUnix && $0.endUnix - old.endUnix <= 3 * 60
               }) {
                let window = SleepPeriod(startUnix: candidate.startUnix, endUnix: old.endUnix - 1,
                                         quietFraction: 0, meanHR: 0, wakeEvents: 0)
                let rebuilt = cache?.night(samples: samples, period: window, correctedTimes: nil, timezoneIdentifier: old.timezoneIdentifier).0
                    ?? make(samples: samples, period: window, timezoneIdentifier: old.timezoneIdentifier)
                if rebuilt.isComplete {
                    result.removeAll {
                        max($0.startUnix, old.startUnix) < min($0.endUnix, old.endUnix)
                    }
                    result.append(rebuilt)
                    continue
                }
            }
            // Archive endpoints do not prove usable data throughout a night.
            // An empty/partial detector result is not evidence that a previously
            // complete recorded session vanished after a recipe upgrade.
            // Any overlapping, completely staged fresh session is a reliable
            // replacement, whatever its duration: a correctly recalculated
            // shorter night (full HR coverage, every epoch classified) must be
            // able to replace an incorrect longer cached one. Manual
            // corrections are protected separately below via isEdited and
            // the saved-correction lookup, never by a duration ratio.
            let missingReliableReplacement = old.isComplete && !fresh.contains {
                $0.isComplete && max($0.startUnix, old.startUnix) < min($0.endUnix, old.endUnix)
            }
            // Some persisted sessions carry isEdited without a corresponding
            // authoritative correction. Do not freeze such a stale wake boundary
            // when late BLE history provides >=5 minutes of consecutive, on-wrist
            // firmware-confirmed sleep and a newer detector candidate.
            // Explicit saved corrections remain authoritative.
            let confirmedLateExtension = savedEdit == nil && old.isEdited && fresh.contains { candidate in
                guard !candidate.isEdited, first <= old.startUnix, last >= candidate.endUnix - 1,
                      candidate.startUnix <= old.endUnix - 5 * 60,
                      candidate.endUnix > old.endUnix else { return false }
                let tail = samples.filter {
                    $0.unix >= old.endUnix && $0.unix < candidate.endUnix
                        && $0.wearing && $0.sleepState == 2
                        && (35...220).contains($0.heartRate)
                }
                return Hrv.contiguousRuns(tail).contains { $0.count >= 300 }
            }
            if confirmedLateExtension { continue }
            guard old.isEdited || editedBoundsChanged || unsupportedExtension || missingReliableReplacement
                    || first > old.startUnix || last < old.endUnix - 1 else { continue }
            // Keep intersecting source windows and the latest saved night, not a growing archive.
            guard (source.startUnix <= last && first < sourceEnd)
                    || old == latestPrevious else { continue }
            // A changed edit remains applicable even if its selected window no longer overlaps raw data.
            if editedBoundsChanged, let savedEdit {
                let updated = make(samples: samples, period: source, correctedTimes: savedEdit, timezoneIdentifier: old.timezoneIdentifier)
                result.removeAll {
                    max($0.startUnix, source.startUnix) < min($0.endUnix, sourceEnd)
                        || max($0.startUnix, updated.startUnix) < min($0.endUnix, updated.endUnix)
                }
                result.append(updated)
                continue
            }
            let changedEdit = fresh.contains {
                $0.isEdited && ($0.startUnix != old.startUnix || $0.endUnix != old.endUnix)
                    && ($0.sourceStartUnix == old.sourceStartUnix
                        || max($0.startUnix, source.startUnix) < min($0.endUnix, sourceEnd))
            }
            guard !changedEdit else { continue }
            // Preserve the user's bounds, not stale measurements. An edit made
            // before the BLE archive finishes can have incomplete (or older)
            // stages. Once the whole edited window can be staged, refresh those
            // measurements without letting detector drift change the edit.
            var retained = old
            if old.isEdited, first <= old.startUnix, last >= old.endUnix - 1 {
                let times = [old.startUnix, old.endUnix]
                let refreshed = cache?.night(samples: samples, period: source, correctedTimes: times, timezoneIdentifier: old.timezoneIdentifier).0
                    ?? make(samples: samples, period: source, correctedTimes: times, timezoneIdentifier: old.timezoneIdentifier)
                // A partial replay must never erase a previously measured night.
                if refreshed.isComplete { retained = refreshed }
            }
            result.removeAll {
                max($0.startUnix, old.startUnix) < min($0.endUnix, old.endUnix)
                    || (old.isEdited && max($0.startUnix, source.startUnix) < min($0.endUnix, sourceEnd))
            }
            result.append(retained)
        }
        return result.sorted { $0.endUnix < $1.endUnix }
    }

    static func make(
        samples: [V18Sample], period: SleepPeriod, correctedTimes: [Int]? = nil,
        timezoneIdentifier: String? = TimeZone.current.identifier
    ) -> SleepSession {
        let times = SleepCorrectionStore.validated(correctedTimes)
        let start = times?.first ?? period.startUnix
        let end = times?.last ?? (period.endUnix + 1)
        let window = SleepPeriod(
            startUnix: start, endUnix: end - 1, quietFraction: period.quietFraction,
            meanHR: period.meanHR, wakeEvents: period.wakeEvents
        )
        let night = samples.filter { start <= $0.unix && $0.unix < end }
        var bySecond: [Int: V18Sample] = [:]
        for sample in night where sample.wearing && (35...220).contains(sample.heartRate) {
            if let old = bySecond[sample.unix], old.rrIntervalsMS.count >= sample.rrIntervalsMS.count { continue }
            bySecond[sample.unix] = sample
        }
        var buckets: [Int: [Double]] = [:]
        for sample in bySecond.values {
            buckets[sample.unix / 60, default: []].append(Double(sample.heartRate))
        }
        let hr = buckets.keys.sorted().map {
            SleepHRPoint(unix: max(start, $0 * 60), bpm: Stats.mean(buckets[$0]!))
        }
        // Count sustained movement episodes, not individual noisy one-second edges.
        // These are diagnostic bouts, NOT verified awakenings or awake subtraction.
        var movingSeconds: [Int: Int] = [:]
        for sample in bySecond.values {
            guard let accel = sample.dynamicAccelG, accel.isFinite,
                  accel > SleepDetect.quietAccelG else { continue }
            movingSeconds[(sample.unix - start) / 30, default: 0] += 1
        }
        let movingEpochs = movingSeconds.keys.filter { (movingSeconds[$0] ?? 0) >= 15 }.sorted()
        var bouts = 0
        var previous: Int?
        for epoch in movingEpochs {
            if let prev = previous {
                if epoch - prev > 4 { bouts += 1 }
            } else {
                bouts += 1
            }
            previous = epoch
        }
        return SleepSession(
            version: algorithmVersion, sourceStartUnix: period.startUnix,
            startUnix: start, endUnix: end,
            staging: SleepStager.stage(samples: night, period: window),
            heartRate: hr, movementBouts: bouts, isEdited: times != nil,
            sourceEndUnix: period.endUnix + 1,
            bandSleepConfirmed: Hrv.contiguousRuns(night.filter {
                $0.wearing && (35...220).contains($0.heartRate) && $0.sleepState == 2
            }).contains { $0.count >= 300 }, timezoneIdentifier: timezoneIdentifier,
            resumptionWakeUnix: times == nil ? period.resumptionWakeUnix : nil
        )
    }
}

/// Existing saved corrections are bed/wake instants, with an EXCLUSIVE wake.
/// Recover a correction after a detector-onset change only for the same night.
enum SleepCorrectionStore {
    static let defaultsKey = "strap.sleep.time.corrections.v1"
    static func validated(_ times: [Int]?) -> [Int]? {
        guard let times, times.count == 2, times[0] > 0,
              times[1] > times[0], times[1] - times[0] <= 24 * 3600 else { return nil }
        return times
    }
    /// Corrupt or legacy override keys must never overflow Int distance arithmetic.
    static func sourceDistance(_ source: Int, _ start: Int, toleranceS: Int = 6 * 3600) -> Int? {
        let (distance, overflow) = source.subtractingReportingOverflow(start)
        guard !overflow, distance != Int.min else { return nil }
        let magnitude = abs(distance)
        return magnitude <= toleranceS ? magnitude : nil
    }
    /// Editors may remain open while a BLE sync moves the automatic bounds.
    /// Compare Save with the bounds shown to the user when they opened it.
    struct EditorSnapshot {
        let period: SleepPeriod
        let displayed: [Int]

        func matches(_ current: EditorSnapshot) -> Bool {
            period.startUnix == current.period.startUnix && period.endUnix == current.period.endUnix
                && displayed == current.displayed
        }

        func canSave(_ times: [Int], current: EditorSnapshot) -> Bool {
            matches(current) && times != displayed
        }
    }

    /// Saving a recovered edit replaces its aliases instead of creating another night.
    static func saving(
        _ times: [Int], for period: SleepPeriod, overrides: [String: [Int]],
        competingPeriods: [SleepPeriod] = []
    ) -> [String: [Int]] {
        guard let times = validated(times) else { return overrides }
        // Merely saving an unchanged automatic window must not freeze an
        // archive-frontier candidate before the rest of the night arrives.
        // A changed bound or an existing edit remains authoritative.
        if self.times(for: period, overrides: overrides) == nil,
           times == [period.startUnix, period.endUnix + 1] { return overrides }
        var result = removing(for: period, overrides: overrides, competingPeriods: competingPeriods)
        result[String(period.startUnix)] = times
        return result
    }

    private static func overlaps(_ a: [Int], _ b: [Int]) -> Bool {
        let overlap = min(a[1], b[1]) - max(a[0], b[0])
        return overlap > 0 && overlap * 2 >= min(a[1] - a[0], b[1] - b[0])
    }

    static func coversSourceWindow(_ period: SleepPeriod, with rows: [V18Sample]) -> Bool {
        guard let first = rows.first, let last = rows.last,
              first.unix <= period.startUnix, last.unix >= period.endUnix else { return false }
        let wornSeconds = Set(rows.lazy.filter {
            period.startUnix <= $0.unix && $0.unix <= period.endUnix
                && $0.wearing && (35...220).contains($0.heartRate)
        }.map(\.unix)).count
        return wornSeconds * 2 >= period.durationS
    }

    static func matchDistance(source: Int, times: [Int], period: SleepPeriod) -> Int? {
        guard let distance = sourceDistance(source, period.startUnix),
              distance == 0 || overlaps([period.startUnix, period.endUnix + 1], times) else { return nil }
        return distance
    }

    /// Explicit reset removes aliases owned by the selected night.
    static func removing(for period: SleepPeriod, overrides: [String: [Int]],
                         competingPeriods: [SleepPeriod] = []) -> [String: [Int]] {
        let sourceBounds = [period.startUnix, period.endUnix + 1]
        let reference = times(for: period, overrides: overrides) ?? sourceBounds
        return overrides.filter { key, value in
            guard let source = Int(key), let existing = validated(value),
                  sourceDistance(source, period.startUnix, toleranceS: 450 * 60) != nil else { return true }
            if source == period.startUnix { return false }
            guard overlaps(reference, existing) || overlaps(sourceBounds, existing) else { return true }
            let ownDistance = sourceDistance(source, period.startUnix) ?? Int.max
            let otherOwnsCorrection = competingPeriods.contains { other in
                guard other.startUnix != period.startUnix,
                      let distance = matchDistance(source: source, times: existing, period: other) else { return false }
                // A replay can report a shifted detector window for the same
                // substantially overlapping edit. Such a window is an alias,
                // while a separate, disjoint edit can still have its own source.
                let otherBounds = [other.startUnix, other.endUnix + 1]
                if overlaps(reference, existing), overlaps(sourceBounds, otherBounds) { return false }
                // Respect the same earliest-end tie break as makeAll.
                return distance < ownDistance || (distance == ownDistance && other.endUnix <= period.endUnix)
            }
            // Beyond the lookup radius, remove only an alias that also
            // substantially overlaps the selected corrected window.
            return otherOwnsCorrection || (ownDistance == Int.max && !overlaps(reference, existing))
        }
    }

    static func times(for period: SleepPeriod, overrides: [String: [Int]]) -> [Int]? {
        if let exact = validated(overrides[String(period.startUnix)]) { return exact }
        let candidates = overrides.compactMap { key, value -> (Int, [Int])? in
            guard let source = Int(key), let times = validated(value),
                  let distance = matchDistance(source: source, times: times, period: period) else { return nil }
            return (distance, times)
        }
        // Dictionary iteration order is undefined. Equal-distance aliases must
        // resolve identically across app launches and archive refreshes.
        return candidates.sorted {
            if $0.0 != $1.0 { return $0.0 < $1.0 }
            if $0.1[0] != $1.1[0] { return $0.1[0] < $1.1[0] }
            return $0.1[1] < $1.1[1]
        }.first?.1
    }
}

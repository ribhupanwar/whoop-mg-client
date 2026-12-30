import Foundation

/// A fresh, deliberately unscored evaluation and its immutable last validated
/// result. The validated value is historical evidence, never a scoring input.
struct ProvisionalHeldWakeEvaluation: Codable, Equatable {
    let sourceToken: String
    let validated: SleepSession
    let current: SleepSession
    let lastValidatedDay: DayMetrics?

    func matchesCurrent(_ session: SleepSession) -> Bool {
        // An exact current lifecycle remains pending even if optional record
        // metadata is corrupt. The separate authority check requires full equality.
        !session.isEdited && session.lifecycleID == current.lifecycleID
    }

    var isValid: Bool { isValid(calendar: .current) }

    func isValid(calendar: Calendar) -> Bool {
        !sourceToken.isEmpty && SleepSession.sameConfirmedWakeBounds(validated, current)
            && validated.isComplete && validated.classification(in: calendar) == .overnight
            && (lastValidatedDay.map { Self.qualifiedDay($0, for: validated, calendar: calendar) } ?? true)
    }

    static func masksDay(_ day: DayMetrics, primaryPendingDays: Set<String>, pendingSessions: [SleepSession]) -> Bool {
        primaryPendingDays.contains(day.dateKey) || pendingSessions.contains {
            $0.startUnix > 0 && $0.endUnix > $0.startUnix
                && day.sleepStartUnix == $0.startUnix && day.sleepEndUnix == $0.endUnix - 1
        }
    }

    static func maskingDays(_ days: [DayMetrics], primaryPendingDays: Set<String>, pendingSessions: [SleepSession]) -> [DayMetrics] {
        days.map { masksDay($0, primaryPendingDays: primaryPendingDays, pendingSessions: pendingSessions)
            ? $0.awaitingHeldWakeEvaluation() : $0 }
    }

    static func shouldPersistMorningProjection(summaryChanged: Bool, hasPendingSessions: Bool, projectionChanged: Bool) -> Bool {
        summaryChanged || (hasPendingSessions && projectionChanged)
    }

    static func acceptsQualifiedLatestPublication(currentSessionID: String?, presentedSessionID: String?,
        currentDateKey: String, presentedDateKey: String, currentPending: Bool, presentedPending: Bool,
        sourceAndArchiveMatch: Bool, generationMatch: Bool) -> Bool {
        guard let currentSessionID, !currentSessionID.isEmpty else { return false }
        return presentedSessionID == currentSessionID && presentedDateKey == currentDateKey
            && !currentPending && !presentedPending && sourceAndArchiveMatch && generationMatch
    }

    static func qualifiedDay(_ day: DayMetrics, for session: SleepSession,
                             calendar: Calendar = .current) -> Bool {
        guard SleepSession.validConfirmedWakeBounds(session), session.isComplete,
              let primaryHours = session.asleepHours, primaryHours.isFinite, primaryHours >= 0,
              day.state == "sleep", day.sleepDurationReliable == true,
              day.sleepHours.isFinite, day.sleepHours >= 0,
              day.sleepStartUnix == session.startUnix, day.sleepEndUnix == session.endUnix - 1,
              day.dateKey == JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(session.endUnix - 1)),
                  calendar: SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)) else { return false }
        // The daily aggregate can include qualified naps, but it cannot be
        // smaller than its own primary night (apart from FP arithmetic noise).
        return day.sleepHours >= primaryHours || primaryHours - day.sleepHours <= 4 * max(primaryHours.ulp, day.sleepHours.ulp)
    }
}

/// Everything the UI can show from one captured sample window. Computed once
/// per capture so screens read plain values instead of re-deriving metrics.
struct CaptureSummary: Codable, Equatable {
    let sampleCount: Int
    let wearingCount: Int
    let firstUnix: Int?
    let lastUnix: Int?
    let spanSeconds: Int
    let lastHeartRate: Int?
    let heartRateMin: Int?
    let heartRateMax: Int?
    let heartRateMean: Double?
    /// Per-minute means of on-wrist heart rate, in chronological order.
    let heartRateSeries: [Double]
    let restingHeartRate: Double?
    let hrv: HrvResult
    let hrvWindowSeconds: Int
    let respiration: RespRate
    let spo2: Spo2Summary
    let sleepPeriods: [SleepPeriod]
    /// Four-class estimate for the most recent detected period. Nil on
    /// captures stored before staging existed; a refusal arrives as a reason,
    /// not as fabricated light sleep.
    var sleepStaging: SleepStaging?
    /// Versioned, window-bound results; nil on older saved captures.
    var sleepSessions: [SleepSession]? = nil
    // Optional on every snapshot written before held-window evaluation existed.
    var provisionalHeldWakeEvaluations: [ProvisionalHeldWakeEvaluation]? = nil

    private func heldRecords(matching session: SleepSession) -> [ProvisionalHeldWakeEvaluation] {
        (provisionalHeldWakeEvaluations ?? []).filter {
            $0.matchesCurrent(session)
        }
    }

    var provisionalHeldWakeSessions: [SleepSession] {
        (sleepSessions ?? []).filter { !heldRecords(matching: $0).isEmpty }
    }

    var provisionalHeldWakeSessionIDs: Set<String> {
        Set(provisionalHeldWakeSessions.map(\.lifecycleID))
    }

    /// Matching lifecycle remains pending even if a decoded/refined active
    /// start disagrees. Protect the exact old valid linked bounds as well as
    /// the active bounds, but never borrow an unrelated record or its alias.
    var provisionalHeldWakeBoundSessions: [SleepSession] { provisionalHeldWakeBoundSessions(calendar: .current) }

    func provisionalHeldWakeBoundSessions(calendar: Calendar) -> [SleepSession] {
        let active = provisionalHeldWakeSessions
        let linked = (provisionalHeldWakeEvaluations ?? []).filter { record in
            record.isValid(calendar: calendar) && active.contains(where: record.matchesCurrent)
        }
        return active + linked.map(\.validated)
    }

    var latestHeldWakeEvaluationPending: Bool { latestHeldWakeEvaluationPending(calendar: .current) }

    func latestHeldWakeEvaluationPending(calendar: Calendar) -> Bool {
        latestSleepSession(calendar: calendar).map { !heldRecords(matching: $0).isEmpty } ?? false
    }

    func heldWakeAuthoritySubject(sourceToken: String, calendar: Calendar = .current)
        -> (validated: SleepSession, current: SleepSession)? {
        guard !sourceToken.isEmpty,
              (sleepSessions ?? []).allSatisfy({ $0.startUnix > 0 && $0.endUnix > $0.startUnix && $0.endUnix <= Int(UInt32.max) + 1 }),
              let current = latestSleepSession(calendar: calendar), SleepSession.validConfirmedWakeBounds(current) else { return nil }
        let matches = heldRecords(matching: current)
        if matches.isEmpty { return current.isComplete ? (current, current) : nil }
        guard matches.count == 1, let record = matches.first, record.isValid(calendar: calendar),
              record.sourceToken == sourceToken, record.current == current else { return nil }
        return (record.validated, current)
    }

    func latestValidatedHeldWakeEvaluation(sourceToken: String, calendar: Calendar = .current) -> ProvisionalHeldWakeEvaluation? {
        guard let current = latestSleepSession(calendar: calendar) else { return nil }
        let matches = heldRecords(matching: current)
        guard matches.count == 1, let record = matches.first, record.isValid(calendar: calendar),
              record.sourceToken == sourceToken, record.current == current else { return nil }
        return record
    }

    /// Only actual active sessions supply aliases. A malformed record may
    /// keep its individual lifecycle pending, but never choose a calendar,
    /// replace an unrelated primary, or suppress another day's metrics.
    func heldEvaluationAffectedDayPrimaries(calendar: Calendar = .current,
                                           classificationCalendar: Calendar = .current) -> [String: SleepSession] {
        let pending = provisionalHeldWakeSessionIDs
        guard !pending.isEmpty else { return [:] }
        var currentGroups: [String: [SleepSession]] = [:]
        var recordedGroups: [String: [SleepSession]] = [:]
        var affected = Set<String>()
        for session in sleepSessions ?? [] where session.startUnix > 0 && session.endUnix > session.startUnix
            && session.endUnix <= Int(UInt32.max) + 1 {
            let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
            let currentKey = JournalStore.dayKey(for: wake, calendar: calendar)
            let recordedKey = JournalStore.dayKey(for: wake,
                calendar: SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar))
            currentGroups[currentKey, default: []].append(session)
            recordedGroups[recordedKey, default: []].append(session)
            if pending.contains(session.lifecycleID) {
                affected.insert(currentKey); affected.insert(recordedKey)
            }
        }
        // Canonical DayMetrics groups by the active calendar. Its actual
        // primary has priority over an alias from a different recorded zone.
        var primaries: [String: SleepSession] = [:]
        for key in affected {
            primaries[key] = DailyAnalysis.primaryNight(currentGroups[key] ?? recordedGroups[key] ?? [],
                classificationCalendar: classificationCalendar)
        }
        return primaries
    }

    func provisionalHeldWakeDayKeys(calendar: Calendar = .current,
                                    classificationCalendar: Calendar = .current) -> Set<String> {
        let pending = provisionalHeldWakeSessionIDs
        return Set(heldEvaluationAffectedDayPrimaries(calendar: calendar,
            classificationCalendar: classificationCalendar).compactMap { key, primary in
            pending.contains(primary.lifecycleID) ? key : nil
        })
    }

    var provisionalHeldWakeDayKeys: Set<String> { provisionalHeldWakeDayKeys() }

    /// Preserve historical provenance unless a demonstrably fresh, complete
    /// evaluation of the exact night has qualified. Retention alone is not
    /// evidence of a completed evaluation; invalid/duplicate records cannot
    /// authorize a score or another held-window derivation.
    mutating func reconcileHeldWakeEvaluations(previous: CaptureSummary?, sourceToken: String?,
        authority: SleepSession?, held: SleepSession?, requiresPending: Bool,
        freshlyEvaluated: [SleepSession], priorDays: [DayMetrics], samples: [V18Sample],
        calendar: Calendar = .current) {
        var records = previous?.provisionalHeldWakeEvaluations ?? []
        if let sourceToken, !sourceToken.isEmpty, let authority, let held,
           SleepSession.sameConfirmedWakeBounds(authority, held), authority.isComplete,
           (sleepSessions ?? []).contains(held) {
            let matching = records.indices.filter { records[$0].matchesCurrent(held) }
            if requiresPending || !held.isComplete || latestSleepOnsetPending(calendar: calendar) || latestSleepWakePending(calendar: calendar) {
                if matching.isEmpty {
                    let previousQualified = previous?.latestSleepSession(calendar: calendar) == authority
                        && previous?.latestSleepPublicationPending(calendar: calendar) == false
                    let qualified = previousQualified
                        ? priorDays.filter { ProvisionalHeldWakeEvaluation.qualifiedDay($0, for: authority, calendar: calendar) } : []
                    records.append(.init(sourceToken: sourceToken, validated: authority, current: held,
                        lastValidatedDay: qualified.count == 1 ? qualified[0] : nil))
                } else if matching.count == 1, let index = matching.first,
                          records[index].isValid(calendar: calendar), records[index].sourceToken == sourceToken,
                          records[index].validated == authority {
                    let prior = records[index]
                    records[index] = .init(sourceToken: sourceToken, validated: prior.validated,
                        current: held, lastValidatedDay: prior.lastValidatedDay)
                }
            }
        }
        // A real new evaluation of the same held boundaries can change its
        // evidence without replacing the immutable prior validated result.
        if let sourceToken {
            for index in records.indices {
                let record = records[index]
                guard record.isValid(calendar: calendar), record.sourceToken == sourceToken,
                      records.filter({ $0.matchesCurrent(record.current) }).count == 1,
                      let evaluated = (sleepSessions ?? []).first(where: record.matchesCurrent),
                      freshlyEvaluated.contains(evaluated),
                      SleepSession.sameConfirmedWakeBounds(record.validated, evaluated) else { continue }
                records[index] = .init(sourceToken: sourceToken, validated: record.validated,
                    current: evaluated, lastValidatedDay: record.lastValidatedDay)
            }
        }
        // Current and historical lanes share this exact conservative gate.
        // A new source, an incomplete pass, retention from old coverage, or
        // ambiguous duplicate metadata must never drop the pending authority.
        if let sourceToken {
            let currentSessions = sleepSessions ?? []
            records = records.filter { record in
                guard record.isValid(calendar: calendar), record.sourceToken == sourceToken,
                      records.filter({ $0.matchesCurrent(record.current) }).count == 1,
                      let evaluated = currentSessions.first(where: record.matchesCurrent),
                      SleepSession.sameConfirmedWakeBounds(record.validated, evaluated),
                      record.current == evaluated, freshlyEvaluated.contains(evaluated), evaluated.isComplete,
                      samples.first.map({ $0.unix <= evaluated.startUnix }) == true,
                      samples.last.map({ $0.unix >= evaluated.endUnix - 1 }) == true else { return true }
                if requiresPending && held == evaluated { return true }
                if evaluated == latestSleepSession(calendar: calendar) {
                    return latestSleepOnsetPending(calendar: calendar) || latestSleepWakePending(calendar: calendar)
                }
                return !(evaluated.bandSleepConfirmed == true || SleepDetect.hasObservedSleepOnset(at: evaluated.startUnix, samples: samples))
                    || !SleepDetect.hasObservedFinalWake(after: evaluated.endUnix, samples: samples)
            }
        }
        provisionalHeldWakeEvaluations = records.isEmpty ? nil : records
        if latestHeldWakeEvaluationPending(calendar: calendar) { sleepStaging = nil }
    }

    var latestSleepSession: SleepSession? { latestSleepSession(calendar: .current) }

    /// Explicit snapshot for history workers; presentation callers retain
    /// current-calendar lookup through the computed property above.
    func latestSleepSession(calendar: Calendar) -> SleepSession? {
        Self.latestPrimaryOvernight(sleepSessions ?? [], calendar: calendar)
    }

    /// The archive frontier is a candidate boundary until later sensor data
    /// confirms wake. Keep the evidence tied to the exact canonical session.
    var confirmedWakeSessionID: String? = nil
    var confirmedOnsetSessionID: String? = nil

    var latestSleepOnsetPending: Bool { latestSleepOnsetPending(calendar: .current) }

    func latestSleepOnsetPending(calendar: Calendar) -> Bool {
        guard let session = latestSleepSession(calendar: calendar), !session.isEdited else { return false }
        return confirmedOnsetSessionID != session.lifecycleID
    }

    var latestSleepPublicationPending: Bool { latestSleepPublicationPending(calendar: .current) }

    func latestSleepPublicationPending(calendar: Calendar) -> Bool {
        latestSleepOnsetPending(calendar: calendar) || latestSleepWakePending(calendar: calendar)
            || latestHeldWakeEvaluationPending(calendar: calendar)
    }

    var latestSleepWakePending: Bool { latestSleepWakePending(calendar: .current) }

    func latestSleepWakePending(calendar: Calendar) -> Bool {
        guard let session = latestSleepSession(calendar: calendar), !session.isEdited else { return false }
        return confirmedWakeSessionID != session.lifecycleID
    }

    var provisionalSleepSessionID: String? { provisionalSleepSessionID(calendar: .current) }

    func provisionalSleepSessionID(calendar: Calendar) -> String? {
        latestSleepPublicationPending(calendar: calendar) ? latestSleepSession(calendar: calendar)?.lifecycleID : nil
    }

    // Optional for summaries saved before pending history was tracked.
    var retainedPendingSleepIDs: Set<String>? = nil

    var unscoredSleepSessionIDs: Set<String> { unscoredSleepSessionIDs(calendar: .current) }

    func unscoredSleepSessionIDs(calendar: Calendar) -> Set<String> {
        var ids = retainedPendingSleepIDs ?? []
        ids.formUnion(provisionalHeldWakeSessionIDs)
        if let provisionalSleepSessionID = provisionalSleepSessionID(calendar: calendar) { ids.insert(provisionalSleepSessionID) }
        return ids
    }

    mutating func retainPendingSleepHistory(from previousIDs: Set<String>, samples: [V18Sample],
                                           calendar: Calendar = .current) {
        let pending = (sleepSessions ?? []).filter { session in
            guard !session.isEdited, previousIDs.contains(session.lifecycleID),
                  session.lifecycleID != latestSleepSession(calendar: calendar)?.lifecycleID else { return false }
            let onsetConfirmed = session.bandSleepConfirmed == true
                || SleepDetect.hasObservedSleepOnset(at: session.startUnix, samples: samples)
            return !onsetConfirmed || !SleepDetect.hasObservedFinalWake(after: session.endUnix, samples: samples)
        }
        retainedPendingSleepIDs = Set(pending.map(\.lifecycleID))
    }

    @discardableResult
    mutating func refreshLatestSleepBoundaryEvidence(
        samples: [V18Sample], priorOnset: String? = nil, priorWake: String? = nil,
        calendar: Calendar = .current
    ) -> SleepSession? {
        confirmedWakeSessionID = nil
        confirmedOnsetSessionID = nil
        guard let session = latestSleepSession(calendar: calendar), !session.isEdited else { return nil }
        if session.bandSleepConfirmed == true
            || SleepDetect.hasObservedSleepOnset(at: session.startUnix, samples: samples)
            || (session.matchesPreviouslyObservedOnset(priorOnset) && (firstUnix ?? 0) > session.startUnix) {
            confirmedOnsetSessionID = session.lifecycleID
        }
        if let firstUnix, firstUnix > session.endUnix, priorWake == session.lifecycleID {
            // Rolling analysis can age a confirmed wake out of raw coverage.
            confirmedWakeSessionID = priorWake
        } else if SleepDetect.hasObservedFinalWake(after: session.endUnix, samples: samples) {
            confirmedWakeSessionID = session.lifecycleID
            return session // Direct observation only; never an aged or manual ID.
        }
        return nil
    }

    static func latestPrimaryOvernight(_ sessions: [SleepSession], calendar: Calendar = .current) -> SleepSession? {
        let overnight = sessions.filter { $0.classification(in: calendar) == .overnight && $0.endUnix > $0.startUnix }
        guard let lastSession = overnight.max(by: { $0.endUnix < $1.endUnix }) else { return nil }
        let wakeCalendar = SleepReliabilityV5.wakeDayCalendar(for: lastSession, fallback: calendar)
        let lastWake = Date(timeIntervalSince1970: Double(lastSession.endUnix - 1))
        let sameDay = sessions.filter {
            $0.endUnix > $0.startUnix &&
            wakeCalendar.isDate(Date(timeIntervalSince1970: Double($0.endUnix - 1)), inSameDayAs: lastWake)
        }
        return DailyAnalysis.primaryNight(sameDay, classificationCalendar: calendar)
    }
    let activities: [ActivitySession]
    /// Awake 5-minute stress share against the awake baseline. nil when the
    /// capture predates the baseline or the field (older persisted summary).
    var awakeStress: StressSplit?
    /// Same, with detected workout windows removed.
    var outsideWorkoutStress: StressSplit?
    /// Per-window awake stress series for the through-the-day chart. nil until
    /// the awake baseline unlocks or on summaries stored before this field.
    var stressSeries: [StressPoint]?
    /// Stress Engine V2 hybrid HRV + HR result from the latest analysis pass.
    /// Runs alongside the protected StressWindows path; not a replacement.
    var stressEngineV2: StressEngineV2.Result?
    /// Versioned research report; optional so older snapshots still decode.
    var stressEngineV3: StressEngineV3.Report? = nil
    var stressCalibration: Baseline? = nil
    var incrementalHydrationSummary: DailyAnalysis.IncrementalArchiveSummary? = nil
    let skinTempMean: Double?
    let skinTempMin: Double?
    let skinTempMax: Double?
    let motionMeanG: Double?
    let steps: Int?
    /// Local 0-21 WHOOP-derived strain estimate; not yet device-validated.
    let strain: Double?

    static let empty = CaptureSummary(
        sampleCount: 0, wearingCount: 0, firstUnix: nil, lastUnix: nil,
        spanSeconds: 0, lastHeartRate: nil, heartRateMin: nil, heartRateMax: nil,
        heartRateMean: nil, heartRateSeries: [], restingHeartRate: nil,
        hrv: .empty, hrvWindowSeconds: 0,
        respiration: RespRate(breathsPerMinute: nil, reason: nil, beats: 0, windows: 0),
        spo2: Spo2Summary(pct: nil, readings: 0, saturated: 0, diagnostic: 0, reason: nil),
        sleepPeriods: [], sleepStaging: nil, activities: [], awakeStress: nil, outsideWorkoutStress: nil,
        stressSeries: nil, stressEngineV2: nil,
        skinTempMean: nil, skinTempMin: nil,
        skinTempMax: nil, motionMeanG: nil, steps: nil, strain: nil
    )

    /// SQLite hydration already returns ascending timestamps. Share its buffer
    /// on the hot path and preserve stable timestamp ordering for external callers.
    fileprivate static func chronological(_ samples: [V18Sample]) -> [V18Sample] {
        if zip(samples, samples.dropFirst()).allSatisfy({ $0.0.unix <= $0.1.unix }) { return samples }
        return samples.sorted { $0.unix < $1.unix }
    }

    private struct SummaryStats {
        var count = 0
        var total = 0.0
        var minimum: Double?
        var maximum: Double?
        var mean: Double? { count == 0 ? nil : total / Double(count) }

        mutating func add(_ value: Double) {
            count += 1
            total += value
            minimum = min(minimum ?? value, value)
            maximum = max(maximum ?? value, value)
        }
    }

    static func make(
        samples: [V18Sample],
        sex: Sex,
        maxHR: Double?,
        awakeBaseline: Baseline? = nil,
        sleepCorrections: [String: [Int]] = [:],
        analysisCache: HistoryAnalysisCache? = nil,
        preparationProgress: ((HistoryProgress.Preparation) -> Void)? = nil,
        preparationTrace: ((HistoryProgress.Preparation, HistoryProgress.PreparationOutcome) -> Void)? = nil,
        sleepProgress: ((Int, Int, Bool) -> Void)? = nil,
        sleepTraceSink: SleepDetect.TraceSink? = nil,
        reuseStressCalibration: Bool = false,
        previousSleepSessions: [SleepSession] = [], sleepCalendar: Calendar = .current,
        classificationCalendar: Calendar = .current,
        reconcileConfirmedWake: (([SleepSession], [V18Sample]) -> [SleepSession])? = nil,
        priorDays: [DayMetrics] = [], liveRRRecords: [LiveRRRecord] = [],
        deferStressV2: Bool = false,
        deferStressWindows: Bool = false,
        shouldContinue: () -> Bool = { true }
    ) -> CaptureSummary {
        guard !samples.isEmpty else { return .empty }
        var trace = HistoryProgress.PreparationTrace(observe: preparationTrace)
        defer { trace.finish(.cancelled) }
        func begin(_ phase: HistoryProgress.Preparation) -> Bool {
            trace.begin(phase, shouldContinue: shouldContinue, progress: preparationProgress)
        }
        func end() -> Bool { trace.end(shouldContinue: shouldContinue) }
        guard begin(.sampleSummary) else { return .empty }
        let ordered = chronological(samples)
        var heartRate = SummaryStats()
        var temperature = SummaryStats()
        var motion = SummaryStats()
        var series: [Double] = []
        var minute: Int?
        var minuteSum = 0.0
        var minuteCount = 0
        var lastHeartRate: Int?
        for sample in ordered {
            if let accel = sample.dynamicAccelG { motion.add(accel) }
            guard sample.wearing else { continue }
            let bpm = Double(sample.heartRate)
            heartRate.add(bpm)
            lastHeartRate = sample.heartRate
            if let temp = sample.skinTempC, (20...43).contains(temp) { temperature.add(temp) }
            let bucket = sample.unix / 60
            if minute != bucket {
                if minuteCount > 0 { series.append(minuteSum / Double(minuteCount)) }
                minute = bucket
                minuteSum = 0
                minuteCount = 0
            }
            minuteCount += 1
            minuteSum += bpm
        }
        if minuteCount > 0 { series.append(minuteSum / Double(minuteCount)) }

        guard end(), begin(.restingHR) else { return .empty }
        let window = analysisCache?.exactWindowCheckpoint(samples: ordered, calendar: sleepCalendar,
                                                           shouldContinue: shouldContinue)
        func captureValue<Value: Codable>(_ metric: HistoryAnalysisCache.CaptureWindowMetric,
                                          _ compute: () -> Value) -> Value? {
            guard shouldContinue() else { return nil }
            if let analysisCache, let window {
                return analysisCache.captureWindowValue(metric, checkpoint: window,
                    shouldContinue: shouldContinue, compute: compute)
            }
            let value = compute()
            return shouldContinue() ? .some(value) : nil
        }
        // Preserve the original default parameters and computation order.
        // These raw-only phases have no dependency on the current sleep edit,
        // baseline, deleted activities, latest wake or live R-R state.
        struct RestingWindow: Codable {
            let result: HrvResult
            let windowSeconds: Int
        }
        guard let resting = captureValue(.restingHR, { Hrv.restingHeartRate(ordered) }),
              end(), begin(.restingHRV),
              let restingWindow = captureValue(.restingHRV, {
                  let value = Hrv.restingHRV(ordered)
                  return RestingWindow(result: value.result, windowSeconds: value.windowSeconds)
              }) else { return .empty }

        guard end(), begin(.sleepPeriods) else { return .empty }
        let periods: [SleepPeriod]
        if let analysisCache, let window {
            periods = analysisCache.sleepPeriods(samples: ordered, calendar: sleepCalendar,
                checkpoint: window, traceSink: sleepTraceSink, shouldContinue: shouldContinue).periods
        } else {
            periods = SleepDetect.detect(ordered, calendar: sleepCalendar, traceSink: sleepTraceSink)
        }
        guard end(), begin(.sleepSessions) else { return .empty }
        let detectedSessions = SleepSession.makeAll(samples: ordered, periods: periods, overrides: sleepCorrections,
                                            cache: analysisCache, progress: sleepProgress,
                                            previous: previousSleepSessions, calendar: sleepCalendar,
                                            classificationCalendar: classificationCalendar)
        let sessions: [SleepSession]
        if let reconcileConfirmedWake {
            guard shouldContinue() else { return .empty }
            sessions = reconcileConfirmedWake(detectedSessions, ordered)
        } else {
            sessions = detectedSessions
        }
        // Sleep duration, nightly biometrics and awake load must share the
        // canonical edited bounds. The measurements remain sensor-derived.
        let canonicalPeriods = sessions.map {
            SleepPeriod(startUnix: $0.startUnix, endUnix: $0.endUnix - 1,
                        quietFraction: 0, meanHR: 0, wakeEvents: $0.movementBouts)
        }
        guard end() else { return .empty }
        var strain: Double?
        if let maxHR, let resting, maxHR > resting {
            guard begin(.awakeStrain) else { return .empty }
            strain = WhoopDerivedStrain.score(ordered, excludingSleepPeriods: canonicalPeriods,
                                              restingHR: resting, maxHR: maxHR)
            guard end() else { return .empty }
        }

        guard begin(.steps),
              let steps = captureValue(.steps, { StepCounter.total(ordered) }),
              end(), begin(.activities) else { return .empty }
        let staging = latestPrimaryOvernight(sessions, calendar: classificationCalendar)?.staging ?? sessions.last?.staging
        let activities = ActivityDetect.detect(
            ordered, sleepPeriods: canonicalPeriods, restingHR: resting, maxHR: maxHR
        )
        let sleepWindows = canonicalPeriods.map { (start: $0.startUnix, end: $0.endUnix) }
        let workoutWindows = sleepWindows + activities.map { (start: $0.startUnix, end: $0.endUnix) }
        guard end() else { return .empty }
        if !deferStressWindows {
            guard begin(.stressWindows) else { return .empty }
        }
        let stressSeries = deferStressWindows ? [] : StressWindows.series(
            samples: ordered, baseline: awakeBaseline, excluded: sleepWindows
        )
        if !deferStressWindows {
            guard end() else { return .empty }
        }
        // Stress Engine V2: hybrid HRV + HR estimator alongside the protected
        // StressWindows path. Sleep windows excluded from awake split;
        // workout windows excluded from outside-workout split.
        guard shouldContinue() else { return .empty }
        // The full history coordinator can defer this until it has reconciled
        // the new daily calibration rows, avoiding an analysis of stale days.
        if !deferStressV2 {
            guard begin(.stressEngine) else { return .empty }
        }
        let stressEngineV2: StressEngineV2.Result? = deferStressV2 ? nil : StressEngineV2.build(
            samples: ordered,
            liveRecords: liveRRRecords,
            sleepWindows: sleepWindows,
            workoutWindows: workoutWindows,
            priorDays: priorDays,
            reuseCalibration: reuseStressCalibration
        )
        if !deferStressV2 {
            guard end() else { return .empty }
        }

        let firstUnix = ordered.first?.unix
        let lastUnix = ordered.last?.unix
        let span = firstUnix.flatMap { first in lastUnix.map { last in
            let (difference, overflow) = last.subtractingReportingOverflow(first)
            return overflow ? Int.max : max(0, difference)
        } } ?? 0

        guard begin(.respiration),
              let respiration = captureValue(.respiration, { Respiration.estimate(ordered) }),
              end(), begin(.oxygen),
              let oxygen = captureValue(.oxygen, { Recovery.spo2Summary(ordered) }),
              end() else { return .empty }
        if !deferStressWindows {
            guard begin(.stressShares) else { return .empty }
        }
        let awakeStress = deferStressWindows ? nil : StressWindows.share(
            samples: ordered, baseline: awakeBaseline, excluded: sleepWindows
        )
        guard shouldContinue() else { return .empty }
        let outsideWorkoutStress = deferStressWindows ? nil : StressWindows.share(
            samples: ordered, baseline: awakeBaseline, excluded: workoutWindows
        )
        if !deferStressWindows {
            guard end() else { return .empty }
        }
        guard begin(.boundaryEvidence) else { return .empty }
        var summary = CaptureSummary(
            sampleCount: ordered.count,
            wearingCount: heartRate.count,
            firstUnix: firstUnix,
            lastUnix: lastUnix,
            spanSeconds: span,
            lastHeartRate: lastHeartRate,
            heartRateMin: heartRate.minimum.flatMap { Int(exactly: $0) },
            heartRateMax: heartRate.maximum.flatMap { Int(exactly: $0) },
            heartRateMean: heartRate.mean,
            heartRateSeries: series,
            restingHeartRate: resting,
            hrv: restingWindow.result,
            hrvWindowSeconds: restingWindow.windowSeconds,
            respiration: respiration,
            spo2: oxygen,
            sleepPeriods: periods,
            sleepStaging: staging,
            sleepSessions: sessions,
            activities: activities,
            awakeStress: awakeStress,
            outsideWorkoutStress: outsideWorkoutStress,
            stressSeries: stressSeries.isEmpty ? nil : stressSeries,
            stressEngineV2: stressEngineV2,
            skinTempMean: temperature.mean,
            skinTempMin: temperature.minimum,
            skinTempMax: temperature.maximum,
            motionMeanG: motion.mean,
            steps: steps,
            strain: strain
        )
        summary.refreshLatestSleepBoundaryEvidence(samples: ordered, calendar: classificationCalendar)
        guard end() else { return .empty }
        return summary
    }
}

/// Per-local-day metrics, the input a personal baseline is built from.
enum DailyAnalysis {
    // Shared by the persisted daily context and its cache-invalidation regression.
    static let respirationRecipe = 7
    static let temperaturePersistenceRecipe = 2

    /// Canonical rolling baseline window discovered from WHOOP `GetRestingHeartRateBaselineRequest` (`0x1099623a0`).
    /// WHOOP evaluates baseline statistics over a rolling buffer of 28 eligible days.
    static let rollingBaselineDays = 28

    /// Use a single canonical session for all nightly biometrics. Prefer the
    /// existing overnight classification when present; keep the established
    /// longest-session fallback for days without an overnight classification.
    static func primaryNight(_ sessions: [SleepSession],
                             classificationCalendar: Calendar = .current) -> SleepSession? {
        let valid = sessions.filter { $0.endUnix > $0.startUnix }
        let overnight = valid.filter { $0.classification(in: classificationCalendar) == .overnight }
        func longest(_ candidates: [SleepSession]) -> SleepSession? {
            candidates.max {
                if $0.timeInBedHours != $1.timeInBedHours { return $0.timeInBedHours < $1.timeInBedHours }
                return $0.startUnix > $1.startUnix
            }
        }
        guard let night = longest(overnight) else { return longest(valid) }
        // A short automatic overnight fragment must not hide a substantially
        // longer, independently band-confirmed morning sleep on the same wake day.
        // Ordinary afternoon naps, incomplete staging and manual edits retain
        // their established priority. This is a conservative selection rule,
        // not a claim that two distinct periods were continuously asleep.
        guard !night.isEdited, night.timeInBedHours <= 2 else { return night }
        let morning = valid.filter { candidate in
            guard candidate.classification(in: classificationCalendar) == .nap, !candidate.isEdited,
                  candidate.bandSleepConfirmed == true, candidate.isComplete,
                  candidate.classifiedAsleepHours >= 4,
                  candidate.classifiedAsleepHours >= 2 * night.timeInBedHours,
                  candidate.startUnix >= night.endUnix else { return false }
            var calendar = classificationCalendar
            if let identifier = night.timezoneIdentifier, let zone = TimeZone(identifier: identifier) {
                calendar.timeZone = zone
            }
            let start = Date(timeIntervalSince1970: Double(candidate.startUnix))
            let end = Date(timeIntervalSince1970: Double(candidate.endUnix - 1))
            let nightEnd = Date(timeIntervalSince1970: Double(night.endUnix - 1))
            return calendar.component(.hour, from: start) < 12
                && calendar.isDate(end, inSameDayAs: nightEnd)
        }
        return longest(morning) ?? night
    }
    /// Inclusive range in the chronologically sorted archive. Preserve all
    /// records at either boundary, including replayed seconds.
    static func rows(in ordered: [V18Sample], from start: Int, through end: Int) -> ArraySlice<V18Sample> {
        guard start <= end else { return ordered.prefix(0) }
        func partition(where precedes: (Int) -> Bool) -> Int {
            var lower = 0
            var upper = ordered.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if precedes(ordered[middle].unix) { lower = middle + 1 } else { upper = middle }
            }
            return lower
        }
        let first = partition { $0 < start }
        let last = partition { $0 <= end }
        return ordered[first..<last]
    }

    /// Chronological union of the exact day and all related night intervals.
    /// Inclusive endpoints and replayed seconds match the old filter exactly.
    /// ArraySlice shares the original backing buffer; no raw row is copied.
    static func dayCheckpointSlices(in ordered: [V18Sample], first: Int, last: Int,
                                    periods: [SleepPeriod]) -> [ArraySlice<V18Sample>] {
        var intervals: [(start: Int, end: Int)] = [(first, last)]
        intervals.append(contentsOf: periods.map { ($0.startUnix, $0.endUnix) })
        intervals = intervals.filter { $0.start <= $0.end }.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.end < $1.end
        }
        var merged: [(start: Int, end: Int)] = []
        for interval in intervals {
            if let previous = merged.last, interval.start <= previous.end {
                merged[merged.count - 1].end = max(previous.end, interval.end)
            } else {
                merged.append(interval)
            }
        }
        return merged.map { rows(in: ordered, from: $0.start, through: $0.end) }
    }

    /// Same validity, first-valid-per-second policy, accumulation order and
    /// inclusive range as IncrementalEnmoAccumulator. Only the requested
    /// interval is visited; no archive-wide timestamps/value/prefix arrays.
    static func checkpointEnmoSummary(in ordered: [V18Sample], from start: Int,
                                      through end: Int) -> (count: Int, meanEnmoG: Double?, immobileFraction: Double?) {
        let threshold = IncrementalEnmoAccumulator().immobileThresholdG
        var latest: Int?
        var count = 0
        var sum = 0.0
        var still = 0
        for row in rows(in: ordered, from: start, through: end) {
            guard let accel = row.dynamicAccelG, accel.isFinite, accel >= 0 else { continue }
            if let latest, row.unix <= latest { continue }
            latest = row.unix
            count += 1
            sum += accel
            if accel <= threshold { still += 1 }
        }
        guard count > 0 else { return (0, nil, nil) }
        return (count, sum / Double(count), Double(still) / Double(count))
    }

    /// Recovery may be read while a refreshed session is published and its
    /// daily metrics are still pending. A same-day row can describe old bounds.
    static func recoveryDay(for session: SleepSession, in days: [DayMetrics],
                            calendar: Calendar = .current) -> DayMetrics? {
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        let recordedCalendar = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
        let key = JournalStore.dayKey(for: wake, calendar: recordedCalendar)
        let fallbackKey = JournalStore.dayKey(for: wake, calendar: calendar)
        let matching = days.filter {
            $0.state == "sleep" && $0.sleepStartUnix == session.startUnix
                && $0.sleepEndUnix == session.endUnix - 1
        }
        return matching.last { $0.dateKey == key }
            ?? matching.last { $0.dateKey == fallbackKey }
    }

    /// Keep exact-night lookup and scoring on the same recorded date. A legacy
    /// current-calendar row remains valid only after recoveryDay checks its bounds.
    static func recoveryAssessment(
        for session: SleepSession?, in days: [DayMetrics], immediateDay: DayMetrics? = nil,
        sleepNeedHours: Double, date: Date = Date(), calendar: Calendar = .current
    ) -> DatedRecovery {
        guard let session else {
            return DatedRecovery.evaluate(day: nil, priorDays: days, date: date,
                sleepNeedHours: sleepNeedHours, calendar: calendar)
        }
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        let recordedCalendar = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
        let selected = recoveryDay(for: session, in: days, calendar: calendar)
            ?? recoveryDay(for: session, in: immediateDay.map { [$0] } ?? [], calendar: calendar)
        let recordedKey = JournalStore.dayKey(for: wake, calendar: recordedCalendar)
        let scoreCalendar = selected?.dateKey == recordedKey ? recordedCalendar : calendar
        // A timezone or pre-upgrade bounds alias of the current physical night is not a prior night.
        let prior = days.filter { candidate in
            guard let s = candidate.sleepStartUnix, let e = candidate.sleepEndUnix else { return true }
            return !(max(s, session.startUnix) < min(e + 1, session.endUnix))
        }
        return DatedRecovery.evaluate(day: selected, priorDays: prior, date: wake,
            sleepNeedHours: sleepNeedHours, calendar: scoreCalendar)
    }

    static func metrics(
        from samples: [V18Sample],
        sex: Sex,
        maxHR: Double?,
        calendar: Calendar = .current,
        classificationCalendar: Calendar = .current,
        sleepCorrections: [String: [Int]] = [:],
        analyzedSleepSessions: [SleepSession]? = nil,
        provisionalSleepSessionID: String? = nil,
        retainedPendingSleepIDs: Set<String> = [],
        analysisCache: HistoryAnalysisCache? = nil,
        shouldContinue: () -> Bool = { true },
        diagnostic: ((String, String, Int) -> Void)? = nil,
        progress: ((Int, Int, Bool) -> Void)? = nil,
        checkpointObserver: ((HistoryAnalysisCache.DailyIncrementalCheckpoint, Bool) -> Void)? = nil
    ) -> [DayMetrics] {
        let ordered = CaptureSummary.chronological(samples)
        guard !ordered.isEmpty, shouldContinue() else { return [] }

        // Keep index ranges rather than copying every archived sample into a
        // second dictionary. A single day's data is materialized when needed.
        var byDay: [String: [Range<Int>]] = [:]
        var runStart = ordered.startIndex
        var dayKey: String?
        var dayEnd = -Double.infinity
        for index in ordered.indices {
            let unix = Double(ordered[index].unix)
            guard unix >= dayEnd else { continue }
            if let dayKey {
                byDay[dayKey, default: []].append(runStart..<index)
            }
            let date = Date(timeIntervalSince1970: unix)
            dayKey = JournalStore.dayKey(for: date, calendar: calendar)
            dayEnd = calendar.dateInterval(of: .day, for: date)?.end.timeIntervalSince1970 ?? unix
            runStart = index
        }
        if let dayKey { byDay[dayKey, default: []].append(runStart..<ordered.endIndex) }
        let sleepSessions = analyzedSleepSessions ?? SleepSession.makeAll(
            samples: ordered, periods: SleepDetect.detect(ordered, calendar: classificationCalendar),
            overrides: sleepCorrections, calendar: classificationCalendar, classificationCalendar: classificationCalendar
        )
        // Sleep duration, nightly biometrics and awake load must share the
        // canonical edited bounds. The measurements remain sensor-derived.
        let excluded = retainedPendingSleepIDs.union(provisionalSleepSessionID.map { [$0] } ?? [])
        let scoredSessions = sleepSessions.filter { !excluded.contains($0.lifecycleID) }
        let periods = sleepSessions.map {
            SleepPeriod(startUnix: $0.startUnix, endUnix: $0.endUnix - 1,
                        quietFraction: 0, meanHR: 0, wakeEvents: $0.movementBouts)
        }
        // Saved/edited nights can outlive raw retention; still update their dated
        // duration and reliability even when that day has no retained samples.
        for session in sleepSessions {
            let end = Date(timeIntervalSince1970: TimeInterval(session.endUnix - 1))
            let key = JournalStore.dayKey(for: end, calendar: calendar)
            if byDay[key] == nil { byDay[key] = [] }
        }

        var result: [DayMetrics] = []
        for key in byDay.keys.sorted() {
            guard shouldContinue() else { break }
            var stageStart = DispatchTime.now().uptimeNanoseconds
            func mark(_ stage: String) {
                let now = DispatchTime.now().uptimeNanoseconds
                diagnostic?(key, stage, Int((now - stageStart) / 1_000_000))
                stageStart = now
            }
            mark("begin")
            // Cache hits do not need a materialized day's samples.
            let dayRanges = byDay[key, default: []]
            let dayPeriods = periods.filter {
                let end = Date(timeIntervalSince1970: TimeInterval($0.endUnix))
                return JournalStore.dayKey(for: end, calendar: calendar) == key
            }
            struct DayContext: Codable {
                // Invalidate daily biometric checkpoints without changing saved sleep bounds.
                // 3: PR #543 last-valid-beat continuity; 4: restrict empty-RR bridging
                // to low heart rate (`<= 60 bpm`) so >60 bpm omission gaps do not collapse consensus.
                // 5: persist the exact-night estimator result in the daily checkpoint.
                // 6: PR #594 corroborated long-night RSA consensus; retry cached refusals.
                // 7: 120s wall-clock linear-detrend Hann-Goertzel RSA with quiet-sleep quantile.
                var respirationRecipe: Int = DailyAnalysis.respirationRecipe
                var oxygenRecipe: String = OxygenHighSignalEvidence.recipe
                // Revisit saved daily rows after strain RHR & temperature backfill repairs.
                // 3: invalidate stale strain checkpoints for canonical archive reconciliation.
                // Preserve the established reliable-night / quiet-awake Strain anchor gate.
                var strainRecipe: Int = 3
                // 2: representative overnight temperature coverage + post-warmup stillness trim.
                var temperaturePersistenceRecipe: Int = DailyAnalysis.temperaturePersistenceRecipe
                // Invalidate broken/zero-hour/truncated sleep checkpoints for safe historical repair.
                var sleepRepairRecipe: Int = 1
                let key: String
                let sex: Sex
                let maxHR: Double?
                let calendar: String
                let zone: String
                // Legacy/unknown recorded zones depend on an additional
                // classification calendar. Omit this optional field for
                // unaffected recorded-zone checkpoints with the same calendar
                // identifier so their existing exact context stays reusable.
                let classificationCalendar: Calendar?
                let sessions: [SleepSession]
                let primarySelectionRecipe: Int
                let excludedSleepIDs: [String]
            }
            // A night ending today can begin yesterday. Include its earlier
            // packets and every canonical bound that excludes today's awake load.
            let first = dayRanges.first.map { ordered[$0.lowerBound].unix }
                ?? dayPeriods.first?.startUnix ?? 0
            let last = dayRanges.last.map { ordered[$0.upperBound - 1].unix }
                ?? dayPeriods.last?.endUnix ?? first
            let related = sleepSessions.filter { session in
                (session.startUnix <= last && first < session.endUnix)
                    || dayPeriods.contains { $0.startUnix == session.startUnix && $0.endUnix == session.endUnix - 1 }
            }
            mark("fingerprint begin")
            guard shouldContinue() else {
                mark("fingerprint cancelled")
                break
            }
            let ticket = analysisCache.flatMap { cache in
                let slices = dayCheckpointSlices(in: ordered, first: first, last: last, periods: dayPeriods)
                let usesFallbackCalendar = classificationCalendar.identifier != calendar.identifier ||
                    related.contains { session in
                        session.timezoneIdentifier.flatMap(TimeZone.init(identifier:)) == nil
                    }
                let context = DayContext(key: key, sex: sex, maxHR: maxHR,
                                         calendar: String(describing: calendar.identifier),
                                         zone: calendar.timeZone.identifier,
                                         classificationCalendar: usesFallbackCalendar ? classificationCalendar : nil,
                                         sessions: related, primarySelectionRecipe: 2,
                                         excludedSleepIDs: related.map(\.lifecycleID).filter { excluded.contains($0) }.sorted())
                return cache.ticket(key: HistoryAnalysisCache.dailyKey(key), sampleSlices: slices,
                                    context: context, shouldContinue: shouldContinue)
            }
            let fingerprintCurrent = shouldContinue()
            mark(fingerprintCurrent ? "fingerprint returned" : "fingerprint cancelled")
            guard fingerprintCurrent else { break }
            // Both values have the same dependency context and raw rows.
            // Reuse the fingerprint, not the value or its storage namespace.
            let incrementalTicket = analysisCache?.pairedTicket(from: ticket, key: HistoryAnalysisCache.incrementalDailyKey(key))
            let dayLookup = analysisCache?.loadReportingOutcome(DayMetrics.self, ticket: ticket)
                ?? (value: nil, outcome: .unavailable)
            if let saved = dayLookup.value {
                let incrementalLookup = analysisCache?.loadReportingOutcome(
                    HistoryAnalysisCache.DailyIncrementalCheckpoint.self, ticket: incrementalTicket
                ) ?? (value: nil, outcome: .unavailable)
                var incrementalWrite = HistoryAnalysisCache.WriteOutcome.notRequested
                if let reusedCheckpoint = incrementalLookup.value {
                    checkpointObserver?(reusedCheckpoint, true)
                } else if incrementalTicket != nil || checkpointObserver != nil {
                    let daySamples = dayRanges.flatMap { ordered[$0] }
                    let enmo = daySamples.isEmpty ? (0, nil, nil) : checkpointEnmoSummary(in: ordered, from: first, through: last)
                    let daySleep = scoredSessions.filter {
                        JournalStore.dayKey(
                            for: Date(timeIntervalSince1970: TimeInterval($0.endUnix - 1)),
                            calendar: calendar
                        ) == key
                    }
                    let sleepRows = primaryNight(daySleep, classificationCalendar: classificationCalendar).map {
                        Array(rows(in: ordered, from: $0.startUnix, through: $0.endUnix - 1))
                    } ?? []
                    let checkpoint = Self.buildIncrementalCheckpoint(
                        key: key, daySamples: daySamples, sleepRows: sleepRows,
                        relatedSessions: related, enmoSummary: enmo
                    )
                    incrementalWrite = analysisCache?.save(checkpoint, ticket: incrementalTicket) ?? .unavailable
                    checkpointObserver?(checkpoint, false)
                }
                mark("cache hit dayRead=\(dayLookup.outcome.rawValue) incrementalRead=\(incrementalLookup.outcome.rawValue) incrementalWrite=\(incrementalWrite.rawValue)")
                result.append(saved)
                progress?(result.count, byDay.count, true)
                continue
            }
            mark("cache miss dayRead=\(dayLookup.outcome.rawValue); starting nightly biometrics")
            let daySamples = dayRanges.flatMap { ordered[$0] }
            let daySleep = scoredSessions.filter {
                JournalStore.dayKey(
                    for: Date(timeIntervalSince1970: TimeInterval($0.endUnix - 1)),
                    calendar: calendar
                ) == key
            }
            // Select the canonical session BEFORE examining available RR/HR.
            // Missing overnight measurements cannot be replaced by a nap.
            let longest = primaryNight(daySleep, classificationCalendar: classificationCalendar)
            let primaryRows = longest.map {
                Array(rows(in: ordered, from: $0.startUnix, through: $0.endUnix - 1))
            } ?? []
            let validSeconds = Set(primaryRows.filter {
                $0.wearing && (35...220).contains($0.heartRate)
            }.map(\.unix)).count
            let deepEpochs = longest?.staging.segments.filter { $0.stage == .deep }
                .compactMap { $0.endUnix > $0.startUnix ? ($0.startUnix...($0.endUnix - 1)) : nil } ?? []
            let lateBounds: Range<Int>? = longest.flatMap {
                $0.isComplete && $0.endUnix > $0.startUnix ? ($0.startUnix..<$0.endUnix) : nil
            }
            let primary = validSeconds >= 300
                ? Hrv.windowedSleepHRV(primaryRows, deepEpochs: deepEpochs, windowSeconds: 300,
                                       lateWeightingBounds: lateBounds) : nil
            let resting = validSeconds >= 300 ? Hrv.restingHeartRate(primaryRows, windowS: 300) : nil
            let primaryRMSSD: Double? = {
                guard let primary, let rmssd = primary.result.rmssdMS,
                      rmssd.isFinite, rmssd > 0,
                      primary.windowSeconds >= 300, primary.result.nnBeats >= 20 else { return nil }
                return rmssd
            }()
            let nightlyLnRMSSD = primaryRMSSD.map { log($0) }
            let nightlyWindowSeconds = primary?.windowSeconds ?? 0
            let sleepHours = daySleep.reduce(0.0) { $0 + ($1.asleepHours ?? 0) }
            let sleepReliable = !daySleep.isEmpty && daySleep.allSatisfy(\.isComplete)
            // Persist value, evidence count and rejection reason for the same canonical night.
            let respiratory = longest.map { _ in Respiration.estimate(primaryRows) }
            // Metric-specific R-R coverage: unique seconds carrying a valid R-R payload,
            // matching Respiration's beat bounds rather than merely timestamp row presence.
            let rrCoverageSeconds = Set(primaryRows.filter { row in
                !row.rrIntervalsMS.isEmpty
                    && row.rrIntervalsMS.count <= 4
                    && row.rrIntervalsMS.allSatisfy { (320...1800).contains($0) }
            }.map(\.unix)).count
            let temperature = NightTemperature.measure(primaryRows, session: longest)
            let oxygenCandidate = longest?.isComplete == true
                ? OxygenHighSignalEvidence.calculate(primaryRows).candidateMedian : nil
            // Training load needs a measured resting reference, not sleep stages
            // or R-R intervals. A verified five-minute daytime rest can supply it.
            let overlappingPeriods = periods.filter { $0.startUnix <= last && $0.endUnix >= first }
            let awakeDaySamples = daySamples.filter { sample in
                !overlappingPeriods.contains { $0.startUnix <= sample.unix && sample.unix <= $0.endUnix }
            }
            mark("nightly biometrics; starting awake HRV")
            let awakeWindow = Hrv.restingHRV(awakeDaySamples, minWindowS: 300)
            mark("awake HRV; starting awake RHR")
            let awakeResting = Hrv.restingHeartRate(awakeDaySamples, windowS: 300)
            mark("awake RHR")
            // Incomplete sleep RHR may calibrate zones, but Strain requires
            // reliable overnight RHR or an independently observed quiet-awake reference.
            let strainResting = (sleepReliable ? resting : nil) ?? awakeResting
            var strain: Double?
            var zoneSeconds: [Int]?
            let zoneSamples = awakeDaySamples.filter { $0.wearing && (35...220).contains($0.heartRate) }
            // Zone calibration can use a verified overnight RHR even when the
            // day has no five-minute quiet awake run. Strain keeps its own gate.
            if let maxHR, let zoneResting = resting ?? awakeResting {
                if !zoneSamples.isEmpty, let zones = Karvonen.zones(restingHR: zoneResting, maxHR: maxHR) {
                    let points = zoneSamples.map {
                        LiveSample(unix: $0.unix, heartRate: $0.heartRate, rrIntervalsMS: [])
                    }
                    zoneSeconds = LiveZones.seconds(samples: points, zones: zones)
                }
            }
            if let maxHR, let strainResting, maxHR > strainResting {
                strain = WhoopDerivedStrain.score(awakeDaySamples, restingHR: strainResting, maxHR: maxHR)
            }
            let stepSummary = StepCounter.summarize(daySamples)
            let steps = stepSummary.steps
            result.append(
                DayMetrics(
                    dateKey: key,
                    state: daySleep.isEmpty ? "awake" : "sleep",
                    restingHR: resting,
                    lnRMSSD: nightlyLnRMSSD,
                    hrvWindowSeconds: nightlyWindowSeconds,
                    sleepHours: sleepHours,
                    sleepStartUnix: longest?.startUnix,
                    sleepEndUnix: longest.map { $0.endUnix - 1 },
                    strain: strain,
                    steps: steps,
                    sleepDurationReliable: sleepReliable,
                    respiratoryRate: respiratory?.breathsPerMinute,
                    zoneSeconds: zoneSeconds,
                    awakeLnRMSSD: awakeWindow.result.lnRMSSD,
                    awakeRestingHR: awakeResting,
                    restingHRWindowSeconds: resting == nil ? nil : 300,
                    respiratoryWindows: respiratory?.windows,
                    respiratoryReason: respiratory?.reason,
                    rrCoverageSeconds: rrCoverageSeconds,
                    skinTemperatureC: temperature.celsius,
                    skinTemperatureSeconds: temperature.seconds,
                    skinTemperatureSource: temperature.celsius == nil ? nil : NightTemperature.source,
                    oxygenCandidatePct: oxygenCandidate,
                    oxygenCandidateRecipe: oxygenCandidate.map { _ in OxygenHighSignalEvidence.recipe },
                    zoneCoverageStartUnix: zoneSeconds == nil ? nil : zoneSamples.first?.unix,
                    zoneCoverageEndUnix: zoneSeconds == nil ? nil : zoneSamples.last.map { $0.unix + 1 },
                    stepValidSeconds: steps == nil ? nil : stepSummary.validSeconds,
                    stepMaxGapSeconds: steps == nil ? nil : stepSummary.maxGapSeconds,
                    stepCoverageSource: steps == nil ? nil : stepSummary.source
                )
            )
            mark("daily metrics; saving checkpoint")
            if let day = result.last {
                let dayWrite = analysisCache?.save(day, ticket: ticket) ?? .unavailable
                var incrementalWrite = HistoryAnalysisCache.WriteOutcome.notRequested
                if incrementalTicket != nil || checkpointObserver != nil {
                    let enmo = daySamples.isEmpty ? (0, nil, nil) : checkpointEnmoSummary(in: ordered, from: first, through: last)
                    let checkpoint = Self.buildIncrementalCheckpoint(
                        key: key, daySamples: daySamples, sleepRows: primaryRows,
                        relatedSessions: related, enmoSummary: enmo
                    )
                    incrementalWrite = analysisCache?.save(checkpoint, ticket: incrementalTicket) ?? .unavailable
                    checkpointObserver?(checkpoint, false)
                }
                mark("checkpoint computed dayWrite=\(dayWrite.rawValue) incrementalWrite=\(incrementalWrite.rawValue)")
            }
            progress?(result.count, byDay.count, false)
        }
        return result.sorted { $0.dateKey < $1.dateKey }
    }

    /// A corrected night owns its biometric inputs, including unavailable ones.
    /// Keep unrelated recorded totals when a partial sync cannot replace them.
    ///
    /// Every session-bound metric (RHR, HRV, respiratory rate and windows,
    /// Sleep Performance, skin temperature and its provenance, oxygen candidate)
    /// comes from exactly one sleep window. Each group is taken from `fresh`
    /// or from `previous` as a unit, never field by field, so values calculated
    /// from different windows cannot be combined. A legacy gap in `previous`
    /// is filled from `fresh` only when both rows carry the same known sleep
    /// bounds. Temperature additionally refreshes from stronger same-window
    /// evidence, or an authoritative complete-night archive recomputation.
    static func mergeDay(previous: DayMetrics, fresh: DayMetrics, replacesSleep: Bool,
                         oxygenCoverageIsComplete: Bool = false,
                         temperatureCoverageIsComplete: Bool = false,
                         respiratoryCoverageIsComplete: Bool = false,
                         canonicalStrainIsAuthoritative: Bool = false) -> DayMetrics {
        let sameSession: Bool = {
            guard let start = previous.sleepStartUnix, let end = previous.sleepEndUnix else { return false }
            return start == fresh.sleepStartUnix && end == fresh.sleepEndUnix
        }()
        let legacyFillAllowed = !replacesSleep && sameSession
        func qualifiedRespiratory(_ row: DayMetrics) -> Bool {
            row.respiratoryRate.map {
                $0.isFinite && (Respiration.plausibleMinBPM...Respiration.plausibleMaxBPM).contains($0)
            } == true && (row.respiratoryWindows ?? 0) > 0 && row.respiratoryReason == nil
        }
        let useFreshRespiratory: Bool
        if !sameSession {
            // Changed sleep bounds require new evidence, never another night's rate.
            useFreshRespiratory = replacesSleep
        } else if respiratoryCoverageIsComplete && fresh.rrCoverageComplete {
            // Both the timestamp rows and the underlying RR payload span the
            // exact saved night. An estimator rejection can now be authoritative.
            useFreshRespiratory = true
        } else if respiratoryCoverageIsComplete {
            // Timestamp rows alone do not establish complete RR evidence.
            useFreshRespiratory = !qualifiedRespiratory(previous)
        } else if qualifiedRespiratory(fresh) {
            let freshWindows = fresh.respiratoryWindows ?? 0
            let prevWindows = previous.respiratoryWindows ?? 0
            let strongerEvidence: Bool
            switch (fresh.rrCoverageSeconds, previous.rrCoverageSeconds) {
            case let (freshSeconds?, previousSeconds?):
                strongerEvidence = freshSeconds >= previousSeconds
                    && (freshWindows > prevWindows
                        || (freshWindows == prevWindows && freshSeconds > previousSeconds))
            case (nil, _?):
                strongerEvidence = false
            default:
                // A legacy saved row has no measured RR coverage to compare.
                strongerEvidence = freshWindows > prevWindows
            }
            useFreshRespiratory = !qualifiedRespiratory(previous) || strongerEvidence
        } else if qualifiedRespiratory(previous) {
            // Replacing the sleep metadata alone is not proof of complete RR coverage.
            useFreshRespiratory = false
        } else {
            useFreshRespiratory = replacesSleep || (legacyFillAllowed
                && previous.respiratoryRate == nil
                && previous.respiratoryWindows == nil && previous.respiratoryReason == nil)
        }
        let useFreshSleepPerformance = replacesSleep || (legacyFillAllowed
            && previous.sleepPerformancePct == nil)
        let useFreshTemperature: Bool
        if sameSession {
            if temperatureCoverageIsComplete {
                // The exact canonical night is present in both the analyzed
                // samples and committed archive. Its result is authoritative.
                useFreshTemperature = true
            } else if fresh.qualifiedSkinTemperature != nil {
                // A fresh valid result can fill a missing/invalid legacy group,
                // including a recorded zero or insufficient-seconds count.
                // With partial coverage, replace a valid result only when
                // the new estimate has strictly more qualifying observations.
                useFreshTemperature = previous.qualifiedSkinTemperature == nil
                    || (fresh.skinTemperatureSeconds ?? 0) > (previous.skinTemperatureSeconds ?? 0)
            } else {
                // Do not let an incomplete analysis erase a valid candidate.
                useFreshTemperature = previous.qualifiedSkinTemperature == nil
                    && (fresh.skinTemperatureSeconds ?? 0) > (previous.skinTemperatureSeconds ?? 0)
            }
        } else {
            // Corrected sleep bounds own all three temperature fields.
            useFreshTemperature = replacesSleep
        }
        let oxygenCandidate: (pct: Double, recipe: String)? = {
            func qualifiedTuple(_ row: DayMetrics) -> (pct: Double, recipe: String)? {
                guard let pct = row.qualifiedOxygenCandidate,
                      let recipe = row.oxygenCandidateRecipe else { return nil }
                return (pct, recipe)
            }
            if sameSession {
                return oxygenCoverageIsComplete ? qualifiedTuple(fresh)
                    : (qualifiedTuple(previous) ?? qualifiedTuple(fresh))
            }
            return replacesSleep ? qualifiedTuple(fresh) : qualifiedTuple(previous)
        }()
        // Protect full-day Strain and HR zones against rolling 72h window edge tails
        // (e.g. a 50-minute bedtime tail must never overwrite a 16-hour day's strain to 0.0).
        let previousHasCoverageWindow = previous.zoneCoverageStartUnix != nil
            && (previous.zoneCoverageEndUnix ?? Int.min) > (previous.zoneCoverageStartUnix ?? Int.max)
        let freshPreservesDaytimeCoverage: Bool = {
            guard let previousStart = previous.zoneCoverageStartUnix,
                  let previousEnd = previous.zoneCoverageEndUnix, previousEnd > previousStart else {
                return true // legacy row has no known coverage interval
            }
            guard let freshStart = fresh.zoneCoverageStartUnix,
                  let freshEnd = fresh.zoneCoverageEndUnix, freshEnd > freshStart,
                  freshStart <= previousStart, freshEnd >= previousEnd else { return false }
            // The same endpoints are not proof that intervening samples survived.
            if let old = previous.zoneSeconds {
                guard let new = fresh.zoneSeconds,
                      old.allSatisfy({ $0 >= 0 }), new.allSatisfy({ $0 >= 0 }) else { return false }
                let oldSeconds = old.reduce(0.0) { $0 + Double($1) }
                let newSeconds = new.reduce(0.0) { $0 + Double($1) }
                guard newSeconds >= oldSeconds else { return false }
            }
            return true
        }()
        let validPreviousStrain = previous.strain.flatMap { $0.isFinite && (0...21).contains($0) ? $0 : nil }
        let validFreshStrain = fresh.strain.flatMap { $0.isFinite && (0...21).contains($0) ? $0 : nil }
        let mergedStrain: Double?
        if canonicalStrainIsAuthoritative || (previousHasCoverageWindow && freshPreservesDaytimeCoverage) {
            // Authoritative canonical or full-day superset recomputation may update daily strain (up or down).
            mergedStrain = validFreshStrain ?? validPreviousStrain
        } else {
            // Legacy row without coverage bounds or partial sync / edge tail:
            // enforce cumulative strain monotonicity so a truncated sync never erases strain.
            switch (validPreviousStrain, validFreshStrain) {
            case let (old?, new?): mergedStrain = max(old, new)
            case let (old?, nil): mergedStrain = old
            case let (nil, new?): mergedStrain = new
            case (nil, nil): mergedStrain = nil
            }
        }
        let useFreshZones = fresh.zoneSeconds != nil && (freshPreservesDaytimeCoverage || previous.zoneSeconds == nil)
        var merged = DayMetrics(
                dateKey: fresh.dateKey,
                state: replacesSleep || fresh.state == "sleep" ? fresh.state : previous.state,
                restingHR: replacesSleep ? fresh.restingHR : previous.restingHR,
                lnRMSSD: replacesSleep ? fresh.lnRMSSD : previous.lnRMSSD,
                hrvWindowSeconds: replacesSleep ? fresh.hrvWindowSeconds : previous.hrvWindowSeconds,
                // Recomputed sleep is authoritative when a detected night is present.
                // A max() merge would permanently preserve the older inflated value.
                sleepHours: replacesSleep ? fresh.sleepHours : previous.sleepHours,
                sleepStartUnix: replacesSleep ? fresh.sleepStartUnix : previous.sleepStartUnix,
                sleepEndUnix: replacesSleep ? fresh.sleepEndUnix : previous.sleepEndUnix,
                // Prefer a fresh full-day recomputation; protect prior full-day
                // strain from being overwritten by a truncated rolling-window tail.
                strain: mergedStrain,
                steps: fresh.steps == nil && previous.steps == nil ? nil :
                    max(fresh.steps ?? 0, previous.steps ?? 0),
                sleepDurationReliable: replacesSleep ? fresh.sleepDurationReliable : previous.sleepDurationReliable,
                respiratoryRate: useFreshRespiratory ? fresh.respiratoryRate : previous.respiratoryRate,
                sleepPerformancePct: useFreshSleepPerformance ? fresh.sleepPerformancePct : previous.sleepPerformancePct,
                zoneSeconds: useFreshZones ? fresh.zoneSeconds : previous.zoneSeconds,
                awakeLnRMSSD: fresh.awakeLnRMSSD ?? previous.awakeLnRMSSD,
                awakeRestingHR: fresh.awakeRestingHR ?? previous.awakeRestingHR,
                restingHRWindowSeconds: replacesSleep ? fresh.restingHRWindowSeconds : previous.restingHRWindowSeconds,
                respiratoryWindows: useFreshRespiratory ? fresh.respiratoryWindows : previous.respiratoryWindows,
                respiratoryReason: useFreshRespiratory ? fresh.respiratoryReason : previous.respiratoryReason,
                rrCoverageSeconds: useFreshRespiratory ? fresh.rrCoverageSeconds : previous.rrCoverageSeconds,
                skinTemperatureC: useFreshTemperature ? fresh.skinTemperatureC : previous.skinTemperatureC,
                skinTemperatureSeconds: useFreshTemperature ? fresh.skinTemperatureSeconds : previous.skinTemperatureSeconds,
                skinTemperatureSource: useFreshTemperature ? fresh.skinTemperatureSource : previous.skinTemperatureSource,
                oxygenCandidatePct: oxygenCandidate?.pct,
                oxygenCandidateRecipe: oxygenCandidate?.recipe,
                zoneCoverageStartUnix: canonicalStrainIsAuthoritative
                    ? (fresh.zoneCoverageStartUnix ?? previous.zoneCoverageStartUnix)
                    : (useFreshZones ? fresh.zoneCoverageStartUnix : previous.zoneCoverageStartUnix),
                zoneCoverageEndUnix: canonicalStrainIsAuthoritative
                    ? (fresh.zoneCoverageEndUnix ?? previous.zoneCoverageEndUnix)
                    : (useFreshZones ? fresh.zoneCoverageEndUnix : previous.zoneCoverageEndUnix),
                stepValidSeconds: (fresh.stepValidSeconds ?? -1) >= (previous.stepValidSeconds ?? -1)
                    ? (fresh.stepValidSeconds ?? previous.stepValidSeconds)
                    : previous.stepValidSeconds,
                stepMaxGapSeconds: (fresh.stepValidSeconds ?? -1) >= (previous.stepValidSeconds ?? -1)
                    ? (fresh.stepMaxGapSeconds ?? previous.stepMaxGapSeconds)
                    : previous.stepMaxGapSeconds,
                stepCoverageSource: (fresh.stepValidSeconds ?? -1) >= (previous.stepValidSeconds ?? -1)
                    ? (fresh.stepCoverageSource ?? previous.stepCoverageSource)
                    : previous.stepCoverageSource
            )
        merged.sleepPerformancePct = useFreshSleepPerformance ? fresh.sleepPerformancePct : previous.sleepPerformancePct
        return merged
    }

    struct IncrementalArchiveSummary: Codable, Equatable {
        let dayCount: Int
        let checkpointReusedCount: Int
        let checkpointBuiltCount: Int
        let sampleCount: Int
        let totalSleepBeats: Int
        let pooledSleepPairs: Int
        let pooledRMSSDMS: Double?
        let pooledHRMoments: RunningMoments
        let enmoSampleCount: Int
        let meanEnmoG: Double?
        let immobileFraction: Double?
    }

    static func summarizeIncrementalCheckpoints(
        _ checkpoints: [HistoryAnalysisCache.DailyIncrementalCheckpoint],
        reusedCount: Int = 0,
        builtCount: Int = 0
    ) -> IncrementalArchiveSummary {
        var hrMoments = RunningMoments()
        var totalSamples = 0
        var totalBeats = 0
        var totalPairs = 0
        var sumSqDiffs = 0.0
        var enmoCount = 0
        var enmoWeightedSum = 0.0
        var immobileWeightedSum = 0.0
        var immobileCount = 0

        for cp in checkpoints {
            totalSamples += cp.sampleCount
            hrMoments.merge(cp.hrMoments)
            totalBeats += cp.nightlyHRV.beats
            totalPairs += cp.nightlyHRV.pairs
            if cp.nightlyHRV.pairs > 0, let rmssd = cp.nightlyHRV.rmssdMS, rmssd.isFinite {
                sumSqDiffs += rmssd * rmssd * Double(cp.nightlyHRV.pairs)
            }
            if cp.enmoSampleCount > 0 {
                if let meanEnmo = cp.enmoMeanG, meanEnmo.isFinite {
                    enmoWeightedSum += meanEnmo * Double(cp.enmoSampleCount)
                    enmoCount += cp.enmoSampleCount
                }
                if let immobile = cp.immobileFraction, immobile.isFinite {
                    immobileWeightedSum += immobile * Double(cp.enmoSampleCount)
                    immobileCount += cp.enmoSampleCount
                }
            }
        }
        let pooledRMSSD: Double? = totalPairs > 0 ? sqrt(sumSqDiffs / Double(totalPairs)) : nil
        return IncrementalArchiveSummary(
            dayCount: checkpoints.count,
            checkpointReusedCount: reusedCount,
            checkpointBuiltCount: builtCount,
            sampleCount: totalSamples,
            totalSleepBeats: totalBeats,
            pooledSleepPairs: totalPairs,
            pooledRMSSDMS: pooledRMSSD,
            pooledHRMoments: hrMoments,
            enmoSampleCount: enmoCount,
            meanEnmoG: enmoCount > 0 ? (enmoWeightedSum / Double(enmoCount)) : nil,
            immobileFraction: immobileCount > 0 ? (immobileWeightedSum / Double(immobileCount)) : nil
        )
    }

    private static func buildIncrementalCheckpoint(
        key: String,
        daySamples: [V18Sample],
        sleepRows: [V18Sample],
        relatedSessions: [SleepSession],
        enmoSummary: (count: Int, meanEnmoG: Double?, immobileFraction: Double?)
    ) -> HistoryAnalysisCache.DailyIncrementalCheckpoint {
        var hrvAcc = IncrementalHrvAccumulator()
        var beatTimeMS = 0.0
        var lastSecond = Int.min
        for sample in sleepRows where sample.wearing && (35...220).contains(sample.heartRate) {
            let sampleBaseMS = Double(sample.unix) * 1000.0
            if sample.unix > lastSecond {
                beatTimeMS = max(beatTimeMS, sampleBaseMS)
                lastSecond = sample.unix
            }
            for rr in sample.rrIntervalsMS where (300...2000).contains(rr) {
                beatTimeMS += Double(rr)
                hrvAcc.append(nnMS: Double(rr), beatTimeMS: beatTimeMS)
            }
        }
        var hrMoments = RunningMoments()
        for sample in daySamples where sample.wearing && (35...220).contains(sample.heartRate) {
            hrMoments.add(Double(sample.heartRate))
        }
        let dependencies = relatedSessions.map {
            "\($0.lifecycleID):\($0.startUnix)-\($0.endUnix)"
        }.sorted()
        return HistoryAnalysisCache.DailyIncrementalCheckpoint(
            dateKey: key,
            sampleCount: daySamples.count,
            firstUnix: daySamples.first?.unix,
            lastUnix: daySamples.last?.unix,
            sleepDependencies: dependencies,
            nightlyHRV: hrvAcc.summary(),
            enmoSampleCount: enmoSummary.count,
            enmoMeanG: enmoSummary.meanEnmoG,
            immobileFraction: enmoSummary.immobileFraction,
            hrMoments: hrMoments
        )
    }

    /// Sliding-window O(1)-update rolling awake baselines built via `RunningMoments`
    /// (`add`/`remove`) across `windowDays`, matching `Baseline.fromDaily` within `1e-10`.
    static func rollingAwakeBaselines(
        from days: [DayMetrics],
        before dateKey: String? = nil,
        windowDays: Int = rollingBaselineDays
    ) -> [(dateKey: String, baseline: Baseline)] {
        let groups = Dictionary(grouping: days.filter { day in
            dateKey.map { day.dateKey < $0 } ?? true
        }, by: \.dateKey)
        let eligible: [(dateKey: String, ln: Double, rhr: Double)] = groups.keys.sorted().compactMap { key in
            guard let rows = groups[key], rows.count == 1, let day = rows.first,
                  let ln = day.awakeLnRMSSD, ln.isFinite,
                  let rhr = day.awakeRestingHR, rhr.isFinite, rhr > 0 else { return nil }
            return (key, ln, rhr)
        }
        guard eligible.count >= 2 else { return [] }
        let limit = max(2, windowDays)
        var hrvMoments = RunningMoments()
        var rhrMoments = RunningMoments()
        var out: [(String, Baseline)] = []
        for idx in eligible.indices {
            hrvMoments.add(eligible[idx].ln)
            rhrMoments.add(eligible[idx].rhr)
            if idx >= limit {
                let evicted = eligible[idx - limit]
                hrvMoments.remove(evicted.ln)
                rhrMoments.remove(evicted.rhr)
            }
            if hrvMoments.count >= 2,
               let hMean = hrvMoments.mean, let hSD = hrvMoments.sampleSD,
               let rMean = rhrMoments.mean, let rSD = rhrMoments.sampleSD {
                out.append((
                    eligible[idx].dateKey,
                    Baseline(lnRMSSDMean: hMean, lnRMSSDSD: hSD, rhrMean: rMean, rhrSD: rSD, days: hrvMoments.count)
                ))
            }
        }
        return out
    }

    /// Sleep measurements cannot stand in for an awake-quiet stress baseline.
    static func awakeBaseline(from days: [DayMetrics], before dateKey: String? = nil) -> Baseline? {
        rollingAwakeBaselines(from: days, before: dateKey, windowDays: rollingBaselineDays).last?.baseline
    }

    /// Shared by Home and Health. Stage coverage is independent of a validated
    /// five-minute nightly R-R measurement; missing stages must not hide HRV.
    static func latestNightHRV(from days: [DayMetrics]) -> Double? {
        for day in days.sorted(by: { $0.dateKey > $1.dateKey }) {
            guard day.state == "sleep", day.hrvWindowSeconds >= 300,
                  let ln = day.lnRMSSD else { continue }
            let value = exp(ln)
            if value.isFinite && value > 0 { return value }
        }
        return nil
    }

    /// Rolling partial archives cannot replace a saved full night with its tail
    /// or overwrite a reliable night with an incomplete/zero-hour record.
    /// Explicit user edits may change the bounds even when old raw data has expired.
    static func replacesSleep(
        previous: DayMetrics, fresh: DayMetrics, coverageStart: Int?, coverageEnd: Int?,
        isEdited: Bool = false,
        previousIsEdited: Bool = false,
        upgradeReconcile: Bool = false
    ) -> Bool {
        guard fresh.sleepDurationReliable != nil else { return false }
        if isEdited && fresh.sleepStartUnix != nil { return true }
        if previousIsEdited && !isEdited { return false }

        let previousReliableFull = previous.sleepDurationReliable == true && previous.sleepHours > 0
        let freshReliable = fresh.sleepDurationReliable == true && fresh.sleepHours > 0

        let freshCovered: Bool = {
            guard let freshStart = fresh.sleepStartUnix,
                  let freshEnd = fresh.sleepEndUnix,
                  let first = coverageStart,
                  let last = coverageEnd else { return false }
            return first <= freshStart && freshEnd <= last
        }()

        let previousCovered: Bool = {
            guard let start = previous.sleepStartUnix,
                  let end = previous.sleepEndUnix,
                  let first = coverageStart,
                  let last = coverageEnd else { return false }
            return first <= start && end <= last
        }()

        // Preserve the established fully covered awake-day reconciliation contract.
        // A bounded but unreliable sleep candidate is not evidence of an empty night.
        if previousReliableFull && !freshReliable {
            return previousCovered && fresh.state == "awake" && fresh.sleepHours == 0
                && fresh.sleepDurationReliable == false
                && fresh.sleepStartUnix == nil && fresh.sleepEndUnix == nil
        }

        // Safe historical repair: a complete, archive-covered night may repair a
        // previously broken/zero-hour row (e.g. 2026-12-04) or a short non-edited
        // truncated fragment (< 2.5h, e.g. 2026-11-28 / 2026-12-03) when the
        // fresh night is at least 3h and at least 2x longer.
        if freshReliable && freshCovered {
            // Legacy and unreliable rows may still hold a full night. A shorter
            // fresh night may not replace one whose window it cannot see.
            let previousBroken = !previousReliableFull
                && (previousCovered || fresh.sleepHours >= previous.sleepHours)
            let previousTruncatedFragment = previous.sleepHours < 2.5
                && fresh.sleepHours >= max(3.0, previous.sleepHours * 2.0)
            if previousBroken || previousTruncatedFragment {
                return true
            }
        }

        // Guard against replacing a reliable >= 3h overnight sleep with a short
        // < 2.5h evening/morning fragment unless the archive provably covered
        // the entire previous sleep window (preventing rolling-window truncation).
        if previous.sleepHours >= 3.0 && fresh.sleepHours < 2.5 {
            return previousCovered
        }

        if upgradeReconcile && freshCovered {
            return true
        }
        guard previous.sleepStartUnix != nil, previous.sleepEndUnix != nil else {
            return fresh.sleepStartUnix != nil
        }
        return previousCovered
    }

    /// Returns true when `previous` and `fresh` represent disjoint or non-superset
    /// daytime windows where `max(previous, fresh)` is only a non-destructive floor
    /// and true cumulative strain requires recomputation over canonical deduplicated
    /// raw history (`canonicalDayStrain`).
    static func requiresCanonicalStrainRecomputation(previous: DayMetrics, fresh: DayMetrics) -> Bool {
        guard let prevStart = previous.zoneCoverageStartUnix,
              let prevEnd = previous.zoneCoverageEndUnix, prevEnd > prevStart else {
            return previous.strain != nil && fresh.strain != nil
        }
        guard let freshStart = fresh.zoneCoverageStartUnix,
              let freshEnd = fresh.zoneCoverageEndUnix, freshEnd > freshStart else {
            return true
        }
        return !(freshStart <= prevStart && freshEnd >= prevEnd)
    }

    /// Accumulate daily strain across arbitrarily fragmented/disjoint partial syncs
    /// by deduplicating raw history by second and excluding canonical sleep windows.
    /// Duplicate packets never double-count; disjoint morning + afternoon windows
    /// combine additively on the raw intensity integral before lookup scaling.
    static func canonicalDayStrain(
        from rawSamples: [V18Sample],
        excludingSleep periods: [SleepPeriod],
        restingHR: Double,
        maxHR: Double
    ) -> Double? {
        guard restingHR.isFinite, maxHR.isFinite, restingHR > 0, maxHR > restingHR else { return nil }
        let ordered = CaptureSummary.chronological(rawSamples)
        var dedupByUnix: [Int: V18Sample] = [:]
        dedupByUnix.reserveCapacity(ordered.count)
        for sample in ordered where dedupByUnix[sample.unix] == nil {
            dedupByUnix[sample.unix] = sample
        }
        let awake = dedupByUnix.values
            .sorted { $0.unix < $1.unix }
            .filter { sample in
                !periods.contains { $0.startUnix <= sample.unix && sample.unix <= $0.endUnix }
            }
        guard !awake.isEmpty else { return nil }
        return WhoopDerivedStrain.score(awake, restingHR: restingHR, maxHR: maxHR)
    }

    struct CanonicalStrainReconciliationResult {
        let days: [DayMetrics]
        let authoritativeKeys: Set<String>
    }

    struct HistoricalSleepRepairResult {
        let days: [DayMetrics]
        let sessions: [SleepSession]
    }

    private struct CanonicalStrainCheckpointContext: Codable {
        var recipe: Int = 2
        // Both the partial-day fallback and downward authority depend on it.
        let previousStrain: Double?
        let dateKey: String
        let restingHR: Double
        let maxHR: Double
        let sleepSpans: [NightSpan]
        let previousCoverageStart: Int?
        let previousCoverageEnd: Int?
        let previousZoneSecondsSum: Int?
        let freshCoverageStart: Int?
        let freshCoverageEnd: Int?
    }

    private struct CanonicalStrainCheckpointPayload: Codable {
        let strain: Double
        let zoneCoverageStartUnix: Int
        let zoneCoverageEndUnix: Int
        let isAuthoritative: Bool
    }

    private struct HistoricalSleepRepairCheckpointContext: Codable {
        // v3 excludes older repair outputs that omitted saved edits or
        // could inherit an inner daily checkpoint from a different environment.
        // Keep the storage key stable so recomputation replaces the old entry.
        var sleepRepairRecipe: Int = 3
        let dateKey: String
        let previous: DayMetrics
        let sex: Sex
        let maxHR: Double?
        let sleepCorrections: [String: [Int]]
        let calendar: Calendar
        // SleepSession.classification and primaryNight also consult the
        // current calendar, even when the queried day uses a recorded zone.
        let currentCalendar: Calendar
        let build: SleepUpgradeReconciliation.BuildStamp
        let operatingSystem: String
        let onsetRecipe: Int
        let respirationRecipe: Int
        let temperaturePersistenceRecipe: Int
        let oxygenRecipe: String
    }

    private struct HistoricalSleepRepairCheckpointPayload: Codable {
        let day: DayMetrics?
        let session: SleepSession?
    }

    /// Proves dense archive wearing/HR coverage across `[startUnix, endUnix]` before
    /// replacing historical sleep so endpoint-only or gapped archives never overwrite
    /// prior nights.
    static func hasArchiveSleepCoverage(
        in samples: [V18Sample],
        from startUnix: Int,
        through endUnix: Int,
        minimumCoverageRatio: Double = 0.85,
        maxInteriorGapSeconds: Int = 1800
    ) -> Bool {
        guard endUnix >= startUnix else { return false }
        let span = endUnix - startUnix + 1
        guard span >= SleepDetect.minSleepS else { return false }
        var sortedUnix = Array(Set(samples.lazy
            .filter { $0.unix >= startUnix && $0.unix <= endUnix && $0.wearing && (35...220).contains($0.heartRate) }
            .map(\.unix)))
        sortedUnix.sort()
        guard let first = sortedUnix.first, let last = sortedUnix.last else { return false }
        guard first - startUnix <= 600, endUnix - last <= 600 else { return false }
        guard Double(sortedUnix.count) / Double(span) >= minimumCoverageRatio else { return false }
        var previous = first
        for unix in sortedUnix.dropFirst() {
            if unix - previous - 1 > maxInteriorGapSeconds { return false }
            previous = unix
        }
        return true
    }

    private static func hasArchiveDaytimeStrainCoverage(
        rawOrdered: [V18Sample],
        previous: DayMetrics,
        fresh: DayMetrics,
        canonicalStrain: Double
    ) -> Bool {
        guard let rawFirst = rawOrdered.first?.unix,
              let rawLast = rawOrdered.last?.unix else { return false }
        let uniqueWorn = Set(rawOrdered.lazy.filter {
            $0.wearing && (35...220).contains($0.heartRate)
        }.map(\.unix)).count
        guard uniqueWorn >= 300 else { return false }

        let isDownwardCorrection = previous.strain.map {
            $0.isFinite && (0...21).contains($0) && canonicalStrain < $0
        } ?? false

        if let prevStart = previous.zoneCoverageStartUnix,
           let prevEnd = previous.zoneCoverageEndUnix, prevEnd > prevStart {
            guard rawFirst <= prevStart, rawLast + 1 >= prevEnd else { return false }
            if let freshStart = fresh.zoneCoverageStartUnix,
               let freshEnd = fresh.zoneCoverageEndUnix, freshEnd > freshStart {
                guard rawFirst <= freshStart, rawLast + 1 >= freshEnd else { return false }
            }
            if let oldZones = previous.zoneSeconds {
                let oldSum = oldZones.reduce(0, +)
                if oldSum > 0, uniqueWorn < oldSum { return false }
            }
            return true
        }

        if let freshStart = fresh.zoneCoverageStartUnix,
           let freshEnd = fresh.zoneCoverageEndUnix, freshEnd > freshStart {
            guard rawFirst <= freshStart && rawLast + 1 >= freshEnd else { return false }
        }
        // When previous has no coverage bounds, require substantial full-day archive
        // evidence (>= 12h of worn HR) before authorizing a downward reduction so
        // partial history can never reduce valid existing Strain.
        if isDownwardCorrection {
            return uniqueWorn >= 12 * 3600
        }
        return true
    }

    /// Reconciles freshly computed daily rows against persisted `previousDays`.
    /// When `requiresCanonicalStrainRecomputation` or repaired sleep changes apply,
    /// loads canonical deduplicated raw samples for that calendar day, verifies
    /// full daytime archive coverage, reuses durable `HistoryAnalysisCache` checkpoints
    /// when unchanged, and returns both updated rows and authoritative day keys so
    /// legitimate downward corrections survive `mergeDay`.
    static func reconcileCanonicalStrain(
        _ freshDays: [DayMetrics],
        against previousDays: [DayMetrics],
        sleepSessions: [SleepSession],
        maxHR: Double?,
        repairedSleepKeys: Set<String> = [],
        calendar: Calendar = .current,
        analysisCache: HistoryAnalysisCache? = nil,
        loadSamples: (_ startUnix: Int, _ endUnix: Int) -> [V18Sample]
    ) -> CanonicalStrainReconciliationResult {
        guard let maxHR, maxHR.isFinite else {
            return CanonicalStrainReconciliationResult(days: freshDays, authoritativeKeys: [])
        }
        let previousByKey = Dictionary(previousDays.map { ($0.dateKey, $0) }, uniquingKeysWith: { _, last in last })
        let sleepPeriods = sleepSessions.map {
            SleepPeriod(startUnix: $0.startUnix, endUnix: $0.endUnix - 1,
                        quietFraction: 0, meanHR: 0, wakeEvents: $0.movementBouts)
        }
        let formatter = dayKeyFormatter(calendar: calendar)
        var authoritativeKeys: Set<String> = []

        let reconciled = freshDays.map { fresh -> DayMetrics in
            guard let previous = previousByKey[fresh.dateKey] else { return fresh }
            let needsRecompute = repairedSleepKeys.contains(fresh.dateKey)
                || requiresCanonicalStrainRecomputation(previous: previous, fresh: fresh)
            guard needsRecompute,
                  let dayDate = formatter.date(from: fresh.dateKey),
                  let interval = calendar.dateInterval(of: .day, for: dayDate) else {
                return fresh
            }
            // Canonical archive recomputation must honor the same quality gate
            // as DailyAnalysis.metrics, including on legacy/partial nights.
            let rhr = (fresh.sleepDurationReliable == true ? fresh.restingHR : nil)
                ?? fresh.awakeRestingHR
                ?? (previous.sleepDurationReliable == true ? previous.restingHR : nil)
                ?? previous.awakeRestingHR
            guard let rhr, rhr.isFinite, rhr > 0, maxHR > rhr else { return fresh }
            let dayStart = Int(interval.start.timeIntervalSince1970.rounded(.down))
            let dayEnd = Int(interval.end.timeIntervalSince1970.rounded(.up)) - 1
            guard dayEnd >= dayStart else { return fresh }
            let rawOrdered = CaptureSummary.chronological(loadSamples(dayStart, dayEnd))
            guard let rawFirst = rawOrdered.first?.unix, let rawLast = rawOrdered.last?.unix else {
                return fresh
            }
            let overlappingSpans = sleepPeriods
                .filter { $0.startUnix <= dayEnd && $0.endUnix >= dayStart }
                .map { NightSpan(startUnix: $0.startUnix, endUnix: $0.endUnix + 1) }
            let context = CanonicalStrainCheckpointContext(
                previousStrain: previous.strain.flatMap { $0.isFinite && (0...21).contains($0) ? $0 : nil },
                dateKey: fresh.dateKey,
                restingHR: rhr,
                maxHR: maxHR,
                sleepSpans: overlappingSpans,
                previousCoverageStart: previous.zoneCoverageStartUnix,
                previousCoverageEnd: previous.zoneCoverageEndUnix,
                previousZoneSecondsSum: previous.zoneSeconds?.reduce(0, +),
                freshCoverageStart: fresh.zoneCoverageStartUnix,
                freshCoverageEnd: fresh.zoneCoverageEndUnix
            )
            let ticket = analysisCache?.ticket(key: "canonical-strain-v2:\(fresh.dateKey)", samples: rawOrdered, context: context)
            if let cached = analysisCache?.load(CanonicalStrainCheckpointPayload.self, ticket: ticket) {
                if cached.isAuthoritative {
                    authoritativeKeys.insert(fresh.dateKey)
                }
                return fresh.withStrain(
                    cached.strain,
                    zoneCoverageStartUnix: cached.zoneCoverageStartUnix,
                    zoneCoverageEndUnix: cached.zoneCoverageEndUnix
                )
            }
            guard let canonical = canonicalDayStrain(
                    from: rawOrdered,
                    excludingSleep: sleepPeriods,
                    restingHR: rhr,
                    maxHR: maxHR
                  ) else {
                return fresh
            }
            let isAuthoritative = hasArchiveDaytimeStrainCoverage(
                rawOrdered: rawOrdered, previous: previous, fresh: fresh, canonicalStrain: canonical
            )
            let resolvedStrain: Double
            if isAuthoritative {
                authoritativeKeys.insert(fresh.dateKey)
                resolvedStrain = canonical
            } else if let prevStrain = previous.strain, prevStrain.isFinite, (0...21).contains(prevStrain) {
                resolvedStrain = max(prevStrain, canonical)
            } else {
                resolvedStrain = canonical
            }
            let payload = CanonicalStrainCheckpointPayload(
                strain: resolvedStrain,
                zoneCoverageStartUnix: rawFirst,
                zoneCoverageEndUnix: rawLast + 1,
                isAuthoritative: isAuthoritative
            )
            analysisCache?.save(payload, ticket: ticket)
            return fresh.withStrain(
                resolvedStrain,
                zoneCoverageStartUnix: rawFirst,
                zoneCoverageEndUnix: rawLast + 1
            )
        }
        return CanonicalStrainReconciliationResult(days: reconciled, authoritativeKeys: authoritativeKeys)
    }

    static func reconcilingCanonicalStrain(
        _ freshDays: [DayMetrics],
        against previousDays: [DayMetrics],
        sleepSessions: [SleepSession],
        maxHR: Double?,
        calendar: Calendar = .current,
        loadSamples: (_ startUnix: Int, _ endUnix: Int) -> [V18Sample]
    ) -> [DayMetrics] {
        reconcileCanonicalStrain(
            freshDays,
            against: previousDays,
            sleepSessions: sleepSessions,
            maxHR: maxHR,
            calendar: calendar,
            loadSamples: loadSamples
        ).days
    }

    /// Repairs broken (`sleepDurationReliable != true || sleepHours <= 0`) or
    /// truncated non-edited (`sleepHours < 2.5`) historical `DayMetrics` rows that
    /// fall outside the active 72-hour analysis window, proving dense archive coverage,
    /// caching per-night decisions in `HistoryAnalysisCache`, and returning both
    /// repaired `DayMetrics` and canonical `SleepSession`s.
    /// Strictly preserves manually edited nights (`SleepCorrectionStore`).
    static func reconcileHistoricalBrokenSleep(
        _ previousDays: [DayMetrics],
        excludingDateKeys activeKeys: Set<String>,
        sleepCorrections: [String: [Int]],
        sex: Sex,
        maxHR: Double?,
        calendar: Calendar = .current,
        classificationCalendar: Calendar = .current,
        analysisCache: HistoryAnalysisCache? = nil,
        loadSleepContextSamples: (_ startUnix: Int, _ endUnix: Int) -> [V18Sample]
    ) -> HistoricalSleepRepairResult {
        let formatter = dayKeyFormatter(calendar: calendar)
        let currentCalendar = classificationCalendar
        let build = SleepUpgradeReconciliation.BuildStamp.current()
        let operatingSystem = ProcessInfo.processInfo.operatingSystemVersionString
        var repairedDays: [DayMetrics] = []
        var repairedSessions: [SleepSession] = []
        for previous in previousDays where !activeKeys.contains(previous.dateKey) {
            // Chart-only imported rows are not band recordings; broken/zero-sleep rows
            // (including legacy "awake" zero-hour rows) remain eligible for archive repair.
            guard previous.state != "whoop-imported" else { continue }
            let isBroken = previous.sleepDurationReliable != true || previous.sleepHours <= 0
            let isTruncated = previous.state == "sleep" && previous.sleepHours < 2.5
            guard isBroken || isTruncated else { continue }
            if let start = previous.sleepStartUnix,
               SleepCorrectionStore.times(for: SleepPeriod(startUnix: start, endUnix: previous.sleepEndUnix ?? start, quietFraction: 0, meanHR: 0, wakeEvents: 0), overrides: sleepCorrections) != nil {
                continue
            }
            guard let dayDate = formatter.date(from: previous.dateKey),
                  let interval = calendar.dateInterval(of: .day, for: dayDate) else { continue }
            let queryStart = Int(interval.start.timeIntervalSince1970.rounded(.down)) - 12 * 3600
            let queryEnd = Int(interval.end.timeIntervalSince1970.rounded(.up)) + 6 * 3600
            let contextSamples = CaptureSummary.chronological(loadSleepContextSamples(queryStart, queryEnd))
            guard !contextSamples.isEmpty else { continue }
            // A detector may split around missing raw data and return a dense fragment.
            // When the stored night has a substantive window, require archive evidence
            // across that window too before allowing automatic historical replacement.
            if let savedStart = previous.sleepStartUnix, let savedEnd = previous.sleepEndUnix,
               savedEnd - savedStart + 1 >= SleepDetect.minSleepS,
               !hasArchiveSleepCoverage(in: contextSamples, from: savedStart, through: savedEnd) {
                continue
            }

            let repairContext = HistoricalSleepRepairCheckpointContext(
                dateKey: previous.dateKey,
                previous: previous,
                sex: sex,
                maxHR: maxHR,
                // makeAll resolves all saved edits against every detected
                // period in this context. An old day may have no saved bounds,
                // so the pre-skip is not enough to qualify a cached repair.
                sleepCorrections: sleepCorrections,
                calendar: calendar,
                currentCalendar: currentCalendar,
                build: build,
                operatingSystem: operatingSystem,
                onsetRecipe: SleepDetect.onsetRecipe,
                respirationRecipe: DailyAnalysis.respirationRecipe,
                temperaturePersistenceRecipe: DailyAnalysis.temperaturePersistenceRecipe,
                oxygenRecipe: OxygenHighSignalEvidence.recipe
            )
            let repairTicket = analysisCache?.ticket(
                key: "historical-sleep-repair-v3:\(previous.dateKey)",
                samples: contextSamples,
                context: repairContext
            )
            if let cached = analysisCache?.load(HistoricalSleepRepairCheckpointPayload.self, ticket: repairTicket) {
                if let cachedDay = cached.day, let cachedSession = cached.session {
                    repairedDays.append(cachedDay)
                    repairedSessions.append(cachedSession)
                }
                continue
            }

            let detected = SleepDetect.detect(contextSamples, calendar: calendar)
            let sessions = SleepSession.makeAll(samples: contextSamples, periods: detected, overrides: sleepCorrections,
                calendar: calendar, classificationCalendar: currentCalendar)
            // An outer miss means the complete repair dependency context
            // changed. The ordinary daily cache does not prove this full
            // environment; do not certify its prior result under a new outer
            // fingerprint. Compute from these rows, then persist the bounded
            // repair result under its own exact checkpoint only.
            let days = metrics(from: contextSamples, sex: sex, maxHR: maxHR, calendar: calendar,
                               classificationCalendar: currentCalendar, sleepCorrections: sleepCorrections, analyzedSleepSessions: sessions,
                               analysisCache: nil)
            let candidateDay = days.first(where: { $0.dateKey == previous.dateKey })
            let candidateSession = candidateDay.flatMap { fresh in
                sessions.first(where: {
                    $0.isComplete && !$0.isEdited && $0.classification(in: currentCalendar) == .overnight
                        && $0.startUnix == fresh.sleepStartUnix && $0.endUnix - 1 == fresh.sleepEndUnix
                })
            }
            var repairedDay: DayMetrics? = nil
            var repairedSession: SleepSession? = nil
            if let fresh = candidateDay,
               let canonicalSession = candidateSession,
               let freshStart = fresh.sleepStartUnix,
               let freshEnd = fresh.sleepEndUnix,
               fresh.sleepDurationReliable == true,
               fresh.sleepHours >= max(3.0, previous.sleepHours < 2.5 ? 2.0 * previous.sleepHours : previous.sleepHours),
               hasArchiveSleepCoverage(in: contextSamples, from: freshStart, through: freshEnd) {
                let firstUnix = contextSamples.first?.unix
                let lastUnix = contextSamples.last?.unix
                if replacesSleep(previous: previous, fresh: fresh, coverageStart: firstUnix, coverageEnd: lastUnix) {
                    repairedDay = mergeDay(previous: previous, fresh: fresh, replacesSleep: true)
                    repairedSession = canonicalSession
                }
            }
            analysisCache?.save(
                HistoricalSleepRepairCheckpointPayload(day: repairedDay, session: repairedSession),
                ticket: repairTicket
            )
            if let repairedDay, let repairedSession {
                repairedDays.append(repairedDay)
                repairedSessions.append(repairedSession)
            }
        }
        return HistoricalSleepRepairResult(days: repairedDays, sessions: repairedSessions)
    }

    static func reconcilingHistoricalBrokenSleep(
        _ previousDays: [DayMetrics],
        excludingDateKeys activeKeys: Set<String>,
        sleepCorrections: [String: [Int]],
        sex: Sex,
        maxHR: Double?,
        calendar: Calendar = .current,
        loadSleepContextSamples: (_ startUnix: Int, _ endUnix: Int) -> [V18Sample]
    ) -> [DayMetrics] {
        reconcileHistoricalBrokenSleep(
            previousDays,
            excludingDateKeys: activeKeys,
            sleepCorrections: sleepCorrections,
            sex: sex,
            maxHR: maxHR,
            calendar: calendar,
            loadSleepContextSamples: loadSleepContextSamples
        ).days
    }

    private static func dayKeyFormatter(calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    /// Baseline from paired daily values. Days without both resting HR and
    /// HRV are skipped, so the two series stay aligned. Pass already-filtered
    /// days: stress needs awake days, sleep stress needs nights.
    ///
    /// When at least 7 paired days exist, extreme physiological outliers
    /// (> 2.5 robust MAD-SD from the personal median, floored at 0.15 ln(ms) / 3.0 bpm)
    /// are Winsorized before computing mean/SD so one acute illness/artifact night
    /// cannot distort 28 days of personal Recovery baselines (315-cycle replay:
    /// MAE 7.74 -> 7.53, RMSE 9.95 -> 9.77, Zone accuracy 78.4% -> 80.0%).
    static func baseline(from days: [DayMetrics]) -> Baseline? {
        let pairs = days.compactMap { day -> (lnRMSSD: Double, rhr: Double)? in
            guard let hrv = day.lnRMSSD, hrv.isFinite,
                  let rhr = day.restingHR, rhr.isFinite, rhr > 0 else { return nil }
            return (hrv, rhr)
        }
        let rawLn = pairs.map { $0.lnRMSSD }
        let rawRHR = pairs.map { $0.rhr }
        guard pairs.count >= Recovery.minBaselineDays else {
            return Baseline.fromDaily(lnRMSSD: rawLn, rhr: rawRHR)
        }
        func winsorize(_ values: [Double], madFloor: Double, limit: Double = 2.5) -> [Double] {
            let median = Stats.median(values)
            guard median.isFinite else { return values }
            let mad = Stats.median(values.map { abs($0 - median) })
            let scale = max(1.4826 * mad, madFloor)
            let lo = median - limit * scale
            let hi = median + limit * scale
            return values.map { min(hi, max(lo, $0)) }
        }
        return Baseline.fromDaily(
            lnRMSSD: winsorize(rawLn, madFloor: 0.15),
            rhr: winsorize(rawRHR, madFloor: 3.0)
        )
    }
}

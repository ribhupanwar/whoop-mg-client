import Foundation

// MARK: - Stress Engine V2

/// Hybrid stress estimator producing per-minute, confidence-qualified stress
/// scores. Not any proprietary WHOOP algorithm.
///
/// Design:
///   * Five-minute rolling cardiac measurement window, one-minute scoring cadence.
///   * Dynamic HR and HRV weighting against a personal quiet-awake baseline.
///   * Robust multi-day HRV median/MAD normalization with fourteen-day
///     stress-specific calibration from eligible retained history.
///   * Confidence-qualified HR-only fallback when RR is unavailable but valid HR
///     and personal calibration exist.
///   * Motion compensation using genuinely measured motion; missing motion is
///     never treated as stillness.
///   * Three-minute EMA smoothing, reset across telemetry gaps and model-version
///     changes.
///   * Separate live RR sources (Type-40 and 0x2A37); never double-counted.
///   * Durable minute-level stress records with idempotent replay and
///     deduplication.
///   * Automatic historical catch-up after BLE synchronization.
///   * Freshness checks and timestamp-based charting; no fabricated zeros.
enum StressEngineV2 {
    // MARK: - Constants

    /// Cardiac measurement window: 5 minutes.
    static let windowSeconds = 300
    /// Scoring cadence: 1 minute.
    static let scoringCadenceSeconds = 60
    /// EMA smoothing window: 3 minutes (alpha = 2 / (N+1)).
    static let emaWindowSeconds = 180
    /// Stress-specific calibration lookback: 14 days.
    static let calibrationDays = 14
    /// Minimum calibration days before producing scores.
    static let minCalibrationDays = 3
    /// Freshness gate: a live point is current within this many seconds.
    static let freshnessSeconds = 10 * 60
    /// Stale historical point grace: show last measured only within this window.
    static let lastMeasuredGraceSeconds = 10 * 60

    /// Stress bands matching the existing 0-3 scale.
    static let lowBandMax: Double = 1.0   // < 1.0 SD below norm
    static let mediumBandMax: Double = 2.0 // 1.0-2.0 SD below norm

    // MARK: - Inputs

    /// One minute of observed cardiac evidence for stress scoring.
    struct MinuteEvidence: Equatable {
        let unix: Int            // minute-aligned timestamp
        let hr: Int?             // observed heart rate (bpm), nil if absent
        let rrIntervalsMS: [Int] // valid R-R intervals within this minute
        let dynamicAccelG: Double? // measured motion, nil = unknown (never assumed still)
        let wearing: Bool        // band on wrist
        let source: StressSource // which live RR source contributed, if any
        let rrDurationSeconds: Double // sum of valid RR durations (s)
        var samples: ArraySlice<V18Sample> = [] // immutable canonical slice for gap-aware HRV
        var liveSamples: [LiveSample] = [] // selected, deduplicated transport only
        var validHRSeconds: Int = 0
        var observedRRSeconds: Int = 0
    }

    /// Origin of an RR observation, kept separate to avoid double-counting.
    enum StressSource: String, Codable, Equatable, CaseIterable {
        case type40 = "WHOOP Type-40"
        case standard2A37 = "Bluetooth 2A37"
        case historical = "historical v18"
        case none = "none"
    }

    /// Scoring method used for a given minute.
    enum StressMethod: String, Codable, Equatable {
        case hrv = "HRV (RMSSD lnRMSSD deviation)"
        case hrOnly = "HR-only (quiet-awake HR deviation)"
        case hybrid = "HRV + HR hybrid"
        case unavailable = "unavailable"
    }

    /// Confidence tier for a stress score.
    enum Confidence: String, Codable, Equatable, CaseIterable {
        case high = "high"
        case medium = "medium"
        case low = "low"
        case none = "none"
    }

    /// One scored minute of stress.
    struct StressMinute: Codable, Equatable {
        let unix: Int                // minute-aligned observation time
        let index: Double            // clamped 0-3 stress index
        let unclampedScore: Double?  // raw SD deviation before clamping
        let method: StressMethod     // how the score was derived
        let confidence: Confidence   // data quality tier
        let source: StressSource     // which RR source contributed
        let rrBeats: Int             // valid R-R beats in the window
        let hr: Int?                 // observed HR, if any
        let measuredDurationSeconds: Int // seconds actually measured (not estimated)
        let estimated: Bool          // true for provisional/estimated evidence, not ordinary smoothing
        let provenance: String       // human-readable data lineage

        static func history(_ groups: [[Self]], through stamp: Int) -> [Self] {
            let lower = stamp - 86_400
            var merged: [Int: Self] = [:]
            for rows in groups {
                for minute in rows where minute.unix >= lower && minute.unix <= stamp && minute.qualifiesForHistory {
                    if let old = merged[minute.unix], !minute.improves(on: old) { continue }
                    merged[minute.unix] = minute
                }
            }
            return merged.values.sorted { $0.unix < $1.unix }
        }

        var usesLiveTransport: Bool { source == .type40 || source == .standard2A37 }

        // Old payloads can contain unavailable placeholders or a single HR second.
        // Zero is meaningful only for a qualified minute.
        var qualifiesForHistory: Bool {
            unix > 0 && !estimated && method != .unavailable && confidence != .none
                && index.isFinite && (0...3).contains(index)
                && (method == .hrOnly ? measuredDurationSeconds > 1 : rrBeats >= Hrv.minCleanBeats)
        }

        /// The same conflict policy applies to SQLite replay and in-memory analysis.
        /// Keep the incumbent on ties, including identical retransmissions.
        func improves(on old: Self) -> Bool {
            guard unix == old.unix, qualifiesForHistory else { return false }
            guard old.qualifiesForHistory else { return true }
            func rank(_ value: Confidence) -> Int {
                switch value {
                case .high: return 3
                case .medium: return 2
                case .low: return 1
                case .none: return 0
                }
            }
            return (rank(confidence), method == .hrOnly ? 0 : 1, measuredDurationSeconds)
                > (rank(old.confidence), old.method == .hrOnly ? 0 : 1, old.measuredDurationSeconds)
        }
    }

    /// Per-day stress distribution split.
    struct StressSplitV2: Codable, Equatable {
        let lowPct: Double?
        let mediumPct: Double?
        let highPct: Double?
        let windows: Int
        let measuredDurationSeconds: Int   // seconds with direct measurement
        let estimatedDurationSeconds: Int  // provisional seconds; smoothing does not fill gaps
        let reason: String?
        let dateKey: String
        let coveragePct: Double            // qualified coverage within represented minute slots
    }

    /// Personal quiet-awake heart-rate reference and HRV normalization.
    struct QuietAwakeReference: Codable, Equatable {
        let hrMean: Double           // personal quiet-awake HR (bpm)
        let hrMAD: Double            // median absolute deviation of quiet-awake HR
        let lnRMSSDMedian: Double    // median lnRMSSD across calibration days
        let lnRMSSDMAD: Double       // MAD of lnRMSSD
        let calibrationDays: Int     // number of days used
        let dateRangeStart: Int      // unix start of calibration window
        let dateRangeEnd: Int        // unix end of calibration window
    }

    /// Calibration state persisted across syncs.
    struct CalibrationRecord: Codable, Equatable {
        static let version = 3
        static let modelVersion = 2
        let reference: QuietAwakeReference?
        let lastCalibratedUnix: Int
        let eligibleDays: Int
    }

    // MARK: - Output

    /// Computed stress engine result for a single analysis pass.
    struct Result: Codable, Equatable {
        let minutes: [StressMinute]              // all scored minutes, chronological
        let latest: StressMinute?                 // most recent minute
        let live: StressMinute?                   // live (fresh) minute, if within freshness gate
        let lastMeasured: StressMinute?           // last directly measured minute (may be stale)
        let awakeSplit: StressSplitV2             // total-day awake stress distribution
        let sleepSplit: StressSplitV2             // in-bed sleep stress distribution
        let outsideWorkoutSplit: StressSplitV2    // outside-workout stress distribution
        let reference: QuietAwakeReference?       // personal calibration reference
        let calibration: CalibrationRecord?       // persisted calibration state
        let reason: String?                       // why unavailable, if nil then available
        let diagnostics: StressEngineDiagnostics  // provenance and gate telemetry
        var liveEvidenceToken: String?
        var calibrationToSave: QuietAwakeReference?
    }

    /// Gate telemetry for explaining why stress is or isn't available.
    struct StressEngineDiagnostics: Codable, Equatable {
        let baselineAdmission: Bool               // enough calibration days
        let rrCoverage: Bool                      // any valid RR in awake windows
        let motionEligibility: Bool               // measured motion available
        let wristContact: Bool                    // wearing observations exist
        let historicalSync: Bool                  // retained history present
        let cachePublished: Bool                  // summary published
        let staleTimestamps: Bool                 // latest point within freshness gate
        let liveRRConsumer: Bool                  // live RR source ingested
        let eligibleCalibrationDays: Int          // days meeting stress calibration bar
        let totalCalibrationDays: Int             // days observed
        let rejectedMinutes: Int                  // minutes dropped by quality gates
        let totalMinutes: Int                     // minutes evaluated
        let sources: [StressSource]               // RR sources observed
        let modelVersion: Int
    }

    // MARK: - State

    /// Persisted calibration, keyed by user. Model version 2:
    /// gap-aware 5-minute HRV + HR hybrid with 1.4826*MAD scaling and physiological floor.
    private static let calibrationKey = "strap.stress.engine.v2.calibration.v2"
    static let modelVersion = 2
    /// Physiological dispersion floors prevent tiny 3-day MAD collapse from
    /// pegging normal sleep/rest minutes at maximum stress.
    static let minLnRMSSDScale: Double = 0.15
    static let minHRScale: Double = 4.0

    static func calibrationDefaultsKey(deviceID: String? = nil) -> String {
        guard let trimmed = deviceID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return calibrationKey
        }
        return "\(calibrationKey).device.\(trimmed)"
    }

    // MARK: - Entry point: build from historical samples

    /// The archive belongs to the person, not to the currently paired strap.
    /// Use the verified device only to admit retained live records, never to
    /// choose a calibration namespace for shared V18 or daily aggregates.
    static func buildPersonalArchive(
        samples: [V18Sample], liveRecords: [LiveRRRecord] = [],
        sleepWindows: [(start: Int, end: Int)] = [],
        workoutWindows: [(start: Int, end: Int)] = [], priorDays: [DayMetrics] = [],
        nowUnix: Int, calendar: Calendar = .current, liveEvidenceDeviceID: String?,
        deferCalibrationWrite: Bool = false
    ) -> Result {
        build(samples: samples, liveRecords: liveEvidenceDeviceID == nil ? [] : liveRecords,
              sleepWindows: sleepWindows, workoutWindows: workoutWindows,
              priorDays: priorDays, nowUnix: nowUnix, calendar: calendar,
              reuseCalibration: true, deviceID: liveEvidenceDeviceID, personalArchiveCalibration: true,
              deferCalibrationWrite: deferCalibrationWrite)
    }

    /// Build a V2 stress result from a captured sample window plus live RR
    /// evidence. `sleepWindows` and `workoutWindows` are [start, end] inclusive
    /// unix spans to exclude from the awake split. Optional `priorDays` supplements
    /// 14-day personal quiet-awake calibration when `samples` is a bounded 72h window.
    static func build(
        samples: [V18Sample],
        liveRecords: [LiveRRRecord] = [],
        sleepWindows: [(start: Int, end: Int)] = [],
        workoutWindows: [(start: Int, end: Int)] = [],
        priorDays: [DayMetrics] = [],
        nowUnix: Int = Int(Date().timeIntervalSince1970),
        calendar: Calendar = .current,
        reuseCalibration: Bool = false,
        deviceID: String? = nil,
        personalArchiveCalibration: Bool = false,
        deferCalibrationWrite: Bool = false
    ) -> Result {
        let calibrationDeviceID = personalArchiveCalibration ? nil : deviceID
        let calibration = reuseCalibration ? loadCalibration(deviceID: calibrationDeviceID) : nil
        // 1. Deduplicate samples by second, preferring richer RR payloads.
        let ordered = orderedArchiveSamples(samples, through: nowUnix)
        // 2. Scope retained live evidence to the worn device recorded at receipt.
        let deviceToken = LiveRRRecord.stressDeviceToken(deviceID)
        let wearableHistoryMinutes = Set(ordered.lazy.filter(\.wearing).map {
            $0.unix / scoringCadenceSeconds * scoringCadenceSeconds
        })
        var liveByMinute: [Int: [LiveRRRecord]] = [:]
        for record in liveRecords where record.sample.unix > 0 && record.sample.unix <= nowUnix {
            let minute = record.sample.unix / scoringCadenceSeconds * scoringCadenceSeconds
            if let deviceToken {
                guard record.stressEligibleDeviceToken == deviceToken, record.receivedAtUnix != nil else { continue }
            } else {
                // Unscoped analysis can only use legacy live beats with separate worn history.
                guard record.stressEligibleDeviceToken == nil, wearableHistoryMinutes.contains(minute) else { continue }
            }
            liveByMinute[minute, default: []].append(record)
        }
        guard !ordered.isEmpty || !liveByMinute.isEmpty else {
            return emptyResult(reason: "no retained sensor history", nowUnix: nowUnix, calibration: calibration)
        }

        // 3. Build per-minute evidence from historical samples.
        let evidence = buildMinuteEvidence(
            from: ordered,
            liveByMinute: liveByMinute,
            sleepWindows: sleepWindows,
            workoutWindows: workoutWindows,
            nowUnix: nowUnix
        )
        guard !evidence.isEmpty else {
            return emptyResult(reason: "no eligible cardiac evidence", nowUnix: nowUnix, calibration: calibration)
        }

        // 4. Build or recover the personal quiet-awake reference (14-day calibration).
        let freshReference = buildReference(
            from: evidence.filter { !isInWindows($0.unix, windows: sleepWindows + workoutWindows) },
            priorDays: priorDays,
            existing: calibration?.reference,
            nowUnix: nowUnix,
            calendar: calendar
        )

        let reference = freshReference.flatMap { validReference($0, nowUnix: nowUnix) ? $0 : nil }
            ?? calibration?.reference.flatMap { validReference($0, nowUnix: nowUnix) ? $0 : nil }

        // 5. Score each minute with the selected method.
        let scored = scoreMinutes(evidence, reference: reference, nowUnix: nowUnix)

        // 6. Apply 3-minute EMA smoothing, resetting across gaps and model changes.
        let smoothed = applyEMASmoothing(scored, reference: reference)

        // 7. Build day-level splits.
        let dayKey = physiologicalDayKey(nowUnix, sleepWindows: sleepWindows, calendar: calendar)
        let dayMinutes = smoothed.filter { physiologicalDayKey($0.unix, sleepWindows: sleepWindows, calendar: calendar) == dayKey }
        let awakeSplit = splitForMinutes(
            dayMinutes.filter { !isInWindows($0.unix, windows: sleepWindows) },
            reference: reference, kind: "awake", dateKey: dayKey
        )
        let sleepSplit = splitForMinutes(
            dayMinutes.filter { isInWindows($0.unix, windows: sleepWindows) },
            reference: reference, kind: "sleep", dateKey: dayKey
        )
        let outsideWorkoutSplit = splitForMinutes(
            dayMinutes.filter { !isInWindows($0.unix, windows: sleepWindows + workoutWindows) },
            reference: reference, kind: "outsideWorkout", dateKey: dayKey
        )

        // 8. Latest / live / last-measured.
        let latest = smoothed.last
        let live = latest.flatMap { point in
            point.method != .unavailable && (0..<Self.freshnessSeconds).contains(nowUnix - point.unix) ? point : nil
        }
        let lastMeasured = smoothed.last {
            $0.method != .unavailable && !$0.estimated && $0.measuredDurationSeconds > 0
        }

        // 9. Diagnostics.
        let diagnostics = StressEngineDiagnostics(
            baselineAdmission: reference != nil,
            rrCoverage: evidence.contains { !$0.rrIntervalsMS.isEmpty },
            motionEligibility: evidence.contains { $0.dynamicAccelG != nil },
            wristContact: evidence.contains { $0.wearing },
            historicalSync: !ordered.isEmpty,
            cachePublished: true,
            staleTimestamps: live != nil,
            liveRRConsumer: liveRecords.contains { $0.source == StressSource.type40.rawValue || $0.source == StressSource.standard2A37.rawValue },
            eligibleCalibrationDays: reference?.calibrationDays ?? 0,
            totalCalibrationDays: reference?.calibrationDays ?? 0,
            rejectedMinutes: evidence.count - smoothed.filter { $0.method != .unavailable }.count,
            totalMinutes: evidence.count,
            sources: Array(Set(evidence.map { $0.source })).sorted { $0.rawValue < $1.rawValue },
            modelVersion: Self.modelVersion
        )

        // A background build may still lose the publication race.
        var pendingReference: QuietAwakeReference?
        let savedReferenceIsValid = calibration?.reference.map { validReference($0, nowUnix: nowUnix) } == true
        if reuseCalibration, let freshReference, validReference(freshReference, nowUnix: nowUnix),
           !savedReferenceIsValid || (calibration?.lastCalibratedUnix ?? 0) < nowUnix - 86_400 {
            if deferCalibrationWrite {
                pendingReference = freshReference
            } else {
                persistCalibration(reference: freshReference, eligibleDays: freshReference.calibrationDays,
                                   deviceID: calibrationDeviceID)
            }
        }

        return Result(
            minutes: smoothed,
            latest: latest,
            live: live,
            lastMeasured: lastMeasured,
            awakeSplit: awakeSplit,
            sleepSplit: sleepSplit,
            outsideWorkoutSplit: outsideWorkoutSplit,
            reference: reference,
            calibration: calibration,
            reason: reference == nil ? "needs at least \(Self.minCalibrationDays) days of qualified awake-quiet history" : nil,
            diagnostics: diagnostics,
            liveEvidenceToken: smoothed.contains(where: { $0.usesLiveTransport }) ? deviceToken : nil,
            calibrationToSave: pendingReference
        )
    }

    /// Retain the newest eligible rows, not the oldest unfiltered prefix. Match
    /// the existing scoring gates; no live record can establish a calibration.
    static func retainedLiveRRForAnalysis(database: HistoryDatabase, samples: [V18Sample],
                                          from start: Int, through end: Int, deviceID: String?,
                                          limit: Int = 50_000,
                                          shouldContinue: () -> Bool) throws -> [LiveRRRecord] {
        guard shouldContinue() else { return [] }
        let deviceToken = LiveRRRecord.stressDeviceToken(deviceID)
        let wornHistoryMinutes: Set<Int> = deviceToken == nil
            ? Set(HistoricalCaptureRecovery.merged(samples.filter { $0.unix <= end }).values.lazy
                .filter(\.wearing).map { $0.unix / scoringCadenceSeconds * scoringCadenceSeconds }) : []
        return try database.newestEligibleLiveRR(from: start, through: end, limit: limit,
                                                shouldContinue: shouldContinue) { row in
            let sample = row.sample
            guard sample.unix >= start, sample.unix <= end,
                  let source = StressSource(rawValue: row.source),
                  source == .type40 || source == .standard2A37,
                  (35...220).contains(sample.heartRate),
                  sample.rrIntervalsMS.contains(where: {
                      (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains($0)
                  }) else { return false }
            if let deviceToken {
                return row.stressEligibleDeviceToken == deviceToken && row.receivedAtUnix != nil
            }
            let minute = sample.unix / scoringCadenceSeconds * scoringCadenceSeconds
            return row.stressEligibleDeviceToken == nil && wornHistoryMinutes.contains(minute)
        }
    }

    /// Only reuse a real, recent personal calibration, never a default zero.
    static func validReference(_ r: QuietAwakeReference, nowUnix: Int) -> Bool {
        r.calibrationDays >= minCalibrationDays
            && r.dateRangeStart <= r.dateRangeEnd && r.dateRangeEnd <= nowUnix
            && Double(nowUnix) - Double(r.dateRangeEnd) <= Double(calibrationDays * 86_400)
            && r.hrMean.isFinite && (40...130).contains(r.hrMean)
            && r.hrMAD.isFinite && r.hrMAD >= 0
            && r.lnRMSSDMedian.isFinite && r.lnRMSSDMAD.isFinite && r.lnRMSSDMAD >= 0
    }

    /// Explicit same-person calibration for verified connection-local RR.
    /// This path never reads or writes a device-scoped calibration key.
    static func personalArchiveReferenceForVerifiedLive(
        personalReference: QuietAwakeReference?, personalModelVersion: Int?,
        nowUnix: Int, verifiedDeviceID: String
    ) -> QuietAwakeReference? {
        guard LiveRRRecord.stressDeviceToken(verifiedDeviceID) != nil else { return nil }
        return referenceForLive(summaryReference: personalReference,
            summaryModelVersion: personalModelVersion, priorDays: [],
            nowUnix: nowUnix, deviceID: nil)
    }

    /// Recover current-model normalization from genuine completed-day quiet-awake
    /// aggregates when history offload or upgrade reconciliation is still pending.
    /// The existing daily-reference builder applies the same date and value gates
    /// as the bounded history path. Never feed a model-1 reference to model-2 scoring.
    /// A verified live device can use only its own in-memory result or its
    /// scoped persisted calibration. Prior daily aggregates lack a device key.
    static func referenceForVerifiedDeviceLive(summaryReference: QuietAwakeReference?,
                                               summaryModelVersion: Int?, summaryDeviceID: String?,
                                               nowUnix: Int, verifiedDeviceID: String) -> QuietAwakeReference? {
        guard LiveRRRecord.stressDeviceToken(verifiedDeviceID) != nil else { return nil }
        let sameDevice = summaryDeviceID == verifiedDeviceID
        return referenceForLive(summaryReference: sameDevice ? summaryReference : nil,
                                summaryModelVersion: sameDevice ? summaryModelVersion : nil,
                                priorDays: [], nowUnix: nowUnix, deviceID: verifiedDeviceID)
    }

    static func referenceForLive(summaryReference: QuietAwakeReference?,
                                 summaryModelVersion: Int?, priorDays: [DayMetrics],
                                 nowUnix: Int, calendar: Calendar = .current,
                                 reuseCalibration: Bool = true,
                                 deviceID: String? = nil) -> QuietAwakeReference? {
        if summaryModelVersion == modelVersion, let summaryReference,
           validReference(summaryReference, nowUnix: nowUnix) {
            return summaryReference
        }
        if reuseCalibration, let saved = loadCalibration(deviceID: deviceID)?.reference,
           validReference(saved, nowUnix: nowUnix) {
            return saved
        }
        // Conflicting duplicate dates cannot add calibration observations.
        let uniqueDays = Dictionary(grouping: priorDays, by: \.dateKey).values
            .compactMap { rows -> DayMetrics? in rows.count == 1 ? rows.first : nil }
        guard let rebuilt = buildReference(from: [], priorDays: uniqueDays, existing: nil,
                                           nowUnix: nowUnix, calendar: calendar),
              validReference(rebuilt, nowUnix: nowUnix) else { return nil }
        return rebuilt
    }

    /// A provisional live HRV-based activation estimate, not a full V2
    /// historical minute. Motion is unverified; never claim high confidence.
    /// Do not bridge receipt gaps, combine transports, or score a known workout.
    static func estimateLive(windows: LiveRRSourceWindows, reference: QuietAwakeReference,
                             nowUnix: Int, onWrist: Bool, workoutActive: Bool) -> StressMinute? {
        guard onWrist, !workoutActive, validReference(reference, nowUnix: nowUnix) else { return nil }
        let bySource = windows.samplesBySource(at: nowUnix)
        let coverage = windows.coverage(at: nowUnix).filter {
            $0.observedSeconds >= 120 && $0.longestContiguousSeconds >= 60
                && $0.beatDurationSeconds >= 90
                && $0.beatDurationSeconds <= Double($0.spanSeconds) * 1.05
                && (0...10).contains(nowUnix - $0.latestUnix)
        }.sorted {
            if $0.observedSeconds != $1.observedSeconds { return $0.observedSeconds > $1.observedSeconds }
            return $0.source < $1.source
        }
        for item in coverage {
            guard let source = StressSource(rawValue: item.source),
                  let samples = bySource[item.source] else { continue }
            let result = Hrv.fromLiveSamples(samples)
            guard result.nnBeats >= 60, let ln = result.lnRMSSD, ln.isFinite else { continue }
            let validHR = samples.map(\.heartRate).filter { (35...220).contains($0) }
            let medianHR = validHR.isEmpty ? nil : Int(Stats.median(validHR.map(Double.init)).rounded())
            guard let z = hybridDeviation(lnRMSSD: ln, hr: medianHR, reference: reference) else { continue }
            return StressMinute(unix: item.latestUnix,
                index: Stats.rounded(max(0, min(3, z)), 2),
                unclampedScore: z, method: .hrv, confidence: .low, source: source,
                rrBeats: result.nnBeats, hr: medianHR,
                measuredDurationSeconds: 0, estimated: true,
                provenance: "Live RR rolling window with measured HR when available; motion unverified; low confidence")
        }
        return nil
    }

    // MARK: - Minute evidence construction

    /// Canonical archive rows have one chronological observation per second.
    /// Verify that invariant before sharing a bounded slice; arbitrary inputs
    /// retain the exact whole-record replay winner and timestamp sort.
    private static func orderedArchiveSamples(_ samples: [V18Sample], through nowUnix: Int)
        -> ArraySlice<V18Sample> {
        if zip(samples, samples.dropFirst()).allSatisfy({ $0.0.unix < $0.1.unix }) {
            let lower = samples.firstIndex(where: { $0.unix > 0 }) ?? samples.endIndex
            let upper = samples.firstIndex(where: { $0.unix > nowUnix }) ?? samples.endIndex
            return lower < upper ? samples[lower..<upper] : []
        }
        return HistoricalCaptureRecovery.merged(samples.filter { $0.unix > 0 && $0.unix <= nowUnix })
            .values.sorted { $0.unix < $1.unix }[...]
    }

    /// Preserve the original invalid-beat slots, but reject entire seconds that
    /// cannot supply trustworthy worn RR. Removing a rejected second creates a
    /// hard timestamp boundary in the shared HRV estimator.
    private static func qualifiedHistoricalRRRows<C: Collection>(_ rows: C) -> [V18Sample]
        where C.Element == V18Sample {
        rows.filter {
            $0.wearing && (35...220).contains($0.heartRate) && $0.rrPaddingValid &&
                ($0.dynamicAccelG.map { $0.isFinite && (0...0.10).contains($0) } ?? true)
        }
    }

    private static func buildMinuteEvidence(
        from rows: ArraySlice<V18Sample>,
        liveByMinute: [Int: [LiveRRRecord]],
        sleepWindows: [(start: Int, end: Int)],
        workoutWindows: [(start: Int, end: Int)],
        nowUnix: Int
    ) -> [MinuteEvidence] {
        // orderedArchiveSamples establishes strict chronology and uniqueness.
        // Keep minute ranges on its shared immutable storage instead of
        // allocating another full history of per-minute V18 arrays.
        var byMinute: [Int: Range<Int>] = [:]
        var start = rows.startIndex
        var previousMinute: Int?
        for index in rows.indices {
            let minute = rows[index].unix / scoringCadenceSeconds * scoringCadenceSeconds
            if let previousMinute, minute != previousMinute {
                byMinute[previousMinute] = start..<index
                start = index
            }
            previousMinute = minute
        }
        if let previousMinute { byMinute[previousMinute] = start..<rows.endIndex }

        var evidence: [MinuteEvidence] = []
        let allMinutes = Set(byMinute.keys).union(Set(liveByMinute.keys)).sorted()

        for minute in allMinutes {
            let samples = byMinute[minute].map { rows[$0] } ?? []
            let live = liveByMinute[minute] ?? []

            // Canonical HR: median across valid wearing seconds in this minute (not a single-second fluke).
            let validHRs = samples.filter(\.wearing).map(\.heartRate).filter { (25...230).contains($0) }.map(Double.init)
            var hr: Int? = validHRs.isEmpty ? nil : Int(Stats.median(validHRs).rounded())
            // Canonical motion: mean genuinely measured acceleration across wearing seconds; nil = unknown.
            let validMotions = samples.filter(\.wearing).compactMap(\.dynamicAccelG).filter { $0.isFinite && $0 >= 0 }
            let motion: Double? = validMotions.isEmpty ? nil : Stats.mean(validMotions)
            var wearing = samples.contains { $0.wearing }

            // Keep sources and receipt timestamps separate. Choose one record per
            // transport/second, preserving rejected beat slots for gap-aware HRV.
            let historicalRows = qualifiedHistoricalRRRows(samples)
            let historicalRR = historicalRows.flatMap(\.rrIntervalsMS)
                .filter { (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains($0) }
            var liveBySource: [StressSource: [Int: LiveSample]] = [:]
            for record in live {
                guard let source = StressSource(rawValue: record.source),
                      source == .type40 || source == .standard2A37 else { continue }
                let sample = record.sample
                guard (35...220).contains(sample.heartRate),
                      sample.rrIntervalsMS.contains(where: { (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains($0) }) else { continue }
                if let previous = liveBySource[source]?[sample.unix],
                   !Hrv.preferRetransmittedRR(sample.rrIntervalsMS, over: previous.rrIntervalsMS) { continue }
                liveBySource[source, default: [:]][sample.unix] = sample
            }
            let validRR: ([Int]) -> [Int] = { $0.filter { (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains($0) } }
            let candidates = liveBySource.map { source, rows in
                let ordered = rows.values.sorted { $0.unix < $1.unix }
                return (source: source, samples: ordered, rr: ordered.flatMap { validRR($0.rrIntervalsMS) })
            }.sorted {
                if $0.rr.count != $1.rr.count { return $0.rr.count > $1.rr.count }
                return $0.source.rawValue < $1.source.rawValue
            }
            let rrIntervals: [Int]
            let source: StressSource
            let selectedLive: [LiveSample]
            let observedRRSeconds: Int
            if let chosen = candidates.first, !chosen.rr.isEmpty {
                rrIntervals = chosen.rr
                source = chosen.source
                selectedLive = chosen.samples
                observedRRSeconds = chosen.samples.count
                // For a live-only minute, the builder already required a matching
                // worn-device token. Motion still has not been measured.
                if samples.isEmpty {
                    let liveHRs = chosen.samples.map(\.heartRate).filter { (35...220).contains($0) }.map(Double.init)
                    if !liveHRs.isEmpty {
                        wearing = true
                        if hr == nil {
                            hr = Int(Stats.median(liveHRs).rounded())
                        }
                    }
                }
            } else if !historicalRR.isEmpty {
                rrIntervals = historicalRR
                source = .historical
                selectedLive = []
                observedRRSeconds = historicalRows.filter { !validRR($0.rrIntervalsMS).isEmpty }.count
            } else {
                rrIntervals = []
                source = .none
                selectedLive = []
                observedRRSeconds = 0
            }
            let rrDuration = rrIntervals.reduce(0.0) { $0 + Double($1) / 1000.0 }
            let evidenceItem = MinuteEvidence(
                unix: minute,
                hr: hr,
                rrIntervalsMS: rrIntervals,
                dynamicAccelG: motion,
                wearing: wearing,
                source: source,
                rrDurationSeconds: rrDuration,
                samples: samples,
                liveSamples: selectedLive,
                validHRSeconds: samples.filter { $0.wearing && (35...220).contains($0.heartRate) }.count,
                observedRRSeconds: observedRRSeconds
            )
            evidence.append(evidenceItem)
        }

        return evidence
    }

    // MARK: - Reference / calibration

    private static func buildReference(
        from evidence: [MinuteEvidence],
        priorDays: [DayMetrics],
        existing: QuietAwakeReference?,
        nowUnix: Int,
        calendar: Calendar
    ) -> QuietAwakeReference? {
        // Collect eligible awake-quiet minutes: wearing, HR present, motion measured and quiet.
        let cutoff = nowUnix - Self.calibrationDays * 86_400
        let quietMinutes = evidence.filter { e in
            e.unix >= cutoff && e.unix <= nowUnix && e.wearing &&
            e.hr.map { (40...130).contains($0) } == true &&
            e.dynamicAccelG.map { $0.isFinite && (0...0.10).contains($0) } == true &&
            e.validHRSeconds > 0
        }

        // Group by day for multi-day median/MAD normalization.
        var byDay: [String: [MinuteEvidence]] = [:]
        for m in quietMinutes {
            let key = calendarDayKey(m.unix, calendar)
            byDay[key, default: []].append(m)
        }

        // Eligible days from raw samples: at least 60 quiet-qualified minutes in the day.
        let eligibleSampleDays = byDay.filter { $0.value.count >= 60 }

        // Build per-day (hrMedian, lnRMSSDMedian) from raw samples (gap-aware 5-min windows),
        // then supplement older days within the 14-day window from persisted DayMetrics when
        // the caller passed a bounded 72h rolling sample window.
        var perDayMetrics: [String: (hr: Double, lnRMSSD: Double, startUnix: Int, endUnix: Int)] = [:]
        for (dayKey, dayMinutes) in eligibleSampleDays {
            let hrs = dayMinutes.compactMap { $0.hr.map(Double.init) }.filter { $0 > 0 }
            guard !hrs.isEmpty else { continue }
            let dayLnValues = computeLnRMSSDWindowsForDay(dayMinutes)
            guard !dayLnValues.isEmpty else { continue }
            perDayMetrics[dayKey] = (
                hr: Stats.median(hrs),
                lnRMSSD: Stats.median(dayLnValues),
                startUnix: dayMinutes.first?.unix ?? nowUnix,
                endUnix: dayMinutes.last?.unix ?? nowUnix
            )
        }

        if !priorDays.isEmpty && perDayMetrics.count < Self.calibrationDays {
            // A saved daily aggregate has no exact intraday cutoff. It is safe
            // only for completed days strictly before the raw input's first day.
            // Do not use a future/current-day aggregate to calibrate replay.
            let oldestRawKey = evidence.first.map { calendarDayKey($0.unix, calendar) }
                ?? calendarDayKey(nowUnix, calendar)
            let today = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(nowUnix)))
            var completed: [String: (start: Int, end: Int)] = [:]
            for offset in 1...Self.calibrationDays {
                guard let start = calendar.date(byAdding: .day, value: -offset, to: today),
                      let end = calendar.date(byAdding: .day, value: 1, to: start) else { continue }
                let first = Int(start.timeIntervalSince1970)
                let last = Int(end.timeIntervalSince1970) - 1
                guard first >= cutoff, last < nowUnix else { continue }
                completed[calendar.dateKey(for: start)] = (first, last)
            }
            for day in priorDays where day.dateKey < oldestRawKey && perDayMetrics[day.dateKey] == nil {
                guard let range = completed[day.dateKey],
                      let awakeLn = day.awakeLnRMSSD, awakeLn.isFinite,
                      let awakeRHR = day.awakeRestingHR, awakeRHR.isFinite,
                      (40...130).contains(awakeRHR) else { continue }
                perDayMetrics[day.dateKey] = (hr: awakeRHR, lnRMSSD: awakeLn,
                    startUnix: range.start, endUnix: range.end)
            }
        }

        guard perDayMetrics.count >= Self.minCalibrationDays else { return nil }
        let sortedDayKeys = perDayMetrics.keys.sorted().suffix(Self.calibrationDays)
        let selected = sortedDayKeys.compactMap { perDayMetrics[$0] }
        guard selected.count >= Self.minCalibrationDays else { return nil }

        // Personal quiet-awake HR reference: prefer minute-level median when all days came from
        // raw samples; otherwise median of daily quiet-awake medians.
        let sampleDayEvidence = sortedDayKeys.flatMap { eligibleSampleDays[$0] ?? [] }
        let hrValues: [Double]
        if sampleDayEvidence.count >= 10 && sortedDayKeys.allSatisfy({ eligibleSampleDays[$0] != nil }) {
            hrValues = sampleDayEvidence.compactMap { Double($0.hr ?? 0) }.filter { $0 > 0 }
        } else {
            hrValues = selected.map(\.hr)
        }
        guard !hrValues.isEmpty else { return nil }
        let hrMean = Stats.median(hrValues)
        guard !hrMean.isNaN else { return nil }
        let hrMAD = medianAbsoluteDeviation(hrValues, median: hrMean)

        let lnRMSSDValues = selected.map(\.lnRMSSD)
        let lnRMSSDMedian = Stats.median(lnRMSSDValues)
        guard !lnRMSSDMedian.isNaN else { return nil }
        let lnRMSSDMAD = medianAbsoluteDeviation(lnRMSSDValues, median: lnRMSSDMedian)

        let start = selected.map(\.startUnix).min() ?? nowUnix
        let end = selected.map(\.endUnix).max() ?? nowUnix

        return QuietAwakeReference(
            hrMean: hrMean,
            hrMAD: hrMAD,
            lnRMSSDMedian: lnRMSSDMedian,
            lnRMSSDMAD: lnRMSSDMAD,
            calibrationDays: selected.count,
            dateRangeStart: start,
            dateRangeEnd: end
        )
    }

    /// Compute gap-aware 5-minute lnRMSSD values within one calibration day.
    private static func computeLnRMSSDWindowsForDay(_ dayMinutes: [MinuteEvidence]) -> [Double] {
        var dailyWindows: [Double] = []
        var by5Min: [Int: [MinuteEvidence]] = [:]
        for m in dayMinutes {
            let bucket = m.unix / windowSeconds * windowSeconds
            by5Min[bucket, default: []].append(m)
        }
        for (_, windowMinutes) in by5Min {
            guard windowMinutes.count == windowSeconds / scoringCadenceSeconds else { continue }
            let orderedMins = windowMinutes.sorted { $0.unix < $1.unix }
            // Calibration is based on timestamped historical worn rows. Never
            // concatenate minute-level RR arrays or mix live transports.
            let windowSamples = qualifiedHistoricalRRRows(orderedMins.flatMap(\.samples))
            guard !windowSamples.isEmpty else { continue }
            let hrv = Hrv.fromSamples(windowSamples)
            guard hrv.nnBeats >= Hrv.minCleanBeats, let rmssd = hrv.rmssdMS, rmssd.isFinite, rmssd > 0 else { continue }
            dailyWindows.append(log(rmssd))
        }
        return dailyWindows
    }

    private static func medianAbsoluteDeviation(_ values: [Double], median: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let deviations = values.map { abs($0 - median) }
        return Stats.median(deviations)
    }

    // MARK: - Scoring

    private static func scoreMinutes(
        _ evidence: [MinuteEvidence],
        reference: QuietAwakeReference?,
        nowUnix: Int
    ) -> [StressMinute] {
        guard let reference else { return [] }

        var minutes: [StressMinute] = []
        minutes.reserveCapacity(evidence.count)
        for idx in evidence.indices {
            let scored = scoreMinute(at: idx, in: evidence, reference: reference)
            minutes.append(scored)
        }
        return minutes
    }

    private static func scoreMinute(
        at index: Int,
        in evidence: [MinuteEvidence],
        reference: QuietAwakeReference
    ) -> StressMinute {
        let ev = evidence[index]
        let minuteStart = ev.unix

        // Determine method and confidence.
        let hasRR = !ev.rrIntervalsMS.isEmpty
        let hasHR = ev.validHRSeconds > 1 && ev.hr.map { (35...220).contains($0) } == true
        let motionMeasured = ev.dynamicAccelG != nil
        let motionQuiet = ev.dynamicAccelG.map { $0.isFinite && (0...0.10).contains($0) } == true
        let wearing = ev.wearing

        // Motion gate: missing motion means we cannot confirm stillness, but we
        // can still score if HR is present (HR-only fallback). Motion that is
        // measured and high disqualifies HRV-based scoring.
        let motionHigh = motionMeasured && ev.dynamicAccelG.map { $0 > 0.10 } == true

        var method: StressMethod = .unavailable
        var confidence: Confidence = .none
        var stressScore: Double?
        var unclamped: Double?
        var rrBeats = ev.rrIntervalsMS.count
        var measuredDuration = 0
        let estimated = false
        var provenance = "no valid cardiac evidence"

        if hasRR && wearing && !motionHigh {
            // Rolling 5-minute gap-aware historical HRV window when historical samples exist;
            // live RR sources remain source-isolated to avoid cross-transport double counting.
            let hrv: HrvResult
            if ev.source == .historical && !ev.samples.isEmpty {
                let windowStart = minuteStart - (windowSeconds - scoringCadenceSeconds)
                var windowSamples: [V18Sample] = []
                var cursor = index
                while cursor >= 0 && evidence[cursor].unix >= windowStart {
                    let item = evidence[cursor]
                    if item.wearing && item.source == .historical
                        && !(item.dynamicAccelG.map { $0 > 0.10 } ?? false) {
                        windowSamples.append(contentsOf: qualifiedHistoricalRRRows(item.samples))
                    }
                    cursor -= 1
                }
                let rolling = Hrv.fromSamples(windowSamples)
                hrv = rolling.nnBeats >= Hrv.minCleanBeats && rolling.lnRMSSD != nil
                    ? rolling : Hrv.fromSamples(qualifiedHistoricalRRRows(ev.samples))
            } else {
                hrv = Hrv.fromLiveSamples(ev.liveSamples)
            }

            if hrv.nnBeats >= Hrv.minCleanBeats, let rmssd = hrv.rmssdMS, rmssd > 0,
               let lnRMSSD = hrv.lnRMSSD,
               let deviation = hybridDeviation(lnRMSSD: lnRMSSD, hr: ev.hr, reference: reference) {
                // Same hybrid mapping used by provisional live estimates.
                // Observed HR and HRV evidence, not a forced low sleep score.
                let clamped = max(0.0, min(3.0, deviation))
                stressScore = Stats.rounded(clamped, 2)
                unclamped = deviation
                method = .hrv
                rrBeats = hrv.nnBeats
                measuredDuration = min(scoringCadenceSeconds, ev.observedRRSeconds,
                    Int(min(Double(scoringCadenceSeconds), max(0, ev.rrDurationSeconds)).rounded(.down)))
                provenance = "HRV RMSSD from \(hrv.nnBeats) NN beats (gap-aware); deviation \(String(format: "%.2f", deviation)) SD"
                // An incomplete minute or unverified motion cannot claim the
                // same confidence as a fully observed quiet historical minute.
                confidence = ev.source != .historical || !motionQuiet ? .low
                    : (ev.observedRRSeconds == scoringCadenceSeconds && ev.validHRSeconds == scoringCadenceSeconds ? .high : .medium)
            } else if hasHR && motionQuiet {
                // Fall back to HR-only within the same minute.
                let hrScore = hrOnlyScore(hr: ev.hr!, reference: reference)
                stressScore = hrScore.index
                unclamped = hrScore.unclamped
                method = .hrOnly
                confidence = .medium
                measuredDuration = min(scoringCadenceSeconds, ev.validHRSeconds)
                provenance = "HR-only fallback; \(ev.hr!) bpm vs quiet-awake median \(String(format: "%.0f", reference.hrMean)) bpm"
            }
        } else if hasHR && motionQuiet && wearing {
            // HR-only fallback: valid HR, personal calibration, quiet motion.
            let hrScore = hrOnlyScore(hr: ev.hr!, reference: reference)
            stressScore = hrScore.index
            unclamped = hrScore.unclamped
            method = .hrOnly
            confidence = .medium
            measuredDuration = min(scoringCadenceSeconds, ev.validHRSeconds)
            provenance = "HR-only (no RR); \(ev.hr!) bpm vs quiet-awake median \(String(format: "%.0f", reference.hrMean)) bpm"
        } else if hasHR && wearing && motionMeasured && !motionQuiet {
            // Motion present but not high enough to fully disqualify; HR-only with low confidence.
            let hrScore = hrOnlyScore(hr: ev.hr!, reference: reference)
            stressScore = hrScore.index
            unclamped = hrScore.unclamped
            method = .hrOnly
            confidence = .low
            measuredDuration = min(scoringCadenceSeconds, ev.validHRSeconds)
            provenance = "HR-only with measured motion; \(ev.hr!) bpm vs quiet-awake median"
        } else if !wearing {
            provenance = "band off wrist; no stress measured"
        } else if motionHigh {
            provenance = "measured motion above quiet threshold; no stress scored"
        } else {
            provenance = "no valid HR or RR; no stress scored"
        }

        if method == .unavailable && wearing && ev.validHRSeconds == 1 {
            provenance = "single HR second without qualified RR"
        }
        let finalIndex = stressScore.map { Stats.rounded($0, 2) } ?? 0.0
        // Never fabricate: if no method, index is 0 but confidence is none and
        // the UI must show "—", not a fabricated value.
        let displayIndex = (method == .unavailable) ? nil : finalIndex

        return StressMinute(
            unix: minuteStart,
            index: displayIndex ?? 0,
            unclampedScore: unclamped,
            method: method,
            confidence: confidence,
            source: ev.source,
            rrBeats: rrBeats,
            hr: ev.hr,
            measuredDurationSeconds: measuredDuration,
            estimated: estimated,
            provenance: provenance
        )
    }

    /// Shared mathematical mapping; live remains provisional because its
    /// motion evidence and sampling window are not equivalent to history.
    static func hybridDeviation(lnRMSSD: Double, hr: Int?, reference: QuietAwakeReference) -> Double? {
        guard lnRMSSD.isFinite else { return nil }
        let hrvScale = max(1.4826 * reference.lnRMSSDMAD, minLnRMSSDScale)
        let hrvZ = (reference.lnRMSSDMedian - lnRMSSD) / hrvScale
        var deviation = hrvZ
        if let hr, (35...220).contains(hr) {
            let hrScale = max(1.4826 * reference.hrMAD, minHRScale)
            let hrZ = (Double(hr) - reference.hrMean) / hrScale
            deviation = 0.65 * hrvZ + 0.35 * hrZ
        }
        return deviation.isFinite ? deviation : nil
    }

    private static func hrOnlyScore(hr: Int, reference: QuietAwakeReference) -> (index: Double, unclamped: Double) {
        // HR above quiet-awake median indicates stress. Scale by robust HR MAD-SD.
        let hrScale = max(1.4826 * reference.hrMAD, Self.minHRScale)
        let deviation = max(0, Double(hr) - reference.hrMean) / hrScale
        // Map HR deviation to 0-3 stress scale: 1 SD ≈ 1.0, 2 SD ≈ 2.0, 3+ SD ≈ 3.0.
        let clamped = max(0.0, min(3.0, deviation))
        return (Stats.rounded(clamped, 2), deviation)
    }

    // MARK: - EMA smoothing

    /// Apply 3-minute EMA smoothing, resetting across telemetry gaps
    /// (missing minutes) and model-version changes.
    private static func applyEMASmoothing(
        _ minutes: [StressMinute],
        reference: QuietAwakeReference?
    ) -> [StressMinute] {
        guard !minutes.isEmpty else { return [] }
        let alpha = 2.0 / (Double(emaWindowSeconds / scoringCadenceSeconds) + 1.0) // 3-min EMA

        var result: [StressMinute] = []
        var previous: Double?
        var previousUnix: Int?

        for minute in minutes {
            // Reset EMA across a telemetry gap (> 1 scoring cadence).
            if minute.method == .unavailable || (previousUnix.map { minute.unix - $0 > scoringCadenceSeconds } ?? false) {
                previous = nil
            }

            let raw = minute.index
            let smoothed: Double
            if let prev = previous {
                smoothed = alpha * raw + (1.0 - alpha) * prev
            } else {
                smoothed = raw
            }
            previous = minute.method == .unavailable ? nil : smoothed
            previousUnix = minute.unix

            // Smoothing a measured value is not interpolation of missing seconds.
            // Retain the evidence classification; report smoothing separately.
            let smoothingChanged = abs(smoothed - raw) > 0.001

            result.append(StressMinute(
                unix: minute.unix,
                index: Stats.rounded(smoothed, 2),
                unclampedScore: minute.unclampedScore,
                method: minute.method,
                confidence: minute.confidence,
                source: minute.source,
                rrBeats: minute.rrBeats,
                hr: minute.hr,
                measuredDurationSeconds: minute.measuredDurationSeconds,
                estimated: minute.estimated,
                provenance: minute.provenance + (smoothingChanged ? "; 3-min EMA smoothed" : "")
            ))
        }
        return result
    }

    // MARK: - Day splits

    private static func splitForMinutes(
        _ minutes: [StressMinute],
        reference: QuietAwakeReference?,
        kind: String,
        dateKey: String
    ) -> StressSplitV2 {
        guard !minutes.isEmpty else {
            return StressSplitV2(
                lowPct: nil, mediumPct: nil, highPct: nil, windows: 0,
                measuredDurationSeconds: 0, estimatedDurationSeconds: 0,
                reason: "no \(kind) minutes", dateKey: dateKey,
                coveragePct: 0
            )
        }
        let scored = minutes.filter { $0.method != .unavailable }
        guard !scored.isEmpty else {
            return StressSplitV2(
                lowPct: nil, mediumPct: nil, highPct: nil, windows: 0,
                measuredDurationSeconds: 0, estimatedDurationSeconds: 0,
                reason: "no scored \(kind) minutes", dateKey: dateKey,
                coveragePct: 0
            )
        }

        var low = 0, medium = 0, high = 0
        var measuredSeconds = 0
        let estimatedSeconds = 0
        for m in scored {
            if m.index < Self.lowBandMax { low += 1 }
            else if m.index < Self.mediumBandMax { medium += 1 }
            else { high += 1 }
            let clampedMeasured = min(scoringCadenceSeconds, max(0, m.measuredDurationSeconds))
            measuredSeconds += clampedMeasured
            // Do not infer coverage from smoothing or provisional scores.
            // A separate explicitly timed estimate would need its own evidence.
        }
        let total = Double(scored.count)
        let denomSeconds = max(1, minutes.count * scoringCadenceSeconds)
        let coveredSeconds = min(denomSeconds, measuredSeconds + estimatedSeconds)
        let coverage = min(100.0, 100.0 * Double(coveredSeconds) / Double(denomSeconds))

        return StressSplitV2(
            lowPct: Stats.rounded(100.0 * Double(low) / total, 1),
            mediumPct: Stats.rounded(100.0 * Double(medium) / total, 1),
            highPct: Stats.rounded(100.0 * Double(high) / total, 1),
            windows: scored.count,
            measuredDurationSeconds: measuredSeconds,
            estimatedDurationSeconds: estimatedSeconds,
            reason: nil,
            dateKey: dateKey,
            coveragePct: Stats.rounded(coverage, 1)
        )
    }

    // MARK: - Helpers

    private static func isInWindows(_ unix: Int, windows: [(start: Int, end: Int)]) -> Bool {
        windows.contains { $0.start <= unix && unix <= $0.end }
    }

    private static func calendarDayKey(_ unix: Int, _ calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(unix))
        return calendar.dateKey(for: date) // uses JournalStore.dayKey equivalent
    }

    /// Physiological day boundary with canonical sleep-session authority.
    ///
    /// A minute belongs to the "day" you woke into: the calendar date of the
    /// end (wake) of the most recent canonical sleep window that starts at or
    /// before it. Daytime minutes after a night therefore share that night's
    /// wake date instead of being split at midnight, and minutes still inside a
    /// sleep window belong to that window's wake date. Windows are the
    /// canonical, edited sleep sessions passed in by the caller — never a
    /// re-derived or midnight boundary. With no applicable sleep window the
    /// plain calendar day is used, so a brand-new user is not blocked.
    static func physiologicalDayKey(_ unix: Int,
                                    sleepWindows: [(start: Int, end: Int)],
                                    calendar: Calendar = .current) -> String {
        let applicable = sleepWindows
            .filter { $0.start <= unix }
            .max { $0.start < $1.start }
        if let window = applicable {
            return calendarDayKey(window.end, calendar)
        }
        return calendarDayKey(unix, calendar)
    }

    // MARK: - Empty result

    private static func emptyResult(reason: String, nowUnix: Int, calibration: CalibrationRecord?) -> Result {
        let reference = calibration?.reference.flatMap { validReference($0, nowUnix: nowUnix) ? $0 : nil }
        return Result(
            minutes: [],
            latest: nil,
            live: nil,
            lastMeasured: nil,
            awakeSplit: StressSplitV2(
                lowPct: nil, mediumPct: nil, highPct: nil, windows: 0,
                measuredDurationSeconds: 0, estimatedDurationSeconds: 0,
                reason: reason, dateKey: "", coveragePct: 0
            ),
            sleepSplit: StressSplitV2(
                lowPct: nil, mediumPct: nil, highPct: nil, windows: 0,
                measuredDurationSeconds: 0, estimatedDurationSeconds: 0,
                reason: reason, dateKey: "", coveragePct: 0
            ),
            outsideWorkoutSplit: StressSplitV2(
                lowPct: nil, mediumPct: nil, highPct: nil, windows: 0,
                measuredDurationSeconds: 0, estimatedDurationSeconds: 0,
                reason: reason, dateKey: "", coveragePct: 0
            ),
            reference: reference,
            calibration: reference == nil ? nil : calibration,
            reason: reason,
            diagnostics: StressEngineDiagnostics(
                baselineAdmission: reference != nil, rrCoverage: false, motionEligibility: false,
                wristContact: false, historicalSync: false, cachePublished: false,
                staleTimestamps: false, liveRRConsumer: false,
                eligibleCalibrationDays: reference?.calibrationDays ?? 0,
                totalCalibrationDays: reference?.calibrationDays ?? 0,
                rejectedMinutes: 0, totalMinutes: 0, sources: [], modelVersion: Self.modelVersion
            )
        )
    }

    // MARK: - Calibration persistence

    private static func loadCalibration(deviceID: String? = nil) -> CalibrationRecord? {
        guard let data = UserDefaults.standard.data(forKey: calibrationDefaultsKey(deviceID: deviceID)),
              let record = try? JSONDecoder().decode(CalibrationRecord.self, from: data) else { return nil }
        return record
    }

    static func acceptPersonalCalibration(_ result: inout Result) {
        guard let reference = result.calibrationToSave else { return }
        result.calibrationToSave = nil
        persistCalibration(reference: reference, eligibleDays: reference.calibrationDays)
    }

    private static func persistCalibration(reference: QuietAwakeReference, eligibleDays: Int, deviceID: String? = nil) {
        let record = CalibrationRecord(
            reference: reference,
            lastCalibratedUnix: Int(Date().timeIntervalSince1970),
            eligibleDays: eligibleDays
        )
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: calibrationDefaultsKey(deviceID: deviceID))
        }
    }
}

// MARK: - Calendar key helper (matches JournalStore.dayKey)

extension Calendar {
    func dateKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = self.timeZone
        return formatter.string(from: date)
    }
}

// MARK: - Durable replay / continuity

/// Durable stress replay and live/historical continuity over the
/// `stress_minute` table. Reads never recompute; they return exactly what was
/// persisted for the current model version, so a regression can be rolled back
/// without losing the raw archive. A model-version bump naturally isolates
/// minutes scored under a different engine.
enum StressStore {
    /// Replay only explicitly personal rows, never the all-device admin view.
    static func replayPersonalArchive(database: HistoryDatabase, from start: Int, through end: Int)
        -> [StressEngineV2.StressMinute] {
        (try? database.personalStressMinutes(modelVersion: StressEngineV2.modelVersion,
                                             from: start, through: end)) ?? []
    }

    static func persistPersonalArchive(_ result: StressEngineV2.Result, to database: HistoryDatabase) throws -> Int {
        try database.commitStressMinutes(result.minutes.filter { !$0.usesLiveTransport },
                                         modelVersion: StressEngineV2.modelVersion)
    }

    /// Replay durable minutes for a model version within an inclusive range.
    static func replay(database: HistoryDatabase,
                       modelVersion: Int = StressEngineV2.modelVersion,
                       deviceID: String? = nil,
                       from start: Int, through end: Int) -> [StressEngineV2.StressMinute] {
        (try? database.stressMinutes(modelVersion: modelVersion, from: start, through: end, deviceID: deviceID)) ?? []
    }

    /// The most recent durable minute at or before `unix`, bridging live and
    /// historical views without a recompute. Nil when nothing is persisted yet.
    static func latest(database: HistoryDatabase,
                       modelVersion: Int = StressEngineV2.modelVersion,
                       deviceID: String? = nil,
                       atOrBefore unix: Int) -> StressEngineV2.StressMinute? {
        try? database.latestStressMinute(modelVersion: modelVersion, atOrBefore: unix, deviceID: deviceID)
    }

    /// Persist freshly scored minutes idempotently. Returns the inserted count.
    @discardableResult
    static func persist(_ minutes: [StressEngineV2.StressMinute],
                        to database: HistoryDatabase,
                        modelVersion: Int = StressEngineV2.modelVersion,
                        deviceID: String? = nil) -> Int {
        (try? database.commitStressMinutes(minutes, modelVersion: modelVersion, deviceID: deviceID)) ?? 0
    }
}

// MARK: - Legacy type adapter (view consumption with fallback)

/// Maps a V2 result onto the legacy `StressResult`/`StressSplit`/`StressPoint`
/// types the existing views already render, so StressEngineV2 can be the
/// consumed production path without rewriting the UI. The caller keeps the
/// protected `StressWindows` path as a fallback when V2 is unavailable.
extension StressEngineV2.Result {
    /// Per-minute series in the legacy point shape, chronological.
    var legacySeries: [StressPoint] {
        minutes.compactMap { minute in
            guard minute.method != .unavailable else { return nil }
            return StressPoint(unix: minute.unix, index: minute.index,
                               unclampedScore: minute.unclampedScore)
        }
    }

    /// The awake split in the legacy shape. `durationCoverageSeconds` is only
    /// asserted when every scored minute was directly measured (not EMA-filled).
    var legacyAwakeSplit: StressSplit {
        awakeSplit.legacySplit
    }

    var legacyOutsideWorkoutSplit: StressSplit {
        outsideWorkoutSplit.legacySplit
    }

    var legacySleepSplit: StressSplit {
        sleepSplit.legacySplit
    }

    /// Live `StressResult` for the gauge. Uses the fresh live minute when within
    /// the freshness gate; otherwise returns an unavailable result that still
    /// carries the last measured timestamp for historical display.
    func legacyStressResult(now: Date = Date()) -> StressResult {
        let nowUnix = Int(now.timeIntervalSince1970)
        if let live, (0..<StressEngineV2.freshnessSeconds).contains(nowUnix - live.unix) {
            let diag = StressDiagnostics(
                baselineMean: reference?.hrMean,
                baselineSD: reference?.hrMAD,
                baselineDays: reference?.calibrationDays ?? 0,
                eligibleRRWindows: live.rrBeats,
                rejectedRRWindows: nil,
                unclampedScore: live.unclampedScore,
                finalScore: live.index,
                lastUpdateUnix: live.unix,
                unavailableReason: nil
            )
            return StressResult(index: live.index, reason: nil, diagnostics: diag)
        }
        let last = lastMeasured ?? latest
        let diag = StressDiagnostics(
            baselineMean: reference?.hrMean,
            baselineSD: reference?.hrMAD,
            baselineDays: reference?.calibrationDays ?? 0,
            eligibleRRWindows: last?.rrBeats ?? 0,
            rejectedRRWindows: nil,
            unclampedScore: last?.unclampedScore,
            finalScore: nil,
            lastUpdateUnix: last?.unix,
            unavailableReason: reason ?? "No recent awake stress window; historical values remain in the chart"
        )
        return StressResult(index: nil,
                            reason: reason ?? "No recent awake stress window; historical values remain in the chart",
                            diagnostics: diag)
    }
}

extension StressEngineV2.StressSplitV2 {
    /// Convert to the legacy `StressSplit`. Duration coverage is asserted only
    /// when the split has windows and no provisionally estimated seconds.
    var legacySplit: StressSplit {
        StressSplit(
            highPct: highPct, mediumPct: mediumPct, lowPct: lowPct,
            windows: windows, reason: reason,
            durationCoverageSeconds: (windows > 0 && estimatedDurationSeconds == 0)
                ? measuredDurationSeconds : nil
        )
    }
}

// MARK: - LiveRRRecord source extension

extension LiveRRRecord {
    /// The normalized stress source label for this record.
    var stressSource: String {
        source
    }
}

// MARK: - HistoricalCaptureRecovery.merged accessor

/// Re-export the dedup helper used across the stress pipeline.
extension HistoricalCaptureRecovery {
    static func mergedValues(_ samples: [V18Sample]) -> [V18Sample] {
        merged(samples).values.sorted { $0.unix < $1.unix }
    }
}

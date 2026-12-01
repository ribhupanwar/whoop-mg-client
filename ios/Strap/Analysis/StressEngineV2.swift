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
        let estimated: Bool          // true when the score is EMA-interpolated, not directly measured
        let provenance: String       // human-readable data lineage
    }

    /// Per-day stress distribution split.
    struct StressSplitV2: Codable, Equatable {
        let lowPct: Double?
        let mediumPct: Double?
        let highPct: Double?
        let windows: Int
        let measuredDurationSeconds: Int   // seconds with direct measurement
        let estimatedDurationSeconds: Int  // seconds covered by EMA interpolation
        let reason: String?
        let dateKey: String
        let coveragePct: Double            // 0-100 share of the day with valid data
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
        static let version = 2
        static let modelVersion = 1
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

    /// Persisted calibration, keyed by user. Model version 1.
    private static let calibrationKey = "strap.stress.engine.v2.calibration"
    static let modelVersion = 1

    // MARK: - Entry point: build from historical samples

    /// Build a V2 stress result from a captured sample window plus live RR
    /// evidence. `sleepWindows` and `workoutWindows` are [start, end] inclusive
    /// unix spans to exclude from the awake split.
    static func build(
        samples: [V18Sample],
        liveRecords: [LiveRRRecord] = [],
        sleepWindows: [(start: Int, end: Int)] = [],
        workoutWindows: [(start: Int, end: Int)] = [],
        nowUnix: Int = Int(Date().timeIntervalSince1970),
        calendar: Calendar = .current,
        reuseCalibration: Bool = false
    ) -> Result {
        // 1. Deduplicate samples by second, preferring richer RR payloads.
        let ordered = HistoricalCaptureRecovery.merged(samples.filter { $0.unix <= nowUnix }).values.sorted { $0.unix < $1.unix }
        guard !ordered.isEmpty else {
            return emptyResult(reason: "no retained sensor history", nowUnix: nowUnix)
        }

        // 2. Ingest live RR records into source-separated minute buckets.
        var liveByMinute: [Int: [LiveRRRecord]] = [:]
        for record in liveRecords where record.sample.unix <= nowUnix {
            let minute = record.sample.unix / scoringCadenceSeconds * scoringCadenceSeconds
            liveByMinute[minute, default: []].append(record)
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
            return emptyResult(reason: "no eligible cardiac evidence", nowUnix: nowUnix)
        }

        // 4. Build or recover the personal quiet-awake reference (14-day calibration).
        let calibration = reuseCalibration ? loadCalibration() : nil
        let freshReference = buildReference(
            from: evidence.filter { !isInWindows($0.unix, windows: sleepWindows + workoutWindows) },
            existing: calibration?.reference,
            nowUnix: nowUnix,
            calendar: calendar
        )

        let reference = freshReference ?? calibration?.reference.flatMap { validReference($0, nowUnix: nowUnix) ? $0 : nil }

        // 5. Score each minute with the selected method.
        let scored = scoreMinutes(evidence, reference: reference, nowUnix: nowUnix)

        // 6. Apply 3-minute EMA smoothing, resetting across gaps and model changes.
        let smoothed = applyEMASmoothing(scored, reference: reference)

        // 7. Build day-level splits.
        let dayKey = physiologicalDayKey(nowUnix, sleepWindows: sleepWindows, calendar: calendar)
        let dayMinutes = smoothed.filter { physiologicalDayKey($0.unix, sleepWindows: sleepWindows, calendar: calendar) == dayKey }
        let awakeSplit = splitForMinutes(
            dayMinutes.filter { !isInWindows($0.unix, windows: sleepWindows + workoutWindows) },
            reference: reference, kind: "awake", dateKey: dayKey
        )
        let sleepSplit = splitForMinutes(
            dayMinutes.filter { isInWindows($0.unix, windows: sleepWindows) },
            reference: reference, kind: "sleep", dateKey: dayKey
        )
        let outsideWorkoutSplit = splitForMinutes(
            dayMinutes.filter { !isInWindows($0.unix, windows: workoutWindows) },
            reference: reference, kind: "outsideWorkout", dateKey: dayKey
        )

        // 8. Latest / live / last-measured.
        let latest = smoothed.last
        let live = latest.flatMap { point in
            point.method != .unavailable && (0...Self.freshnessSeconds).contains(nowUnix - point.unix) ? point : nil
        }
        let lastMeasured = smoothed.last { $0.method != .unavailable && !$0.estimated }

        // 9. Diagnostics.
        let diagnostics = StressEngineDiagnostics(
            baselineAdmission: reference != nil,
            rrCoverage: evidence.contains { !$0.rrIntervalsMS.isEmpty },
            motionEligibility: evidence.contains { $0.dynamicAccelG != nil },
            wristContact: evidence.contains { $0.wearing },
            historicalSync: true,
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

        // Persist calibration if we have a new reference.
        if reuseCalibration, let freshReference,
           calibration?.reference == nil || (calibration?.lastCalibratedUnix ?? 0) < nowUnix - 86_400 {
            persistCalibration(reference: freshReference, eligibleDays: freshReference.calibrationDays)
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
            diagnostics: diagnostics
        )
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
            let z = (reference.lnRMSSDMedian - ln) / max(reference.lnRMSSDMAD, 0.01)
            guard z.isFinite else { continue }
            return StressMinute(unix: item.latestUnix / scoringCadenceSeconds * scoringCadenceSeconds,
                index: Stats.rounded(max(0, min(3, z)), 2),
                unclampedScore: z, method: .hrv, confidence: .low, source: source,
                rrBeats: result.nnBeats, hr: samples.last?.heartRate,
                measuredDurationSeconds: 0, estimated: true,
                provenance: "Live RR rolling window; motion unverified; low confidence")
        }
        return nil
    }

    /// Provisional HR-only stress when live RR is too sparse for an NN window.
    /// This is NOT a WHOOP-equivalent score or a durable scored minute.
    /// Require a fresh, on-wrist HR reading and a real personal calibration;
    /// unknown motion lowers confidence rather than pretending it is quiet.
    static func estimateLiveHeartRate(
        hr: Int, observedUnix: Int, reference: QuietAwakeReference,
        nowUnix: Int, onWrist: Bool, workoutActive: Bool,
        motionG: Double? = nil
    ) -> StressMinute? {
        guard onWrist, !workoutActive, validReference(reference, nowUnix: nowUnix),
              (35...220).contains(hr), (0...10).contains(nowUnix - observedUnix) else {
            return nil
        }
        if let motionG {
            guard motionG.isFinite, (0...0.10).contains(motionG) else { return nil }
        }
        let score = hrOnlyScore(hr: hr, reference: reference)
        return StressMinute(
            unix: observedUnix, index: score.index, unclampedScore: score.unclamped,
            method: .hrOnly, confidence: .low, source: .none,
            rrBeats: 0, hr: hr, measuredDurationSeconds: 0, estimated: true,
            provenance: motionG == nil
                ? "Provisional live HR; motion unverified; personal awake baseline"
                : "Provisional live HR; quiet IMU motion; personal awake baseline"
        )
    }

    // MARK: - Minute evidence construction

    private static func buildMinuteEvidence(
        from samples: [V18Sample],
        liveByMinute: [Int: [LiveRRRecord]],
        sleepWindows: [(start: Int, end: Int)],
        workoutWindows: [(start: Int, end: Int)],
        nowUnix: Int
    ) -> [MinuteEvidence] {
        // Group samples by minute, deduplicating by second.
        var byMinute: [Int: [V18Sample]] = [:]
        for sample in samples {
            let minute = sample.unix / scoringCadenceSeconds * scoringCadenceSeconds
            byMinute[minute, default: []].append(sample)
        }

        var evidence: [MinuteEvidence] = []
        let allMinutes = Set(byMinute.keys).union(Set(liveByMinute.keys)).sorted()

        for minute in allMinutes {
            let samples = byMinute[minute] ?? []
            let live = liveByMinute[minute] ?? []

            // Canonical HR: prefer the record with valid HR; missing HR is not zero.
            let hr = samples.compactMap { $0.heartRate }.filter { (25...230).contains($0) }.first
            // Canonical motion: genuinely measured only; nil = unknown, never assumed still.
            let motion = samples.compactMap { $0.dynamicAccelG }.first
            let wearing = samples.contains { $0.wearing }

            // Merge RR from historical and live sources, keeping them separate.
            var historicalRR: [Int] = []
            var liveBySource: [StressSource: [Int]] = [:]

            for sample in samples {
                let valid = sample.rrIntervalsMS.filter { (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains($0) }
                historicalRR.append(contentsOf: valid)
            }

            for record in live {
                let valid = record.sample.rrIntervalsMS.filter { (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains($0) }
                if !valid.isEmpty, let source = StressSource(rawValue: record.source),
                   source == .type40 || source == .standard2A37 {
                    liveBySource[source, default: []].append(contentsOf: valid)
                }
            }

            // Never double-count: prefer live source if present, else historical.
            let rrIntervals: [Int]
            let source: StressSource
            if let chosen = liveBySource.sorted(by: {
                if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
                return $0.key.rawValue < $1.key.rawValue
            }).first {
                rrIntervals = chosen.value
                source = chosen.key
            } else if !historicalRR.isEmpty {
                rrIntervals = historicalRR
                source = .historical
            } else {
                rrIntervals = []
                source = .none
            }

            let rrDuration = Double(rrIntervals.reduce(0, +)) / 1000.0

            let evidenceItem = MinuteEvidence(
                unix: minute,
                hr: hr,
                rrIntervalsMS: rrIntervals,
                dynamicAccelG: motion,
                wearing: wearing,
                source: source,
                rrDurationSeconds: rrDuration
            )
            evidence.append(evidenceItem)
        }

        return evidence
    }

    // MARK: - Reference / calibration

    private static func buildReference(
        from evidence: [MinuteEvidence],
        existing: QuietAwakeReference?,
        nowUnix: Int,
        calendar: Calendar
    ) -> QuietAwakeReference? {
        // Collect eligible awake-quiet minutes: wearing, HR present, motion measured and quiet.
        let cutoff = nowUnix - Self.calibrationDays * 86_400
        let quietMinutes = evidence.filter { e in
            e.unix >= cutoff && e.unix <= nowUnix && e.wearing &&
            e.hr.map { (40...130).contains($0) } == true &&
            e.dynamicAccelG.map { $0.isFinite && (0...0.10).contains($0) } == true
        }

        // Group by day for multi-day median/MAD normalization.
        var byDay: [String: [MinuteEvidence]] = [:]
        for m in quietMinutes {
            let key = calendarDayKey(m.unix, calendar)
            byDay[key, default: []].append(m)
        }

        // Eligible days: at least 60 quiet-qualified minutes in the day.
        let eligibleDays = byDay.filter { $0.value.count >= 60 }
        guard eligibleDays.count >= Self.minCalibrationDays else { return nil }

        // Take the most recent 14 calibration days.
        let sortedDays = eligibleDays.keys.sorted().suffix(Self.calibrationDays)
        let dayEvidence = sortedDays.flatMap { byDay[$0]! }

        // Personal quiet-awake HR reference (median).
        let hrValues = dayEvidence.compactMap { Double($0.hr ?? 0) }.filter { $0 > 0 }
        guard hrValues.count >= 10 else { return nil }
        let hrMean = Stats.median(hrValues)
        guard !hrMean.isNaN else { return nil }
        let hrMAD = medianAbsoluteDeviation(hrValues, median: hrMean)

        // HRV: lnRMSSD per eligible 5-minute window, then median/MAD across days.
        let selectedDays = eligibleDays.filter { sortedDays.contains($0.key) }
        let lnRMSSDValues = computeLnRMSSDPerDay(byDay: selectedDays)
        guard lnRMSSDValues.count >= Self.minCalibrationDays else { return nil }
        let lnRMSSDMedian = Stats.median(lnRMSSDValues)
        guard !lnRMSSDMedian.isNaN else { return nil }
        let lnRMSSDMAD = medianAbsoluteDeviation(lnRMSSDValues, median: lnRMSSDMedian)

        let start = dayEvidence.first?.unix ?? nowUnix
        let end = dayEvidence.last?.unix ?? nowUnix

        return QuietAwakeReference(
            hrMean: hrMean,
            hrMAD: hrMAD,
            lnRMSSDMedian: lnRMSSDMedian,
            lnRMSSDMAD: lnRMSSDMAD,
            calibrationDays: sortedDays.count,
            dateRangeStart: start,
            dateRangeEnd: end
        )
    }

    /// Compute one lnRMSSD value per calibration day from its 5-minute windows.
    private static func computeLnRMSSDPerDay(byDay: [String: [MinuteEvidence]]) -> [Double] {
        var result: [Double] = []
        for (_, dayMinutes) in byDay.sorted(by: { $0.key < $1.key }) {
            var dailyWindows: [Double] = []
            // Bucket into 5-minute windows within this day.
            var by5Min: [Int: [MinuteEvidence]] = [:]
            for m in dayMinutes {
                let bucket = m.unix / windowSeconds * windowSeconds
                by5Min[bucket, default: []].append(m)
            }
            for (_, windowMinutes) in by5Min {
                guard windowMinutes.count == windowSeconds / scoringCadenceSeconds else { continue } // five minute records, not 60
                var allRR: [Int] = []
                for m in windowMinutes.sorted(by: { $0.unix < $1.unix }) { allRR.append(contentsOf: m.rrIntervalsMS) }
                guard allRR.count >= Hrv.minCleanBeats else { continue }
                let hrv = Hrv.fromRR(allRR.map(Double.init))
                guard hrv.nnBeats >= Hrv.minCleanBeats, let rmssd = hrv.rmssdMS, rmssd.isFinite, rmssd > 0 else { continue }
                dailyWindows.append(log(rmssd))
            }
            if !dailyWindows.isEmpty { result.append(Stats.median(dailyWindows)) }
        }
        return result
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
        for ev in evidence {
            let scored = scoreMinute(ev, reference: reference)
            minutes.append(scored)
        }
        return minutes
    }

    private static func scoreMinute(
        _ ev: MinuteEvidence,
        reference: QuietAwakeReference
    ) -> StressMinute {
        let minuteStart = ev.unix

        // Determine method and confidence.
        let hasRR = !ev.rrIntervalsMS.isEmpty
        let hasHR = ev.hr.map { (35...220).contains($0) } == true
        let motionMeasured = ev.dynamicAccelG != nil
        let motionQuiet = ev.dynamicAccelG.map { $0.isFinite && (0...0.10).contains($0) } == true
        let wearing = ev.wearing

        // Motion gate: missing motion means we cannot confirm stillness, but we
        // can still score if HR is present (HR-only fallback). Motion that is
        // measured and high disqualifies HRV-based scoring.
        let motionHigh = motionMeasured && ev.dynamicAccelG.map { $0 > 0.10 } == true

        var method: StressMethod = .unavailable
        var confidence: Confidence = .none
        var index: Double?
        var unclamped: Double?
        var rrBeats = ev.rrIntervalsMS.count
        var measuredDuration = 0
        var estimated = false
        var provenance = "no valid cardiac evidence"

        if hasRR && wearing && !motionHigh {
            // HRV path: RMSSD from RR intervals in this minute's window.
            let hrv = Hrv.fromRR(ev.rrIntervalsMS.map(Double.init))
            if hrv.nnBeats >= Hrv.minCleanBeats, let rmssd = hrv.rmssdMS, rmssd > 0, let lnRMSSD = hrv.lnRMSSD {
                let deviation = (reference.lnRMSSDMedian - lnRMSSD) / max(reference.lnRMSSDMAD, 0.01)
                let clamped = max(0.0, min(3.0, deviation))
                index = Stats.rounded(clamped, 2)
                unclamped = deviation
                method = .hrv
                rrBeats = hrv.nnBeats
                measuredDuration = Int(ev.rrDurationSeconds.rounded())
                provenance = "HRV RMSSD from \(hrv.nnBeats) NN beats; deviation \(String(format: "%.2f", deviation)) SD below personal median"
                confidence = .high
            } else if hasHR && motionQuiet {
                // Fall back to HR-only within the same minute.
                let hrScore = hrOnlyScore(hr: ev.hr!, reference: reference)
                index = hrScore.index
                unclamped = hrScore.unclamped
                method = .hrOnly
                confidence = .medium
                measuredDuration = 60
                provenance = "HR-only fallback; \(ev.hr!) bpm vs quiet-awake median \(String(format: "%.0f", reference.hrMean)) bpm"
            }
        } else if hasHR && motionQuiet && wearing {
            // HR-only fallback: valid HR, personal calibration, quiet motion.
            let hrScore = hrOnlyScore(hr: ev.hr!, reference: reference)
            index = hrScore.index
            unclamped = hrScore.unclamped
            method = .hrOnly
            confidence = .medium
            measuredDuration = 60
            provenance = "HR-only (no RR); \(ev.hr!) bpm vs quiet-awake median \(String(format: "%.0f", reference.hrMean)) bpm"
        } else if hasHR && wearing && motionMeasured && !motionQuiet {
            // Motion present but not high enough to fully disqualify; HR-only with low confidence.
            let hrScore = hrOnlyScore(hr: ev.hr!, reference: reference)
            index = hrScore.index
            unclamped = hrScore.unclamped
            method = .hrOnly
            confidence = .low
            measuredDuration = 60
            provenance = "HR-only with measured motion; \(ev.hr!) bpm vs quiet-awake median"
        } else if !wearing {
            provenance = "band off wrist; no stress measured"
        } else if motionHigh {
            provenance = "measured motion above quiet threshold; no stress scored"
        } else {
            provenance = "no valid HR or RR; no stress scored"
        }

        let finalIndex = index.map { Stats.rounded($0, 2) } ?? 0.0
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

    private static func hrOnlyScore(hr: Int, reference: QuietAwakeReference) -> (index: Double, unclamped: Double) {
        // HR above quiet-awake median indicates stress. Scale by HR MAD.
        let deviation = max(0, Double(hr) - reference.hrMean) / max(reference.hrMAD, 1.0)
        // Map HR deviation to 0-3 stress scale: 1 MAD ≈ 1.0 SD, 2 MAD ≈ 2.0, 3+ MAD ≈ 3.0.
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

            // Mark as estimated when the EMA moved the value away from raw.
            let estimated = abs(smoothed - raw) > 0.001 || minute.method == .unavailable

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
                estimated: estimated,
                provenance: minute.provenance + (estimated ? "; 3-min EMA smoothed" : "")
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
        var estimatedSeconds = 0
        for m in scored {
            if m.index < Self.lowBandMax { low += 1 }
            else if m.index < Self.mediumBandMax { medium += 1 }
            else { high += 1 }
            measuredSeconds += m.measuredDurationSeconds
            if m.estimated { estimatedSeconds += scoringCadenceSeconds }
        }
        let total = Double(scored.count)
        let measuredTotal = measuredSeconds + estimatedSeconds
        let coverage = measuredTotal > 0 ? 100.0 * Double(measuredTotal) / Double(scored.count * scoringCadenceSeconds) : 0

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

    private static func emptyResult(reason: String, nowUnix: Int) -> Result {
        Result(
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
            reference: nil,
            calibration: nil,
            reason: reason,
            diagnostics: StressEngineDiagnostics(
                baselineAdmission: false, rrCoverage: false, motionEligibility: false,
                wristContact: false, historicalSync: false, cachePublished: false,
                staleTimestamps: false, liveRRConsumer: false,
                eligibleCalibrationDays: 0, totalCalibrationDays: 0,
                rejectedMinutes: 0, totalMinutes: 0, sources: [], modelVersion: Self.modelVersion
            )
        )
    }

    // MARK: - Calibration persistence

    private static func loadCalibration() -> CalibrationRecord? {
        guard let data = UserDefaults.standard.data(forKey: calibrationKey),
              let record = try? JSONDecoder().decode(CalibrationRecord.self, from: data) else { return nil }
        return record
    }

    private static func persistCalibration(reference: QuietAwakeReference, eligibleDays: Int) {
        let record = CalibrationRecord(
            reference: reference,
            lastCalibratedUnix: Int(Date().timeIntervalSince1970),
            eligibleDays: eligibleDays
        )
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: calibrationKey)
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
    /// Replay durable minutes for a model version within an inclusive range.
    static func replay(database: HistoryDatabase,
                       modelVersion: Int = StressEngineV2.modelVersion,
                       from start: Int, through end: Int) -> [StressEngineV2.StressMinute] {
        (try? database.stressMinutes(modelVersion: modelVersion, from: start, through: end)) ?? []
    }

    /// The most recent durable minute at or before `unix`, bridging live and
    /// historical views without a recompute. Nil when nothing is persisted yet.
    static func latest(database: HistoryDatabase,
                       modelVersion: Int = StressEngineV2.modelVersion,
                       atOrBefore unix: Int) -> StressEngineV2.StressMinute? {
        try? database.latestStressMinute(modelVersion: modelVersion, atOrBefore: unix)
    }

    /// Persist freshly scored minutes idempotently. Returns the inserted count.
    @discardableResult
    static func persist(_ minutes: [StressEngineV2.StressMinute],
                        to database: HistoryDatabase,
                        modelVersion: Int = StressEngineV2.modelVersion) -> Int {
        (try? database.commitStressMinutes(minutes, modelVersion: modelVersion)) ?? 0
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
        if let live, (0...StressEngineV2.freshnessSeconds).contains(nowUnix - live.unix) {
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
    /// when the split has windows and no estimated (EMA-filled) seconds.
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

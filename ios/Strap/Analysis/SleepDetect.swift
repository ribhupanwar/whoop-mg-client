import Foundation

/// Actigraphy + heart-rate-drop sleep detector ported from `whoop/health.py`.
/// It finds the window and scores duration/continuity; the four-class estimate
/// is a separate pass over that window in `SleepStager`.
enum SleepDetect {
    static let onsetRecipe = 1
    static let quietAccelG = 0.08
    static let minSleepS = 3600
    static let maxSleepS = 12 * 3600 // WHOOP 5.80.2 TWELVE_HOUR limit (SleepWindow.swift)
    static let gapToleranceS = 300
    static let hrDropBPM = 5.0
    static let wakeObservationWindowS = 45 * 60
    /// Autonomic onset gate: HR must settle ≤ awakeMedian + 5 for ≥10 min sustained stillness.
    static let autonomicOnsetThresholdBPM = 5.0
    static let autonomicOnsetWindowS = 10 * 60
    
    // NOOP parity improvements
    /// Sparse gravity threshold: when gravity coverage < 50% of HR coverage, engage robustness branches
    static let sparseGravityCoverageThreshold = 0.5
    /// Sparse gravity uses lower stillness threshold
    static let sparseQuietAccelG = 0.10
    /// Motion-corroborated HR confirmation multipliers
    static let hrSleepBaselineMult = 1.05
    static let quiescentHrSleepMult = 1.15
    /// Off-wrist fractional backstop: drop run only when off-wrist fraction >= threshold
    static let maxOffWristSleepFraction = 0.5
    
    /// SQLite emits unique seconds in ascending order. Only skip deduplication
    /// after verifying that invariant on the supplied rows. All other callers
    /// retain the original whole-record selection, including conflicting ties.
    static func orderedEvidence(_ rows: [V18Sample]) -> [V18Sample] {
        for index in rows.indices.dropFirst() where rows[index - 1].unix >= rows[index].unix {
            return HistoricalCaptureRecovery.merged(rows).values.sorted { $0.unix < $1.unix }
        }
        return rows
    }

    /// Exact median of integral BPM observations selected by the existing
    /// movement predicate (35...220). Retain the whole-window reference, but
    /// avoid copying V18Sample rows and sorting a window-sized Double array.
    /// Every represented integer and its half-integer midpoint is exact.
    private static func activeMedianHR(_ rows: [V18Sample],
                                       where qualifies: (V18Sample) -> Bool) -> Double? {
        var counts = [Int](repeating: 0, count: 220 - 35 + 1)
        var count = 0
        for row in rows where qualifies(row) {
            counts[row.heartRate - 35] += 1
            count += 1
        }
        guard count > 0 else { return nil }
        let lowerRank = (count - 1) / 2
        let upperRank = count / 2
        var cumulative = 0
        var lower: Int?
        for index in counts.indices {
            cumulative += counts[index]
            if lower == nil && cumulative > lowerRank { lower = index + 35 }
            if cumulative > upperRank, let lower {
                return (Double(lower) + Double(index + 35)) / 2
            }
        }
        return nil // No rank outside the total can be observed.
    }

    /// Diagnostic trace callback for forensic gate analysis
    /// Emits structured JSON-like dictionaries per gate decision
    typealias TraceSink = ([String: Any]) -> Void

/// Sustained-quiet periods confirmed by a heart-rate drop.
    ///
    /// Motion alone is not enough — sitting still at a desk is not sleep — so
    /// a candidate must also sit below the capture's active median by
    /// `hrDropBPM`. With no active seconds to compare against, the period is
    /// rejected rather than assumed.
    ///
    /// NOOP parity improvements:
    /// - Sparse gravity handling for WHOOP 5.0/MG
    /// - Motion-corroborated dual-band HR confirmation
    /// - Off-wrist fractional backstop
    /// - Structured diagnostic tracing
    static func detect(
        _ samples: [V18Sample],
        quietAccelG: Double = SleepDetect.quietAccelG,
        minSleepS: Int = SleepDetect.minSleepS,
        gapToleranceS: Int = SleepDetect.gapToleranceS,
        hrDropBPM: Double = SleepDetect.hrDropBPM,
        calendar: Calendar = .current,
        traceSink: TraceSink? = nil
    ) -> [SleepPeriod] {
        // Replayed records must not increase the duration of evidence or bias HR.
        let ordered = orderedEvidence(samples)
        guard !ordered.isEmpty else { return [] }
        
        // Sparse gravity detection (NOOP P0): when gravity coverage < 50% of HR coverage
        let gravSeconds = ordered.lazy.filter { $0.wearing && (35...220).contains($0.heartRate)
            && ($0.dynamicAccelG.map { $0.isFinite && $0 >= 0 } ?? false) }.count
        // orderedEvidence guarantees one row per second; no second Set is needed.
        let hrSeconds = ordered.lazy.filter { $0.wearing }.count
        let sparse = hrSeconds > 0 && Double(gravSeconds) / Double(hrSeconds) < sparseGravityCoverageThreshold
        if sparse {
            traceSink?(["gate": "sparseBridge", "verdict": "sparse", "gravityCoverageRatio": hrSeconds > 0 ? Double(gravSeconds) / Double(hrSeconds) : 0])
        }
        
        // Adjust stillness threshold for sparse gravity
        let effectiveQuietAccelG = sparse ? sparseQuietAccelG : quietAccelG
        
        let quiet = ordered.map { sample in
            guard let accel = sample.dynamicAccelG, accel.isFinite, accel >= 0 else { return false }
            return sample.wearing && (35...220).contains(sample.heartRate) && accel <= effectiveQuietAccelG
        }
        // An unknown acceleration is not an active waking observation.
        func measuredMovement(_ sample: V18Sample) -> Bool {
            guard sample.wearing, (35...220).contains(sample.heartRate),
                  let motion = sample.dynamicAccelG, motion.isFinite else { return false }
            return motion >= 0 && motion > effectiveQuietAccelG
        }
        guard let activeMedian = activeMedianHR(ordered, where: measuredMovement) else { return [] }
        
        let closed = GapClosing.closed(
            quiet, unix: ordered.map { $0.unix }, maxGapS: gapToleranceS
        )
        
        var periods: [SleepPeriod] = []
        var index = 0
        while index < ordered.count {
            guard closed[index] else {
                index += 1
                continue
            }
            let start = index
            while index < ordered.count && closed[index] {
                // No samples means no evidence of quiet. A gap longer than
                // the movement tolerance must split the candidate night.
                if index > start && ordered[index].unix - ordered[index - 1].unix - 1 > gapToleranceS {
                    break
                }
                index += 1
            }
            let end = index
            let fullDuration = ordered[end - 1].unix - ordered[start].unix + 1
            // Let the existing segment-level nocturnal eligibility and merge
            // rules examine short fragments. The final minimum-duration filter
            // still rejects fragments that do not merge into a qualifying night.
            let minCandidateS = minSleepS >= 3600 ? 45 * 60 : minSleepS
            guard fullDuration >= minCandidateS else {
                if fullDuration >= 15 * 60 {
                    traceSink?(["gate": "preSplitMinSleep", "verdict": "dropped",
                                "start": ordered[start].unix, "end": ordered[end - 1].unix,
                                "duration": fullDuration, "min": minCandidateS])
                }
                continue
            }

            let fullRun = Array(ordered[start..<end])
            let runSegments = splitRunAtHRTransitions(
                fullRun, activeMedian: activeMedian, hrDropBPM: hrDropBPM,
                minSegmentS: minSleepS,
                minFragmentS: minSleepS >= 3600 ? 45 * 60 : nil,
                calendar: calendar,
                traceSink: traceSink
            )
            for run in runSegments {
                traceSink?(["gate": "actigraphy", "verdict": "candidate", "start": fullRun[0].unix,
                            "segmentStart": run[0].unix, "segmentEnd": run[run.count - 1].unix,
                            "awakeHR": activeMedian])
                let startHour = calendar.component(
                    .hour, from: Date(timeIntervalSince1970: TimeInterval(run[0].unix))
                )
                let allowMergeFragment = (startHour >= 20 || startHour < 8)
                    && minSleepS >= 3600
                let segmentMinSleepS = allowMergeFragment ? 45 * 60 : minSleepS
                let duration = run[run.count - 1].unix - run[0].unix + 1
                guard duration >= segmentMinSleepS else {
                    traceSink?(["gate": "postSplitMinSleep", "verdict": "dropped",
                                "segmentStart": run[0].unix, "segmentEnd": run[run.count - 1].unix,
                                "duration": duration, "min": segmentMinSleepS])
                    continue
                }
            // A short evening rest or lying still is easily mistaken for
            // sleep by actigraphy plus HR drop. Require substantially longer
            // evidence for daytime/evening sleep candidates. Overnight
            // sessions retain the original minimum for fragmented sleep.
            let daytime = (8..<22).contains(startHour)
            if daytime && duration < max(minSleepS, 90 * 60) {
                // Early-evening sleep (20:00-21:59) split by a brief arousal can
                // sit between 60 and 90 minutes before merging with the overnight
                // session. Qualify only with >= 30 min of sustained quiet state-2
                // evidence; daytime rests (< 20:00) and unconfirmed evening rests
                // still require the full 90-minute threshold.
                let earlyEveningQualified: Bool
                if startHour >= 20 {
                    let quietSleepRows = run.filter {
                        $0.wearing && (35...220).contains($0.heartRate)
                            && $0.sleepState == 2
                            && ($0.dynamicAccelG.map { $0.isFinite && (0...effectiveQuietAccelG).contains($0) } ?? false)
                    }
                    let quietSleepSeconds = quietSleepRows.count // canonical run, unique seconds
                    let contiguousSleep = longestQuietSleepSpanSeconds(quietSleepRows, maxMicroGapS: 30)
                    earlyEveningQualified = quietSleepSeconds >= 30 * 60 && contiguousSleep >= 30 * 60
                } else {
                    earlyEveningQualified = false
                }
                traceSink?(["gate": "earlyEvening90Min",
                            "verdict": earlyEveningQualified ? "qualified" : "dropped",
                            "startHour": startHour, "segmentStart": run[0].unix,
                            "segmentEnd": run[run.count - 1].unix, "duration": duration])
                guard earlyEveningQualified else { continue }
            }
            
            // Run segments are timestamp-filtered subsets of orderedEvidence,
            // never replays: the same count as the former distinct-second sets.
            let runHRs = run.compactMap { row -> Double? in
                row.wearing && (35...220).contains(row.heartRate) ? Double(row.heartRate) : nil
            }
            let wornSeconds = runHRs.count
            let observedSeconds = run.count
            // Avoid interpreting sparse or off-wrist quiet records as sleep.
            guard observedSeconds >= minSleepS / 2,
                  wornSeconds * 5 >= observedSeconds * 4,
                  !runHRs.isEmpty else {
                traceSink?(["gate": "coverage", "verdict": "dropped",
                            "observedSeconds": observedSeconds, "wornSeconds": wornSeconds,
                            "minSleepS": minSleepS])
                continue
            }
            
            // Primary HR drop gate (original STRAP): run median must be below active median by hrDropBPM
            let primaryThreshold = activeMedian - hrDropBPM
            
            // Motion-corroborated dual-band HR confirmation (NOOP P1)
            let deeplyQuiescent = runIsDeeplyQuiescent(run)
            let adaptiveThreshold = deeplyQuiescent ? activeMedian * quiescentHrSleepMult : activeMedian * hrSleepBaselineMult
            
            // Stillness alone cannot prove sleep. Keep the established HR-drop
            // gate until relaxed thresholds have independent validation.
            // The stricter threshold also agrees with the HR transition splitter.
            let effectiveThreshold = min(primaryThreshold, adaptiveThreshold)
            let runMedianHR = Stats.median(runHRs)
            guard runMedianHR <= effectiveThreshold else {
                traceSink?(["gate": "hrConfirm", "verdict": "dropped", 
                            "runMedianHR": runMedianHR, "primaryThreshold": primaryThreshold,
                            "adaptiveThreshold": adaptiveThreshold, "effectiveThreshold": effectiveThreshold,
                            "deeplyQuiescent": deeplyQuiescent])
                continue
            }
            
            traceSink?(["gate": "hrConfirm", "verdict": "passed", 
                        "runMedianHR": runMedianHR, "primaryThreshold": primaryThreshold,
                        "adaptiveThreshold": adaptiveThreshold, "effectiveThreshold": effectiveThreshold,
                        "deeplyQuiescent": deeplyQuiescent])
            
            // Off-wrist fractional backstop (NOOP P1)
            let offWristFraction = computeOffWristFraction(run)
            if offWristFraction >= maxOffWristSleepFraction {
                traceSink?(["gate": "offWrist", "verdict": "dropped", "offWristFraction": offWristFraction])
                continue
            }
            
            // A waking HR spike can make sedentary rest appear to have a
            // large HR drop. Require the candidate's lowest sustained HR
            // to be below the waking reference as an independent check.
            if daytime {
                guard let resting = Hrv.minimumRollingMean(runHRs, window: 300),
                      resting <= activeMedian * 0.95 else {
                    traceSink?(["gate": "daytimeGuard", "verdict": "dropped", "restingHR": Hrv.minimumRollingMean(runHRs, window: 300) as Any, "threshold": activeMedian * 0.95])
                    continue
                }
            }

            // WHOOP v18 inner[73] bits 4–5 encode a coarse band
            // wake(0)/still(1)/sleep(2)/up(3) state. It is NOT a sleep
            // stage or a definitive physiological measurement. Only use
            // sustained, positively identified "up" to veto a candidate;
            // do not require state=2, because the band's state lags onset
            // and may be absent/overridden on some firmware.
            let stateRows = run.lazy.filter { $0.sleepState != nil }
            let upRows = stateRows.lazy.filter { $0.sleepState == 3 }.count
            let declaredSleepRows = stateRows.lazy.filter { $0.sleepState == 2 }.count
            let declaredStillRows = stateRows.lazy.filter { $0.sleepState == 1 }.count
            // Early-evening quiet while reading or using a phone can last
            // hours and lower HR. Do not label pre-22:00 stillness as sleep
            // unless the band positively reports sustained sleep evidence.
            // This conservative gate may leave early bedtimes unclassified.
            // A long pre-bed quiet period can precede true sleep. Do not
            // discard the whole overnight window when onset is ambiguous;
            // trim the false early onset to the first sustained band sleep
            // declaration instead. Keep the rest of the night available.
            var verifiedStart = run[0].unix
            // Only daytime/evening rest before 22:00 needs a positive five-minute
            // band-sleep declaration. The device's coarse state=2 may lag true
            // overnight sleep onset by minutes. Overnight 22:00–07:59 quiet
            // candidates already require worn, observed, low-HR evidence above;
            // advancing to state=2 must not discard that measured prefix.
            if daytime {
                let sleepRows = run.filter {
                    $0.sleepState == 2 && $0.wearing && (35...220).contains($0.heartRate)
                }
                // An isolated state=2 packet while resting with a phone is
                // not sustained onset. Require five contiguous minutes, and
                // retain the start of that confirmation rather than its end.
                guard let confirmed = Hrv.contiguousRuns(sleepRows).first(where: { $0.count >= 300 }),
                      let first = confirmed.first else {
                    traceSink?(["gate": "bandSleepOnset", "verdict": "dropped", "reason": "noSustainedBandSleep"])
                    continue
                }
                verifiedStart = first.unix
                // The coarse band sleep flag can lag physiological settling.
                // Backtrack only through sustained, worn, quiet, low-HR
                // evidence immediately preceding a confirmed sleep run.
                // Never subtract a fixed number of minutes.
                let confirmedHR = Stats.median(Array(confirmed.prefix(300)).map { Double($0.heartRate) })
                let floorUnix = max(run[0].unix, verifiedStart - 30 * 60)
                let prelude = run.filter { floorUnix <= $0.unix && $0.unix < verifiedStart }
                var cursor = verifiedStart
                while cursor - 60 >= floorUnix {
                    let minute = prelude.filter { cursor - 60 <= $0.unix && $0.unix < cursor }
                    let valid = minute.filter {
                        $0.wearing && (35...220).contains($0.heartRate)
                            && $0.sleepState != 3
                            && ($0.dynamicAccelG.map { $0.isFinite && $0 >= 0 && $0 <= 0.05 } ?? false)
                            && Double($0.heartRate) <= confirmedHR + 8
                    }
                    // At least 40 distinct observed seconds per minute;
                    // a sparse replay cannot be interpreted as sleep.
                    // Allows minor positional settling rustles.
                    guard Set(valid.map(\.unix)).count >= 40 else { break }
                    cursor -= 60
                }
                // Low movement alone can be awake resting. Only accept the
                // backtrack when the prelude contains a measured HR settling
                // transition, rather than hours of flat quiet lying.
                // Look in `fullRun` (not `ordered`) when checking the 5-min pre-onset
                // HR drop: active walking outside `fullRun` must not unlock pre-22:00
                // lying-still time, while quiet settling trimmed from `fullRun[0]` by
                // the HR splitter remains visible without backtracking before `run[0]`.
                let earlier = fullRun.filter {
                    cursor - 5 * 60 <= $0.unix && $0.unix < cursor
                        && $0.wearing && (35...220).contains($0.heartRate)
                }
                let transitionObserved = earlier.count >= 180
                    && Stats.median(earlier.map { Double($0.heartRate) }) >= confirmedHR + 6
                // A movement-delimited run can start immediately after measured
                // settling, leaving no pre-onset reference inside fullRun.
                // Rescue only a corroborated short nocturnal fragment that would
                // otherwise be discarded after the delayed firmware hint. Require
                // the existing independent onset evidence and a sustained quiet
                // state-1 prefix; movement outside the run alone is insufficient.
                let boundarySettlingObserved: Bool = {
                    guard allowMergeFragment, duration < 90 * 60,
                          run[run.count - 1].unix - verifiedStart + 1 < segmentMinSleepS,
                          cursor - run[0].unix < 60,
                          verifiedStart - cursor >= 5 * 60 else { return false }
                    let still = prelude.filter {
                        $0.unix >= cursor && $0.sleepState == 1 && $0.wearing
                            && (35...220).contains($0.heartRate)
                            && ($0.dynamicAccelG.map { $0.isFinite && (0...0.015).contains($0) } ?? false)
                            && Double($0.heartRate) <= confirmedHR + 8
                    }
                    guard Hrv.contiguousRuns(still).contains(where: { $0.count >= 300 }) else { return false }
                    return hasObservedSleepOnset(at: cursor, samples: ordered)
                }()
                if verifiedStart - cursor >= 5 * 60 && (transitionObserved || boundarySettlingObserved) {
                    verifiedStart = cursor
                } else if calendar.component(.hour, from: Date(timeIntervalSince1970: Double(verifiedStart))) >= 22,
                          let onset = settledEveningOnset(in: run, before: verifiedStart, anchorHR: confirmedHR,
                                                         traceSink: traceSink) {
                    verifiedStart = onset
                }
            } else {
                // For overnight candidates, if the run begins with sustained band-up (state 3)
                // (e.g. awake in bed reading, moving, or talking before settling), trim that awake prefix.
                // Overnight sleep onset must not include a >= 5 minute (300s) sustained up(3) lead.
                var leadingUpSeconds = 0
                var leadingAwakeEnd: Int? = nil
                for sample in run {
                    guard sample.wearing, (35...220).contains(sample.heartRate) else { break }
                    if sample.sleepState == 3 {
                        leadingUpSeconds += 1
                        leadingAwakeEnd = sample.unix
                    } else if leadingUpSeconds >= 300 {
                        break
                    } else {
                        leadingUpSeconds = 0
                        leadingAwakeEnd = nil
                        break
                    }
                }
                if leadingUpSeconds >= 300, let leadingAwakeEnd {
                    // Coarse band state=3 can remain latched across settled rest after a brief
                    // nocturnal arousal. Retain a deeply quiet, low-HR leading up(3) prefix
                    // only when corroborated as a mid-sleep continuation (prior quiet state=2
                    // sleep within 60 min before run start, followed by >= 15 min contiguous
                    // state=2 sleep without an HR drop). Initial bedtime or quiet awake-in-bed
                    // prefixes remain trimmed.
                    let priorQuietSleepSeconds = Set(ordered.lazy.filter {
                        run[0].unix - 60 * 60 <= $0.unix && $0.unix < run[0].unix
                            && $0.wearing && (35...220).contains($0.heartRate)
                            && $0.sleepState == 2
                            && ($0.dynamicAccelG.map { $0.isFinite && (0...effectiveQuietAccelG).contains($0) } ?? false)
                    }.map(\.unix)).count
                    let leadRows = run.filter {
                        $0.unix <= leadingAwakeEnd && $0.wearing && (35...220).contains($0.heartRate)
                    }
                    let postRows = run.filter {
                        $0.unix > leadingAwakeEnd && $0.wearing && (35...220).contains($0.heartRate)
                    }
                    let confirmedPostSleep = Hrv.contiguousRuns(
                        postRows.filter { $0.sleepState == 2 }
                    ).max(by: { $0.count < $1.count }) ?? []
                    let leadQuiet = leadRows.filter {
                        $0.dynamicAccelG.map { $0.isFinite && (0...0.015).contains($0) } == true
                    }.count
                    let leadMoving = leadRows.filter {
                        $0.dynamicAccelG.map { $0.isFinite && $0 > 0.03 } == true
                    }.count
                    let deeplyQuietLead = !leadRows.isEmpty
                        && leadQuiet * 5 >= leadRows.count * 4
                        && leadMoving * 10 < leadRows.count
                    let hrSettledToConfirmedSleep = confirmedPostSleep.count >= 15 * 60
                        && Stats.median(leadRows.map { Double($0.heartRate) })
                            < Stats.median(confirmedPostSleep.map { Double($0.heartRate) }) + 4
                    let shouldTrim = !(priorQuietSleepSeconds >= 15 * 60
                        && deeplyQuietLead && hrSettledToConfirmedSleep)
                    traceSink?(["gate": "leadingUp", "verdict": shouldTrim ? "trimmed" : "retained",
                                "upSeconds": leadingUpSeconds, "leadEnd": leadingAwakeEnd,
                                "priorSleepSeconds": priorQuietSleepSeconds,
                                "postSleepSeconds": confirmedPostSleep.count,
                                "deeplyQuietLead": deeplyQuietLead,
                                "hrSettled": hrSettledToConfirmedSleep])
                    if shouldTrim {
                        verifiedStart = max(verifiedStart, leadingAwakeEnd + 1)
                    }
                }
                let refinedStart = refineOvernightOnset(run, start: verifiedStart, quietAccelG: quietAccelG)
                if refinedStart == verifiedStart,
                   let settlingStart = corroboratedStillTransition(run, after: verifiedStart, traceSink: traceSink) {
                    // A real awake lead must stay excluded when a partial
                    // archive has not yet observed a full sleep candidate.
                    verifiedStart = settlingStart
                } else if run[run.count - 1].unix - refinedStart + 1 >= minSleepS {
                    verifiedStart = refinedStart
                }
            }

            // Autonomic onset gate (WHOOP parity): HR must settle ≤ activeMedian + 5 for sustained stillness.
            // This finds the true physiological sleep onset independent of band state lag.
            let autonomicThreshold = activeMedian + SleepDetect.autonomicOnsetThresholdBPM
            var autonomicCursor = verifiedStart
            let runStart = run[0].unix
            let searchFloor = max(runStart, verifiedStart - 60 * 60) // Search up to 1 hour before verifiedStart
            while autonomicCursor - 60 >= searchFloor {
                let minute = run.filter { autonomicCursor - 60 <= $0.unix && $0.unix < autonomicCursor }
                let valid = minute.filter {
                    $0.wearing && (35...220).contains($0.heartRate)
                        && $0.sleepState != 3
                        && ($0.dynamicAccelG.map { $0.isFinite && $0 >= 0 && $0 <= quietAccelG } ?? false)
                        && Double($0.heartRate) <= autonomicThreshold
                }
                // At least 50 distinct observed seconds per minute (≥83% coverage)
                guard Set(valid.map(\.unix)).count >= 50 else { break }
                autonomicCursor -= 60
            }
            // Only apply autonomic backtrack if it extends ≥5 min and shows a settling transition
            let autonomicBacktrack = verifiedStart - autonomicCursor
            if autonomicBacktrack >= 5 * 60 {
                let earlier = run.filter {
                    autonomicCursor - 5 * 60 <= $0.unix && $0.unix < autonomicCursor
                        && $0.wearing && (35...220).contains($0.heartRate)
                }
                let transitionObserved = earlier.count >= 180
                    && Stats.median(earlier.map { Double($0.heartRate) }) >= autonomicThreshold + 3
                if transitionObserved {
                    verifiedStart = autonomicCursor
                    print("[SleepDetect] Autonomic onset gate advanced start by \(autonomicBacktrack / 60) min to \(Date(timeIntervalSince1970: TimeInterval(verifiedStart)))")
                }
            }
            // Validate a discordant awake lead after the legacy boundary proposals.
            // A proposal or a late firmware hint cannot override observed settling.
            switch qualifiedAwakeLeadOnset(in: run, awakeHR: activeMedian,
                                          proposed: verifiedStart, traceSink: traceSink) {
            case .settled(let onset): verifiedStart = onset
            case .unresolved where verifiedStart == run[0].unix:
                traceSink?(["gate": "qualifiedOnset", "verdict": "unresolvedAtRunStart",
                            "proposed": verifiedStart, "runStart": run[0].unix])
                continue
            case .unresolved, .unchallenged: break
            }

            // Split/gap-delimited nocturnal fragments (>= 45 min) may enter
            // nocturnal merging and are pruned afterward if they do not merge to >= minSleepS.
            guard run[run.count - 1].unix - verifiedStart + 1 >= segmentMinSleepS else {
                traceSink?(["gate": "minSleepMin", "verdict": "dropped", "duration": run[run.count - 1].unix - verifiedStart + 1, "min": segmentMinSleepS])
                continue
            }
            // If the signal is a constant zero/default, abstain entirely.
            // A reliable veto needs at least five minutes of actual state
            // observations, with "up" occupying most of the period and no
            // positive sleep declaration.
            if stateRows.count >= 300,
               upRows * 10 >= stateRows.count * 7,
               declaredSleepRows == 0,
               declaredStillRows * 10 < stateRows.count {
                traceSink?(["gate": "stateVeto", "verdict": "dropped", "stateRows": stateRows.count, "upRows": upRows, "sleepRows": declaredSleepRows, "stillRows": declaredStillRows])
                continue
            }

            // A prolonged, explicitly reported band-up tail is wakefulness,
            // even when the wearer remains physically still. Trim at its onset
            // rather than extending the night's end on a later archive replay.
            // Do not infer wake from missing or ambiguous band states.
            var verifiedEnd = run[run.count - 1].unix
            // A terminal band state 0 means no positive sleep declaration,
            // not that an earlier sustained up(3) run has disappeared.
            // Skip only a short contiguous terminal 0 suffix, then require
            // at least five minutes of explicit up(3) before trimming.
            // This handles archive tails like 3 -> 0 without treating a
            // transient mid-night up(3) interval as final wake-up.
            var upStart: Int? = nil
            var upEndUnix: Int? = nil
            var nextUnix: Int? = nil
            var trailingUnknownSeconds = 0
            var dropoutSeconds = 0
            var upSeconds = 0
            let maxExtendedWakeSuffixS = 90 * 60
            for sample in run.reversed() {
                let gap = nextUnix.map { $0 - sample.unix } ?? 1
                if upSeconds == 0 {
                    guard gap <= gapToleranceS else { break }
                    if gap > 2 {
                        trailingUnknownSeconds += gap - 1
                        dropoutSeconds += gap - 1
                        guard trailingUnknownSeconds <= maxExtendedWakeSuffixS,
                              dropoutSeconds <= gapToleranceS else { break }
                    }
                    if !sample.wearing || !(35...220).contains(sample.heartRate) {
                        trailingUnknownSeconds += 1
                        dropoutSeconds += 1
                    } else if sample.sleepState == 0 {
                        trailingUnknownSeconds += 1
                    } else if sample.sleepState == 3 {
                        upStart = sample.unix
                        upEndUnix = sample.unix
                        upSeconds += 1
                    } else {
                        break
                    }
                    guard trailingUnknownSeconds <= maxExtendedWakeSuffixS,
                          dropoutSeconds <= gapToleranceS else { break }
                } else {
                    guard sample.wearing, (35...220).contains(sample.heartRate),
                          gap <= 2, sample.sleepState == 3 else { break }
                    upStart = sample.unix
                    upSeconds += gap
                }
                nextUnix = sample.unix
            }
            let validatedExtendedTrailingWake: Bool = {
                guard let upStart else { return false }
                guard trailingUnknownSeconds > 30 * 60 else { return true }
                guard let upEndUnix else { return false }
                let baselineRows = run.filter {
                    upStart - 30 * 60 <= $0.unix && $0.unix < upStart - 5 * 60
                        && $0.wearing && (35...220).contains($0.heartRate)
                }
                let trailingRows = run.filter {
                    $0.unix > upEndUnix && $0.wearing && (35...220).contains($0.heartRate)
                }
                guard baselineRows.count >= 600, !trailingRows.isEmpty else { return false }
                return Stats.median(trailingRows.map { Double($0.heartRate) })
                    >= Stats.median(baselineRows.map { Double($0.heartRate) }) + 8
            }()
            if let upStart, upSeconds >= 300, validatedExtendedTrailingWake {
                verifiedEnd = (observedWakeBeforeBandUp(run, upStart: upStart,
                                                        earliest: verifiedStart + segmentMinSleepS,
                                                        traceSink: traceSink) ?? upStart) - 1
            } else if let terminalUp = run.last(where: { $0.sleepState == 3 }),
                      let lastSample = run.last,
                      lastSample.unix - terminalUp.unix <= 60 {
                // A fresh terminal band-up transition corroborates wake, but
                // cannot alone establish when waking began. Require sustained
                // elevated HR AND motion relative to the preceding resting
                // baseline. A short bathroom break followed by sleep has no
                // terminal up marker and must not truncate the night.
                let baseline = run.filter {
                    terminalUp.unix - 30 * 60 <= $0.unix
                        && $0.unix < terminalUp.unix - 10 * 60
                        && $0.wearing && (35...220).contains($0.heartRate)
                }
                if baseline.count >= 600 {
                    let restingHR = Stats.median(baseline.map { Double($0.heartRate) })
                    let lowerBound = max(verifiedStart + segmentMinSleepS, terminalUp.unix - 12 * 60)
                    var wakeCandidate: Int?
                    var minute = lowerBound
                    while minute + 180 <= terminalUp.unix {
                        let window = run.filter {
                            minute <= $0.unix && $0.unix < minute + 180
                                && $0.wearing && (35...220).contains($0.heartRate)
                                && $0.dynamicAccelG.map { $0.isFinite && $0 >= 0 } == true
                        }
                        let elevated = window.filter {
                            Double($0.heartRate) >= restingHR + 10
                        }.count
                        let moving = window.filter {
                            ($0.dynamicAccelG ?? 0) >= 0.015
                        }.count
                        if Set(window.map(\.unix)).count >= 150,
                           elevated >= 150, moving >= 30 {
                            wakeCandidate = minute
                            break
                        }
                        minute += 60
                    }
                    if let wakeCandidate {
                        verifiedEnd = min(verifiedEnd, wakeCandidate - 1)
                    }
                }
            }
            // A band can continue reporting coarse sleep(2) after the wearer
            // wakes. Require a complete, densely sampled terminal five-minute
            // HR-and-motion transition before trimming without band-up(3).
            // Only examine the terminal tail: a bathroom awakening followed by
            // resumed sleep must not truncate the night.
            let terminalEnd = run[run.count - 1].unix
            let terminalStart = terminalEnd - 299
            let terminal = run.filter {
                terminalStart <= $0.unix && $0.unix <= terminalEnd
                    && $0.wearing && (35...220).contains($0.heartRate)
                    && ($0.dynamicAccelG.map { $0.isFinite && $0 >= 0 } ?? false)
            }
            let reference = run.filter {
                terminalStart - 30 * 60 <= $0.unix
                    && $0.unix < terminalStart - 10 * 60
                    && $0.wearing && (35...220).contains($0.heartRate)
            }
            if Set(terminal.map(\.unix)).count >= 270,
               Set(reference.map(\.unix)).count >= 600 {
                let restingHR = Stats.median(reference.map { Double($0.heartRate) })
                let elevated = terminal.filter { Double($0.heartRate) >= restingHR + 10 }.count
                let moving = terminal.filter { ($0.dynamicAccelG ?? 0) >= 0.015 }.count
                // Sustained elevation and measured movement are both required.
                // A single alarm vibration spike or HR-only rise is insufficient.
                if elevated >= 240, moving >= 90 {
                    verifiedEnd = min(verifiedEnd, terminalStart - 1)
                    traceSink?(["gate": "terminalWake", "verdict": "trimmed",
                                "terminalStart": terminalStart, "restingHR": restingHR,
                                "elevated": elevated, "moving": moving])
                } else {
                    traceSink?(["gate": "terminalWake", "verdict": "insufficient",
                                "terminalStart": terminalStart, "restingHR": restingHR,
                                "elevated": elevated, "moving": moving])
                }
            }
            // Genuine sleep can exceed 12 hours during illness or deep recovery (Issue #126).
            // Do not drop genuine >12h sleep; protect only against multi-day corrupt RTC jumps.
            let finalDuration = verifiedEnd - verifiedStart + 1
            guard finalDuration >= segmentMinSleepS,
                  finalDuration <= 24 * 3600 else {
                traceSink?(["gate": "finalDuration", "verdict": "dropped",
                            "duration": finalDuration, "min": segmentMinSleepS, "max": 24 * 3600])
                continue
            }

            // Metrics must describe the verified interval, not the discarded
            // awake tail or a trimmed pre-bed onset.
            let verifiedIndices = (start..<end).filter {
                ordered[$0].unix >= verifiedStart && ordered[$0].unix <= verifiedEnd
            }
            // The pre-trim coverage check can be satisfied entirely by awake
            // evening records. Re-check coverage inside the confirmed sleep
            // window so an archive gap cannot become fabricated sleep.
            let verifiedDuration = verifiedEnd - verifiedStart + 1
            let verifiedObserved = verifiedIndices.count
            let verifiedWorn = verifiedIndices.lazy.filter {
                ordered[$0].wearing && (35...220).contains(ordered[$0].heartRate)
            }.count
            guard verifiedObserved >= verifiedDuration / 2,
                  verifiedWorn * 5 >= verifiedObserved * 4 else {
                traceSink?(["gate": "verifiedCoverage", "verdict": "dropped",
                            "verifiedObserved": verifiedObserved, "verifiedWorn": verifiedWorn,
                            "verifiedDuration": verifiedDuration])
                continue
            }
            let quietSeconds = verifiedIndices.filter { quiet[$0] }.count
            let verifiedHRs = verifiedIndices.compactMap { index -> Double? in
                let row = ordered[index]
                return row.wearing && (35...220).contains(row.heartRate)
                    ? Double(row.heartRate) : nil
            }
            // Harmonize wakeEvents with WHOOP 5.80.2 disturbanceCount and SleepSession.movementBouts:
            // Count sustained movement bouts (movement persisting >= 15 seconds), not 1-second edge noise.
            // Timestamp gaps must break the contiguous movement bout rather than bridging across minutes.
            var movingSeconds = 0
            var wakeEvents = 0
            var lastMovingUnix: Int? = nil
            for index in verifiedIndices {
                let u = ordered[index].unix
                if measuredMovement(ordered[index]) {
                    if let last = lastMovingUnix {
                        if u == last + 1 {
                            movingSeconds += 1
                        } else if u > last + 1 {
                            // Sparse gap: reset to single moving second rather than bridging across gap
                            movingSeconds = 1
                        }
                    } else {
                        movingSeconds = 1
                    }
                    lastMovingUnix = u
                    if movingSeconds == 15 { wakeEvents += 1 }
                } else {
                    movingSeconds = 0
                    lastMovingUnix = nil
                }
            }
            traceSink?(["gate": "onsetBoundary", "verdict": "candidateAccepted", "version": onsetRecipe,
                        "actigraphyStart": fullRun[0].unix, "segmentStart": run[0].unix,
                        "selected": verifiedStart, "wake": verifiedEnd + 1])
            periods.append(
                SleepPeriod(
                    startUnix: verifiedStart,
                    endUnix: verifiedEnd,
                    quietFraction: Double(quietSeconds) / Double(max(1, verifiedIndices.count)),
                    meanHR: Stats.mean(verifiedHRs),
                    wakeEvents: wakeEvents
                )
            )
            }
        }
        let merged = mergeNocturnalPeriods(periods, samples: ordered, quietAccelG: quietAccelG,
                                           calendar: calendar, traceSink: traceSink)
            .map { period in
                guard isNocturnalPeriod(period, calendar: calendar) else { return period }
                return trimmingWakeDominatedPrefix(period, samples: ordered,
                    quietAccelG: effectiveQuietAccelG, minSleepS: minSleepS, traceSink: traceSink)
            }
            .filter { $0.durationS >= minSleepS }
        return merged.enumerated().map { index, period in
            let nextStart = index + 1 < merged.count ? merged[index + 1].startUnix : Int.max
            guard let end = observedShortResumption(after: period, samples: ordered,
                                                    before: nextStart, calendar: calendar, traceSink: traceSink) else {
                return period
            }
            traceSink?(["gate": "shortResumption", "verdict": "passed",
                        "previousEnd": period.endUnix, "resumedEnd": end])
            let rows = ordered.filter { period.startUnix <= $0.unix && $0.unix <= end }
            let worn = rows.filter { $0.wearing && (35...220).contains($0.heartRate) }
            let quietCount = worn.filter {
                $0.dynamicAccelG.map { $0.isFinite && (0...quietAccelG).contains($0) } == true
            }.count
            return SleepPeriod(startUnix: period.startUnix, endUnix: end,
                quietFraction: Double(quietCount) / Double(rows.count),
                meanHR: Stats.mean(worn.map { Double($0.heartRate) }), wakeEvents: period.wakeEvents + 1,
                resumptionWakeUnix: period.endUnix + 1)
        }
    }

    /// Locate an observed awakening immediately before sustained band-up.
    /// The band can report sleep through the start of morning activity.
    /// A later four-minute resettling block disqualifies an earlier burst.
    private static func observedWakeBeforeBandUp(_ run: [V18Sample], upStart: Int,
                                                 earliest: Int, traceSink: TraceSink?) -> Int? {
        let from = max(earliest, upStart - 12 * 60)
        let nearby = run.filter {
            from - 180 <= $0.unix && $0.unix < upStart + 300
                && $0.wearing && (35...220).contains($0.heartRate)
                && $0.dynamicAccelG.map { $0.isFinite && $0 >= 0 } == true
        }
        let after = nearby.filter { $0.unix >= upStart && $0.sleepState == 3 }
        guard after.count >= 270, after.filter({ ($0.dynamicAccelG ?? 0) > 0.03 }).count >= 45 else {
            return nil
        }
        var prior: V18Sample?
        for row in nearby {
            defer { prior = row }
            guard row.unix >= from, row.unix < upStart - 60,
                  (row.dynamicAccelG ?? 0) > 0.03,
                  prior.map({ $0.unix == row.unix - 1 && ($0.dynamicAccelG ?? 0) <= 0.03 }) == true
            else { continue }
            let before = nearby.filter { row.unix - 180 <= $0.unix && $0.unix < row.unix }
            let firstMinute = nearby.filter { row.unix <= $0.unix && $0.unix < row.unix + 60 }
            let resting = Stats.median(before.map(\.heartRate))
            guard before.filter({ ($0.dynamicAccelG ?? .infinity) <= 0.015 }).count >= 162,
                  firstMinute.count >= 54,
                  firstMinute.filter({ ($0.dynamicAccelG ?? 0) > 0.03 }).count >= 12,
                  Stats.median(firstMinute.map(\.heartRate)) >= resting + 10,
                  Stats.median(after.map(\.heartRate)) >= resting + 10 else { continue }
            var resumed = false
            for start in stride(from: row.unix + 60, through: upStart - 240, by: 30) {
                let block = nearby.filter { start <= $0.unix && $0.unix < start + 240 }
                guard block.count >= 216 else {
                    resumed = true   // Missing coverage cannot establish continuous wake.
                    break
                }
                if block.filter({ ($0.dynamicAccelG ?? .infinity) <= 0.015 }).count >= 216,
                   Stats.median(block.map(\.heartRate)) <= resting + 5 {
                    resumed = true
                    break
                }
            }
            guard !resumed else { continue }
            traceSink?(["gate": "bandUpWake", "verdict": "selected", "bandUp": upStart,
                        "wake": row.unix, "restingHR": resting])
            return row.unix
        }
        return nil
    }

    private static let onsetWindowS = 10 * 60

    private enum OnsetQualification {
        case unchallenged
        case unresolved
        case settled(Int)
    }

    private struct OnsetEvidence {
        let worn: [V18Sample]
        let measured: [V18Sample]
        let hr: Double
        let spread: Double
        let quiet: Int
        let moving: Int
        let motionBursts: Int
        let postureChanges: Int
        let states: [String: Int]

        init(_ rows: [V18Sample]) {
            worn = rows.filter { $0.wearing && (35...220).contains($0.heartRate) }
            measured = worn.filter { $0.dynamicAccelG.map { $0.isFinite && $0 >= 0 } == true }
            let rates = worn.map(\.heartRate).sorted()
            hr = Stats.median(rates)
            spread = rates.isEmpty ? 0 : Double(rates[(rates.count - 1) * 9 / 10] - rates[rates.count / 10])
            quiet = measured.filter { ($0.dynamicAccelG ?? .infinity) <= 0.015 }.count
            let movingRows = measured.filter { ($0.dynamicAccelG ?? 0) > 0.03 }
            moving = movingRows.count
            motionBursts = movingRows.isEmpty ? 0 : 1 + zip(movingRows, movingRows.dropFirst())
                .filter { $1.unix - $0.unix > 1 }.count
            postureChanges = zip(worn, worn.dropFirst()).filter { a, b in
                guard b.unix == a.unix + 1,
                      let ax = a.gravityXG, let ay = a.gravityYG, let az = a.gravityZG,
                      let bx = b.gravityXG, let by = b.gravityYG, let bz = b.gravityZG else { return false }
                return hypot(hypot(ax - bx, ay - by), az - bz) > 0.12
            }.count
            states = worn.reduce(into: [:]) { counts, row in
                counts[row.sleepState.map(String.init) ?? "unknown", default: 0] += 1
            }
        }

        func isSettled(seconds: Int) -> Bool {
            measured.count * 10 >= seconds * 9 && quiet * 10 >= seconds * 8
                && moving * 10 <= seconds && spread <= 10
                && postureChanges * 20 <= seconds && states["3", default: 0] * 10 <= seconds
        }
    }

    /// Correct a dense, motion-discordant onset prefix only when a later
    /// autonomic and actigraphy transition is observable in the same run.
    /// Search forward from the actual candidate, so lagging firmware neither
    /// sets the boundary nor determines the size of the search.
    private static func qualifiedAwakeLeadOnset(in run: [V18Sample], awakeHR: Double,
                                                proposed: Int, traceSink: TraceSink?) -> OnsetQualification {
        guard let first = run.first?.unix, let last = run.last?.unix,
              last - first >= onsetWindowS * 2 else { return .unchallenged }
        let rows = Dictionary(uniqueKeysWithValues: run.map { ($0.unix, $0) })
        func evidence(at start: Int, seconds: Int) -> OnsetEvidence {
            OnsetEvidence((start..<(start + seconds)).compactMap { rows[$0] })
        }
        let lead = evidence(at: first, seconds: onsetWindowS)
        guard lead.measured.count >= onsetWindowS * 9 / 10,
              lead.states["1", default: 0] + lead.states["2", default: 0] <= onsetWindowS / 5,
              lead.moving >= onsetWindowS / 10 else {
            return .unchallenged
        }
        var rejected: [Int] = []
        for onset in stride(from: first + onsetWindowS, through: last - onsetWindowS + 1, by: 60) {
            let initial = evidence(at: onset, seconds: 60)
            guard initial.isSettled(seconds: 60) else { continue }
            // An isolated quiet minute next to another active bout cannot
            // open the sustained window. Require the immediate lead-in too.
            let firstThreeMinutes = evidence(at: onset, seconds: 180)
            let settled = evidence(at: onset, seconds: onsetWindowS)
            guard firstThreeMinutes.isSettled(seconds: 180),
                  settled.isSettled(seconds: onsetWindowS),
                  initial.hr <= settled.hr + 3,
                  settled.hr <= awakeHR - 5,
                  lead.hr >= settled.hr + 4,
                  lead.moving >= settled.moving * 2 || lead.spread >= settled.spread + 4 else {
                rejected.append(onset)
                continue
            }
            traceSink?(["gate": "qualifiedOnset", "verdict": "selected", "version": onsetRecipe,
                        "candidate": first, "proposed": proposed, "selected": onset,
                        "awakeHR": awakeHR, "leadHR": lead.hr, "settledHR": settled.hr,
                        "settledHRSpread": settled.spread, "quietSeconds": settled.quiet,
                        "movingSeconds": settled.moving, "motionBursts": settled.motionBursts,
                        "leadMotionBursts": lead.motionBursts, "leadStates": lead.states,
                        "motionCoverageSeconds": settled.measured.count, "wornSeconds": settled.worn.count,
                        "postureChanges": settled.postureChanges, "states": settled.states,
                        "rrSeconds": settled.worn.filter { row in
                            row.rrIntervalsMS.contains { (300...2000).contains($0) }
                        }.count,
                        "backtrackSeconds": max(0, proposed - onset), "rejected": rejected,
                        "reason": "localHRAndMotionSettling", "confidence": "corroborated"])
            return .settled(onset)
        }
        traceSink?(["gate": "qualifiedOnset", "verdict": "unresolved", "version": onsetRecipe,
                    "candidate": first, "proposed": proposed, "awakeHR": awakeHR,
                    "leadHR": lead.hr, "rejected": rejected, "confidence": "insufficient"])
        return .unresolved
    }

    /// Confirm an onset based on a measured local transition. A broad
    /// actigraphy run alone must not activate publication without firmware
    /// corroboration or this independent physiological evidence.
    static func hasObservedSleepOnset(at onset: Int, samples: [V18Sample]) -> Bool {
        let fiveMinutes = 5 * 60
        guard onset >= onsetWindowS, onset <= Int.max - onsetWindowS else { return false }
        let nearby = samples.filter {
            onset - onsetWindowS <= $0.unix && $0.unix < onset + onsetWindowS
        }
        let observed = HistoricalCaptureRecovery.merged(nearby).values
            .filter { $0.wearing && (35...220).contains($0.heartRate) }
            .sorted { $0.unix < $1.unix }
        let before = observed.filter { onset - fiveMinutes <= $0.unix && $0.unix < onset }
        let settled = observed.filter { row in
            onset <= row.unix && row.unix < onset + fiveMinutes && row.sleepState != 3
                && (row.dynamicAccelG.map { (0...0.02).contains($0) } ?? false)
        }
        if before.count >= 270, settled.count >= 270,
           Stats.median(before.map(\.heartRate)) >= Stats.median(settled.map(\.heartRate)) + 8 {
            return true
        }
        let lead = OnsetEvidence(observed.filter { $0.unix < onset })
        let after = OnsetEvidence(observed.filter { $0.unix >= onset })
        // A drop from activity to sedentary rest can be immediate. The
        // modest-drop route needs a mixed, already-inactive lead with
        // intermittent wrist motion, as opposed to a sustained active block.
        return lead.measured.count >= onsetWindowS * 9 / 10
            && lead.quiet >= onsetWindowS * 3 / 10
            && lead.moving >= onsetWindowS / 10
            && after.isSettled(seconds: onsetWindowS)
            && lead.hr >= after.hr + 4
            && lead.moving >= after.moving * 2
    }

    /// Confirm the detector's chosen boundary from observed post-wake
    /// records. A clock advance or an archive jump alone proves nothing.
    static func hasObservedFinalWake(after wake: Int, samples: [V18Sample]) -> Bool {
        let extendedHorizonS = 120 * 60
        guard wake >= 20 * 60, wake <= Int.max - extendedHorizonS else { return false }
        let bucketSeconds = 5 * 60
        let nearby = samples.filter { wake - 20 * 60 <= $0.unix && $0.unix < wake + extendedHorizonS }
        let unique = HistoricalCaptureRecovery.merged(nearby).values.filter {
            $0.wearing && (35...220).contains($0.heartRate)
                && $0.dynamicAccelG.map { $0.isFinite && $0 >= 0 } == true
        }.sorted { $0.unix < $1.unix }
        let reference = unique.filter { $0.unix < wake - 2 * 60 && ($0.dynamicAccelG ?? .infinity) <= 0.015 }
        guard reference.count >= 600 else { return false }
        let restingHR = Stats.median(reference.map { Double($0.heartRate) })
        let afterAll = unique.filter { $0.unix >= wake }
        let afterPrimary = afterAll.filter { $0.unix < wake + wakeObservationWindowS }
        let primaryBuckets = Dictionary(grouping: afterPrimary) { ($0.unix - wake) / bucketSeconds }

        // Require immediate, continuous post-wake coverage without a multi-minute
        // archive gap that could hide resumed sleep; brief BLE packet drops still pass.
        guard (primaryBuckets[0]?.count ?? 0) >= 180 else { return false }
        let initialWindowRows = afterPrimary.filter { $0.unix < wake + 20 * 60 }
        let denseInitialBuckets = (0..<4).filter { (primaryBuckets[$0]?.count ?? 0) >= 210 }.count
        guard initialWindowRows.count >= 900, denseInitialBuckets >= 3 else { return false }

        var previousUnix = wake - 1
        for row in initialWindowRows {
            if row.unix - previousUnix - 1 > gapToleranceS { return false }
            previousUnix = row.unix
        }

        // A bathroom interruption can itself be brisk. Require subsequent
        // observations and reject a stale boundary with measured sleep beyond it.
        let declaredSleep = afterPrimary.filter {
            $0.sleepState == 2 && ($0.dynamicAccelG ?? .infinity) <= 0.015
                && Double($0.heartRate) <= restingHR + 6
        }
        guard !Hrv.contiguousRuns(declaredSleep).contains(where: { $0.count >= 300 }) else { return false }

        let qualifyingPrimary = primaryBuckets.values.filter { $0.count >= 210 }
        if qualifyingPrimary.contains(where: { rows in
            let elevated = rows.filter { Double($0.heartRate) >= restingHR + 10 }.count
            let moving = rows.filter { ($0.dynamicAccelG ?? 0) >= 0.015 }.count
            return elevated * 5 >= rows.count * 4 && moving * 10 >= rows.count * 3
        }) { return true }

        if (0..<4).compactMap({ primaryBuckets[$0] }).contains(where: { rows in
            rows.count >= 210 && rows.filter {
                Double($0.heartRate) >= restingHR + 10 && ($0.dynamicAccelG ?? 0) >= 0.08
            }.count >= 30
        }), afterPrimary.count >= 1200 {
            return true
        }

        // Extended daytime wakefulness after a continuous, non-sleep morning prefix
        // finalizes wakes that began calmly (e.g., quiet phone checking before getting up).
        guard afterPrimary.count >= 1800 else { return false }
        var primaryGapCursor = wake - 1
        for row in afterPrimary {
            if row.unix - primaryGapCursor - 1 > gapToleranceS { return false }
            primaryGapCursor = row.unix
        }
        let extendedDeclaredSleep = afterAll.filter {
            $0.sleepState == 2 && ($0.dynamicAccelG ?? .infinity) <= 0.015
                && Double($0.heartRate) <= restingHR + 6
        }
        guard !Hrv.contiguousRuns(extendedDeclaredSleep).contains(where: { $0.count >= 300 }) else { return false }

        let extendedBuckets = Dictionary(grouping: afterAll) { ($0.unix - wake) / bucketSeconds }
        if extendedBuckets.values.contains(where: { rows in
            guard rows.count >= 210 else { return false }
            let elevated = rows.filter { Double($0.heartRate) >= restingHR + 10 }.count
            let moving = rows.filter { ($0.dynamicAccelG ?? 0) >= 0.015 }.count
            return elevated * 5 >= rows.count * 4 && moving * 10 >= rows.count * 3
        }) { return true }

        let explicitAwakeSeconds = afterAll.filter { $0.sleepState == 0 }.count
        let totalMovingSeconds = afterAll.filter { ($0.dynamicAccelG ?? 0) >= 0.03 }.count
        return explicitAwakeSeconds >= 30 * 60
            && Stats.median(afterAll.map { Double($0.heartRate) }) >= restingHR + 8
            && totalMovingSeconds >= 180
    }

    /// A short return to sleep need not qualify as a new, hour-long session.
    /// Require an observed interruption followed by dense quiet minutes near
    /// the preceding night's HR. When state 3 persists, stable wrist angle
    /// corroborates resettling even if the wearer changed sleeping position.
    static func observedShortResumption(after period: SleepPeriod, samples: [V18Sample],
                                        before upperBound: Int, calendar: Calendar = .current,
                                        traceSink: TraceSink? = nil) -> Int? {
        let wake = period.endUnix + 1
        guard period.durationS >= 3600, isNocturnalPeriod(period, calendar: calendar),
              calendar.component(.hour, from: Date(timeIntervalSince1970: Double(wake))) < 8,
              upperBound - wake >= 6 * 60 else { return nil }

        // A detected night can resume for 45 minutes after an observed gap.
        let searchWindow = period.durationS >= 3 * 3600 ? 70 * 60 : wakeObservationWindowS
        let horizon = min(upperBound, wake + searchWindow)
        let nearby = samples.filter { wake - 20 * 60 <= $0.unix && $0.unix < horizon }
        let rows = HistoricalCaptureRecovery.merged(nearby)
        func observed(_ row: V18Sample) -> Bool {
            row.wearing && (35...220).contains(row.heartRate)
                && row.dynamicAccelG.map { $0.isFinite && $0 >= 0 } == true
        }
        let reference = rows.values.filter {
            $0.unix < wake - 2 * 60 && observed($0) && ($0.dynamicAccelG ?? .infinity) <= 0.015
        }
        guard reference.count >= 10 * 60 else {
            traceSink?(["gate": "shortResumption", "verdict": "insufficientBaseline", "wake": wake])
            return nil
        }
        let resting = Stats.median(reference.map { Double($0.heartRate) })
        let interruption = (wake..<(wake + 3 * 60)).compactMap { rows[$0] }.filter(observed)
        let elevated = interruption.filter { Double($0.heartRate) >= resting + 10 }
        let strongMotion = elevated.filter { ($0.dynamicAccelG ?? 0) >= 0.08 }.count
        let moderateMotion = elevated.filter { ($0.dynamicAccelG ?? 0) >= 0.015 }.count
        // A brief awakening can raise HR while the band still declares sleep
        // and the wrist moves only moderately. Do not simply lower the original
        // high-motion gate: the alternate route requires dense observations and
        // later five consecutive minutes of positively declared, quiet sleep.
        let strongInterruption = strongMotion >= 30
        let moderateInterruption = interruption.count >= 150 && elevated.count >= 30
            && moderateMotion >= 10 && interruption.filter { $0.sleepState == 2 }.count >= 120
        guard strongInterruption || moderateInterruption else {
            traceSink?(["gate": "shortResumption", "verdict": "noObservedInterruption", "wake": wake])
            return nil
        }
        let requiresDeclaredResumption = !strongInterruption
        traceSink?(["gate": "shortResumption", "verdict": requiresDeclaredResumption
                    ? "moderateInterruption" : "strongInterruption", "wake": wake,
                    "observed": interruption.count, "elevated": elevated.count,
                    "strongMotion": strongMotion, "moderateMotion": moderateMotion])

        func stableAngle(_ quiet: [V18Sample]) -> Bool {
            let vectors = quiet.compactMap { row -> (Double, Double, Double)? in
                guard let x = row.gravityXG, let y = row.gravityYG, let z = row.gravityZG,
                      (0.8...1.2).contains(x * x + y * y + z * z) else { return nil }
                return (x, y, z)
            }
            guard vectors.count >= 35 else { return false }
            let a = Stats.median(vectors.map { $0.0 })
            let b = Stats.median(vectors.map { $0.1 })
            let c = Stats.median(vectors.map { $0.2 })
            return vectors.filter { x, y, z in
                let dx = x - a, dy = y - b, dz = z - c
                return dx * dx + dy * dy + dz * dz <= 0.04
            }.count >= 35
        }

        var gapCoverage = 0
        var firstQuiet: Int?
        var quietMinutes = 0
        var declaredMinutes = 0
        var consecutiveDeclaredMinutes = 0
        var nearBaselineMinutes = 0
        var rejectedMinutes = 0
        var lastQuietEnd: Int?
        var confirmed = false
        for minute in stride(from: wake, to: horizon - 59, by: 60) {
            let window = (minute..<(minute + 60)).compactMap { rows[$0] }.filter(observed)
            if minute == wake {
                gapCoverage = window.count
                traceSink?(["gate": "resumptionMinute", "verdict": "wakeAnchor",
                            "start": minute, "observed": window.count])
                continue
            }
            let quiet = window.filter { ($0.dynamicAccelG ?? .infinity) <= 0.015 }
            let quietHR = Stats.median(quiet.map { Double($0.heartRate) })
            let settled = window.count >= 50 && quiet.count >= 38 && quietHR <= resting + 6
            let declared = settled && quiet.filter { $0.sleepState == 2 }.count >= 38
            // Preserve the existing horizon for latched-up evidence. Only positively
            // declared sleep can extend beyond the normal final-wake observation window.
            let returned = minute < wake + wakeObservationWindowS
                && settled && stableAngle(quiet.filter { $0.sleepState == 3 })
            // Stop at corroborated activity after positively declared sleep,
            // before a later quiet sitting interval can resemble resettling.
            if declaredMinutes >= 5, confirmed,
               window.filter({ $0.sleepState == 3 }).count >= 38 {
                let activeHR = window.filter { Double($0.heartRate) >= resting + 10 }
                if activeHR.count >= 15,
                   activeHR.filter({ ($0.dynamicAccelG ?? 0) >= 0.015 }).count >= 10 {
                    traceSink?(["gate": "resumptionMinute", "verdict": "corroboratedFinalWake",
                                "start": minute])
                    break
                }
            }
            consecutiveDeclaredMinutes = declared ? consecutiveDeclaredMinutes + 1 : 0
            let decision = declared ? "bandSleepAndSettled" : returned ? "latchedUpAndSettled" : "rejected"
            if let traceSink {
                var event: [String: Any] = ["gate": "resumptionMinute", "verdict": decision, "start": minute,
                                            "observed": window.count, "quiet": quiet.count, "nightHR": resting]
                if quietHR.isFinite { event["quietHR"] = quietHR }
                traceSink(event)
            }
            if declared || returned {
                if firstQuiet == nil {
                    let gap = minute - wake
                    let interruption = (wake..<minute).compactMap { rows[$0] }
                    guard gapCoverage * 5 >= gap * 4,
                          interruption.allSatisfy(\.wearing),
                          interruption.filter({
                              $0.heartRate >= 90 && ($0.dynamicAccelG ?? 0) >= 0.15
                          }).count < 180 else { return nil }
                    firstQuiet = minute
                }
                quietMinutes += 1
                if declared { declaredMinutes += 1 }
                if quietHR <= resting + 2 { nearBaselineMinutes += 1 }
                lastQuietEnd = quiet.last?.unix
                rejectedMinutes = 0
                // Stable wrist angle alone cannot distinguish sleep from resting
                // after getting up. With a latched up state, require most quiet
                // minutes to return to the preceding sleep HR.
                if requiresDeclaredResumption {
                    if consecutiveDeclaredMinutes >= 5 { confirmed = true }
                } else if declaredMinutes >= 5 || (quietMinutes >= 6 && nearBaselineMinutes >= 4) {
                    confirmed = true
                }
            } else if firstQuiet != nil {
                rejectedMinutes += 1
                // Brief arousals may occur after resettling. A sparse minute
                // or sustained loss of corroboration ends this search.
                if window.count < 50 || rejectedMinutes >= 2 {
                    if confirmed { break }
                    return nil
                }
            }
            if firstQuiet == nil {
                gapCoverage += window.count
                if minute >= wake + 10 * 60 { break }
            } else if !confirmed, let firstQuiet, minute - firstQuiet >= 8 * 60 {
                return nil
            }
        }
        guard confirmed else {
            traceSink?(["gate": "shortResumption", "verdict": "noSustainedResettling", "wake": wake])
            return nil
        }
        return lastQuietEnd
    }

    /// Find the motion-to-stillness and HR transition before a delayed
    /// evening sleep declaration. Short arousals inside a dense settling
    /// prefix do not erase the earlier transition.
    private static func settledEveningOnset(in run: [V18Sample], before hint: Int,
                                           anchorHR: Double, traceSink: TraceSink?) -> Int? {
        let lower = max(run[0].unix, hint - 45 * 60)
        let rows = Dictionary(uniqueKeysWithValues: run.filter { $0.unix >= lower && $0.unix < hint }
            .map { ($0.unix, $0) })
        var settled: [Bool] = []
        var active: [Bool] = []
        let floor = hint - ((hint - lower) / 60) * 60
        for start in stride(from: floor, to: hint, by: 60) {
            let worn = (start..<(start + 60)).compactMap { rows[$0] }.filter {
                $0.wearing && (35...220).contains($0.heartRate)
                    && $0.dynamicAccelG.map { $0.isFinite && $0 >= 0 } == true
            }
            guard worn.count >= 50 else {
                settled.append(false)
                active.append(false)
                continue
            }
            let quiet = worn.filter { $0.sleepState != 3 && ($0.dynamicAccelG ?? .infinity) <= 0.015 }
            let median = Stats.median(worn.map { Double($0.heartRate) })
            settled.append(quiet.count >= 45 && median <= anchorHR + 7)
            active.append(median >= anchorHR + 10
                && worn.filter { ($0.dynamicAccelG ?? 0) >= 0.08 }.count >= 15)
        }
        for (index, isSettled) in settled.enumerated()
        where isSettled && index >= 3 && index + 10 <= settled.count {
            guard active[(index - 3)..<index].contains(true),
                  settled[index..<(index + 5)].filter({ $0 }).count >= 4 else { continue }
            let tail = settled[index...]
            guard tail.filter({ $0 }).count * 4 >= tail.count * 3,
                  !zip(tail, zip(tail.dropFirst(), tail.dropFirst(2))).contains(where: {
                      !$0.0 && !$0.1.0 && !$0.1.1
                  }) else { continue }
            let onset = floor + index * 60
            traceSink?(["gate": "eveningSettling", "verdict": "passed", "hint": hint,
                        "onset": onset, "anchorHR": anchorHR])
            return onset
        }
        traceSink?(["gate": "eveningSettling", "verdict": "noCorroboratedOnset", "hint": hint, "searchStart": floor])
        return nil
    }

    /// Trim a sustained quiet-awake lead when the first still transition
    /// coincides with an HR drop and later sustained band sleep.
    private static func corroboratedStillTransition(
        _ run: [V18Sample], after start: Int, traceSink: TraceSink?
    ) -> Int? {
        let worn = run.filter { $0.unix >= start && $0.wearing && (35...220).contains($0.heartRate) }
        guard let hint = Hrv.contiguousRuns(worn.filter { $0.sleepState == 2 })
            .first(where: { $0.count >= 300 }), let sleepStart = hint.first?.unix,
              let still = Hrv.contiguousRuns(worn.filter { $0.sleepState == 1 && $0.unix < sleepStart })
                .first(where: { $0.count >= 300 }), let transition = still.first?.unix,
              let stillEnd = still.last?.unix,
              transition - start >= 15 * 60, sleepStart - transition <= 45 * 60,
              sleepStart - stillEnd <= 3 * 60 else { return nil }
        let before = worn.filter { transition - 15 * 60 <= $0.unix && $0.unix < transition }
        let after = Array(still.prefix(300))
        let anchor = Stats.median(hint.prefix(300).map { Double($0.heartRate) })
        let settled = Stats.median(after.map { Double($0.heartRate) })
        let quiet = after.filter {
            $0.dynamicAccelG.map { (0...0.02).contains($0) } == true
        }.count
        let active = before.filter {
            $0.dynamicAccelG.map { $0.isFinite && $0 > 0.02 } == true
        }.count
        guard before.filter({ $0.sleepState == 0 }).count >= 810, active >= 135, quiet >= 270,
              settled <= anchor + 6,
              Stats.median(before.map { Double($0.heartRate) }) >= settled + 8 else { return nil }
        traceSink?(["gate": "corroboratedStillTransition", "verdict": "passed",
                    "previousStart": start, "settlingStart": transition, "sleepHint": sleepStart])
        return transition
    }

    /// The full-run HR median can hide a prolonged elevated-HR lead-in.
    /// Refine only when a later, sustained band hint corroborates a distinct
    /// lower-HR portion of the run. A brief lag or missing hint keeps the
    /// original actigraphy onset.
    private static func refineOvernightOnset(
        _ run: [V18Sample], start: Int, quietAccelG: Double
    ) -> Int {
        let minimumDelay = 30 * 60      // 30 min: must have delayed hint before attempting
        let backtrackWindow = 90 * 60   // 90 min: max search window for HR transition
        let observed = run.filter { $0.unix >= start && $0.wearing && (35...220).contains($0.heartRate) }
        let sleepHints = observed.filter { $0.sleepState == 2 }
        guard let confirmation = Hrv.contiguousRuns(sleepHints).first(where: { $0.count >= 300 }),
              let hintStart = confirmation.first?.unix, hintStart - start >= minimumDelay else { return start }

        let anchor = Array(confirmation.prefix(300))
        guard anchor.filter({ sample in
            sample.dynamicAccelG.map { $0.isFinite && $0 >= 0 && $0 <= quietAccelG } ?? false
        }).count >= 270 else { return start }
        let confirmedHR = Stats.median(anchor.map { Double($0.heartRate) })

        // Use one observation per second. The same relative HR margin used
        // for daytime backtracking keeps stable, delayed-hint sleep intact.
        let prefix = observed.prefix { $0.unix < start + minimumDelay }
        var prefixHR: [Int: Int] = [:]
        for sample in prefix { prefixHR[sample.unix] = sample.heartRate }
        guard prefixHR.count >= minimumDelay * 4 / 5,
              Stats.median(prefixHR.values.map(Double.init)) > confirmedHR + 8 else { return start }

        let lowerBound = max(start, hintStart - backtrackWindow)
        var quietHRBySecond: [Int: Int] = [:]
        for sample in observed where lowerBound <= sample.unix && sample.unix < hintStart {
            guard sample.sleepState != 3, let motion = sample.dynamicAccelG,
                  motion.isFinite, motion >= 0, motion <= quietAccelG else { continue }
            quietHRBySecond[sample.unix] = sample.heartRate
        }

        var onset = hintStart
        while onset - 60 >= lowerBound {
            let minuteHR = ((onset - 60)..<onset).compactMap { quietHRBySecond[$0] }
            // Missing observations and the search limit cannot locate an onset.
            guard minuteHR.count >= 40 else { return start }
            if Stats.median(minuteHR.map(Double.init)) > confirmedHR + 8 {
                return onset
            }
            onset -= 60
        }
        return start
    }

    /// Longest span of quiet sleep samples tolerating brief posture micro-twitches
    /// without counting moving/missing seconds toward the sustained duration total.
    private static func longestQuietSleepSpanSeconds(_ rows: [V18Sample], maxMicroGapS: Int = 30) -> Int {
        let sortedUnix = Set(rows.map(\.unix)).sorted()
        guard let first = sortedUnix.first else { return 0 }
        var best = 1
        var current = 1
        var previous = first
        for unix in sortedUnix.dropFirst() {
            if unix - previous - 1 <= maxMicroGapS {
                current += 1
            } else {
                best = max(best, current)
                current = 1
            }
            previous = unix
        }
        return max(best, current)
    }

    /// Split a quiet run at three-consecutive-minute sustained HR elevations
    /// (e.g. quiet awake-in-bed laptop use before sleep or sustained mid-night wake),
    /// without splitting on brief 1–2 minute REM surges.
    static func splitRunAtHRTransitions(
        _ run: [V18Sample],
        activeMedian: Double,
        hrDropBPM: Double,
        minSegmentS: Int = 1800,
        minFragmentS: Int? = nil,
        calendar: Calendar? = nil,
        protectCorroboratedSleep: Bool = true,
        traceSink: TraceSink? = nil
    ) -> [[V18Sample]] {
        guard let firstUnix = run.first?.unix, let lastUnix = run.last?.unix,
              lastUnix - firstUnix + 1 >= minSegmentS else { return [run] }

        var hrBySec: [Int: Double] = [:]
        var quietDeclaredSleepSeconds = Set<Int>()
        for sample in run where sample.wearing && (35...220).contains(sample.heartRate) {
            if hrBySec[sample.unix] == nil {
                hrBySec[sample.unix] = Double(sample.heartRate)
                // Same canonical observation as the HR sample. Missing motion
                // and replayed seconds cannot establish sleep corroboration.
                if sample.sleepState == 2,
                   let motion = sample.dynamicAccelG, motion.isFinite,
                   (0...0.015).contains(motion) {
                    quietDeclaredSleepSeconds.insert(sample.unix)
                }
            }
        }
        // This veto prevents an HR-only split inside an already detected run.
        // It does not establish sleep onset, override final wake, or assign stages.
        var usedProtection = false
        func corroboratesSleep(_ start: Int, seconds: Int) -> Bool {
            guard protectCorroboratedSleep else { return false }
            let count = (start..<(start + seconds)).reduce(0) {
                $0 + (quietDeclaredSleepSeconds.contains($1) ? 1 : 0)
            }
            guard count * 5 >= seconds * 4 else { return false }
            usedProtection = true
            return true
        }
        guard hrBySec.count >= minSegmentS / 2 else { return [run] }

        let elevatedThreshold = activeMedian - hrDropBPM

        func minuteMedian(_ startSec: Int) -> Double? {
            let hrs = (startSec..<(startSec + 60)).compactMap { hrBySec[$0] }
            guard hrs.count >= 30 else { return nil }
            return Stats.median(hrs)
        }

        let hasBandSleep = run.contains { $0.sleepState == 2 }
        var t = firstUnix
        while t + 60 <= lastUnix {
            if hasBandSleep && run.contains(where: { t <= $0.unix && $0.unix < t + 60 && $0.sleepState == 1 }) {
                break
            }
            if let med = minuteMedian(t), med >= elevatedThreshold {
                t += 60
            } else {
                break
            }
        }
        var segStart = t
        var segments: [[V18Sample]] = []

        // A leading band-still prefix followed by declared sleep belongs to
        // the existing overnight onset refinement policy. The internal HR
        // splitter must not bypass its delay, anchor and coverage guards.
        // Preserve segStart, and only scan for internal transitions after
        // the first declared sleep sample when the leading scan stopped on still.
        if hasBandSleep,
           run.contains(where: { t <= $0.unix && $0.unix < t + 60 && $0.sleepState == 1 }),
           let firstDeclaredSleep = run.first(where: { $0.unix >= t && $0.sleepState == 2 }) {
            t = firstDeclaredSleep.unix
        }

        while t + 180 <= lastUnix {
            if let m0 = minuteMedian(t), m0 >= elevatedThreshold,
               let m1 = minuteMedian(t + 60), m1 >= elevatedThreshold,
               let m2 = minuteMedian(t + 120), m2 >= elevatedThreshold,
               !corroboratesSleep(t, seconds: 180) {
                var endT = t + 180
                while endT + 60 <= lastUnix {
                    if let mNext = minuteMedian(endT), mNext >= elevatedThreshold,
                       !corroboratesSleep(endT, seconds: 60) {
                        endT += 60
                    } else {
                        break
                    }
                }
                // Do not split near the end of the night if the remaining resumed sleep
                // is shorter than minSegmentS (e.g. brief bathroom trip before final wake).
                guard lastUnix - endT + 1 >= minSegmentS else { break }
                let preSplitMinS: Int = {
                    guard let minFragmentS else { return minSegmentS }
                    guard let calendar else { return minFragmentS }
                    let segHour = calendar.component(.hour, from: Date(timeIntervalSince1970: TimeInterval(segStart)))
                    return (segHour >= 20 || segHour < 8) ? minFragmentS : minSegmentS
                }()
                if t - segStart >= preSplitMinS {
                    let seg = run.filter { segStart <= $0.unix && $0.unix < t }
                    if !seg.isEmpty {
                        segments.append(seg)
                        traceSink?(["gate": "splitter", "verdict": "split",
                                    "segmentStart": segStart, "segmentEnd": t - 1,
                                    "elevatedStart": t, "elevatedEnd": endT - 1])
                    }
                }
                t = endT
                segStart = t
            } else {
                if let m0 = minuteMedian(t), m0 >= elevatedThreshold,
                   let m1 = minuteMedian(t + 60), m1 >= elevatedThreshold,
                   let m2 = minuteMedian(t + 120), m2 >= elevatedThreshold {
                    traceSink?(["gate": "splitter", "verdict": "protected", "unix": t])
                }
                t += 60
            }
        }

        if lastUnix - segStart + 1 >= minSegmentS {
            let tail = run.filter { segStart <= $0.unix && $0.unix <= lastUnix }
            if !tail.isEmpty { segments.append(tail) }
        }
        let candidates = segments.isEmpty ? [run] : segments
        // A veto must not turn previously qualifying low-HR sleep into one
        // long candidate that the unchanged HR-confirmation gate rejects.
        // In that case restore the original splitter's candidates. Do not
        // relax the HR gate, and do not recurse with protection enabled.
        if usedProtection && candidates.contains(where: { candidate in
            let hrs = candidate.filter {
                $0.wearing && (35...220).contains($0.heartRate)
            }.map { Double($0.heartRate) }
            let adaptive = activeMedian * (runIsDeeplyQuiescent(candidate)
                ? quiescentHrSleepMult : hrSleepBaselineMult)
            return !hrs.isEmpty && Stats.median(hrs) > min(elevatedThreshold, adaptive)
        }) {
            traceSink?(["gate": "splitter", "verdict": "protectionReverted",
                        "runStart": firstUnix, "runEnd": lastUnix])
            return splitRunAtHRTransitions(run, activeMedian: activeMedian,
                hrDropBPM: hrDropBPM, minSegmentS: minSegmentS,
                minFragmentS: minFragmentS,
                calendar: calendar,
                protectCorroboratedSleep: false, traceSink: traceSink)
        }
        return candidates
    }

    private static func isNocturnalPeriod(_ period: SleepPeriod, calendar: Calendar) -> Bool {
        let startHour = calendar.component(
            .hour, from: Date(timeIntervalSince1970: TimeInterval(period.startUnix))
        )
        let endHour = calendar.component(
            .hour, from: Date(timeIntervalSince1970: TimeInterval(period.endUnix))
        )
        // Nocturnal sleep starts in the evening (>= 20) or overnight/early morning (< 8),
        // or extends into the morning hours (<= 12).
        return startHour >= 20 || startHour < 8 || endHour <= 12
    }

    /// A dense, independently observed wake/still prefix can contradict an
    /// earlier sleep candidate. Absence of a firmware hint alone is NOT a veto:
    /// old firmware, missing records and delayed/latched hints remain eligible.
    /// A distinct >=45-minute candidate with explicit wake in a majority of
    /// elapsed seconds and no state-2 evidence must not borrow a later
    /// independently confirmed night's onset. Never count retransmissions.
    static func hasWakeDominatedPrefix(from start: Int, to end: Int,
                                       samples: [V18Sample]) -> Bool {
        let span = end - start
        guard span >= 45 * 60 else { return false }
        let rows = HistoricalCaptureRecovery.merged(samples.filter {
            start <= $0.unix && $0.unix < end
        }).values.filter {
            $0.wearing && (35...220).contains($0.heartRate)
                && $0.dynamicAccelG.map { $0.isFinite && $0 >= 0 } == true
        }
        guard !rows.contains(where: { $0.sleepState == 2 }) else { return false }
        let known = rows.filter { $0.sleepState == 0 || $0.sleepState == 1 }.count
        let awake = rows.filter { $0.sleepState == 0 }.count
        return known * 10 >= span * 9 && awake * 2 > span
    }

    /// Repair an unsplit actigraphy run without relying on a correct saved
    /// session. The firmware sleep hint is an anchor, not a bedtime.
    static func trimmingWakeDominatedPrefix(
        _ period: SleepPeriod, samples: [V18Sample],
        quietAccelG: Double = SleepDetect.quietAccelG,
        minSleepS: Int = SleepDetect.minSleepS, traceSink: TraceSink? = nil
    ) -> SleepPeriod {
        let rows = HistoricalCaptureRecovery.merged(samples.filter {
            period.startUnix <= $0.unix && $0.unix <= period.endUnix
        }).values.sorted { $0.unix < $1.unix }
        func worn(_ row: V18Sample) -> Bool {
            row.wearing && (35...220).contains(row.heartRate)
        }
        func quiet(_ row: V18Sample, threshold: Double) -> Bool {
            worn(row) && row.dynamicAccelG.map {
                $0.isFinite && (0...threshold).contains($0)
            } == true
        }
        var count = 0
        var previous: Int?
        var hintIndex: Int?
        for (index, row) in rows.enumerated() {
            if worn(row) && row.sleepState == 2 {
                count = previous.map { row.unix == $0 + 1 ? count + 1 : 1 } ?? 1
                previous = row.unix
                if count == 300 {
                    hintIndex = index - 299
                    break
                }
            } else {
                count = 0
                previous = nil
            }
        }
        guard let hintIndex else { return period }
        let hint = rows[hintIndex].unix
        guard hint - period.startUnix >= 45 * 60 else { return period }
        let anchor = rows[hintIndex..<(hintIndex + 300)]
        guard anchor.filter({ quiet($0, threshold: quietAccelG) }).count >= 270 else {
            return period
        }
        let anchorHR = Stats.median(anchor.map { Double($0.heartRate) })
        var bridgeIndex = hintIndex
        while bridgeIndex > 0 {
            let prior = rows[bridgeIndex - 1]
            guard prior.unix + 1 == rows[bridgeIndex].unix,
                  worn(prior), prior.sleepState == 1 else { break }
            bridgeIndex -= 1
        }
        let bridgeStart = rows[bridgeIndex].unix
        // Reuse the existing dense wake-majority/no-state-2 predicate.
        // Unknown, sparse, previously confirmed or long ambiguous bridges
        // remain eligible for the established detector.
        guard hint - bridgeStart <= 45 * 60,
              hasWakeDominatedPrefix(from: period.startUnix, to: bridgeStart,
                                     samples: rows) else { return period }

        var onset = hint
        if bridgeIndex < hintIndex {
            // Retain the measured settling transition before a delayed flag.
            // The contiguous bridge and 300-second anchor bound these slices.
            var settled: Int?
            for index in stride(from: bridgeIndex, to: hintIndex, by: 60) {
                let minute = rows[index..<(index + 60)]
                let window = rows[index..<(index + 300)]
                guard minute.filter({ quiet($0, threshold: 0.015) }).count >= 45,
                      Stats.median(minute.map { Double($0.heartRate) }) <= anchorHR + 7,
                      window.filter({ quiet($0, threshold: 0.02) }).count >= 270,
                      Stats.median(window.map { Double($0.heartRate) }) <= anchorHR + 6 else { continue }
                settled = rows[index].unix
                break
            }
            // No corroborated boundary: do not arbitrarily move bedtime.
            guard let settled else { return period }
            onset = settled
        }
        guard onset > period.startUnix, period.endUnix - onset + 1 >= minSleepS else {
            return period
        }
        // Recompute the statistics over the retained interval using the
        // detector's measured 15-second movement-bout rule.
        let retained = rows.filter { $0.unix >= onset }
        let valid = retained.filter(worn)
        var movingSeconds = 0
        var wakeEvents = 0
        var lastMoving: Int?
        for row in retained {
            if worn(row), let motion = row.dynamicAccelG,
               motion.isFinite, motion > quietAccelG {
                movingSeconds = lastMoving.map { row.unix == $0 + 1 ? movingSeconds + 1 : 1 } ?? 1
                lastMoving = row.unix
                if movingSeconds == 15 { wakeEvents += 1 }
            } else {
                movingSeconds = 0
                lastMoving = nil
            }
        }
        traceSink?(["gate": "wakeDominatedPrefixTrim", "verdict": "trimmed",
                    "oldStart": period.startUnix, "newStart": onset, "firstBandSleep": hint])
        return SleepPeriod(startUnix: onset, endUnix: period.endUnix,
            quietFraction: Double(retained.filter { quiet($0, threshold: quietAccelG) }.count)
                / Double(max(1, retained.count)),
            meanHR: Stats.mean(valid.map { Double($0.heartRate) }), wakeEvents: wakeEvents,
            resumptionWakeUnix: period.resumptionWakeUnix.flatMap { $0 >= onset ? $0 : nil })
    }

    private static func hasIndependentBandSleep(_ period: SleepPeriod,
                                                 samples: [V18Sample]) -> Bool {
        let seconds = Set(samples.lazy.filter {
            period.startUnix <= $0.unix && $0.unix <= period.endUnix
                && $0.wearing && (35...220).contains($0.heartRate) && $0.sleepState == 2
        }.map(\.unix)).sorted()
        var run = 0
        var previous: Int?
        for second in seconds {
            run = previous.map { second == $0 + 1 ? run + 1 : 1 } ?? 1
            if run >= 300 { return true }
            previous = second
        }
        return false
    }

    /// Merges consecutive nocturnal sleep candidates separated by a brief
    /// awakening (e.g. bathroom break, hydration, or restless wakefulness <= 30 minutes)
    /// into a single continuous overnight sleep session, preserving the awakening as
    /// in-bed awake time for downstream staging.
    static func mergeNocturnalPeriods(
        _ periods: [SleepPeriod],
        samples: [V18Sample],
        quietAccelG: Double = SleepDetect.quietAccelG,
        maxAwakeningGapS: Int = 30 * 60,
        maxCombinedSleepS: Int = 18 * 3600,
        calendar: Calendar = .current,
        traceSink: TraceSink? = nil
    ) -> [SleepPeriod] {
        guard periods.count > 1 else { return periods }
        var merged: [SleepPeriod] = []
        var current = periods[0]

        for next in periods.dropFirst() {
            let gap = next.startUnix - current.endUnix - 1
            let combinedEnd = max(current.endUnix, next.endUnix)
            let combinedSpan = combinedEnd - current.startUnix + 1

            let isNocturnal = isNocturnalPeriod(current, calendar: calendar)
                && isNocturnalPeriod(next, calendar: calendar)
            let gapSamples = samples.filter { current.endUnix < $0.unix && $0.unix < next.startUnix }

            // Telemetry discontinuity protection: an unobserved gap > 15 minutes splits the night
            if gap > 15 * 60 && gapSamples.isEmpty {
                merged.append(current)
                current = next
                continue
            }

            // Exclude short morning lie-in doze from wake boundary
            let nextStartHour = calendar.component(
                .hour, from: Date(timeIntervalSince1970: TimeInterval(next.startUnix))
            )
            let shortResumption = (0...30 * 60).contains(gap) && next.durationS < 60 * 60
            if !shortResumption && nextStartHour >= 6 && nextStartHour < 12 && current.durationS >= 3 * 3600
                && Double(next.durationS) < 0.5 * Double(current.durationS) {
                // Short morning doze / lie-in (< 0.5x main sleep): exclude from main night wake
                merged.append(current)
                current = next
                continue
            }

            // Backward WASO merge (up to 120 min) and forward comparable merge (up to 60 min).
            // Allow a 45-59 min nocturnal continuation after an extended WASO (>60 min)
            // when corroborated by >= 5 contiguous minutes of strict quiet state-2 evidence.
            let nextHasStrongBandSleep: Bool = {
                let candidate = samples.filter {
                    next.startUnix <= $0.unix && $0.unix < next.startUnix + 15 * 60
                        && $0.wearing && (35...220).contains($0.heartRate)
                        && $0.sleepState == 2
                        && $0.dynamicAccelG.map { $0.isFinite && (0...0.015).contains($0) } == true
                }
                return Hrv.contiguousRuns(candidate).contains { $0.count >= 300 }
            }()
            let isWasoGap = gap <= 120 * 60
                && (next.durationS >= 60 * 60 || (next.durationS >= 45 * 60 && nextHasStrongBandSleep))
                && calendar.component(.hour, from: Date(timeIntervalSince1970: Double(current.endUnix))) < 6
            let extendedLimit = isWasoGap ? 120 * 60 : 60 * 60
            guard isNocturnal, combinedSpan <= maxCombinedSleepS,
                  gap <= max(maxAwakeningGapS, extendedLimit) else {
                if isNocturnal && combinedSpan <= maxCombinedSleepS
                    && gap > maxAwakeningGapS && gap <= 120 * 60 {
                    traceSink?(["gate": "wasoMerge", "verdict": "dropped",
                                "gap": gap, "nextDuration": next.durationS,
                                "nextHasStrongBandSleep": nextHasStrongBandSleep])
                }
                merged.append(current)
                current = next
                continue
            }
            // Short gap coverage establishes that the band was worn, not
            // that the earlier candidate was sleep. A later confirmed night
            // cannot retroactively validate a separately detected wake-heavy
            // rest. Keep the periods separate; ordinary confirmed fragments
            // and unknown-state firmware retain the established merge rules.
            if gap >= 0, gap <= maxAwakeningGapS,
               current.durationS < next.durationS,
               hasWakeDominatedPrefix(from: current.startUnix, to: current.endUnix + 1,
                                      samples: samples),
               hasIndependentBandSleep(next, samples: samples) {
                traceSink?(["gate": "wakeDominatedPrefixMerge", "verdict": "dropped",
                            "start": current.startUnix, "nextStart": next.startUnix, "gap": gap])
                merged.append(current)
                current = next
                continue
            }
            if gap > maxAwakeningGapS {
                let confirmedExtended = confirmedExtendedNocturnalResumption(
                    current, next, gapSamples: gapSamples, samples: samples, quietAccelG: quietAccelG, calendar: calendar
                )
                // Wear coverage alone cannot establish an in-bed awakening.
                // Count distinct observed seconds and veto sustained active gaps.
                let validGapSeconds = Set(gapSamples.lazy.filter {
                    $0.wearing && (35...220).contains($0.heartRate)
                        && $0.dynamicAccelG.map { $0.isFinite && $0 >= 0 } == true
                }.map(\.unix)).count
                let activeGapSeconds = Set(gapSamples.lazy.filter {
                    $0.wearing && (35...220).contains($0.heartRate)
                        && (($0.dynamicAccelG ?? 0) >= 0.12 || $0.sleepState == 0)
                }.map(\.unix)).count
                // The 30–60 minute case must preserve the strict resumption
                // gate; quiet wear alone is not evidence of falling asleep again.
                // Longer WASO candidates also need independent state-2 quiet
                // evidence immediately after resumption.
                let resumedQuietSeconds = Set(samples.lazy.filter {
                    next.startUnix <= $0.unix && $0.unix < next.startUnix + 15 * 60
                        && $0.wearing && (35...220).contains($0.heartRate)
                        && $0.sleepState == 2
                        && $0.dynamicAccelG.map { $0.isFinite && (0...0.015).contains($0) } == true
                }.map(\.unix)).count
                let validWaso = gap > 60 * 60 && isWasoGap
                    && validGapSeconds * 5 >= gap * 3
                    && activeGapSeconds < 5 * 60 && resumedQuietSeconds >= 10 * 60
                guard maxAwakeningGapS == 30 * 60, (confirmedExtended || validWaso) else {
                    traceSink?(["gate": "wasoMerge", "verdict": "dropped",
                                "gap": gap, "nextDuration": next.durationS,
                                "nextHasStrongBandSleep": nextHasStrongBandSleep,
                                "validGapSeconds": validGapSeconds, "activeGapSeconds": activeGapSeconds,
                                "resumedQuietSeconds": resumedQuietSeconds])
                    merged.append(current)
                    current = next
                    continue
                }
                traceSink?(["gate": "wasoMerge", "verdict": "passed",
                            "gap": gap, "nextDuration": next.durationS,
                            "confirmedExtended": confirmedExtended, "validWaso": validWaso])
            }
            // A short bathroom break still requires positive on-wrist coverage.
            // Use elapsed seconds so missing records and replays cannot pass the gate.
            let wornSeconds = Set(gapSamples.lazy.filter {
                $0.wearing && (35...220).contains($0.heartRate)
            }.map(\.unix)).count
            let wornDuringGap = gap <= 0 || wornSeconds * 5 >= gap * 3

            // A sustained active workout is not an in-bed awakening.
            let activeWorkoutDuringGap = Set(gapSamples.lazy.filter {
                $0.wearing && ($0.dynamicAccelG ?? 0) >= 0.15 && $0.heartRate >= 90
            }.map(\.unix)).count >= 180

            if wornDuringGap && !activeWorkoutDuringGap {
                let allIndices = samples.filter { current.startUnix <= $0.unix && $0.unix <= combinedEnd }
                let quietCount = allIndices.filter { sample in
                    guard let accel = sample.dynamicAccelG, accel.isFinite, accel >= 0 else { return false }
                    return sample.wearing && (35...220).contains(sample.heartRate) && accel <= quietAccelG
                }.count
                let validHRs = allIndices.compactMap {
                    $0.wearing && (35...220).contains($0.heartRate) ? Double($0.heartRate) : nil
                }
                current = SleepPeriod(
                    startUnix: current.startUnix,
                    endUnix: combinedEnd,
                    quietFraction: Double(quietCount) / Double(max(1, allIndices.count)),
                    meanHR: Stats.mean(validHRs),
                    wakeEvents: current.wakeEvents + next.wakeEvents + 1
                )
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)
        return merged
    }

    /// Narrow extension for two independently detected nocturnal periods.
    /// Coarse band state alone is not a physiological sleep stage.
    private static func confirmedExtendedNocturnalResumption(
        _ previous: SleepPeriod, _ next: SleepPeriod,
        gapSamples: [V18Sample], samples: [V18Sample], quietAccelG: Double, calendar: Calendar
    ) -> Bool {
        let gap = next.startUnix - previous.endUnix - 1
        guard gap > 30 * 60, gap <= 60 * 60,
              previous.durationS >= 45 * 60, next.durationS >= 45 * 60 else { return false }
        let wake = Date(timeIntervalSince1970: Double(previous.endUnix))
        let resume = Date(timeIntervalSince1970: Double(next.startUnix))
        guard calendar.isDate(wake, inSameDayAs: resume),
              calendar.component(.hour, from: wake) < 8,
              calendar.component(.hour, from: resume) < 8 else { return false }

        func valid(_ row: V18Sample) -> Bool {
            row.wearing && (35...220).contains(row.heartRate)
                && row.dynamicAccelG.map { $0.isFinite && $0 >= 0 } == true
        }
        let observed = gapSamples.filter(valid)
        let covered = Set(observed.map(\.unix)).count
        let quiet = Set(observed.filter { ($0.dynamicAccelG ?? .infinity) <= quietAccelG }.map(\.unix)).count
        guard covered * 10 >= gap * 9, quiet * 5 >= gap * 4 else { return false }

        // A sustained band sleep hint corroborates each independently detected
        // period; require unique worn quiet seconds, not retransmission counts.
        func confirmed(from lower: Int, through upper: Int) -> Bool {
            let seconds = Set(samples.lazy.filter {
                lower <= $0.unix && $0.unix <= upper && valid($0)
                    && $0.sleepState == 2 && ($0.dynamicAccelG ?? .infinity) <= quietAccelG
            }.map(\.unix))
            return seconds.count >= 15 * 60
        }
        // Match the canonical saved-night extension guard. A candidate must
        // contain at least five continuous minutes of distinct measured seconds
        // of strict quiet state-2 evidence in its resumed period.
        let strictSeconds = Set(samples.lazy.filter {
            next.startUnix <= $0.unix && $0.unix <= next.endUnix
                && valid($0) && $0.sleepState == 2
                && ($0.dynamicAccelG ?? .infinity) <= 0.015
        }.map(\.unix)).sorted()
        var longest = 0
        var consecutive = 0
        var last: Int?
        for second in strictSeconds {
            consecutive = last.map { second - $0 == 1 } == true ? consecutive + 1 : 1
            longest = max(longest, consecutive)
            last = second
        }
        guard longest >= 300 else { return false }
        return confirmed(from: max(previous.startUnix, previous.endUnix - 30 * 60 + 1),
                         through: previous.endUnix)
            && confirmed(from: next.startUnix,
                         through: min(next.endUnix, next.startUnix + 30 * 60 - 1))
    }

    static func totalHours(_ periods: [SleepPeriod]) -> Double {
        periods.reduce(0.0) { $0 + $1.hours }
    }
    
    // MARK: - NOOP Parity Helper Functions
    
    /// Check if run is deeply quiescent: wrist barely moved AND posture unchanged.
    /// NOOP's runIsDeeplyQuiescent: gravity vector delta < threshold for all samples.
    private static func runIsDeeplyQuiescent(_ run: [V18Sample]) -> Bool {
        guard run.count >= 2 else { return false }
        let gravitySamples = run.compactMap { $0.gravityXG != nil && $0.gravityYG != nil && $0.gravityZG != nil ? $0 : nil }
        guard gravitySamples.count >= 2 else { return false }
        // Check gravity vector stability (posture unchanged)
        let refX = gravitySamples[0].gravityXG!
        let refY = gravitySamples[0].gravityYG!
        let refZ = gravitySamples[0].gravityZG!
        for s in gravitySamples.dropFirst() {
            let dx = abs(s.gravityXG! - refX)
            let dy = abs(s.gravityYG! - refY)
            let dz = abs(s.gravityZG! - refZ)
            if dx > 0.05 || dy > 0.05 || dz > 0.05 {
                return false
            }
        }
        // Check motion is minimal
        for s in run {
            if let accel = s.dynamicAccelG, accel > 0.01 {
                return false
            }
        }
        return true
    }
    
    /// Measure off-wrist COVERAGE as union of HR gaps + wrist-off events.
    /// NOOP measures off-wrist fraction, drops run only when >= 50%.
    /// Only called with canonical unique seconds from orderedEvidence.
    /// The original union counted every elapsed second absent from the run
    /// plus explicitly off-wrist observations. Off-wrist rows not in the
    /// selected run are already in its missing set, so counting additional
    /// off-wrist run rows is exactly that union's cardinality.
    private static func computeOffWristFraction(_ run: [V18Sample]) -> Double {
        guard let runStart = run.first?.unix, let runEnd = run.last?.unix else { return 1.0 }
        let runDuration = runEnd - runStart + 1
        guard runDuration > 0 else { return 1.0 }
        let missing = runDuration - run.count
        let offWrist = run.lazy.filter { !$0.wearing }.count
        return Double(missing + offWrist) / Double(runDuration)
    }
}

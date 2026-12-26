import Foundation

/// Confidence classification for candidate activity evaluation.
enum ActivityConfidence: String, Codable {
    case confirmed
    case uncertain
    case dailyMovement
}

/// Evaluated activity candidate carrying classification diagnostics.
struct ActivityCandidate {
    let session: ActivitySession
    let confidence: ActivityConfidence
    let reason: String
}

/// Measured cadence or simultaneous elevated HR and motion supply activity
/// evidence. A candidate needs a dense five-minute confirmation window.
/// Short gaps between confirmed evidence bouts may be pauses. Individual
/// bursts beyond those bouts cannot keep a session open.
struct ActivityDecision: Encodable {
    let startUnix: Int
    let endUnix: Int
    let proposedKind: String?
    let observedSeconds: Int
    let supportedSeconds: Int
    let meanHR: Double
    let cadenceMedian: Double?
    let movementSeconds: Int
    let reason: String
}

enum ActivityDetect {
    static let baselineMinAgeS = 300
    static let baselineMaxAgeS = 900
    static let baselineMinSamples = 5
    static let hrStartAbsolute = 100.0
    static let hrStartDelta = 20.0
    static let startSustainS = 240
    static let minSessionS = 300
    // WHOOP's public 2026 ten-minute minimum is an optional comparison mode,
    // not evidence that every sport uses the same physiological gate.
    static let comparisonMinSessionS = 600
    // Walking needs sustained cardiovascular evidence; steps alone remain daily movement.
    // These conservative gates are STRAP heuristics, not reverse-engineered WHOOP thresholds.
    static let walkWorkoutMinSessionS = 600
    static let gapToleranceS = 180
    static let stepWindowS = 60
    // Sustained brisk cadence, not incidental one-step-per-second movement.
    // This is a STRAP workout classifier threshold; daily step counting is separate.
    static let walkSPM = 100.0
    static let runSPM = 140.0

    static let gaitStill = 0
    static let gaitWalk = 1
    static let gaitRun = 2

    // Keep the canonical archive buffer shared. Eligibility and duplicate
    // selection store indices, never full V18Sample values. Each awake
    // segment is a zero-based view into the same immutable evidence.
    private struct OrderedSamples: RandomAccessCollection {
        let samples: [V18Sample]
        let positions: ArraySlice<Int>
        var startIndex: Int { 0 }
        var endIndex: Int { positions.count }
        func index(after i: Int) -> Int { i + 1 }
        func index(before i: Int) -> Int { i - 1 }
        subscript(position: Int) -> V18Sample {
            samples[positions[positions.startIndex + position]]
        }
        func segment(_ range: Range<Int>) -> OrderedSamples {
            let low = positions.startIndex + range.lowerBound
            let high = positions.startIndex + range.upperBound
            return OrderedSamples(samples: samples, positions: positions[low..<high])
        }
    }

    static func detect(
        _ samples: [V18Sample],
        sleepPeriods: [SleepPeriod] = [],
        minimumDurationS: Int = minSessionS,
        restingHR: Double? = nil,
        maxHR: Double? = nil,
        onDecision: ((ActivityDecision) -> Void)? = nil
    ) -> [ActivitySession] {
        // Preserve the established five-minute behavior unless a caller
        // explicitly opts into a longer, independently evaluated duration.
        guard minimumDurationS > 0 else { return [] }
        // Historical offload can replay the same second after reconnect.
        // Choose one record per timestamp before calculating cadence, HR
        // baselines and sustained-activity duration; duplicates are not time.
        var positions: [Int] = []
        var strictlyIncreasing = true
        for index in samples.indices {
            let sample = samples[index]
            guard sample.wearing && (35...220).contains(sample.heartRate),
                  !sleepPeriods.contains(where: {
                      $0.startUnix <= sample.unix && sample.unix <= $0.endUnix
                  }) else { continue }
            if let prior = positions.last, samples[prior].unix >= sample.unix {
                strictlyIncreasing = false
            }
            positions.append(index)
        }
        // SQLite normally provides chronological unique eligible seconds.
        // Replays and out-of-order data still use the exact original winner
        // rule, including first-arrival tie precedence, then ascending time.
        if !strictlyIncreasing {
            var bySecond: [Int: Int] = [:]
            for index in positions {
                let sample = samples[index]
                if let oldIndex = bySecond[sample.unix] {
                    let old = samples[oldIndex]
                    let oldQuality = (old.stepCounter == nil ? 0 : 2)
                        + (old.dynamicAccelG == nil ? 0 : 1)
                        + old.rrIntervalsMS.count
                    let newQuality = (sample.stepCounter == nil ? 0 : 2)
                        + (sample.dynamicAccelG == nil ? 0 : 1)
                        + sample.rrIntervalsMS.count
                    if newQuality <= oldQuality { continue }
                }
                bySecond[sample.unix] = index
            }
            positions = bySecond.values.sorted { samples[$0].unix < samples[$1].unix }
        }
        let ordered = OrderedSamples(samples: samples, positions: positions[...])
        guard !ordered.isEmpty else { return [] }

        // A confirmed sleep interval is a hard activity boundary, not a
        // traffic-light/rest-set pause. Removing sleep samples alone leaves
        // adjacent awake records that gap closing can stitch across sleep.
        // Analyze each awake segment independently, including cadence,
        // baseline latching and sustained-evidence confirmation.
        var segmentStarts = [0]
        if !sleepPeriods.isEmpty {
            for index in ordered.indices.dropFirst() {
                let previous = ordered[index - 1].unix
                let current = ordered[index].unix
                if sleepPeriods.contains(where: {
                    $0.startUnix <= $0.endUnix &&
                    $0.startUnix <= current && $0.endUnix >= previous
                }) {
                    segmentStarts.append(index)
                }
            }
        }
        func analyze(_ rows: OrderedSamples) -> [ActivitySession] {
            detectAwakeSegment(rows, minimumDurationS: minimumDurationS,
                               restingHR: restingHR, maxHR: maxHR, onDecision: onDecision)
        }
        guard segmentStarts.count > 1 else { return analyze(ordered) }
        var sessions: [ActivitySession] = []
        segmentStarts.append(ordered.count)
        for (start, end) in zip(segmentStarts, segmentStarts.dropFirst()) {
            sessions.append(contentsOf: analyze(ordered.segment(start..<end)))
        }
        return suppressDuplicates(sessions)
    }

    private static func detectAwakeSegment(
        _ ordered: OrderedSamples,
        minimumDurationS: Int,
        restingHR: Double?,
        maxHR: Double?,
        onDecision: ((ActivityDecision) -> Void)?
    ) -> [ActivitySession] {
        // The reference firmware selects one of two independently produced
        // step counters (R18 inner[56] == 0 or 0x10). A cross-source delta
        // cannot establish locomotion. Old archives without this metadata
        // still form their own continuous legacy run.
        let sourceStarts = stepCounterSourceStarts(ordered)
        let rates = canonicalStepRates(ordered, sourceStarts: sourceStarts)
        let baselines = baselineHRValues(ordered)

        var flags: [Bool] = []
        var measuredMotion: [Bool] = []
        flags.reserveCapacity(ordered.count)
        measuredMotion.reserveCapacity(ordered.count)
        var latchedBaseline: Double?
        var baselineFrozen = false
        var lastEvidenceUnix: Int?

        for (index, sample) in ordered.enumerated() {
            if let lastEvidenceUnix, sample.unix - lastEvidenceUnix > gapToleranceS {
                latchedBaseline = nil
                baselineFrozen = false
            }
            // The gait byte is not vendor-verified. A still/unknown gait
            // must not suppress a sustained, measured step rate.
            // Prefer recent measured counter movement for every gait state:
            // the trailing 60-second rate otherwise extends runs into cooldown.
            let recentSteps: Bool
            if index > 0,
               let current = sample.stepCounter,
               let previous = ordered[index - 1].stepCounter {
                let elapsed = sample.unix - ordered[index - 1].unix
                // The 16-bit counter wraps near 65,535 and may reset on sync.
                // Reuse the validated counter semantics instead of signed
                // subtraction, which loses real movement at a legitimate wrap.
                let delta = elapsed > 0
                    ? StepCounter.delta(from: previous, to: current, seconds: elapsed) : 0
                // A single two-step burst is not evidence of brisk walking.
                // Require the validated trailing cadence AND immediate motion:
                // the first prevents shopping/office false positives, the
                // second prevents the 60-second rate extending cooldown.
                recentSteps = sourceStarts[index] < index &&
                    elapsed > 0 && elapsed <= 5 &&
                    delta > 0 && delta <= StepCounter.maxStepsPerSecond * elapsed &&
                    (rates[index] ?? 0) >= walkSPM
            } else {
                recentSteps = (rates[index] ?? 0) >= walkSPM
            }
            // The unverified gait byte can describe a candidate, but only
            // measured step deltas may supply locomotion evidence.
            let locomotion = recentSteps
            let moving = hasMeasuredAcceleration(sample)

            // Pre-workout baseline latching prevents long workouts from inflating
            // their own baseline and prematurely cutting off after 10-15 minutes.
            let computedBaseline = baselines[index]
            // Do not learn a new 'resting' baseline from the middle of a
            // workout; a frozen nil means no pre-workout baseline is available.
            let baseline = baselineFrozen ? latchedBaseline : computedBaseline

            let elevated: Bool
            if let baseline = baseline {
                elevated = Double(sample.heartRate) >= max(hrStartAbsolute, baseline + hrStartDelta)
            } else if sample.stepCounter == nil {
                // When no pre-activity resting baseline exists and device has no step counter
                // (e.g. cardio, cycling, rowing starting at sync boundary), allow sustained
                // elevated HR combined with dynamic acceleration to initiate a candidate session
                // while strictly rejecting sedentary resting stress.
                elevated = Double(sample.heartRate) >= hrStartAbsolute && moving
            } else {
                elevated = false
            }
            measuredMotion.append(locomotion)
            let isActive = locomotion || (elevated && moving)
            flags.append(isActive)

            if isActive {
                if !baselineFrozen {
                    let prevIndex = max(0, index - 1)
                    latchedBaseline = baselines[prevIndex] ?? computedBaseline
                    baselineFrozen = true
                }
                lastEvidenceUnix = sample.unix
            }
        }
        let timestamps = ordered.map(\.unix)
        let supported = sustainedEvidence(flags, unix: timestamps)
        let closed = GapClosing.closed(supported, unix: timestamps, maxGapS: gapToleranceS)
        if let onDecision {
            let rejected = ordered.indices.filter { flags[$0] && !closed[$0] }
            if let first = rejected.first, let last = rejected.last {
                onDecision(ActivityDecision(startUnix: timestamps[first], endUnix: timestamps[last],
                    proposedKind: nil, observedSeconds: last - first + 1,
                    supportedSeconds: 0, meanHR: Stats.mean(rejected.map { Double(ordered[$0].heartRate) }),
                    cadenceMedian: nil, movementSeconds: rejected.filter { hasMeasuredAcceleration(ordered[$0]) }.count,
                    reason: "Sparse evidence outside confirmed bouts"))
            }
        }

        var sessions: [ActivitySession] = []
        var index = 0
        while index < ordered.count {
            guard closed[index] else {
                index += 1
                continue
            }
            let start = index
            while index < ordered.count && closed[index] {
                if index > start && ordered[index].unix - ordered[index - 1].unix - 1 > gapToleranceS { break }
                index += 1
            }
            let end = index
            // HR remains elevated after a measured walk/run stops. Keep short
            // pauses inside the workout but exclude trailing HR-only cooldown.
            // Generic workouts already end at the last supported HR/motion evidence.
            let motionIndices = (start..<end).filter { supported[$0] && measuredMotion[$0] }
            let motionEnd = motionIndices.count >= startSustainS
                ? ((motionIndices.last ?? end) + 1) : end
            let run = ordered.segment(start..<motionEnd)

            let walkTicks = run.lazy.filter { $0.activityClass == gaitWalk }.count
            let runTicks = run.lazy.filter { $0.activityClass == gaitRun }.count
            let spm = rates[start..<motionEnd].compactMap { $0 }.filter { $0 > 0 }
            let hasSteps = run.contains {
                $0.stepCounter != nil && StepCounter.isQualifiedStepSource($0.auxiliaryDiagnostics?.stepOverrideRaw)
            }

            let detectedKind = kind(spm: spm, hasSteps: hasSteps)
            let evidenceCount = supported[start..<motionEnd].filter { $0 }.count
            let duration = run[run.count - 1].unix - run[0].unix + 1
            func decision(_ reason: String) {
                guard let onDecision else { return }
                onDecision(ActivityDecision(startUnix: run[0].unix, endUnix: run[run.count - 1].unix,
                    proposedKind: detectedKind, observedSeconds: run.count, supportedSeconds: evidenceCount,
                    meanHR: Stats.mean(run.map { Double($0.heartRate) }),
                    cadenceMedian: spm.isEmpty ? nil : Stats.median(spm),
                    movementSeconds: run.lazy.filter(hasMeasuredAcceleration).count, reason: reason))
            }
            guard duration >= minimumDurationS, evidenceCount >= startSustainS else {
                decision("Insufficient duration or confirmed evidence")
                continue
            }
            if detectedKind == "walk" {
                // Casual steps must not be promoted to an automatic workout.
                // Keep step counting independent; only gate auto-saved walking sessions.
                guard duration >= max(minimumDurationS, walkWorkoutMinSessionS) else {
                    decision("Walk below the ten-minute floor")
                    continue
                }
                // Only an HR baseline observed BEFORE the candidate is
                // eligible. A baseline computed from workout samples can make
                // 135 bpm exercise appear unelevated relative to itself.
                let preWorkoutBaseline = baselines[start]
                let hrFloor = max(
                    hrStartAbsolute,
                    (preWorkoutBaseline ?? (hrStartAbsolute - hrStartDelta)) + hrStartDelta
                )
                let exertionSeconds = (start..<motionEnd).filter { sampleIndex in
                    supported[sampleIndex] && measuredMotion[sampleIndex] &&
                        Double(ordered[sampleIndex].heartRate) >= hrFloor
                }.count
                guard exertionSeconds >= startSustainS else {
                    decision("Walk lacks sustained cardiovascular evidence")
                    continue
                }
            }

            if detectedKind == "workout" || detectedKind == "cardio" {
                let baseline = baselines[start]
                let hrFloor = max(hrStartAbsolute, (baseline ?? (hrStartAbsolute - hrStartDelta)) + hrStartDelta)
                let concurrentSeconds = (start..<motionEnd).filter { sampleIndex in
                    supported[sampleIndex] && Double(ordered[sampleIndex].heartRate) >= hrFloor &&
                        hasMeasuredAcceleration(ordered[sampleIndex])
                }.count
                let confirmed = detectedKind == "workout"
                    ? confirmsGenericWorkout(durationS: duration, concurrentSeconds: concurrentSeconds,
                                             hasPreActivityBaseline: baseline != nil)
                    : concurrentSeconds >= startSustainS
                guard confirmed else {
                    decision("Candidate lacks sustained concurrent HR and motion")
                    continue
                }
            }

            // The existing total/strain APIs require an array. Materialize
            // only an accepted session, not the whole history or each awake
            // segment. Rejected windows never need a full sample copy.
            let sessionRows = Array(run)
            let steps = StepCounter.total(sessionRows) ?? 0
            var sessionStrain: Double? = nil
            var strainInputs: ActivitySession.StrainInputs?
            // The detector's activity baseline is not a resting HR measurement.
            // Match CaptureAnalysis's strain gate while retaining the session.
            if let restingHR, let maxHR, maxHR > restingHR,
               let score = WhoopDerivedStrain.score(sessionRows, restingHR: restingHR, maxHR: maxHR) {
                sessionStrain = score
                strainInputs = .init(version: 1, restingHR: restingHR, maximumHR: maxHR)
            }

            decision("Confirmed in retained samples before overlap and persistence checks")
            sessions.append(
                ActivitySession(
                    startUnix: run[0].unix,
                    endUnix: run[run.count - 1].unix,
                    kind: detectedKind,
                    steps: steps,
                    meanHR: Stats.mean(run.map { Double($0.heartRate) }),
                    walkTicks: walkTicks,
                    runTicks: runTicks,
                    maxHR: run.lazy.map(\.heartRate).max(),
                    strain: sessionStrain, strainInputs: strainInputs
                )
            )
        }
        return suppressDuplicates(sessions)
    }

    private static func hasMeasuredAcceleration(_ sample: V18Sample) -> Bool {
        guard let acceleration = sample.dynamicAccelG else { return false }
        return acceleration.isFinite && acceleration >= 0.03
    }

    /// Keep observed evidence only where four minutes of it fit in a rolling
    /// five-minute wall-clock interval. Never count a missing or inactive
    /// second as evidence, even when it is later bridged as a short pause.
    static func sustainedEvidence(_ flags: [Bool], unix: [Int]) -> [Bool] {
        var supported = Array(repeating: false, count: flags.count)
        var left = 0
        var count = 0
        var coveredThrough = -1
        for right in flags.indices {
            if flags[right] { count += 1 }
            while unix[right] - unix[left] >= minSessionS {
                if flags[left] { count -= 1 }
                left += 1
            }
            guard count >= startSustainS else { continue }
            for index in max(left, coveredThrough + 1)...right {
                supported[index] = flags[index]
            }
            coveredThrough = right
        }
        return supported
    }

    /// Suppress auto-detected sessions that overlap by >= 50% with an earlier accepted session
    /// (matching WHOOP 5.80.2 ActivityEntity duplicate suppression, 0xa39cef2).
    static func suppressDuplicates(
        _ sessions: [ActivitySession],
        existing: [ActivitySession] = []
    ) -> [ActivitySession] {
        var accepted: [ActivitySession] = []
        for candidate in sessions.sorted(by: { $0.startUnix < $1.startUnix }) {
            let candidateDuration = max(1, candidate.durationS)
            let isDuplicate = (accepted + existing).contains { other in
                let overlapStart = max(candidate.startUnix, other.startUnix)
                let overlapEnd = min(candidate.endUnix, other.endUnix)
                guard overlapEnd >= overlapStart else { return false }
                let overlap = overlapEnd - overlapStart + 1
                return Double(overlap) / Double(candidateDuration) >= 0.50
            }
            if !isDuplicate {
                accepted.append(candidate)
            }
        }
        return accepted
    }

    /// Evaluates activity candidate windows for diagnostic review and confidence classification.
    static func evaluateCandidates(
        _ samples: [V18Sample],
        sleepPeriods: [SleepPeriod] = [],
        minimumDurationS: Int = minSessionS
    ) -> [ActivityCandidate] {
        let detected = detect(samples, sleepPeriods: sleepPeriods, minimumDurationS: minimumDurationS)
        return detected.map { ActivityCandidate(session: $0, confidence: .confirmed, reason: $0.kind) }
    }

    /// Steps per minute over the trailing minute, from counter deltas. The
    /// shared accumulator handles wrap and restarts; leaps above the sprint
    /// ceiling are dropped rather than smeared into a fake minute of walking.
    static func stepRate(_ samples: [V18Sample], at index: Int) -> Double? {
        guard samples.indices.contains(index) else { return nil }
        let lower = max(0, index - stepWindowS - 1)
        let source = samples[index].auxiliaryDiagnostics?.stepOverrideRaw
        var start = index
        while start > lower,
              samples[start - 1].auxiliaryDiagnostics?.stepOverrideRaw == source {
            start -= 1
        }
        return stepRate(samples, at: index, sourceStart: start)
    }

    private static func stepCounterSourceStarts(_ samples: OrderedSamples) -> [Int] {
        var start = 0
        var previous: Int?
        return samples.enumerated().map { index, sample in
            let source = sample.auxiliaryDiagnostics?.stepOverrideRaw
            if index > 0, source != previous { start = index }
            previous = source
            return start
        }
    }

    private static func stepRate<Rows: RandomAccessCollection>(
        _ samples: Rows, at index: Int, sourceStart: Int
    ) -> Double? where Rows.Element == V18Sample, Rows.Index == Int {
        // Absent metadata is a legacy archive, not an observed unknown code.
        // The reference serializer emits only 0 / 0x10. Preserve unsupported
        // raw codes, but do not interpret their counter as measured cadence.
        if let source = samples[index].auxiliaryDiagnostics?.stepOverrideRaw,
           source != 0 && source != 0x10 { return nil }
        // The existing rate implementation only inspects the last
        // windowSeconds + 2 indexed rows. Preserve that exact suffix and
        // the original step source boundary, with at most 62 sample values.
        let lower = max(sourceStart, max(0, index - stepWindowS - 1))
        let segment = Array(samples[lower...index])
        return StepCounter.rate(segment, at: segment.count - 1, windowSeconds: stepWindowS)
    }

    /// Equivalent batch rate for the detector's zero-based, strictly increasing unique,
    /// on-wrist selected rows. The public arbitrary-input stepRate is unchanged.
    /// Preserve the exact trailing row and clock limits, raw source boundaries,
    /// first nonnil counter denominator (even an invalid counter), and the
    /// shared accumulator's admitted deltas. Subtract the first valid row's
    /// incoming edge because its predecessor may be outside this window.
    static func canonicalStepRates<Rows: RandomAccessCollection>(
        _ samples: Rows, sourceStarts: [Int]
    ) -> [Double?] where Rows.Element == V18Sample, Rows.Index == Int {
        precondition(samples.startIndex == 0 && sourceStarts.count == samples.count)
        var result: [Double?] = []
        result.reserveCapacity(samples.count)
        var prefix: [Int] = []
        prefix.reserveCapacity(samples.count)
        var total = 0
        var previous: (unix: Int, value: Int)?
        var left = 0
        var firstCounter = 0
        var firstValid = 0
        for index in samples.indices {
            let sample = samples[index]
            if sourceStarts[index] == index {
                previous = nil
                left = index
                firstCounter = index
                firstValid = index
            }
            let source = sample.auxiliaryDiagnostics?.stepOverrideRaw
            let qualified = StepCounter.isQualifiedStepSource(source)
            if qualified, let value = sample.stepCounter,
               (0..<StepCounter.modulus).contains(value) {
                if let before = previous {
                    let seconds = sample.unix - before.unix
                    let change = StepCounter.delta(from: before.value, to: value, seconds: seconds)
                    if seconds > 0 && seconds <= 10 && change <= StepCounter.maxStepsPerSecond * seconds {
                        total += change
                    }
                }
                previous = (sample.unix, value)
            }
            prefix.append(total)
            guard qualified, sample.stepCounter != nil else {
                result.append(nil)
                continue
            }
            left = max(left, max(sourceStarts[index], max(0, index - stepWindowS - 1)))
            while left < index && sample.unix - samples[left].unix > stepWindowS {
                left += 1
            }
            firstCounter = max(firstCounter, left)
            while firstCounter <= index && samples[firstCounter].stepCounter == nil {
                firstCounter += 1
            }
            firstValid = max(firstValid, left)
            while firstValid <= index {
                if let value = samples[firstValid].stepCounter,
                   (0..<StepCounter.modulus).contains(value) { break }
                firstValid += 1
            }
            guard firstCounter <= index, firstValid <= index else {
                result.append(nil)
                continue
            }
            let span = sample.unix - samples[firstCounter].unix
            guard span > 0 else {
                result.append(nil)
                continue
            }
            result.append(Double(total - prefix[firstValid]) * 60.0 / Double(span))
        }
        return result
    }

    /// Median HR of the 5-15 min old window, one value per sample.
    static func baselineHRs(_ samples: [V18Sample]) -> [Double?] {
        baselineHRValues(samples)
    }

    private static func baselineHRValues<Rows: RandomAccessCollection>(
        _ samples: Rows
    ) -> [Double?] where Rows.Element == V18Sample, Rows.Index == Int {
        // The detector's selected integer-BPM rows have strict timestamps.
        // Preserve the original arbitrary-order/out-of-range reference path.
        var canonical = true
        var previousUnix: Int?
        for sample in samples {
            if !(35...220).contains(sample.heartRate) ||
                (previousUnix.map { $0 >= sample.unix } ?? false) {
                canonical = false
                break
            }
            previousUnix = sample.unix
        }
        if canonical { return canonicalBaselineHRValues(samples) }

        var result: [Double?] = []
        result.reserveCapacity(samples.count)
        var low = 0
        var high = 0
        for index in 0..<samples.count {
            let unix = samples[index].unix
            while low < index && samples[low].unix < unix - baselineMaxAgeS { low += 1 }
            while high < index && samples[high].unix <= unix - baselineMinAgeS { high += 1 }
            if high > low {
                let window = samples[low..<high].map { Double($0.heartRate) }
                result.append(window.count >= baselineMinSamples ? Stats.median(window) : nil)
            } else {
                result.append(nil)
            }
        }
        return result
    }

    /// Exact ranks of the old 300...900 second interval. Counts retain every
    /// admitted integer BPM observation; the even-window midpoint is exact.
    /// Each timestamp enters and leaves at most once, without per-row sorting.
    private static func canonicalBaselineHRValues<Rows: RandomAccessCollection>(
        _ samples: Rows
    ) -> [Double?] where Rows.Element == V18Sample, Rows.Index == Int {
        var result: [Double?] = []
        result.reserveCapacity(samples.count)
        var counts = [Int](repeating: 0, count: 220 - 35 + 1)
        var low = 0
        var high = 0
        for index in samples.indices {
            let unix = samples[index].unix
            // Admit first, then expire. A large clock gap can advance both
            // pointers past the previous window; never remove an unseen row.
            while high < index && samples[high].unix <= unix - baselineMinAgeS {
                counts[samples[high].heartRate - 35] += 1
                high += 1
            }
            while low < high && samples[low].unix < unix - baselineMaxAgeS {
                counts[samples[low].heartRate - 35] -= 1
                low += 1
            }
            let count = high - low
            guard count >= baselineMinSamples else {
                result.append(nil)
                continue
            }
            let lowerRank = (count - 1) / 2
            let upperRank = count / 2
            var cumulative = 0
            var lower: Int?
            var median: Double?
            for bucket in counts.indices {
                cumulative += counts[bucket]
                if lower == nil && cumulative > lowerRank { lower = bucket + 35 }
                if cumulative > upperRank, let lower {
                    median = (Double(lower) + Double(bucket + 35)) / 2
                    break
                }
            }
            result.append(median)
        }
        return result
    }

    static func confirmsGenericWorkout(
        durationS: Int, concurrentSeconds: Int, hasPreActivityBaseline: Bool
    ) -> Bool {
        let requiredEvidence = hasPreActivityBaseline ? startSustainS : startSustainS * 2
        return durationS >= walkWorkoutMinSessionS && concurrentSeconds >= requiredEvidence
    }

    static func kind(spm: [Double], hasSteps: Bool) -> String {
        if !spm.isEmpty {
            let median = Stats.median(spm)
            if median >= runSPM { return "run" }
            if median >= walkSPM { return "walk" }
        }
        return hasSteps ? "workout" : "cardio"
    }
}

/// Phase 6 Activity and Motion Intelligence adapter connecting V21 100 Hz IMU,
/// V22 tag-6 accel, and live IMU rhythm to detected activities while preserving
/// the protected historical-step counter and existing ActivityDetect classifier.
enum ActivityMotionIntelligence {
    struct SessionMotionAssessment: Equatable, Codable {
        enum MotionProfile: String, Codable, Equatable {
            case highDynamicLocomotion
            case periodicGaitSupported
            case moderateMixedActivity
            case sedentaryOrPostural
            case v18Only
        }

        let activityID: Int
        let kind: String
        let startUnix: Int
        let endUnix: Int
        let meanHRBPM: Double?
        let v21MovementIntensityG: Double?
        let v21AngularVelocityDPS: Double?
        let v22MovementG: Double?
        let motionArtifactFraction: Double?
        let imuPairedSeconds: Int
        let profile: MotionProfile
        let confidence: FeatureConfidence
        // Optional for decoding older assessments; not activity scoring inputs.
        var v21QualifiedAccelerationSeconds: Int? = nil
        var v21MagnitudeVariationG: Double? = nil
        var v21AdjacentChangeRMSG: Double? = nil
    }

    struct Report: Equatable {
        let deviceID: String
        let archiveRevision: Int
        let assessedActivities: [SessionMotionAssessment]
        let nonWorkoutIMURhythm: IMURhythmWindow.Candidate?
        let inactiveSleepWindowFraction: Double?
    }

    static func evaluate(
        provider: PhysiologicalFeatureProvider.Snapshot,
        deviceID: String,
        activities: [ActivitySession],
        sleepSessions: [SleepSession],
        rhythmCandidate: IMURhythmWindow.Candidate? = nil,
        minArchiveRevision: Int = 0
    ) -> Report? {
        guard provider.isAuthorized(expectedDeviceID: deviceID, minArchiveRevision: minArchiveRevision) else {
            return nil
        }
        var assessments: [SessionMotionAssessment] = []
        assessments.reserveCapacity(activities.count)

        for session in activities {
            let query = provider.queryActivity(
                expectedDeviceID: deviceID,
                session: session,
                minArchiveRevision: minArchiveRevision
            )
            guard !query.staleOrMismatched else { continue }
            let accel = query.imuMovementIntensityG.value ?? query.v22MovementG.value
            let gyro = query.imuAngularVelocityDPS.value ?? 0
            let profile: SessionMotionAssessment.MotionProfile = {
                guard let accel else { return .v18Only }
                if accel >= 0.14 || gyro >= 60 {
                    return .highDynamicLocomotion
                }
                if accel >= 0.06 && (session.kind == "walk" || session.kind == "run") {
                    return .periodicGaitSupported
                }
                if accel >= 0.03 {
                    return .moderateMixedActivity
                }
                return .sedentaryOrPostural
            }()
            let confidence: FeatureConfidence = {
                // Retain the existing 60-second threshold, but require
                // actual simultaneous valid HR and IMU support.
                if query.pairedSecondCount >= 60 { return .high }
                if query.imuSecondCount > 0 || query.v22MovementG.value != nil { return .moderate }
                return query.meanHRBPM.value != nil ? .low : .unavailable
            }()
            assessments.append(SessionMotionAssessment(
                activityID: session.id,
                kind: session.kind,
                startUnix: session.startUnix,
                endUnix: session.endUnix,
                meanHRBPM: query.meanHRBPM.value,
                v21MovementIntensityG: query.imuMovementIntensityG.value,
                v21AngularVelocityDPS: query.imuAngularVelocityDPS.value,
                v22MovementG: query.v22MovementG.value,
                motionArtifactFraction: query.motionArtifactFraction,
                imuPairedSeconds: query.pairedSecondCount,
                profile: profile,
                confidence: confidence,
                v21QualifiedAccelerationSeconds: query.independentAccelerationSeconds,
                v21MagnitudeVariationG: query.meanMagnitudeVariationG,
                v21AdjacentChangeRMSG: query.meanAdjacentChangeRMSG
            ))
        }

        // Summarize sleep inactivity across sleep sessions with V21 IMU coverage.
        var imuSleepTotal = 0
        var imuSleepQuiescent = 0
        for sleep in sleepSessions where sleep.endUnix > sleep.startUnix {
            for unix in sleep.startUnix..<sleep.endUnix {
                if let acceleration = provider.imuByUnix[unix]?.qualifiedCenteredAccelerationRMSG {
                    imuSleepTotal += 1
                    if acceleration <= 0.025 {
                        imuSleepQuiescent += 1
                    }
                }
            }
        }
        let inactiveFrac = imuSleepTotal > 0 ? Double(imuSleepQuiescent) / Double(imuSleepTotal) : nil

        return Report(
            deviceID: deviceID,
            archiveRevision: provider.archiveRevision,
            assessedActivities: assessments,
            nonWorkoutIMURhythm: rhythmCandidate,
            inactiveSleepWindowFraction: inactiveFrac
        )
    }
}

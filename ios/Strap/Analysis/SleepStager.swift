import Foundation

/// Four-stage sleep stager over a window the actigraphy detector already found.
///
/// This is an APPROXIMATION, not PSG-validated staging. It exists because the
/// v18 stream carries the three channels a transparent rule stager needs — 1 Hz
/// HR, beat-to-beat R-R and a gravity vector — and a labelled estimate is more
/// useful than silence. Every surface that shows these stages labels them as an
/// estimate.
///
/// The recipe follows the published approach NOOP's SleepStagerV2 documents,
/// reimplemented here from the description (no code copied):
///   1. per-night z-scores of HR, 5-minute HR variability, movement fraction
///      and R-R RSA regularity;
///   2. a deep gate on the night's own 11-minute HR-flatness percentile;
///   3. a soft sleep-cycle prior (deep early, REM rising) plus REM/deep latency
///      guards measured from one session-level sustained onset;
///   4. a wake gate on peak jerk relative to the night's own quiescent floor;
///   5. Viterbi smoothing with a sticky transition matrix.
///
/// Two deliberate departures: staging refuses below 50 % HR coverage instead of
/// collapsing to "all light", and the latency guards run in absolute minutes so
/// a long window cannot stretch them.
///
/// Four-class agreement for rules of this family on wrist data is low, so treat
/// the hypnogram as a plausible shape, never as a clinical reading.
enum SleepStager {
    static let epochS = 30
    static let minHRCoverage = 0.5
    static let minBeatsPerEpoch = 12

    private static let stageOrder: [SleepStage] = [.deep, .rem, .light, .wake]
    private static let baseLogPrior: [SleepStage: Double] = [
        .light: log(0.50), .deep: log(0.15), .rem: log(0.22), .wake: log(0.10)
    ]

    private static let deepGateThreshold = 0.25
    private static let deepGateSlope = 5.0
    private static let jerkFloorMoveMult = 38.0
    private static let jerkFloorGateMult = 55.0
    private static let motionGateBoost = 2.0
    private static let respWeight = 0.6

    private static let remLatencyPenalty = 3.0
    private static let remLatencyMinutes = 60.0
    private static let deepLatencyPenalty = 3.0
    private static let deepLatencyMinutes = 20.0
    private static let onsetSustainedEpochs = 10

    private static let rrMinMS = 300.0
    private static let rrMaxMS = 2000.0
    private static let respResampleHz = 4.0
    private static let respBandHz = (lo: 0.15, hi: 0.40)

    private static let transition: [SleepStage: [SleepStage: Double]] = [
        .deep: [.deep: 0.86, .rem: 0.007, .light: 0.126, .wake: 0.007],
        .rem: [.deep: 0.005, .rem: 0.88, .light: 0.10, .wake: 0.015],
        .light: [.deep: 0.06, .rem: 0.06, .light: 0.85, .wake: 0.03],
        .wake: [.deep: 0.0, .rem: 0.0, .light: 0.10, .wake: 0.90]
    ]

    // MARK: - Public entry

    /// Observation-only trace of this classifier's actual decisions, not
    /// reference-product or PSG ground truth. Scores are log-emissions.
    struct StageDecisionEvidence: Encodable {
        let startUnix: Int
        let endUnixExclusive: Int
        let localWinnerBeforeGuard: SleepStage
        let localWinnerAfterGuard: SleepStage
        let sequenceWinner: SleepStage
        var finalStage: SleepStage
        let deepEmission: Double
        let remEmission: Double
        let deepLatencyPenalty: Double
        let remLatencyPenalty: Double
        let respiratoryFeaturePresent: Bool
    }

    static func stage(samples: [V18Sample], period: SleepPeriod) -> SleepStaging {
        stage(samples: samples, period: period, decisionSink: nil)
    }

    static func stage(samples: [V18Sample], period: SleepPeriod,
                      decisionSink: (([StageDecisionEvidence]) -> Void)?,
                      shadowV16: Bool = false) -> SleepStaging {
        let start = period.startUnix
        let end = period.endUnix + 1  // SleepPeriod's end is inclusive
        guard end > start else {
            return SleepStaging(
                segments: [], deepMinutes: 0, lightMinutes: 0, remMinutes: 0,
                wakeMinutes: 0, epochs: 0, hrCoverage: 0, reason: "empty sleep window"
            )
        }
        // Match the physiological HR gate used by sleep detection and resting HRV.
        // One timestamp contributes at most one worn second, regardless of replay.
        var records: [Int: V18Sample] = [:]
        for sample in samples where sample.unix >= start && sample.unix < end {
            guard sample.wearing, (35...220).contains(sample.heartRate) else { continue }
            if let previous = records[sample.unix], !preferRecord(sample, over: previous) {
                continue
            }
            records[sample.unix] = sample
        }

        var secHR: [Int: Double] = [:]
        var secGravity: [Int: (Double, Double, Double)] = [:]
        var rrBySecond: [Int: [Double]] = [:]
        var secDynamicAccel: [Int: Double] = [:]
        for (second, sample) in records {
            secHR[second] = Double(sample.heartRate)
            secGravity[second] = finiteGravity(sample)
            rrBySecond[second] = validRR(sample)
            if let accel = sample.dynamicAccelG, accel.isFinite, accel >= 0 {
                secDynamicAccel[second] = accel
            }
        }

        let epochs = features(
            start: start, end: end, secHR: secHR, secGravity: secGravity,
            secDynamicAccel: secDynamicAccel, rrBySecond: rrBySecond, shadowV16: shadowV16
        )
        let coverage = Double(secHR.count) / Double(end - start)
        let validEpochCount = epochs.filter { $0.hr != nil }.count
        let percent = Int((coverage * 100).rounded())
        let coverageReason = coverage < minHRCoverage
            ? "heart rate covers \(percent)% of the sleep window; full-night scoring needs at least 50%"
            : nil
        // Retain measured epochs in a partial night; never label missing time.
        // A minimum hour of valid epochs is needed for a partial hypnogram.
        if coverageReason != nil && validEpochCount < 120 {
            return SleepStaging(
                segments: [], deepMinutes: 0, lightMinutes: 0, remMinutes: 0,
                wakeMinutes: 0, epochs: validEpochCount, hrCoverage: coverage,
                reason: coverageReason
            )
        }

        var evidence: [Int: StageDecisionEvidence]? = decisionSink == nil ? nil : [:]
        var labels = labelsForValidRuns(epochs, evidence: &evidence, shadowV16: shadowV16)
        guard labels.count == epochs.count else {
            return SleepStaging(
                segments: [], deepMinutes: 0, lightMinutes: 0, remMinutes: 0,
                wakeMinutes: 0, epochs: validEpochCount, hrCoverage: coverage,
                reason: "staging produced no labels"
            )
        }

        // V18 band state 3 is a coarse "up" hint, not a sleep-stage label.
        // A sustained, well-covered 5-minute up run is strong evidence of wake
        // and should not be smoothed into deep/light by the physiological model.
        // Short bathroom/movement intervals remain part of the same night and
        // are left to the normal stage classifier.
        // One pass through the worn seconds instead of a full-night scan
        // for each epoch; preserve the existing 80% up-state wake gate.
        var upSecondsByEpoch: [Int: Int] = [:]
        for sample in records.values where sample.sleepState == 3 {
            let index = absoluteEpochIndex(unix: sample.unix, sessionStart: start)
            guard index >= 0, index < epochs.count,
                  epochs[index].start <= sample.unix,
                  sample.unix < epochs[index].end else { continue }
            upSecondsByEpoch[index, default: 0] += 1
        }
        let upEpochs = epochs.enumerated().map { index, epoch -> Bool in
            let duration = epoch.end - epoch.start
            guard duration > 0 else { return false }
            return Double(upSecondsByEpoch[index, default: 0]) / Double(duration) >= 0.8
        }
        var runStart: Int?
        for index in 0...upEpochs.count {
            let isUp = index < upEpochs.count && upEpochs[index]
            if isUp {
                if runStart == nil { runStart = index }
            } else if let first = runStart {
                if index - first >= (shadowV16 ? 4 : 10) {
                    // State=3 can remain latched after a brief bathroom trip.
                    // Preserve a physiologically quiet return-to-bed tail for
                    // normal staging instead of forcing the entire up run awake.
                    // A genuinely active up epoch remains wake evidence.
                    for stageIndex in first..<index {
                        let epoch = epochs[stageIndex]
                        let active = (epoch.dynamicMotionFraction ?? 0) >= 0.25
                            || (epoch.moveFrac ?? 0) >= 0.20
                            || epoch.jerkMax > epoch.jerkScale * jerkFloorGateMult
                        if active && (!shadowV16 || epoch.hr != nil) { labels[stageIndex] = .wake }
                    }
                }
                runStart = nil
            }
        }

        if let decisionSink, var trace = evidence {
            for (index, epoch) in epochs.enumerated() {
                if let final = labels[index] { trace[epoch.start]?.finalStage = final }
            }
            decisionSink(trace.values.sorted { $0.startUnix < $1.startUnix })
        }

        var segments: [SleepStageSegment] = []
        for (index, epoch) in epochs.enumerated() {
            guard let stage = labels[index] else { continue }
            if let last = segments.last, last.stage == stage, last.endUnix == epoch.start {
                segments[segments.count - 1] = SleepStageSegment(
                    startUnix: last.startUnix, endUnix: epoch.end, stage: stage
                )
            } else {
                segments.append(
                    SleepStageSegment(startUnix: epoch.start, endUnix: epoch.end, stage: stage)
                )
            }
        }

        var deep = 0.0
        var light = 0.0
        var rem = 0.0
        var wake = 0.0
        for segment in segments {
            switch segment.stage {
            case .deep: deep += segment.minutes
            case .light: light += segment.minutes
            case .rem: rem += segment.minutes
            case .wake: wake += segment.minutes
            }
        }

        return SleepStaging(
            segments: segments, deepMinutes: deep, lightMinutes: light,
            remMinutes: rem, wakeMinutes: wake, epochs: validEpochCount,
            hrCoverage: coverage, reason: coverageReason
        )
    }

    /// Feature epochs are anchored to absolute 30-second boundaries, with
    /// a clipped first epoch for non-aligned session starts.
    static func absoluteEpochIndex(unix: Int, sessionStart: Int) -> Int {
        let gridStart = sessionStart - ((sessionStart % epochS + epochS) % epochS)
        return (unix - gridStart) / epochS
    }

    // MARK: - Features

    private static func validRR(_ sample: V18Sample) -> [Double] {
        sample.rrIntervalsMS.filter { (Int(rrMinMS)...Int(rrMaxMS)).contains($0) }.map { Double($0) }
    }

    private static func finiteGravity(_ sample: V18Sample) -> (Double, Double, Double)? {
        guard let x = sample.gravityXG, let y = sample.gravityYG, let z = sample.gravityZG,
              x.isFinite, y.isFinite, z.isFinite else { return nil }
        return (x, y, z)
    }

    /// Select one whole packet, rather than averaging HR or concatenating replayed beats.
    private static func preferRecord(_ sample: V18Sample, over previous: V18Sample) -> Bool {
        let rr = validRR(sample)
        let oldRR = validRR(previous)
        if rr.count != oldRR.count { return rr.count > oldRR.count }
        let gravity = finiteGravity(sample)
        let oldGravity = finiteGravity(previous)
        if (gravity != nil) != (oldGravity != nil) { return gravity != nil }
        if sample.header.subsecQ15 != previous.header.subsecQ15 {
            return sample.header.subsecQ15 < previous.header.subsecQ15
        }
        if sample.header.recordIndex != previous.header.recordIndex {
            return sample.header.recordIndex < previous.header.recordIndex
        }
        if sample.heartRate != previous.heartRate { return sample.heartRate < previous.heartRate }
        // A payload tie-break selects a packet; the beat order inside it is unchanged.
        if rr != oldRR { return rr.lexicographicallyPrecedes(oldRR) }
        if let a = gravity, let b = oldGravity {
            if a.0 != b.0 { return a.0 < b.0 }
            if a.1 != b.1 { return a.1 < b.1 }
            if a.2 != b.2 { return a.2 < b.2 }
        }
        return false
    }

    /// Sparse prefix moments of measured integer-bpm seconds. No filling
    /// missing seconds or changing feature windows. Storage scales with
    /// observed seconds rather than the timestamp span.
    struct HRWindowMoments {
        private let times: [Int]
        private let sums: [Double]
        private let squares: [Double]

        init(seconds: [Int: Double]) {
            let ordered = seconds.sorted { $0.key < $1.key }
            var t: [Int] = []
            var s: [Double] = [0]
            var q: [Double] = [0]
            t.reserveCapacity(ordered.count)
            s.reserveCapacity(ordered.count + 1)
            q.reserveCapacity(ordered.count + 1)
            for (second, value) in ordered {
                t.append(second)
                s.append(s[s.count - 1] + value)
                q.append(q[q.count - 1] + value * value)
            }
            times = t
            sums = s
            squares = q
        }

        private func lowerBound(_ value: Int) -> Int {
            var lo = 0
            var hi = times.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if times[mid] < value { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }

        func standardDeviation(lo: Int, hi: Int) -> Double? {
            guard hi > lo else { return nil }
            let first = lowerBound(lo)
            let last = lowerBound(hi)
            let count = last - first
            guard count >= 2 else { return nil }
            let mean = (sums[last] - sums[first]) / Double(count)
            let meanSquare = (squares[last] - squares[first]) / Double(count)
            return sqrt(max(0, meanSquare - mean * mean))
        }
    }

    private struct RawFeature {
        let start: Int
        let end: Int
        let hr: Double?
        let hrVar: Double?
        let hrFlat11: Double?
        let jerks: [Double]
        let gravityPairCount: Int
        let jerkMax: Double
        let dynamicMotionFraction: Double?
        let respReg: Double?
        let clock: Double
        let minutes: Double
    }

    private struct Epoch {
        let start: Int
        let end: Int
        let hr: Double?
        let hrVar: Double?
        let hrFlat11: Double?
        let moveFrac: Double?
        let jerkMax: Double
        let respReg: Double?
        let clock: Double
        let jerkScale: Double
        let dynamicMotionFraction: Double?
        let minutes: Double
    }

    private static func features(
        start: Int,
        end: Int,
        secHR: [Int: Double],
        secGravity: [Int: (Double, Double, Double)],
        secDynamicAccel: [Int: Double],
        rrBySecond: [Int: [Double]], shadowV16: Bool
    ) -> [Epoch] {
        let span = Double(end - start)

        let moments = HRWindowMoments(seconds: secHR)
        func windowStd(_ lo: Int, _ hi: Int) -> Double? {
            moments.standardDeviation(lo: max(start, lo), hi: min(end, hi))
        }

        var raws: [RawFeature] = []
        var allJerks: [Double] = []

        // Keep the absolute 30-second grid, clipping both boundary epochs.
        var gridStart = start - ((start % epochS + epochS) % epochS)
        while gridStart < end {
            let epochStart = max(start, gridStart)
            let epochEnd = min(end, gridStart + epochS)
            let hrs = (epochStart..<epochEnd).compactMap { secHR[$0] }
            let valid = Double(hrs.count) / Double(epochEnd - epochStart) >= minHRCoverage

            var jerks: [Double] = []
            let dynamicValues = (epochStart..<epochEnd).compactMap { secDynamicAccel[$0] }
            // Absolute dynamic acceleration complements orientation changes:
            // wrist motion can occur without a large gravity-vector delta.
            // Require dense coverage; never treat missing motion as wake.
            let dynamicMotionFraction = observedMotionFraction(
                moving: dynamicValues.filter { $0 >= 0.12 }.count,
                observed: dynamicValues.count, expected: epochEnd - epochStart
            )
            if valid {
                for second in epochStart..<epochEnd {
                    // Missing seconds are not consecutive motion observations.
                    guard second > epochStart,
                          let a = secGravity[second - 1], let b = secGravity[second] else { continue }
                    let dx = a.0 - b.0
                    let dy = a.1 - b.1
                    let dz = a.2 - b.2
                    let jerk = sqrt(dx * dx + dy * dy + dz * dz)
                    if jerk.isFinite { jerks.append(jerk) }
                }
                allJerks.append(contentsOf: jerks)
            }

            var beats: [(t: Double, rr: Double)] = []
            if valid {
                for second in max(start, epochStart - 90)..<min(end, epochEnd + 90) {
                    guard let values = rrBySecond[second], !values.isEmpty else { continue }
                    // Subsecond beat times are unavailable: distribute the packet's
                    // beats within its second in their original acquisition order.
                    for (index, rr) in values.enumerated() {
                        beats.append((t: Double(second) + Double(index) / Double(values.count), rr: rr))
                    }
                }
            }

            let midpoint = (Double(epochStart) + Double(epochEnd)) / 2 - Double(start)
            raws.append(
                RawFeature(
                    start: epochStart,
                    end: epochEnd,
                    hr: valid ? Stats.mean(hrs) : nil,
                    hrVar: valid ? windowStd(epochStart - 150, epochEnd + 150) : nil,
                    hrFlat11: valid ? windowStd(epochStart - 330, epochEnd + 360) : nil,
                    jerks: jerks,
                    gravityPairCount: jerks.count,
                    jerkMax: jerks.max() ?? 0,
                    dynamicMotionFraction: dynamicMotionFraction,
                    respReg: valid ? (shadowV16 ? shadowRespRegularity(beats) : respRegularity(beats)) : nil,
                    clock: midpoint / span,
                    minutes: midpoint / 60.0
                )
            )
            gridStart += epochS
        }

        let jerkScale: Double
        if allJerks.isEmpty {
            jerkScale = 1e-6
        } else {
            let median = Stats.median(allJerks)
            jerkScale = median > 0 ? median : 1e-6
        }
        let moveThreshold = jerkScale * jerkFloorMoveMult

        return raws.map { raw in
            let moves = raw.jerks.filter { $0 > moveThreshold }.count
            return Epoch(
                start: raw.start,
                end: raw.end,
                hr: raw.hr,
                hrVar: raw.hrVar,
                hrFlat11: raw.hrFlat11,
                moveFrac: observedMotionFraction(moving: moves, observed: raw.gravityPairCount,
                                                  expected: raw.end - raw.start - 1),
                jerkMax: raw.jerkMax,
                respReg: raw.respReg,
                clock: raw.clock,
                jerkScale: jerkScale,
                dynamicMotionFraction: raw.dynamicMotionFraction,
                minutes: raw.minutes
            )
        }
    }

    /// Peakedness of RSA power in 0.15-0.40 Hz over a 4 Hz resampled tachogram.
    static func respRegularity(_ beats: [(t: Double, rr: Double)]) -> Double? {
        // The packet's second is known even when within-second beat timing is
        // approximate. Empty RR packets or missing seconds are not measured RSA:
        // do not interpolate a tachogram across them, including long dropouts.
        var runs: [[(t: Double, rr: Double)]] = []
        for beat in beats {
            guard beat.t.isFinite, beat.rr.isFinite else { continue }
            if let previous = runs.last?.last,
               beat.t > previous.t, floor(beat.t) - floor(previous.t) <= 1 {
                runs[runs.count - 1].append(beat)
            } else {
                runs.append([beat])
            }
        }
        // A long flat or insufficient fragment must not hide a shorter usable
        // measured run. Equal-length ties retain chronological acquisition order.
        let ordered = runs.enumerated().sorted {
            $0.element.count == $1.element.count ? $0.offset < $1.offset
                : $0.element.count > $1.element.count
        }
        for run in ordered {
            if let value = contiguousRespRegularity(run.element) { return value }
        }
        return nil
    }

    private static func contiguousRespRegularity(_ beats: [(t: Double, rr: Double)], hann: Bool = false) -> Double? {
        guard beats.count >= minBeatsPerEpoch else { return nil }
        // The caller supplies chronological seconds and original within-packet order.
        guard let first = beats.first, let last = beats.last else { return nil }
        let t0 = first.t
        let t1 = last.t
        guard t1 > t0 else { return nil }

        let step = 1.0 / respResampleHz
        let count = Int(ceil((t1 - t0) / step - 1e-9))
        guard count >= 16 else { return nil }

        var grid = [Double](repeating: 0, count: count)
        var segment = 0
        for index in 0..<count {
            let time = t0 + step * Double(index)
            while segment < beats.count - 2 && beats[segment + 1].t < time {
                segment += 1
            }
            let a = beats[segment]
            let b = beats[segment + 1]
            if b.t <= a.t {
                grid[index] = a.rr
            } else {
                let fraction = min(max((time - a.t) / (b.t - a.t), 0), 1)
                grid[index] = a.rr + fraction * (b.rr - a.rr)
            }
        }

        let mean = Stats.mean(grid)
        for index in 0..<count {
            grid[index] -= mean
            if hann { grid[index] *= 0.5 * (1 - cos(2 * Double.pi * Double(index) / Double(count - 1))) }
        }

        let kLo = Int(ceil((hann ? 0.10 : respBandHz.lo) * step * Double(count)))
        let kHi = Int(floor(respBandHz.hi * step * Double(count)))
        guard kHi >= kLo, kLo >= 0 else { return nil }

        var maxPower = 0.0
        var sumPower = 0.0
        for k in kLo...kHi {
            let power = spectralPower(grid, bin: k)
            sumPower += power
            if power > maxPower { maxPower = power }
        }
        guard sumPower > 0 else { return nil }
        return maxPower / sumPower
    }

    /// Separate, opt-in V16 hypothesis. Split at every rejected beat and
    /// packet gap before resampling. Never reconstruct missing intervals.
    /// Hann changes the peakedness scale: compare as a new candidate only.
    static func shadowRespRegularity(_ beats: [(t: Double, rr: Double)]) -> Double? {
        guard beats.count >= minBeatsPerEpoch, beats.count <= 2048 else { return nil }
        var runs: [[(t: Double, rr: Double)]] = []
        var run: [(t: Double, rr: Double)] = []
        func flush() { if !run.isEmpty { runs.append(run); run.removeAll(keepingCapacity: true) } }
        for beat in beats {
            guard beat.t.isFinite, beat.rr.isFinite, (rrMinMS...rrMaxMS).contains(beat.rr) else {
                flush(); continue
            }
            if let previous = run.last,
               beat.t <= previous.t || floor(beat.t) - floor(previous.t) > 1 {
                flush()
            }
            run.append(beat)
        }
        flush()
        var eligible: [[(t: Double, rr: Double)]] = []
        for measured in runs {
            var clean: [(t: Double, rr: Double)] = []
            for i in measured.indices {
                let neighbors = measured[max(0, i - 2)...min(measured.count - 1, i + 2)].map(\.rr)
                let median = Stats.median(neighbors)
                if abs(measured[i].rr - median) <= 0.20 * median {
                    clean.append(measured[i])
                } else {
                    if !clean.isEmpty { eligible.append(clean); clean.removeAll(keepingCapacity: true) }
                }
            }
            if !clean.isEmpty { eligible.append(clean) }
        }
        for candidate in eligible.enumerated().sorted(by: {
            $0.element.count == $1.element.count ? $0.offset < $1.offset : $0.element.count > $1.element.count
        }) {
            guard let first = candidate.element.first, let last = candidate.element.last,
                  last.t - first.t >= 60, last.t - first.t <= 210 else { continue }
            if let value = contiguousRespRegularity(candidate.element, hann: true), value.isFinite {
                return value
            }
        }
        return nil
    }

    static func shadowQuietWake(zVar: Double, localHRZ: Double) -> Double {
        let raw = 0.8 * zVar + 0.4 * localHRZ
        return localHRZ > 1.5 && zVar > 1 ? 0.5 * raw : min(0, raw)
    }

    /// Goertzel evaluates the same DFT bin with one cosine per frequency,
    /// rather than two transcendental calls per sample. This preserves the RSA
    /// feature while reducing the repeated work across thousands of epochs.
    static func spectralPower(_ values: [Double], bin: Int) -> Double {
        guard !values.isEmpty else { return 0 }
        let coefficient = 2 * cos(2 * Double.pi * Double(bin) / Double(values.count))
        var previous = 0.0
        var beforePrevious = 0.0
        for value in values {
            let next = value + coefficient * previous - beforePrevious
            beforePrevious = previous
            previous = next
        }
        return max(0, previous * previous + beforePrevious * beforePrevious
                   - coefficient * previous * beforePrevious)
    }

    // MARK: - Staging

    private static func zScorer(_ values: [Double?]) -> (Double?) -> Double {
        let present = values.compactMap { $0 }
        guard !present.isEmpty else { return { _ in 0 } }
        let mean = Stats.mean(present)
        let variance = present.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(present.count)
        let sd = variance > 0 ? sqrt(variance) : 1
        return { value in
            guard let value else { return 0 }
            return (value - mean) / sd
        }
    }

    private static func percentileRank(_ sorted: [Double], _ value: Double?) -> Double {
        guard let value, !sorted.isEmpty else { return 0.5 }
        var low = 0
        var high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] <= value { low = mid + 1 } else { high = mid }
        }
        return Double(low) / Double(sorted.count)
    }

    /// Missing motion is unknown, not measured stillness. Partial edge epochs
    /// must meet the same proportional coverage gate as full epochs.
    static func observedMotionFraction(moving: Int, observed: Int, expected: Int) -> Double? {
        guard expected > 0, observed > 0, observed <= expected,
              moving >= 0, moving <= observed,
              Double(observed) / Double(expected) >= 0.8 else { return nil }
        return Double(moving) / Double(observed)
    }

    /// A measured active channel must not be overridden by another quiet or
    /// absent channel. The cardiac wake term is suppressed only with positive
    /// evidence of quiescence.
    static func motionQuiescent(moveFrac: Double?, jerkMax: Double, jerkScale: Double,
                                dynamicMotionFraction: Double?) -> Bool {
        guard moveFrac != nil || dynamicMotionFraction != nil else { return false }
        if let moveFrac, moveFrac > 0 { return false }
        if let dynamicMotionFraction, dynamicMotionFraction > 0 { return false }
        return jerkMax <= jerkScale * jerkFloorGateMult
    }

    private static func motionQuiescent(_ epoch: Epoch) -> Bool {
        motionQuiescent(moveFrac: epoch.moveFrac, jerkMax: epoch.jerkMax,
                        jerkScale: epoch.jerkScale, dynamicMotionFraction: epoch.dynamicMotionFraction)
    }

    static func remGuard(_ minutesSinceOnset: Double) -> Double {
        remLatencyPenalty * min(1, max(0, 1 - minutesSinceOnset / remLatencyMinutes))
    }

    static func deepGuard(_ minutesSinceOnset: Double) -> Double {
        deepLatencyPenalty * min(1, max(0, 1 - minutesSinceOnset / deepLatencyMinutes))
    }

    private static func cyclePrior(
        clock: Double, minutesSinceOnset: Double
    ) -> [SleepStage: Double] {
        [
            .deep: 1.2 * max(0, 1 - clock / 0.55),
            .rem: 0.60 * clock - remGuard(minutesSinceOnset),
            .light: 0,
            .wake: 0
        ]
    }

    private static func viterbi(_ emissions: [[SleepStage: Double]]) -> [SleepStage] {
        guard !emissions.isEmpty else { return [] }
        var logTransition: [SleepStage: [SleepStage: Double]] = [:]
        for (source, row) in transition {
            var logged: [SleepStage: Double] = [:]
            for (target, value) in row {
                logged[target] = log(max(value, 1e-9))
            }
            logTransition[source] = logged
        }

        var scores = emissions[0]
        var back: [[SleepStage: SleepStage]] = []
        for index in 1..<emissions.count {
            var newScores: [SleepStage: Double] = [:]
            var pointers: [SleepStage: SleepStage] = [:]
            for stage in stageOrder {
                var bestPrevious = stageOrder[0]
                var best = scores[bestPrevious]! + logTransition[bestPrevious]![stage]!
                for previous in stageOrder.dropFirst() {
                    let value = scores[previous]! + logTransition[previous]![stage]!
                    if value > best {
                        best = value
                        bestPrevious = previous
                    }
                }
                newScores[stage] = best + emissions[index][stage]!
                pointers[stage] = bestPrevious
            }
            scores = newScores
            back.append(pointers)
        }

        var last = stageOrder[0]
        var lastScore = scores[last]!
        for stage in stageOrder.dropFirst() where scores[stage]! > lastScore {
            lastScore = scores[stage]!
            last = stage
        }
        var path = [last]
        for pointers in back.reversed() {
            last = pointers[last]!
            path.append(last)
        }
        return Array(path.reversed())
    }

    private static func sustainedSleepOnset(_ labels: [SleepStage]) -> Int? {
        var run = 0
        for (index, label) in labels.enumerated() {
            if label == .wake {
                run = 0
                continue
            }
            run += 1
            if run >= onsetSustainedEpochs {
                return index - onsetSustainedEpochs + 1
            }
        }
        return nil
    }

    /// Resolve one latency origin for a night whose valid epochs were split by
    /// sensor gaps. Only the first valid run can establish the origin. A sustained
    /// non-Wake label at the beginning of a recording is ambiguous (quiet awake in
    /// bed can look like Light), so require an explicit modelled Wake before the
    /// candidate transition. If that evidence is absent,
    /// leave latency unanchored instead of treating the recording boundary as sleep.
    static func sessionSleepOnsetMinutes(
        provisionalRuns: [[SleepStage]], epochMinutes: [[Double]]
    ) -> Double? {
        guard let labels = provisionalRuns.first,
              let minutes = epochMinutes.first,
              labels.count == minutes.count,
              let onset = sustainedSleepOnset(labels),
              onset > 0,
              labels[..<onset].contains(.wake) else {
            return nil
        }
        return minutes[onset]
    }

    private static func labelsForValidRuns(_ epochs: [Epoch],
                                          evidence: inout [Int: StageDecisionEvidence]?, shadowV16: Bool) -> [SleepStage?] {
        let population = epochs.filter { $0.hr != nil }
        var labels = [SleepStage?](repeating: nil, count: epochs.count)
        // HMM state restarts at each unclassified gap. A gapped session shares one
        // latency origin only when the first valid run contains a sustained,
        // modelled Wake-to-sleep transition; later runs never restart that clock.
        var runs: [Range<Int>] = []
        var index = 0
        while index < epochs.count {
            guard epochs[index].hr != nil else {
                index += 1
                continue
            }
            let first = index
            index += 1
            while index < epochs.count, epochs[index].hr != nil,
                  epochs[index - 1].end == epochs[index].start {
                index += 1
            }
            runs.append(first..<index)
        }

        let runEpochs = runs.map { Array(epochs[$0]) }
        let provisionalRuns = runEpochs.map { provisionalStages($0, population: population, shadowV16: shadowV16) }
        let sessionOnset: Double?
        if runs.count == 1 {
            // Preserve the established no-gap behavior. A single contiguous run
            // uses its original provisional onset and recording-start fallback.
            if let onset = sustainedSleepOnset(provisionalRuns[0]) {
                sessionOnset = runEpochs[0][onset].minutes
            } else {
                sessionOnset = runEpochs[0].first?.minutes
            }
        } else {
            sessionOnset = sessionSleepOnsetMinutes(
                provisionalRuns: provisionalRuns,
                epochMinutes: runEpochs.map { $0.map(\.minutes) }
            )
        }
        for (runIndex, range) in runs.enumerated() {
            let runLabels = stageEpochs(runEpochs[runIndex], population: population,
                                        onsetMinutes: sessionOnset, evidence: &evidence, shadowV16: shadowV16)
            for (offset, label) in runLabels.enumerated() { labels[range.lowerBound + offset] = label }
        }
        return labels
    }

    private static func provisionalStages(_ epochs: [Epoch], population: [Epoch], shadowV16: Bool) -> [SleepStage] {
        viterbi(baseEmissions(epochs, population: population, shadowV16: shadowV16))
    }

    private static func stageEpochs(
        _ epochs: [Epoch], population: [Epoch], onsetMinutes: Double?,
        evidence: inout [Int: StageDecisionEvidence]?, shadowV16: Bool
    ) -> [SleepStage] {
        guard !epochs.isEmpty else { return [] }
        var emissions = baseEmissions(epochs, population: population, shadowV16: shadowV16)
        let originalEmissions = evidence == nil ? nil : emissions
        if let onsetMinutes {
            for index in epochs.indices {
                let sinceOnset = epochs[index].minutes - onsetMinutes
                emissions[index][.rem] = (emissions[index][.rem] ?? 0) - remGuard(sinceOnset)
                emissions[index][.deep] = (emissions[index][.deep] ?? 0) - deepGuard(sinceOnset)
            }
        }
        var labels = viterbi(emissions)
        if let originalEmissions {
            func winner(_ scores: [SleepStage: Double]) -> SleepStage {
                stageOrder.max { (scores[$0] ?? -.infinity) < (scores[$1] ?? -.infinity) } ?? .light
            }
            for index in epochs.indices {
                let epoch = epochs[index]
                let sinceOnset = onsetMinutes.map { epoch.minutes - $0 }
                evidence?[epoch.start] = StageDecisionEvidence(
                    startUnix: epoch.start, endUnixExclusive: epoch.end,
                    localWinnerBeforeGuard: winner(originalEmissions[index]),
                    localWinnerAfterGuard: winner(emissions[index]),
                    sequenceWinner: labels[index], finalStage: labels[index],
                    deepEmission: emissions[index][.deep] ?? 0,
                    remEmission: emissions[index][.rem] ?? 0,
                    deepLatencyPenalty: sinceOnset.map { deepGuard($0) } ?? 0,
                    remLatencyPenalty: sinceOnset.map { remGuard($0) } ?? 0,
                    respiratoryFeaturePresent: epoch.respReg != nil)
            }
        }
        if let onsetMinutes, onsetMinutes > epochs[0].minutes {
            for index in epochs.indices where epochs[index].minutes < onsetMinutes {
                labels[index] = .wake
            }
        }
        return labels
    }

    private static func localHRZScores(_ epochs: [Epoch], radiusEpochs: Int = 90) -> [Double] {
        let n = epochs.count
        let radiusSeconds = radiusEpochs * epochS
        var out = [Double](repeating: 0, count: n)
        var lo = 0
        var hi = 0
        for index in 0..<n {
            guard let hr = epochs[index].hr else { continue }
            let tMin = epochs[index].start - radiusSeconds
            let tMax = epochs[index].start + radiusSeconds
            while lo < n && epochs[lo].start < tMin {
                lo += 1
            }
            while hi < n && epochs[hi].start < tMax {
                hi += 1
            }
            let window = epochs[lo..<hi].compactMap(\.hr)
            guard !window.isEmpty else { continue }
            let median = Stats.median(window)
            let variance = window.reduce(0.0) { $0 + ($1 - median) * ($1 - median) } / Double(window.count)
            let sd = max(1.0, sqrt(variance))
            out[index] = (hr - median) / sd
        }
        return out
    }

    private static func baseEmissions(_ epochs: [Epoch], population: [Epoch], shadowV16: Bool) -> [[SleepStage: Double]] {
        guard !epochs.isEmpty else { return [] }
        let localHRZ = localHRZScores(epochs)
        let zVar = zScorer(population.map { $0.hrVar })
        let zMove = zScorer(population.map(\.moveFrac))
        let zResp = zScorer(population.map { $0.respReg })
        let flatSorted = population.compactMap { $0.hrFlat11 }.sorted()

        var emissions: [[SleepStage: Double]] = []
        for (index, epoch) in epochs.enumerated() {
            let lhr = localHRZ[index]
            let gate = deepGateSlope
                * max(0, percentileRank(flatSorted, epoch.hrFlat11) - deepGateThreshold)
            var awakeCardiac = 0.8 * zVar(epoch.hrVar) + 0.4 * lhr
            if motionQuiescent(epoch) {
                awakeCardiac = shadowV16 ? shadowQuietWake(zVar: zVar(epoch.hrVar), localHRZ: lhr) : min(0, awakeCardiac)
            }
            var emission: [SleepStage: Double] = [
                .deep: -1.1 * zVar(epoch.hrVar) - 0.5 * zMove(epoch.moveFrac)
                    - gate + baseLogPrior[.deep]!,
                .rem: 0.6 * zVar(epoch.hrVar) - 0.6 * zMove(epoch.moveFrac)
                    + 0.4 * lhr + baseLogPrior[.rem]!,
                .light: baseLogPrior[.light]!,
                .wake: zMove(epoch.moveFrac) + awakeCardiac + baseLogPrior[.wake]!
            ]
            // Pass 1 keeps the latency guards disabled; pass 2 re-adds them
            // from the onset that first pass finds.
            let prior = cyclePrior(clock: epoch.clock, minutesSinceOnset: .infinity)
            for stage in stageOrder {
                emission[stage]! += prior[stage]!
            }
            if epoch.jerkMax > epoch.jerkScale * jerkFloorGateMult {
                emission[.wake]! += motionGateBoost
            }
            // Only substantial, sustained measured acceleration adds wake
            // evidence; ordinary wrist micro-motion must not erase REM/Deep.
            if (epoch.dynamicMotionFraction ?? 0) >= 0.25 {
                emission[.wake]! += motionGateBoost * 3
            }
            if let resp = epoch.respReg {
                let value = zResp(resp)
                emission[.deep]! += respWeight * value
                emission[.rem]! -= respWeight * value
            }
            emissions.append(emission)
        }

        return emissions
    }

    // MARK: - Carbon Shadow Multimodal Feature Handoff

    /// Production-ready per-epoch feature bundle aligned to exact 30s boundaries
    /// for Carbon's sleep-classification work. Shadow-only until native replay
    /// promotes specific stage weights; existing `SleepStager.stage` stays intact.
    struct MultimodalEpochInput: Equatable, Codable {
        let epochIndex: Int
        let startUnix: Int
        let endUnixExclusive: Int
        let meanHRBPM: Double?
        let rrIntervalCount: Int
        let wearConfirmedFraction: Double?
        let v21MovementIntensityG: Double?
        let v21AngularVelocityDPS: Double?
        let v22MovementG: Double?
        let v21PostureTiltDeltaG: Double?
        let opticalSignalQuality: Double?
        let opticalRespiratoryRPM: Double?
        let isMotionQuiescent: Bool
        let hasMotionArtifact: Bool
        let quietWakeScore: Double?
        let remSupportScore: Double?
        let nremSupportScore: Double?
    }

    struct MultimodalFeatureReport: Equatable, Codable {
        let isShadowOnly: Bool
        let deviceID: String
        let archiveRevision: Int
        let sleepSessionID: String
        let startUnix: Int
        let endUnixExclusive: Int
        let totalEpochs: Int
        let epochsWithV21IMU: Int
        let epochsWithV22Motion: Int
        let epochsWithOpticalQuality: Int
        let epochsWithOpticalRespiration: Int
        let distinctOpticalRespiratoryBursts: Int
        let quiescentEpochCount: Int
        let quietWakeCandidateCount: Int
        let epochs: [MultimodalEpochInput]
    }

    static func evaluateMultimodalShadow(
        provider: PhysiologicalFeatureProvider.Snapshot,
        deviceID: String,
        session: SleepSession,
        minArchiveRevision: Int = 0
    ) -> MultimodalFeatureReport? {
        guard provider.isAuthorized(expectedDeviceID: deviceID, minArchiveRevision: minArchiveRevision),
              provider.clockReliable,
              session.endUnix > session.startUnix else {
            return nil
        }
        var queried: [PhysiologicalFeatureProvider.SleepEpochFeatureQuery] = []
        var cursor = session.startUnix
        var epochIdx = 0
        while cursor < session.endUnix {
            let next = min(session.endUnix, cursor + epochS)
            let q = provider.querySleepEpoch(
                expectedDeviceID: deviceID,
                sleepSessionID: session.lifecycleID,
                epochStartUnix: cursor,
                epochEndUnixExclusive: next,
                minArchiveRevision: minArchiveRevision
            )
            if q.staleOrMismatched { return nil }
            queried.append(q)
            cursor = next
            epochIdx += 1
        }
        guard !queried.isEmpty else { return nil }
        let hrPopulation = queried.compactMap { $0.hrBPM.value }
        let sessionMedianHR = hrPopulation.isEmpty ? nil : Stats.median(hrPopulation)

        var previousGravityZ: Double?
        var epochs: [MultimodalEpochInput] = []
        epochs.reserveCapacity(queried.count)
        var imuCount = 0
        var v22Count = 0
        var optQualCount = 0
        var optRespCount = 0
        var seenBurstIDs = Set<String>()
        var quiescentCount = 0
        var quietWakeCount = 0

        for (index, q) in queried.enumerated() {
            let imuMeanG = q.imuMovementIntensityG.value
            let imuGyro = q.imuAngularVelocityDPS.value
            let v22G = q.v22MovementG.value
            if imuMeanG != nil { imuCount += 1 }
            if v22G != nil { v22Count += 1 }
            if q.opticalSignalQuality.value != nil { optQualCount += 1 }
            if q.opticalRespiratoryRPM.value != nil { optRespCount += 1 }
            for u in q.overlappingV20BurstEndUnix { seenBurstIDs.insert("v20:\(u)") }
            for u in q.overlappingV26BurstEndUnix { seenBurstIDs.insert("v26:\(u)") }

            // Compute posture/orientation delta from epoch median V21 gravity-Z if present.
            let midUnix = q.startUnix..<q.endUnixExclusive
            let zValues = midUnix.compactMap { provider.imuByUnix[$0]?.meanGravityZG }
            let meanZ = zValues.isEmpty ? nil : Stats.mean(zValues)
            let tiltDelta: Double? = {
                guard let meanZ else { return nil }
                defer { previousGravityZ = meanZ }
                guard let prev = previousGravityZ else { return nil }
                return abs(meanZ - prev)
            }()

            let motionMeasured = (imuMeanG != nil || v22G != nil)
            let hasArtifact = (imuMeanG ?? 0) > 0.08 || (v22G ?? 0) > 0.08
            let isQuiescent = motionMeasured
                && !hasArtifact
                && (imuMeanG ?? 0) <= 0.025
                && (v22G ?? 0) <= 0.025
                && (imuGyro ?? 0) <= 12.0
            if isQuiescent { quiescentCount += 1 }

            let wearOk = (q.wearConfirmedFraction.value ?? 0) >= 0.8
            let hrElevation = (q.hrBPM.value != nil && sessionMedianHR != nil)
                ? (q.hrBPM.value! - sessionMedianHR!) : nil

            // Shadow quiet-awake discrimination: positive only with measured wear + quiescence + sustained cardiac elevation.
            let quietWakeScore: Double? = {
                guard wearOk, isQuiescent, let hrElevation else { return nil }
                let score = max(0, (hrElevation - 6.0) / 10.0)
                if score >= 0.5 { quietWakeCount += 1 }
                return score
            }()

            let remSupport: Double? = {
                guard wearOk, !hasArtifact, let hrElevation else { return nil }
                let respBoost = q.opticalRespiratoryRPM.value != nil ? 0.25 : 0.0
                return isQuiescent ? (0.4 * max(0, hrElevation / 8.0) + respBoost) : nil
            }()

            let nremSupport: Double? = {
                guard wearOk, isQuiescent, let hrElevation else { return nil }
                let optQualityBoost = (q.opticalSignalQuality.value ?? 0) >= 0.8 ? 0.2 : 0.0
                return (hrElevation <= 1.0 ? 0.6 : 0.1) + optQualityBoost
            }()

            epochs.append(MultimodalEpochInput(
                epochIndex: index,
                startUnix: q.startUnix,
                endUnixExclusive: q.endUnixExclusive,
                meanHRBPM: q.hrBPM.value,
                rrIntervalCount: q.rrMS.value?.count ?? 0,
                wearConfirmedFraction: q.wearConfirmedFraction.value,
                v21MovementIntensityG: imuMeanG,
                v21AngularVelocityDPS: imuGyro,
                v22MovementG: v22G,
                v21PostureTiltDeltaG: tiltDelta,
                opticalSignalQuality: q.opticalSignalQuality.value,
                opticalRespiratoryRPM: q.opticalRespiratoryRPM.value,
                isMotionQuiescent: isQuiescent,
                hasMotionArtifact: hasArtifact,
                quietWakeScore: quietWakeScore,
                remSupportScore: remSupport,
                nremSupportScore: nremSupport
            ))
        }

        return MultimodalFeatureReport(
            isShadowOnly: true,
            deviceID: deviceID,
            archiveRevision: provider.archiveRevision,
            sleepSessionID: session.lifecycleID,
            startUnix: session.startUnix,
            endUnixExclusive: session.endUnix,
            totalEpochs: epochs.count,
            epochsWithV21IMU: imuCount,
            epochsWithV22Motion: v22Count,
            epochsWithOpticalQuality: optQualCount,
            epochsWithOpticalRespiration: optRespCount,
            distinctOpticalRespiratoryBursts: seenBurstIDs.count,
            quiescentEpochCount: quiescentCount,
            quietWakeCandidateCount: quietWakeCount,
            epochs: epochs
        )
    }
}

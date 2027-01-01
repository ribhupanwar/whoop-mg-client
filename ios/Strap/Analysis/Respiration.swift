import Foundation

/// Respiratory-rate estimate from R-R via respiratory sinus arrhythmia, ported
/// from `whoop/health.py`. The gen5 v18 wire carries no respiration ADC: the
/// only signal is how beat-to-beat timing modulates with breathing. This is an
/// on-device estimate, not a chest-band measurement.
enum Respiration {
    static let resampleHz = 4.0
    static let detrendWindowS = 8.0
    static let minPeakDistanceS = 2.5
    static let windowS = 300.0
    static let wallClockWindowS = 120
    static let wallClockQuantile = 0.30
    static let wallClockMinHRBPM = 35
    static let wallClockMaxHRBPM = 120
    static let wallClockMaxQuietMotionG = 0.06
    static let wallClockMaxEmptySecondsHighHR = 10
    static let wallClockHighHRThreshold = 65
    static let wallClockMinBeats = 72
    static let wallClockMaxOutlierFraction = 0.05
    static let gapToleranceS = 3.0
    static let minBreathIntervalS = 2.5   // 24 breaths/min
    static let maxBreathIntervalS = 10.0  // 6 breaths/min
    static let intervalBand = 0.4
    static let plausibleMinBPM = 8.0
    static let plausibleMaxBPM = 25.0
    static let minBeats = 30
    static let minimumBeatCoverage = 0.80
    static let rateAgreementRPM = 2.0
    static let lowHREmptyBridgeMaxBPM = 60

    static func estimate(_ samples: [V18Sample]) -> RespRate {
        let ordered = orderedRRQualitySamples(samples)
        let segments = beatSegments(ordered: ordered)
        let totalBeats = segments.reduce(0) { $0 + $1.count }
        guard totalBeats >= minBeats else {
            return RespRate(
                breathsPerMinute: nil,
                reason: "needs at least \(minBeats) R-R beats from a still or sleep window",
                beats: totalBeats,
                windows: 0
            )
        }


        // Group strictly consecutive wearing, quiet, HR-valid seconds into unbroken stretches,
        // then evaluate non-overlapping 120-second wall-clock windows inside each stretch.
        // Preserving wall-clock timing eliminates the ~1.0 rpm positive time-compression bias
        // caused by cumulative-RR axes over intermittent empty seconds.
        // The ordered rows are immutable. Retain slice bounds rather than
        // copying every V18Sample into separate continuous-stretch arrays.
        var stretches: [ArraySlice<V18Sample>] = []
        var stretchStart: Int?
        for index in ordered.indices {
            let sample = ordered[index]
            let validRR = sample.rrIntervalsMS.allSatisfy { $0 >= 320 && $0 <= 1800 }
                && sample.rrIntervalsMS.count <= 4
            let quietMotion = sample.dynamicAccelG.map { $0.isFinite && (0...wallClockMaxQuietMotionG).contains($0) } ?? false
            let validHR = (wallClockMinHRBPM...wallClockMaxHRBPM).contains(sample.heartRate)
            if sample.wearing && quietMotion && validHR && validRR {
                if let start = stretchStart {
                    if sample.unix != ordered[index - 1].unix + 1 {
                        stretches.append(ordered[start..<index])
                        stretchStart = index
                    }
                } else {
                    stretchStart = index
                }
            } else if let start = stretchStart {
                stretches.append(ordered[start..<index])
                stretchStart = nil
            }
        }
        if let start = stretchStart { stretches.append(ordered[start...]) }

        var spectralRates: [Double] = []
        var timeDomainCorroborationRates: [Double] = []
        var attemptedWindows = 0
        var overcountedWindows = 0
        var undercoveredWindows = 0

        // A short analysis window must never bridge a sustained loss of R-R
        // observations. Retain naturally empty seconds, but split at runs
        // longer than the established local gap tolerance.
        var beatContinuousStretches: [ArraySlice<V18Sample>] = []
        for stretch in stretches {
            var start = stretch.startIndex
            var i = start
            while i < stretch.endIndex {
                guard stretch[i].rrIntervalsMS.isEmpty else { i += 1; continue }
                let gapStart = i
                while i < stretch.endIndex && stretch[i].rrIntervalsMS.isEmpty { i += 1 }
                if Double(i - gapStart) > gapToleranceS {
                    if gapStart > start { beatContinuousStretches.append(stretch[start..<gapStart]) }
                    start = i
                }
            }
            if start < stretch.endIndex { beatContinuousStretches.append(stretch[start...]) }
        }

        for stretch in beatContinuousStretches {
            // Preserve the legacy minimum continuous evidence requirement even
            // though spectral windows now use a shorter wall-clock grid.
            let minimumEvidenceS = windowS / 2.0
            let beatDurationS = stretch.reduce(0.0) { sum, row in
                sum + Double(row.rrIntervalsMS.reduce(0, +)) / 1000.0
            }
            guard Double(stretch.count) >= minimumEvidenceS,
                  beatDurationS + 1e-9 >= minimumEvidenceS else { continue }
            var offset = stretch.startIndex
            while offset + wallClockWindowS <= stretch.endIndex {
                let winSlice = stretch[offset..<(offset + wallClockWindowS)]
                offset += wallClockWindowS
                let startUnix = winSlice.first!.unix

                var times: [Double] = []
                var rrs: [Double] = []
                var hrs: [Int] = []
                var emptySeconds = 0
                for row in winSlice {
                    hrs.append(row.heartRate)
                    let vals = row.rrIntervalsMS
                    if vals.isEmpty {
                        emptySeconds += 1
                    } else {
                        for (idx, val) in vals.enumerated() {
                            times.append(Double(row.unix - startUnix) + (Double(idx) + 0.5) / Double(vals.count))
                            rrs.append(Double(val))
                        }
                    }
                }
                guard rrs.count >= wallClockMinBeats else { continue }
                let beatTime = rrs.reduce(0.0, +) / 1000.0
                if beatTime > Double(wallClockWindowS) * 1.05 {
                    overcountedWindows += 1
                    continue
                }
                if beatTime < Double(wallClockWindowS) * minimumBeatCoverage {
                    undercoveredWindows += 1
                    continue
                }
                let medianWindowHR = Stats.median(hrs.map(Double.init))
                if emptySeconds > wallClockMaxEmptySecondsHighHR && medianWindowHR > Double(wallClockHighHRThreshold) {
                    continue
                }
                var outliers = 0
                for i in rrs.indices {
                    let local = Array(rrs[max(0, i - 5)..<min(rrs.count, i + 6)])
                    let med = Stats.median(local)
                    if abs(rrs[i] - med) > 0.22 * med { outliers += 1 }
                }
                guard Double(outliers) / Double(rrs.count) <= wallClockMaxOutlierFraction else { continue }

                attemptedWindows += 1

                guard let firstT = times.first, let lastT = times.last, lastT > firstT else { continue }
                let dt = 1.0 / resampleHz
                var grid: [Double] = []
                var segIdx = 0
                var t = firstT
                while t <= lastT + 1e-9 {
                    while segIdx + 1 < times.count - 1 && times[segIdx + 1] < t { segIdx += 1 }
                    let denomT = times[segIdx + 1] - times[segIdx]
                    let frac = denomT > 0 ? min(1.0, max(0.0, (t - times[segIdx]) / denomT)) : 0.0
                    grid.append(rrs[segIdx] + frac * (rrs[segIdx + 1] - rrs[segIdx]))
                    t += dt
                }
                let n = grid.count
                guard n >= 384, Stats.populationStdev(grid) >= 1.0 else { continue }

                // Linear detrend avoids high-pass positive frequency skew from short 8s moving averages.
                let meanGrid = Stats.mean(grid)
                let mid = Double(n - 1) / 2.0
                var sumXX = 0.0
                var sumXY = 0.0
                for i in 0..<n {
                    let dx = Double(i) - mid
                    sumXY += dx * (grid[i] - meanGrid)
                    sumXX += dx * dx
                }
                let slope = sumXX > 0 ? sumXY / sumXX : 0.0
                var linearDetrended = [Double](repeating: 0, count: n)
                var tapered = [Double](repeating: 0, count: n)
                let hannDenom = Double(max(1, n - 1))
                for i in 0..<n {
                    let val = grid[i] - (meanGrid + slope * (Double(i) - mid))
                    linearDetrended[i] = val
                    tapered[i] = val * (0.5 - 0.5 * cos(2.0 * .pi * Double(i) / hannDenom))
                }

                let medianRRMS = Stats.median(rrs)
                let upperHz = min(0.44, 450.0 / medianRRMS)
                var powers: [(hz: Double, power: Double)] = []
                var freq = 0.165
                while freq <= upperHz + 1e-9 {
                    let omega = 2.0 * .pi * freq / resampleHz
                    let cosW = cos(omega)
                    let sinW = sin(omega)
                    let coeff = 2.0 * cosW
                    var s1 = 0.0
                    var s2 = 0.0
                    for v in tapered {
                        let s0 = v + coeff * s1 - s2
                        s2 = s1
                        s1 = s0
                    }
                    let re = s1 - s2 * cosW
                    let im = s2 * sinW
                    powers.append((freq, re * re + im * im))
                    freq += 0.005
                }
                guard powers.count >= 10, let peak = powers.max(by: { $0.power < $1.power }) else { continue }
                let totalPower = powers.reduce(0.0) { $0 + $1.power }
                let noiseFloor = Stats.median(powers.map(\.power))
                guard totalPower.isFinite, totalPower > 0, peak.power >= 3.0 * max(noiseFloor, 1e-12) else { continue }
                var maxOutOfBandPower = 0.0
                var oobFreq = 0.05
                while oobFreq <= 0.160 + 1e-9 {
                    let omega = 2.0 * .pi * oobFreq / resampleHz
                    let cosW = cos(omega)
                    let sinW = sin(omega)
                    let coeff = 2.0 * cosW
                    var s1 = 0.0
                    var s2 = 0.0
                    for v in tapered {
                        let s0 = v + coeff * s1 - s2
                        s2 = s1
                        s1 = s0
                    }
                    let re = s1 - s2 * cosW
                    let im = s2 * sinW
                    let p = re * re + im * im
                    if p > maxOutOfBandPower { maxOutOfBandPower = p }
                    oobFreq += 0.005
                }
                guard maxOutOfBandPower <= 100.0 * peak.power else { continue }

                var selected = peak
                if peak.hz > 0.32,
                   let fundamental = powers.filter({ abs($0.hz - peak.hz / 2.0) <= 0.02 }).max(by: { $0.power < $1.power }),
                   fundamental.power >= 0.70 * peak.power {
                    selected = fundamental
                }
                let concentration = powers.filter { abs($0.hz - selected.hz) <= 0.022 }.reduce(0.0) { $0 + $1.power } / totalPower
                let rpm = selected.hz * 60.0
                if concentration >= 0.25, (plausibleMinBPM...plausibleMaxBPM).contains(rpm) {
                    spectralRates.append(rpm)
                    timeDomainCorroborationRates.append(contentsOf: timeDomainRatesForLinearSignal(linearDetrended))
                }
            }
        }

        if !spectralRates.isEmpty {
            let sorted = spectralRates.sorted()
            let center = Stats.median(sorted)
            let agreeing = sorted.filter { abs($0 - center) <= rateAgreementRPM }.count
            let corroborated = !timeDomainCorroborationRates.isEmpty
                && abs(Stats.median(timeDomainCorroborationRates) - center) <= rateAgreementRPM
            let majorityConsensus = agreeing * 2 >= attemptedWindows
                && (sorted.count >= 3 || corroborated)
            let corroboratedMultiWindow = agreeing >= 36
                && agreeing * 5 >= attemptedWindows * 2
                && agreeing * 2 >= sorted.count
            guard majorityConsensus || corroboratedMultiWindow else {
                return RespRate(
                    breathsPerMinute: nil,
                    reason: "Insufficient RSA consensus: \(agreeing)/\(attemptedWindows) eligible windows agree; or thin evidence lacks peak-train corroboration",
                    beats: totalBeats,
                    windows: sorted.count
                )
            }
            // Use the 0.30 steady-NREM quantile (eliminates REM/arousal upward breathing skew).
            let qIndex = min(sorted.count - 1, max(0, Int(floor(wallClockQuantile * Double(sorted.count - 1)))))
            let candidate = sorted[qIndex]
            guard candidate >= plausibleMinBPM && candidate <= plausibleMaxBPM else {
                return RespRate(
                    breathsPerMinute: nil,
                    reason: String(
                        format: "RSA estimate %.1f/min fell outside the plausible %.0f-%.0f band",
                        candidate, plausibleMinBPM, plausibleMaxBPM
                    ),
                    beats: totalBeats,
                    windows: sorted.count
                )
            }
            return RespRate(
                breathsPerMinute: Stats.rounded(candidate, 1),
                reason: nil,
                beats: totalBeats,
                windows: sorted.count
            )
        }

        var legacyOvercounted = overcountedWindows
        var legacyUndercovered = undercoveredWindows
        var longestUnbrokenS = 0
        for segment in segments {
            guard let f = segment.first, let l = segment.last else { continue }
            let span = l.unix - f.unix + 1
            if span > longestUnbrokenS { longestUnbrokenS = span }
            let beatSeconds = segment.reduce(0.0) { $0 + Double($1.rr) } / 1000.0
            if beatSeconds > Double(span) * 1.05 { legacyOvercounted += 1 }
            else if beatSeconds < Double(span) * minimumBeatCoverage { legacyUndercovered += 1 }
        }
        let minRequiredS = Int(windowS / 2.0)
        return RespRate(
            breathsPerMinute: nil,
            reason: legacyOvercounted > 0
                ? "no usable RSA peak train — RR beat duration exceeded elapsed recording time"
                : (legacyUndercovered > 0
                    ? "no usable RSA peak train — insufficient RR beat-time coverage"
                    : (attemptedWindows > 0
                        ? "no usable RSA peak train — no qualifying respiratory modulation in the eligible R-R windows"
                        : (longestUnbrokenS < minRequiredS
                            ? "no usable RSA peak train — longest unbroken stretch \(longestUnbrokenS) s, short of \(minRequiredS) s (needs a continuous still or sleep R-R window)"
                            : "no usable RSA peak train — no continuous R-R segment met the \(minRequiredS) s analysis window requirements"))),
            beats: totalBeats,
            windows: 0
        )
    }

    private static func timeDomainRatesForLinearSignal(_ signal: [Double]) -> [Double] {
        let minDistance = max(2, Int((minPeakDistanceS * resampleHz).rounded()))
        let dt = 1.0 / resampleHz
        let peaks = findPeaks(signal, minDistance: minDistance)
        guard peaks.count >= 3 else { return [] }
        let intervals = (1..<peaks.count).map { Double(peaks[$0] - peaks[$0 - 1]) * dt }
            .filter { $0 >= minBreathIntervalS && $0 <= maxBreathIntervalS }
        guard intervals.count >= 2 else { return [] }
        let median = Stats.median(intervals)
        guard median > 0 else { return [] }
        let anchored = intervals.filter { abs($0 - median) <= intervalBand * median }
        let meanInterval = anchored.isEmpty ? median : Stats.mean(anchored)
        return meanInterval > 0 ? [60.0 / meanInterval] : []
    }

    // MARK: - Experimental 60-second spectral respiration (research only)
    /// Independent candidate from public 60-second f²-weighted RSA research.
    /// Never feeds the production RespRate; a candidate is not a calibrated measurement.
    /// Uses the same quiet/worn, gap, replay and beat-coverage gates as estimate(_:).
    static func shadowSixtySecondRates(_ samples: [V18Sample]) -> [Double] {
        var output: [Double] = []
        for segment in beatSegments(samples) {
            guard segment.count >= minBeats,
                  let first = segment.first, let last = segment.last else { continue }
            let span = Double(last.unix - first.unix + 1)
            let duration = segment.reduce(0.0) { $0 + Double($1.rr) / 1000.0 }
            guard duration <= span * 1.05, duration >= span * minimumBeatCoverage else { continue }
            var elapsed = 0.0
            let times = segment.map { beat -> Double in
                elapsed += Double(beat.rr) / 1000.0
                return elapsed
            }
            guard elapsed >= 60.0, times.count >= 2 else { continue }
            let grid = detrend(resampleBeatTimes(times, values: segment.map { $0.rr }))
            let medianRR = Stats.median(segment.map { Double($0.rr) / 1000.0 })
            output += shadowSixtySecondSpectralRates(grid, medianRRSeconds: medianRR)
        }
        return output
    }

    /// Hann-windowed Goertzel DFT; score each 0.1–0.5 Hz bin by f²·power.
    /// Explicit beat-Nyquist limit, spectral prominence and physiological gates.
    /// No overlapping partial windows: short fragments cannot create false evidence.
    static func shadowSixtySecondSpectralRates(
        _ detrended: [Double], medianRRSeconds: Double
    ) -> [Double] {
        let length = Int(60 * resampleHz)
        guard length > 0, medianRRSeconds.isFinite, medianRRSeconds > 0 else { return [] }
        let ceiling = min(0.50, 0.5 / medianRRSeconds)
        guard ceiling >= plausibleMinBPM / 60.0 else { return [] }
        var results: [Double] = []
        for start in stride(from: 0, through: max(0, detrended.count - length), by: length) {
            guard start + length <= detrended.count else { break }
            let n = length
            let mean = Stats.mean(Array(detrended[start..<(start + n)]))
            let window = (0..<n).map { i -> Double in
                let hann = 0.5 * (1 - cos(2 * Double.pi * Double(i) / Double(n - 1)))
                return (detrended[start + i] - mean) * hann
            }
            var powers: [(frequency: Double, power: Double)] = []
            for bin in 10...50 {
                let frequency = Double(bin) / 100.0
                // Inspect the entire search band before applying the beat-rate ceiling.
                // Truncating here can promote leakage from an unsupported dominant peak.
                let omega = 2 * Double.pi * frequency / resampleHz
                let coefficient = 2 * cos(omega)
                var s1 = 0.0
                var s2 = 0.0
                for sample in window {
                    let s0 = sample + coefficient * s1 - s2
                    s2 = s1
                    s1 = s0
                }
                let re = s1 - s2 * cos(omega)
                let im = s2 * sin(omega)
                let weightedPower = frequency * frequency * (re * re + im * im)
                powers.append((frequency, weightedPower))
            }
            guard let best = powers.max(by: { $0.power < $1.power }),
                  best.frequency <= ceiling else { continue }
            let average = powers.reduce(0.0) { $0 + $1.power } / Double(powers.count)
            let rpm = best.frequency * 60
            guard average.isFinite, average > 0, best.power / average >= 2,
                  (plausibleMinBPM...plausibleMaxBPM).contains(rpm) else { continue }
            results.append(Stats.rounded(rpm, 1))
        }
        return results
    }

    // MARK: - Beat train

    /// Split the beat stream wherever R-R is missing or the record clock jumps.
    /// Stitching across a dropout puts a step into the tachogram that the peak
    /// picker would read as a breath, so only short gaps are tolerated.
    static func beatSegments(_ samples: [V18Sample]) -> [[(unix: Int, rr: Int)]] {
        // Keep every record in clock order. Filtering to only still records
        // before segmentation hides motion/missing-RR gaps and can stitch
        // unrelated beats into a false respiration peak train.
        // Offload/reconnect may replay a timestamp. Keep the most complete
        // second rather than letting duplicates break an otherwise valid
        // continuous breathing window or double-count R-R beats.
        return beatSegments(ordered: orderedRRQualitySamples(samples))
    }

    /// Canonical archive rows are commonly strictly ordered and unique.
    /// Verify that rather than copying them. All other callers retain the
    /// exact RR-quality winner and clock-order fallback used previously.
    private static func orderedRRQualitySamples(_ samples: [V18Sample]) -> [V18Sample] {
        if zip(samples, samples.dropFirst()).allSatisfy({ $0.0.unix < $0.1.unix }) {
            return samples
        }
        var uniqueBySecond: [Int: V18Sample] = [:]
        for sample in samples {
            if let previous = uniqueBySecond[sample.unix],
               !Hrv.preferRetransmittedRR(sample.rrIntervalsMS, over: previous.rrIntervalsMS) {
                continue
            }
            uniqueBySecond[sample.unix] = sample
        }
        return uniqueBySecond.values.sorted { $0.unix < $1.unix }
    }

    private static func beatSegments(ordered: [V18Sample]) -> [[(unix: Int, rr: Int)]] {
        var segments: [[(unix: Int, rr: Int)]] = []
        var current: [(unix: Int, rr: Int)] = []
        // Last-valid-beat anchor: the second and valid-beat span of the most
        // recent record that contributed at least one valid beat. Records with
        // no valid beat NEVER advance it, so a run of present-but-empty (or
        // absent) seconds keeps widening the gap to the next real beat instead
        // of being laundered into a fresh "last seen" time.
        var anchorUnix: Int?
        var anchorSpanS = 0.0
        func closeSegment() {
            if !current.isEmpty { segments.append(current) }
            current = []
            anchorUnix = nil
            anchorSpanS = 0
        }
        for sample in ordered {
            // Hard boundaries. `wearing` already requires a valid HR (the decoder
            // maps HR outside 25...230 to 0) and rejects tabletop artefacts.
            guard sample.wearing,
                  let motion = sample.dynamicAccelG,
                  motion.isFinite, (0...0.10).contains(motion) else {
                closeSegment()
                continue
            }
            let rr = sample.rrIntervalsMS.filter {
                $0 >= V18Decoder.minRRMS && $0 <= V18Decoder.maxRRMS
            }
            guard !rr.isEmpty else {
                // Empty `rrIntervalsMS` with a valid heart rate (`<= 60 bpm`, where beat
                // period >= 1000 ms) happens normally when a single slow beat spans two
                // integer-second boundaries; keep the segment open and let `localGapS`
                // enforce the 3 s bound at the next real beat. Above 60 bpm (`32.7%` of
                // quiet worn records in Dec 10 history), empty seconds represent firmware
                // RR omission gaps whose bridging bloats `attemptedWindows` and destroys
                // spectral consensus (`6/26 -> 0/26` on physical replay). Records carrying
                // R-R words with zero valid intervals also remain hard boundaries.
                if !sample.rrIntervalsMS.isEmpty || sample.heartRate > lowHREmptyBridgeMaxBPM {
                    closeSegment()
                }
                continue
            }
            // Local gap: wall-clock advance since the last valid-beat record minus
            // that record's beat time. No cumulative surplus is carried, so earlier
            // beat time cannot mask a later dropout. Beat times are reconstructed
            // from R-R sums downstream; `unix` is integer seconds (sub-second
            // evidence lives in header.timestamp and is intentionally not used
            // here without recorded-data validation).
            if let anchorUnix {
                let localGapS = Double(sample.unix - anchorUnix) - anchorSpanS
                if sample.unix <= anchorUnix || localGapS > gapToleranceS {
                    closeSegment()
                }
            }
            for value in rr { current.append((unix: sample.unix, rr: value)) }
            anchorUnix = sample.unix
            anchorSpanS = rr.reduce(0.0) { $0 + Double($1) } / 1000.0
        }
        if !current.isEmpty { segments.append(current) }
        return segments
    }

    static func resampleBeatTimes(_ times: [Double], values: [Int]) -> [Double] {
        let dt = 1.0 / resampleHz
        let count = Int(times[times.count - 1] / dt) + 1
        var grid: [Double] = []
        grid.reserveCapacity(count)
        var segment = 0
        for index in 0..<count {
            let time = Double(index) * dt
            while segment < times.count - 2 && times[segment + 1] < time { segment += 1 }
            let t0 = times[segment]
            let t1 = times[segment + 1]
            let v0 = Double(values[segment])
            let v1 = Double(values[segment + 1])
            if t1 <= t0 {
                grid.append(v0)
            } else {
                let fraction = min(max((time - t0) / (t1 - t0), 0.0), 1.0)
                grid.append(v0 + fraction * (v1 - v0))
            }
        }
        return grid
    }

    static func detrend(_ values: [Double]) -> [Double] {
        let half = max(1, Int((detrendWindowS * resampleHz / 2.0).rounded()))
        var output: [Double] = []
        output.reserveCapacity(values.count)
        for index in 0..<values.count {
            let low = max(0, index - half)
            let high = min(values.count - 1, index + half)
            let window = values[low...high]
            output.append(values[index] - window.reduce(0.0, +) / Double(window.count))
        }
        return output
    }

    /// Local maxima above zero, thinned greedily by height like scipy's picker.
    static func findPeaks(_ values: [Double], minDistance: Int) -> [Int] {
        guard values.count >= 3 else { return [] }
        let candidates = (1..<(values.count - 1)).filter {
            values[$0] > 0 && values[$0] > values[$0 - 1] && values[$0] >= values[$0 + 1]
        }
        guard !candidates.isEmpty else { return [] }
        let ordered = candidates.sorted {
            values[$0] != values[$1] ? values[$0] > values[$1] : $0 < $1
        }
        var kept: [Int] = []
        for index in ordered where kept.allSatisfy({ abs(index - $0) >= minDistance }) {
            kept.append(index)
        }
        return kept.sorted()
    }

    static func windowRates(_ detrended: [Double]) -> [Double] {
        let minDistance = max(2, Int((minPeakDistanceS * resampleHz).rounded()))
        let windowSamples = max(minDistance * 3, Int((windowS * resampleHz).rounded()))
        let dt = 1.0 / resampleHz
        var rates: [Double] = []
        var start = 0
        while start < detrended.count {
            let end = min(start + windowSamples, detrended.count)
            let window = Array(detrended[start..<end])
            start += windowSamples
            // A short trailing fragment can contain three accidental peaks and yield
            // a plausible but unsupported nightly breathing rate. Require at
            // least half of the intended 5-minute window before estimating.
            guard window.count >= Int(windowS * resampleHz / 2.0) else { continue }
            let peaks = findPeaks(window, minDistance: minDistance)
            guard peaks.count >= 3 else { continue }
            var intervals = (1..<peaks.count).map {
                Double(peaks[$0] - peaks[$0 - 1]) * dt
            }
            intervals = intervals.filter {
                $0 >= minBreathIntervalS && $0 <= maxBreathIntervalS
            }
            guard intervals.count >= 2 else { continue }
            let median = Stats.median(intervals)
            guard median > 0 else { continue }
            let anchored = intervals.filter { abs($0 - median) <= intervalBand * median }
            let meanInterval = anchored.isEmpty ? median : Stats.mean(anchored)
            if meanInterval > 0 { rates.append(60.0 / meanInterval) }
        }
        return rates
    }

    /// Hann-windowed spectral RSA: search up to 0.50 Hz (beat-Nyquist limited),
    /// but publish only peaks in the existing plausible respiratory band.
    /// (Nyquist-bounded by `0.5 / medianRRSeconds`) with SNR >= 2.0 gating.
    /// Avoids the high-frequency jitter bias of time-domain peak picking.
    static func spectralWindowRates(_ detrended: [Double], medianRRSeconds: Double) -> [Double] {
        // Searching only to 0.40 Hz can hide a dominant out-of-band signal
        // and falsely publish its weaker in-band peak. Search wider, do not
        // widen the accepted rate range.
        let ceilingHz = medianRRSeconds > 0 ? min(0.50, 0.5 / medianRRSeconds) : 0.50
        guard ceilingHz > 0.16 else { return [] }
        let windowSamples = Int((windowS * resampleHz).rounded())
        let minSamples = Int((windowS * resampleHz / 2.0).rounded())
        var rates: [Double] = []
        var start = 0
        while start < detrended.count {
            let end = min(start + windowSamples, detrended.count)
            let n = end - start
            start += windowSamples
            guard n >= minSamples else { continue }
            var windowed = [Double](repeating: 0, count: n)
            let denom = Double(max(1, n - 1))
            for i in 0..<n {
                let hann = 0.5 * (1.0 - cos(2.0 * .pi * Double(i) / denom))
                windowed[i] = detrended[start - windowSamples + i] * hann
            }
            var bestPower = -1.0
            var bestFreq = 0.0
            var totalPower = 0.0
            var bins = 0
            var freq = 0.05
            while freq <= ceilingHz + 1e-6 {
                // Goertzel algorithm: 1 cos + 1 sin per frequency bin instead of 2*N trig calls.
                let omega = 2.0 * .pi * freq / resampleHz
                let cosW = cos(omega)
                let sinW = sin(omega)
                let coeff = 2.0 * cosW
                var s1 = 0.0
                var s2 = 0.0
                for i in 0..<n {
                    let s0 = windowed[i] + coeff * s1 - s2
                    s2 = s1
                    s1 = s0
                }
                let re = s1 - s2 * cosW
                let im = s2 * sinW
                let power = re * re + im * im
                totalPower += power
                bins += 1
                if power > bestPower {
                    bestPower = power
                    bestFreq = freq
                }
                freq += 0.005
            }
            let meanPower = bins > 0 ? totalPower / Double(bins) : 0.0
            if meanPower > 0, (bestPower / meanPower) >= 2.0,
               bestFreq * 60 >= plausibleMinBPM, bestFreq * 60 <= plausibleMaxBPM,
               bestFreq + 0.005 <= ceilingHz + 1e-6 {
                rates.append(bestFreq * 60.0)
            }
        }
        return rates
    }
}


/// Capture-local shadow corroboration, not a fused production reading.
/// Require actual RR observations inside the optical interval as well as
/// the existing RSA estimator's coverage and consensus checks.
struct OpticalRRRespirationComparison: Equatable {
    let endUnix: UInt32
    let opticalRPM: Double
    let rrRPM: Double?
    let overlappingRRSeconds: Int

    var agrees: Bool? {
        rrRPM.map { abs($0 - opticalRPM) <= Respiration.rateAgreementRPM }
    }

    static func compare(_ optical: V26RespiratoryEvidence.Candidate, samples: [V18Sample]) -> Self {
        let end = Int(optical.endUnix)
        let start = end - 299
        let rows = HistoricalCaptureRecovery.merged(samples.filter { (start...end).contains($0.unix) })
            .values.sorted { $0.unix < $1.unix }
        let overlap = rows.filter { row in
            guard row.unix >= end - 39, row.wearing,
                  let motion = row.dynamicAccelG, motion.isFinite,
                  (0...0.10).contains(motion) else { return false }
            return row.rrIntervalsMS.contains { (300...2000).contains($0) }
        }.count
        let rr = overlap >= 32 && rows.count >= 240 ? Respiration.estimate(rows).breathsPerMinute : nil
        return Self(endUnix: optical.endUnix, opticalRPM: optical.breathsPerMinute,
                    rrRPM: rr, overlappingRRSeconds: overlap)
    }
}


/// Conservative research fusion across non-overlapping, same-night RR windows.
/// Optical and RR are related physiological signals, not independent gold standards.
/// This candidate cannot replace the validated-production metric without paired
/// physical reference replay. Missing/disagreeing windows count against consensus.
struct OpticalRRFusionEvidence: Equatable {
    let attemptedWindows: Int
    let agreedWindows: Int
    let candidateRPM: Double?

    static func aggregate(_ comparisons: [OpticalRRRespirationComparison]) -> Self {
        var selected: [OpticalRRRespirationComparison] = []
        for item in comparisons.sorted(by: { $0.endUnix < $1.endUnix }) {
            if let previous = selected.last, UInt64(item.endUnix) < UInt64(previous.endUnix) + 300 { continue }
            selected.append(item)
        }
        let matching = selected.compactMap { item -> Double? in
            guard item.agrees == true, let rr = item.rrRPM,
                  rr.isFinite, item.opticalRPM.isFinite,
                  (8.0...25.0).contains(rr), (9.0...24.0).contains(item.opticalRPM) else { return nil }
            return (rr + item.opticalRPM) / 2
        }
        guard matching.count >= 3, matching.count * 3 >= selected.count * 2 else {
            return Self(attemptedWindows: selected.count, agreedWindows: matching.count, candidateRPM: nil)
        }
        let center = Stats.median(matching)
        let coherent = matching.filter { abs($0 - center) <= Respiration.rateAgreementRPM }
        let rpm = coherent.count >= 3 && coherent.count * 3 >= selected.count * 2
            ? Stats.rounded(Stats.median(coherent), 1) : nil
        return Self(attemptedWindows: selected.count, agreedWindows: matching.count, candidateRPM: rpm)
    }

    static func evaluate(_ candidates: [V26RespiratoryEvidence.Candidate], samples: [V18Sample],
                         startUnix: Int, endUnix: Int) -> Self? {
        // endUnix is exclusive (SleepSession convention).
        var selected: [V26RespiratoryEvidence.Candidate] = []
        for item in candidates.sorted(by: { $0.endUnix < $1.endUnix }) {
            let end = Int(item.endUnix)
            guard end - 299 >= startUnix, end < endUnix else { continue }
            if let previous = selected.last, UInt64(item.endUnix) < UInt64(previous.endUnix) + 300 { continue }
            selected.append(item)
        }
        guard !selected.isEmpty else { return nil }
        // At most 24 distinct five-minute comparisons per analysis. Keep
        // the latest candidates, with all rejected/missing matches counted.
        let comparisons = selected.suffix(24).map { OpticalRRRespirationComparison.compare($0, samples: samples) }
        return aggregate(comparisons)
    }
}


/// Phase 5 research candidate: preserve observed wall-clock timing at slow HR.
/// Not a drop-in reproduction of the Python benchmark, and no production caller.
/// Deliberately requires measured quiet seconds, rejects conflicting replays,
/// and uses nonoverlapping windows for independent nightly consensus.
enum RespirationV4Evidence {
    struct Result: Equatable, Encodable {
        let candidateRPM: Double?
        let attemptedWindows: Int
        let acceptedWindows: Int
        let agreeingWindows: Int
        let quietNREMCandidateRPM: Double?
        let quietNREMWindows: Int
        let cycleCorroboratedWindows: Int
        let respiratoryCycleRMSSDMS: Double?
    }

    static func evaluate(_ samples: [V18Sample], start: Int, end: Int, stages: [SleepStageSegment] = []) -> Result {
        let empty = Result(candidateRPM: nil, attemptedWindows: 0, acceptedWindows: 0, agreeingWindows: 0,
                           quietNREMCandidateRPM: nil, quietNREMWindows: 0,
                           cycleCorroboratedWindows: 0, respiratoryCycleRMSSDMS: nil)
        guard start >= 0, end > start, end <= Int(UInt32.max), end - start <= 86400 else { return empty }
        var seconds: [Int: V18Sample] = [:]
        var conflicts = Set<Int>()
        for row in samples where row.unix >= start && row.unix < end {
            if let old = seconds[row.unix] {
                if old.rrIntervalsMS != row.rrIntervalsMS || old.rrPaddingValid != row.rrPaddingValid ||
                    old.wearing != row.wearing || old.heartRate != row.heartRate ||
                    old.dynamicAccelG != row.dynamicAccelG {
                    conflicts.insert(row.unix)
                }
            } else { seconds[row.unix] = row }
        }
        // Separate diagnostic candidate, not verified WHOOP sleep stages.
        var stageMask = [UInt8](repeating: 0, count: end - start)
        for segment in stages {
            let lo = max(start, segment.startUnix), hi = min(end, segment.endUnix)
            guard lo < hi else { continue }
            let value: UInt8 = segment.stage == .deep ? 2 : (segment.stage == .light ? 1 : 3)
            for u in lo..<hi {
                let i = u - start
                if stageMask[i] != 0 && stageMask[i] != value { stageMask[i] = 3 }
                else { stageMask[i] = value }
            }
        }
        let heartRates = seconds.values.filter {
            !conflicts.contains($0.unix) && $0.wearing &&
            (35...120).contains($0.heartRate) &&
            ($0.dynamicAccelG.map { $0.isFinite && (0...0.06).contains($0) } ?? false)
        }.map { Double($0.heartRate) }.sorted()
        let p30: Double? = heartRates.isEmpty ? nil : heartRates[Int(Double(heartRates.count - 1) * 0.30)]
        var rates: [Double] = [], quietRates: [Double] = [], cycleRMSSD: [Double] = []
        var quietAttempts = 0
        var attempted = 0
        for begin in stride(from: start, to: end, by: 120) where begin + 120 <= end {
            var times: [Double] = [], rr: [Double] = [], windowHR: [Double] = []
            let nremSeconds = stageMask[(begin - start)..<(begin - start + 120)].filter { $0 == 1 || $0 == 2 }.count
            let nremEligible = nremSeconds >= 108
            var validSeconds = 0
            var invalid = false
            for u in begin..<(begin + 120) {
                guard !conflicts.contains(u), let row = seconds[u] else { invalid = true; break }
                guard row.wearing, row.rrPaddingValid, (35...120).contains(row.heartRate),
                      let motion = row.dynamicAccelG, motion.isFinite, (0...0.08).contains(motion)
                else { invalid = true; break }
                if motion <= 0.06 { validSeconds += 1 }
                windowHR.append(Double(row.heartRate))
                let values = row.rrIntervalsMS
                guard values.count <= 4, values.allSatisfy({ (320...1800).contains($0) }) else { invalid = true; break }
                // Empty quiet observed seconds are not synthetic beats.
                // Approximate within-second placement; native beat phase unknown.
                for (i, value) in values.enumerated() {
                    times.append(Double(u - begin) + (Double(i) + 0.5) / Double(values.count))
                    rr.append(Double(value))
                }
            }
            // Count only physically wearable, still, conflict-free candidate blocks
            // as respiratory attempts; moving/unworn blocks must not inflate the
            // denominator (fixes 8.3% -> 75.0% coverage on 12-night diag_nov28).
            guard !invalid else { continue }
            attempted += 1
            if nremEligible { quietAttempts += 1 }
            guard validSeconds >= 114, rr.count >= 72,
                  let first = times.first, let last = times.last, last - first >= 98.4,
                  zip(times.dropFirst(), times).allSatisfy({ $0.0 - $0.1 <= 4.5 })
            else { continue }
            let beatTime = rr.reduce(0, +) / 1000
            guard beatTime >= 0.80 * 120, beatTime <= 1.05 * 120 else { continue }
            // Reject artifact-rich windows rather than replacing ectopic beats
            // with a fabricated normal interval. Median-edit is not promoted.
            var outliers = 0
            for i in rr.indices {
                let med = Stats.median(Array(rr[max(0, i - 5)..<min(rr.count, i + 6)]))
                if abs(rr[i] - med) > 0.22 * med { outliers += 1 }
            }
            guard Double(outliers) / Double(rr.count) <= 0.05 else { continue }
            var grid: [Double] = []
            var j = 0
            var t = first
            while t <= last {
                while j + 1 < times.count - 1 && times[j + 1] < t { j += 1 }
                let f = (t - times[j]) / (times[j + 1] - times[j])
                grid.append(rr[j] + min(1, max(0, f)) * (rr[j + 1] - rr[j]))
                t += 0.25
            }
            guard grid.count >= 394, Stats.populationStdev(grid) >= 1 else { continue }
            let signal = Respiration.detrend(grid)
            let n = signal.count
            let tapered = signal.indices.map { i in signal[i] * (0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1))) }
            let upper = min(0.44, 450 / Stats.median(rr))
            var powers: [(hz: Double, power: Double)] = []
            var hz = 0.165
            while hz <= upper + 1e-9 {
                // Goertzel: no per-sample trigonometry.
                let omega = 2 * Double.pi * hz / 4
                let c = cos(omega), sn = sin(omega), coeff = 2 * c
                var s1 = 0.0, s2 = 0.0
                for value in tapered {
                    let s0 = value + coeff * s1 - s2
                    s2 = s1; s1 = s0
                }
                let re = s1 - s2 * c, im = s2 * sn
                powers.append((hz, re * re + im * im))
                hz += 0.005
            }
            guard powers.count >= 10, let peak = powers.max(by: { $0.power < $1.power }),
                  peak.hz > 0.17, peak.hz + 0.005 <= upper + 1e-9 else { continue }
            let total = powers.reduce(0.0) { $0 + $1.power }
            let noise = Stats.median(powers.map(\.power))
            guard total.isFinite, total > 0, peak.power >= 3 * max(noise, 1e-12) else { continue }
            var selected = peak
            if peak.hz > 0.32, let fundamental = powers.filter({ abs($0.hz - peak.hz / 2) <= 0.02 })
                .max(by: { $0.power < $1.power }), fundamental.power >= 0.7 * peak.power {
                selected = fundamental
            }
            let concentration = powers.filter { abs($0.hz - selected.hz) <= 0.022 }
                .reduce(0.0) { $0 + $1.power } / total
            let rpm = selected.hz * 60
            guard concentration >= 0.25, (8...25).contains(rpm) else { continue }
            rates.append(rpm)
            if let cycle = cycleEvidence(signal, spectralRPM: rpm) { cycleRMSSD.append(cycle) }
            if nremEligible, let p30, Stats.median(windowHR) <= p30 + 1.5,
               Stats.populationStdev(windowHR) <= 3 { quietRates.append(rpm) }
        }
        let consensus = VitalAccuracyV3.consensus(rates, attempts: attempted, minimum: 5, fraction: 0.5)
        let quiet = VitalAccuracyV3.consensus(quietRates, attempts: quietAttempts, minimum: 5, fraction: 0.5)
        return Result(candidateRPM: consensus.1, attemptedWindows: attempted,
                      acceptedWindows: rates.count, agreeingWindows: consensus.0,
                      quietNREMCandidateRPM: quiet.1, quietNREMWindows: quietRates.count,
                      cycleCorroboratedWindows: cycleRMSSD.count,
                      respiratoryCycleRMSSDMS: cycleRMSSD.isEmpty ? nil : Stats.median(cycleRMSSD))
    }

    /// Cycle onset from band-limited reconstruction of the same RSA signal.
    /// Corroboration is diagnostic, not independent sensor evidence.
    static func cycleEvidence(_ signal: [Double], spectralRPM: Double) -> Double? {
        let n = signal.count
        guard (100...480).contains(n), spectralRPM.isFinite, (8...25).contains(spectralRPM),
              signal.allSatisfy({ $0.isFinite }), Stats.populationStdev(signal) >= 1 else { return nil }
        let center = spectralRPM / 60
        let lo = max(1, Int(ceil(max(0.165, center - 0.10) * Double(n) / 4)))
        let hi = min(n / 2 - 1, Int(floor(min(0.44, center + 0.10) * Double(n) / 4)))
        guard lo <= hi else { return nil }
        var reconstructed = [Double](repeating: 0, count: n)
        for k in lo...hi {
            let omega = 2 * Double.pi * Double(k) / Double(n)
            let c = cos(omega), sn = sin(omega)
            var re = 0.0, im = 0.0, x = 1.0, y = 0.0
            for value in signal {
                re += value * x; im -= value * y
                let next = x * c - y * sn
                y = y * c + x * sn; x = next
            }
            x = 1; y = 0
            for i in reconstructed.indices {
                reconstructed[i] += 2 * (re * x - im * y) / Double(n)
                let next = x * c - y * sn
                y = y * c + x * sn; x = next
            }
        }
        guard Stats.populationStdev(reconstructed) >= 1 else { return nil }
        var onsets: [Double] = []
        for i in 1..<n where reconstructed[i - 1] <= 0 && reconstructed[i] > 0 {
            let fraction = -reconstructed[i - 1] / (reconstructed[i] - reconstructed[i - 1])
            let t = (Double(i - 1) + fraction) / 4
            if onsets.last.map({ t - $0 >= 1.8 }) ?? true { onsets.append(t) }
        }
        guard onsets.count >= 5 else { return nil }
        let intervals = zip(onsets.dropFirst(), onsets).map { $0.0 - $0.1 }
        guard intervals.allSatisfy({ (1.8...6.2).contains($0) }),
              abs(60 / Stats.median(intervals) - spectralRPM) <= 1.2 else { return nil }
        let squared = zip(intervals.dropFirst(), intervals).map { d in
            let diff = d.0 - d.1
            return diff * diff
        }
        return sqrt(Stats.mean(squared)) * 1000
    }
}

/// Phase 4 multisource respiratory assessment comparing frozen V18 RR RSA output,
/// V26 25 Hz PIP optical modulation, and V20 25 Hz multi-block optical modulation
/// under V21/V22 motion-artifact and wear-state quality gates.
/// Does NOT replace `Respiration.estimate(...)` or modify protected DayMetrics scores.
struct RespiratoryEvidenceSummary: Equatable, Codable {
    enum SourceAgreement: String, Codable, Equatable {
        case corroborated
        case singleSourceV18
        case singleSourceOptical
        case discordant
        case unavailable
    }

    let deviceID: String
    let archiveRevision: Int
    let sleepSessionID: String
    let v18ProductionRPM: Double?
    let v18ValidWindows: Int
    let v26OpticalRPM: Double?
    let v26ValidBursts: Int
    let v20OpticalRPM: Double?
    let v20ValidBursts: Int
    let rejectedNon25HzFrames: Int
    let motionArtifactRejectedWindows: Int
    let coverageFraction: Double
    let agreement: SourceAgreement
    let confidence: FeatureConfidence
    let safeFallbackReason: String?

    func belongsTo(deviceID: String?, archiveRevision: Int?, sleepSessionID: String?) -> Bool {
        guard let sleepSessionID, self.sleepSessionID == sleepSessionID else { return false }
        if let deviceID, !deviceID.isEmpty, self.deviceID != deviceID { return false }
        if let archiveRevision, self.archiveRevision != archiveRevision { return false }
        return true
    }

    static func evaluate(
        provider: PhysiologicalFeatureProvider.Snapshot,
        deviceID: String,
        samples: [V18Sample],
        session: SleepSession,
        minArchiveRevision: Int = 0
    ) -> RespiratoryEvidenceSummary? {
        let sessionQuery = provider.querySleepSession(
            expectedDeviceID: deviceID,
            session: session,
            minArchiveRevision: minArchiveRevision
        )
        guard !sessionQuery.staleOrMismatched else { return nil }
        guard provider.clockReliable else {
            return RespiratoryEvidenceSummary(
                deviceID: deviceID,
                archiveRevision: provider.archiveRevision,
                sleepSessionID: session.lifecycleID,
                v18ProductionRPM: nil,
                v18ValidWindows: 0,
                v26OpticalRPM: nil,
                v26ValidBursts: 0,
                v20OpticalRPM: nil,
                v20ValidBursts: 0,
                rejectedNon25HzFrames: 0,
                motionArtifactRejectedWindows: 0,
                coverageFraction: 0,
                agreement: .unavailable,
                confidence: .unavailable,
                safeFallbackReason: "Band clock unreliable during capture; respiratory evidence excluded"
            )
        }

        let segment = samples.filter { session.startUnix <= $0.unix && $0.unix < session.endUnix }
        let rrResult = Respiration.estimate(segment)
        let rrRPM = rrResult.breathsPerMinute

        // Require complete 40s burst boundaries inside the sleep session, >=80% clean
        // 25 Hz optical coverage, and >=80% positive wear + measured stillness (never
        // treating missing motion or missing wear as motion-free).
        func validBurst(_ endUnix: UInt32, isV26: Bool) -> Bool {
            let end = Int(endUnix)
            let start = end - 39
            guard start >= session.startUnix, end < session.endUnix else { return false }
            let window = start...end

            var opticalClean = 0
            var wearConfirmed = 0
            var measuredStill = 0

            for unix in window {
                if isV26 {
                    guard let v26 = provider.v26ByUnix[unix], v26.isClean25Hz else { return false }
                    opticalClean += 1
                } else {
                    guard let v20 = provider.v20ByUnix[unix], v20.sampleRateHz == 25,
                          !v20.hasConflictingFrames, v20.saturatedSamples == 0, v20.flatlineSlots == 0 else { return false }
                    if v20.isConflictFreeClean25Hz { opticalClean += 1 }
                }

                // Missing positive wear cannot erase measured motion from another
                // stream. Reject known motion anywhere in the optical burst first.
                let v18 = provider.v18ByUnix[unix]
                let imuG = provider.imuByUnix[unix]?.qualifiedCenteredAccelerationRMSG
                let v22G = provider.v22ByUnix[unix]?.accelCenteredRMSG
                let v18G = v18?.dynamicAccelG
                let measuredMotion = [imuG, v22G, v18G].compactMap { $0 }
                if measuredMotion.contains(where: { !$0.isFinite || !(0...0.08).contains($0) }) {
                    return false
                }
                guard v18?.wearing == true else { continue }
                wearConfirmed += 1
                if !measuredMotion.isEmpty {
                    measuredStill += 1
                }
            }
            return opticalClean >= 32 && wearConfirmed >= 32 && measuredStill >= 32
        }

        let cleanV26 = sessionQuery.v26RespiratoryBursts.filter { validBurst($0.endUnix, isV26: true) }
        let cleanV20 = sessionQuery.v20RespiratoryBursts.filter { validBurst($0.endUnix, isV26: false) }
        let rejectedMotion = (sessionQuery.v26RespiratoryBursts.count - cleanV26.count)
            + (sessionQuery.v20RespiratoryBursts.count - cleanV20.count)

        let rejectedNon25Hz = (session.startUnix..<session.endUnix).filter { unix in
            if let v26 = provider.v26ByUnix[unix], v26.sampleRateHz != 25 { return true }
            if let v20 = provider.v20ByUnix[unix], v20.sampleRateHz != 25 { return true }
            return false
        }.count

        let v26RPM = cleanV26.isEmpty ? nil : Stats.median(cleanV26.map(\.breathsPerMinute))
        let v20RPM = cleanV20.isEmpty ? nil : Stats.median(cleanV20.map(\.breathsPerMinute))
        let opticalValues = [v26RPM, v20RPM].compactMap { $0 }

        let agreement: SourceAgreement = {
            if let rrRPM, !opticalValues.isEmpty {
                let agrees = opticalValues.allSatisfy { abs($0 - rrRPM) <= 1.5 }
                return agrees ? .corroborated : .discordant
            }
            if rrRPM != nil { return .singleSourceV18 }
            // Without RSA, disagreement between optical streams is still
            // disagreement, not a coherent single-source candidate.
            if let v26RPM, let v20RPM, abs(v26RPM - v20RPM) > 1.5 {
                return .discordant
            }
            if !opticalValues.isEmpty { return .singleSourceOptical }
            return .unavailable
        }()

        // Count nonoverlapping 40-second intervals, not streams. V20 and
        // V26 can observe the same optical interval; that is not two
        // independent pieces of temporal support.
        var independentOpticalWindows = 0
        var previousEnd: Int?
        let opticalEnds = cleanV26.map(\.endUnix) + cleanV20.map(\.endUnix)
        for end in opticalEnds.map(Int.init).sorted() {
            if let previousEnd, end - previousEnd < 40 { continue }
            independentOpticalWindows += 1
            previousEnd = end
        }

        let confidence: FeatureConfidence = {
            switch agreement {
            case .corroborated:
                return rrResult.windows >= 5 ? .high : .moderate
            case .singleSourceV18:
                return rrResult.windows >= 5 ? .moderate : .low
            case .singleSourceOptical:
                return independentOpticalWindows >= 3 ? .moderate : .low
            case .discordant:
                return .low
            case .unavailable:
                return .unavailable
            }
        }()

        let fallbackReason: String? = {
            switch agreement {
            case .corroborated:
                return nil
            case .singleSourceV18:
                return rejectedNon25Hz > 0
                    ? "Optical modulation unavailable (non-25 Hz frames excluded); using V18 RR"
                    : "Using validated V18 RR RSA windows"
            case .singleSourceOptical:
                return rrResult.reason ?? "V18 RR sparse; optical modulation available as candidate only"
            case .discordant:
                return rrRPM != nil
                    ? "Optical and V18 RR estimates differ >1.5 rpm; retaining V18 RR conservatively"
                    : "V20 and V26 optical estimates differ >1.5 rpm; no corroborated respiratory estimate"
            case .unavailable:
                return rrResult.reason ?? "Insufficient motion-free wearing windows"
            }
        }()

        return RespiratoryEvidenceSummary(
            deviceID: deviceID,
            archiveRevision: provider.archiveRevision,
            sleepSessionID: session.lifecycleID,
            v18ProductionRPM: rrRPM,
            v18ValidWindows: rrResult.windows,
            v26OpticalRPM: v26RPM,
            v26ValidBursts: cleanV26.count,
            v20OpticalRPM: v20RPM,
            v20ValidBursts: cleanV20.count,
            rejectedNon25HzFrames: rejectedNon25Hz,
            motionArtifactRejectedWindows: rejectedMotion,
            coverageFraction: max(sessionQuery.v18CoverageFraction,
                                  max(sessionQuery.v20CoverageFraction, sessionQuery.v26Valid25HzCoverageFraction)),
            agreement: agreement,
            confidence: confidence,
            safeFallbackReason: fallbackReason
        )
    }
}

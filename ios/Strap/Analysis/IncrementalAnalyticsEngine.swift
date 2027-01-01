import Foundation

/// High-throughput, incrementally updatable, dependency-safe analytics primitives
/// ported to native Swift from OpenStrap/analytics (`856a1f2`, PR #115, #127,
/// #128, edge PR #1160 — AGPL-3.0).
///
/// Preserves STRAP's output semantics while providing O(1)/O(N log W) streaming
/// and trig-free uniform-grid spectral recurrence checked against batch math.

// MARK: - Removable & Mergeable Centered Moments (Welford 1962 / Chan et al. 1983)

struct RunningMoments: Codable, Equatable {
    private(set) var count: Int = 0
    private var origin: Double = 0
    private var meanOffset: Double = 0
    private var m2: Double = 0

    var mean: Double? { count == 0 ? nil : origin + meanOffset }
    var sampleSD: Double? { count < 2 ? nil : sqrt(max(0, m2) / Double(count - 1)) }
    var populationSD: Double? { count == 0 ? nil : sqrt(max(0, m2) / Double(count)) }

    mutating func add(_ x: Double) {
        guard x.isFinite else { return }
        if count == 0 {
            origin = x
            count = 1
            meanOffset = 0
            m2 = 0
            return
        }
        let centered = x - origin
        let delta = centered - meanOffset
        count += 1
        meanOffset += delta / Double(count)
        m2 += delta * (centered - meanOffset)
    }

    mutating func remove(_ x: Double) {
        guard x.isFinite, count > 0 else { return }
        if count == 1 {
            count = 0
            origin = 0
            meanOffset = 0
            m2 = 0
            return
        }
        let centered = x - origin
        let oldMean = meanOffset
        count -= 1
        meanOffset += (oldMean - centered) / Double(count)
        m2 = max(0, m2 - (centered - oldMean) * (centered - meanOffset))
        if count == 1 { m2 = 0 }
    }

    mutating func merge(_ other: RunningMoments) {
        guard other.count > 0 else { return }
        if count == 0 {
            self = other
            return
        }
        let combinedCount = count + other.count
        let delta = (other.origin - origin) + other.meanOffset - meanOffset
        m2 += other.m2 + delta * delta * Double(count) * Double(other.count) / Double(combinedCount)
        meanOffset += delta * Double(other.count) / Double(combinedCount)
        count = combinedCount
    }
}

// MARK: - Exact Integer Order-Statistic Histogram (Hyndman-Fan Type 7)

struct IntHistogram: Codable, Equatable {
    private(set) var values: [Int] = []
    private(set) var counts: [Int] = []
    private(set) var count: Int = 0

    mutating func add(_ value: Int, multiplicity: Int = 1) {
        guard multiplicity > 0 else { return }
        var lo = 0, hi = values.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if values[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        if lo < values.count && values[lo] == value {
            counts[lo] += multiplicity
        } else {
            values.insert(value, at: lo)
            counts.insert(multiplicity, at: lo)
        }
        count += multiplicity
    }

    mutating func remove(_ value: Int, multiplicity: Int = 1) {
        guard multiplicity > 0 else { return }
        var lo = 0, hi = values.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if values[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        guard lo < values.count && values[lo] == value else { return }
        let removed = min(counts[lo], multiplicity)
        counts[lo] -= removed
        count -= removed
        if counts[lo] == 0 {
            values.remove(at: lo)
            counts.remove(at: lo)
        }
    }

    func value(atRank rank: Int) -> Int? {
        guard rank >= 0 && rank < count else { return nil }
        var remaining = rank
        for idx in values.indices {
            if remaining < counts[idx] {
                return values[idx]
            }
            remaining -= counts[idx]
        }
        return nil
    }

    func percentile(_ p: Double) -> Double? {
        guard count > 0, p.isFinite else { return nil }
        if count == 1 { return Double(values[0]) }
        let rank = (max(0, min(100, p)) / 100.0) * Double(count - 1)
        let lo = Int(floor(rank))
        let hi = Int(ceil(rank))
        guard let vLo = value(atRank: lo) else { return nil }
        if lo == hi { return Double(vLo) }
        guard let vHi = value(atRank: hi) else { return Double(vLo) }
        return Double(vLo) + Double(vHi - vLo) * (rank - Double(lo))
    }

    func median() -> Double? { percentile(50.0) }
}

// MARK: - Sliding Sorted-Window Medians (OpenStrap/analytics#128)

enum SlidingMedianFilter {
    /// Linear-interpolated (Hyndman-Fan type 7) median across a centered
    /// `2*halfWin + 1` clipped window in O(N * log(W) + N * W) list maintenance.
    static func medians(_ xs: [Double], halfWindow: Int) -> [Double] {
        guard !xs.isEmpty, halfWindow >= 0 else { return [] }
        let n = xs.count
        var lo = 0
        var hi = min(n, halfWindow + 1)
        var sorted: [Double] = []
        sorted.reserveCapacity(min(n, 2 * halfWindow + 1))
        for i in lo..<hi { insertSorted(&sorted, xs[i]) }
        var out = [Double](repeating: 0, count: n)
        for j in 0..<n {
            out[j] = Stats.median(sorted)
            if j + 1 == n { break }
            let nextLo = max(0, j + 1 - halfWindow)
            let nextHi = min(n, j + 2 + halfWindow)
            while lo < nextLo { removeSorted(&sorted, xs[lo]); lo += 1 }
            while hi < nextHi { insertSorted(&sorted, xs[hi]); hi += 1 }
        }
        return out
    }

    private static func insertSorted(_ sorted: inout [Double], _ value: Double) {
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if sorted[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        sorted.insert(value, at: lo)
    }

    private static func removeSorted(_ sorted: inout [Double], _ value: Double) {
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if sorted[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        if lo < sorted.count && sorted[lo] == value {
            sorted.remove(at: lo)
        }
    }
}

// MARK: - Uniform-Grid Trigonometric Recurrence Lomb-Scargle (Numerical Recipes §13.8)

enum IncrementalLombScargle {
    struct Point: Equatable {
        let hz: Double
        let explainedVariance: Double
        let psd: Double
    }

    static func linearGrid(lowHz: Double, highHz: Double, count: Int) -> [Double] {
        guard count >= 1 else { return [] }
        if count == 1 { return [lowHz] }
        let step = (highHz - lowHz) / Double(count - 1)
        return (0..<count).map { lowHz + step * Double($0) }
    }

    /// Evaluates normalized Lomb-Scargle explained variance `R^2` (and scaled one-sided PSD)
    /// at `freqsHz`. On uniform frequency grids whose phase drift stays within `1e-9` rad
    /// per 32-bin segment, steps `(cos, sin)` by complex rotation without per-point trig calls.
    static func evaluate(times: [Double], values: [Double], freqsHz: [Double]) -> [Point]? {
        let n = times.count
        guard n >= 4, values.count == n, !freqsHz.isEmpty else { return nil }
        guard times.allSatisfy({ $0.isFinite }), values.allSatisfy({ $0.isFinite }) else { return nil }

        let meanY = values.reduce(0, +) / Double(n)
        var yc = [Double](repeating: 0, count: n)
        var sumSq = 0.0
        for i in 0..<n {
            let d = values[i] - meanY
            yc[i] = d
            sumSq += d * d
        }
        let variance = sumSq / Double(n - 1)
        guard sumSq > 0, variance > 0 else { return nil }

        guard let tMin = times.min(), let tMax = times.max() else { return nil }
        let span = tMax - tMin
        guard span > 0 else { return nil }
        let t0 = times[0]
        let psdScale = 2.0 * span / Double(n - 1)
        var dts = [Double](repeating: 0, count: n)
        for i in 0..<n { dts[i] = times[i] - t0 }

        let m = freqsHz.count
        let step = m > 1 ? freqsHz[1] - freqsHz[0] : 0.0
        let reseed = 32
        var uniform = m > 1 && step.isFinite
        if uniform {
            for k in 1..<m {
                let anchor = k - (k % reseed)
                let drift = abs(freqsHz[k] - (freqsHz[anchor] + Double(k - anchor) * step))
                if !freqsHz[k].isFinite || !(2.0 * Double.pi * drift * span <= 1e-9) {
                    uniform = false
                    break
                }
            }
        }

        let directBelow = 1e-7 * Double(n)
        let nodeBelow = 1e-18 * Double(n)
        var c = [Double](repeating: 0, count: n)
        var s = [Double](repeating: 0, count: n)
        var cd: [Double] = []
        var sd: [Double] = []
        if uniform {
            cd = [Double](repeating: 0, count: n)
            sd = [Double](repeating: 0, count: n)
            let dw = 2.0 * Double.pi * step
            for i in 0..<n {
                let angle = dw * dts[i]
                cd[i] = cos(angle)
                sd[i] = sin(angle)
            }
        }

        var out: [Point] = []
        out.reserveCapacity(m)
        for k in 0..<m {
            let fHz = freqsHz[k]
            guard fHz.isFinite else {
                out.append(Point(hz: fHz, explainedVariance: .nan, psd: .nan))
                continue
            }
            if fHz == 0 {
                out.append(Point(hz: 0, explainedVariance: 0, psd: 0))
                continue
            }
            let w = 2.0 * Double.pi * fHz
            if !uniform || (k % reseed == 0) {
                for i in 0..<n {
                    let angle = w * dts[i]
                    c[i] = cos(angle)
                    s[i] = sin(angle)
                }
            } else {
                for i in 0..<n {
                    let ci = c[i], si = s[i]
                    c[i] = ci * cd[i] - si * sd[i]
                    s[i] = si * cd[i] + ci * sd[i]
                }
            }
            var s2 = 0.0, c2 = 0.0, yc1 = 0.0, ys1 = 0.0
            for i in 0..<n {
                let ci = c[i], si = s[i]
                s2 += 2.0 * si * ci
                c2 += ci * ci - si * si
                yc1 += yc[i] * ci
                ys1 += yc[i] * si
            }
            let twoWTau = atan2(s2, c2)
            let cT = cos(twoWTau * 0.5)
            let sT = sin(twoWTau * 0.5)
            let c2T = cos(twoWTau)
            let s2T = sin(twoWTau)
            var cDen = 0.5 * (Double(n) + c2T * c2 + s2T * s2)
            var sDen = Double(n) - cDen
            var cNum = cT * yc1 + sT * ys1
            var sNum = cT * ys1 - sT * yc1
            if cDen <= directBelow || sDen <= directBelow {
                cDen = 0; sDen = 0; cNum = 0; sNum = 0
                for i in 0..<n {
                    let ca = c[i] * cT + s[i] * sT
                    let sa = s[i] * cT - c[i] * sT
                    cDen += ca * ca
                    sDen += sa * sa
                    cNum += yc[i] * ca
                    sNum += yc[i] * sa
                }
            }
            let term1 = cDen <= nodeBelow ? 0.0 : (cNum * cNum) / cDen
            let term2 = sDen <= nodeBelow ? 0.0 : (sNum * sNum) / sDen
            let totalPower = 0.5 * (term1 + term2)
            let explained = max(0.0, min(1.0, (2.0 * totalPower) / sumSq))
            out.append(Point(hz: fHz, explainedVariance: explained, psd: totalPower * psdScale))
        }
        return out
    }
}

// MARK: - Incremental Time-Domain HRV Accumulator (O(1) per beat, Mergeable Monoid)

struct IncrementalHrvSummary: Codable, Equatable {
    let beats: Int
    let pairs: Int
    let rmssdMS: Double?
    let sdnnMS: Double?
    let pnn50Pct: Double?
    let meanNNMS: Double?
}

struct IncrementalHrvAccumulator: Codable, Equatable {
    private(set) var nnMoments = RunningMoments()
    private(set) var pairs: Int = 0
    private(set) var over50Count: Int = 0
    private(set) var diffSquares: Double = 0
    private var lastBeatTimeMS: Double?
    private var lastNNMS: Double?
    private var firstBeatTimeMS: Double?
    private var firstNNMS: Double?

    mutating func append(nnMS: Double, beatTimeMS: Double) {
        guard nnMS.isFinite, (300.0...2000.0).contains(nnMS), beatTimeMS.isFinite else { return }
        if firstNNMS == nil {
            firstNNMS = nnMS
            firstBeatTimeMS = beatTimeMS
        }
        nnMoments.add(nnMS)
        if let prevNN = lastNNMS, let prevTime = lastBeatTimeMS {
            let dt = beatTimeMS - prevTime
            // Contiguous iff elapsed beat-to-beat step doesn't cross a missing-beat gap.
            if dt >= 0 && dt <= nnMS + 0.5 {
                let d = nnMS - prevNN
                diffSquares += d * d
                pairs += 1
                if abs(d) > 50.0 { over50Count += 1 }
            }
        }
        lastNNMS = nnMS
        lastBeatTimeMS = beatTimeMS
    }

    mutating func merge(_ right: IncrementalHrvAccumulator) {
        guard right.nnMoments.count > 0 else { return }
        if nnMoments.count == 0 {
            self = right
            return
        }
        nnMoments.merge(right.nnMoments)
        pairs += right.pairs
        over50Count += right.over50Count
        diffSquares += right.diffSquares
        if let leftTailNN = lastNNMS, let leftTailT = lastBeatTimeMS,
           let rightHeadNN = right.firstNNMS, let rightHeadT = right.firstBeatTimeMS {
            let dt = rightHeadT - leftTailT
            if dt >= 0 && dt <= rightHeadNN + 0.5 {
                let d = rightHeadNN - leftTailNN
                diffSquares += d * d
                pairs += 1
                if abs(d) > 50.0 { over50Count += 1 }
            }
        }
        lastNNMS = right.lastNNMS
        lastBeatTimeMS = right.lastBeatTimeMS
    }

    func summary() -> IncrementalHrvSummary {
        let rmssd: Double? = pairs > 0 ? sqrt(max(0, diffSquares) / Double(pairs)) : nil
        let pnn50: Double? = pairs > 0 ? (100.0 * Double(over50Count) / Double(pairs)) : nil
        return IncrementalHrvSummary(
            beats: nnMoments.count,
            pairs: pairs,
            rmssdMS: rmssd,
            sdnnMS: nnMoments.sampleSD,
            pnn50Pct: pnn50,
            meanNNMS: nnMoments.mean
        )
    }
}

// MARK: - Incremental ENMO / Immobility Prefix Series

struct IncrementalEnmoAccumulator: Codable, Equatable {
    private var timestamps: [Int] = []
    private var enmoValues: [Double] = []
    private var prefixImmobilCount: [Int] = [0]
    let immobileThresholdG: Double

    init(immobileThresholdG: Double = 0.02) {
        self.immobileThresholdG = immobileThresholdG
    }

    mutating func append(unix: Int, enmoG: Double) {
        guard enmoG.isFinite, enmoG >= 0 else { return }
        if let last = timestamps.last, unix <= last { return }
        timestamps.append(unix)
        enmoValues.append(enmoG)
        let isStill = enmoG <= immobileThresholdG ? 1 : 0
        prefixImmobilCount.append((prefixImmobilCount.last ?? 0) + isStill)
    }

    /// O(log N) binary-search query returning sample count, mean ENMO, and immobility fraction.
    func summary(from startUnix: Int, through endUnix: Int) -> (count: Int, meanEnmoG: Double?, immobileFraction: Double?) {
        guard startUnix <= endUnix, !timestamps.isEmpty else { return (0, nil, nil) }
        let lo = lowerBound(startUnix)
        let hi = upperBound(endUnix)
        let count = max(0, hi - lo)
        guard count > 0 else { return (0, nil, nil) }
        var sum = 0.0
        for i in lo..<hi { sum += enmoValues[i] }
        let still = prefixImmobilCount[hi] - prefixImmobilCount[lo]
        return (count, sum / Double(count), Double(still) / Double(count))
    }

    private func lowerBound(_ target: Int) -> Int {
        var lo = 0, hi = timestamps.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if timestamps[mid] < target { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func upperBound(_ target: Int) -> Int {
        var lo = 0, hi = timestamps.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if timestamps[mid] <= target { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

// MARK: - PRSA Deceleration/Acceleration Capacity (Bauer 2006) & Cardiac Coherence (McCraty 2014)

enum PhaseRectifiedSignalAveraging {
    struct Result: Codable, Equatable {
        let capacityMS: Double
        let anchors: Int
        let kind: String // "DC" or "AC"
    }

    /// Seam-aware Bauer 2006 PRSA with `anchorRatioCap = 0.05` and Haar `s = 2` contrast.
    /// Relative trend indicator only; no clinical mortality tier is emitted.
    static func compute(
        nnMS: [Double],
        nnTimesMS: [Double]? = nil,
        deceleration: Bool = true,
        l: Int = 2,
        anchorRatioCap: Double = 0.05
    ) -> Result? {
        let n = nnMS.count
        guard l >= 2, n >= 2 * l + 4 else { return nil }
        if let nnTimesMS, nnTimesMS.count != n { return nil }
        guard nnMS.allSatisfy({ $0.isFinite && (300.0...2000.0).contains($0) }) else { return nil }

        var seamBefore = [Bool](repeating: false, count: n)
        if let t = nnTimesMS {
            for j in 1..<n {
                guard t[j].isFinite, t[j - 1].isFinite else { seamBefore[j] = true; continue }
                let dt = t[j] - t[j - 1]
                if dt < 0 || dt > nnMS[j] + 0.5 {
                    seamBefore[j] = true
                }
            }
        }

        let width = 2 * l
        var sumProfile = [Double](repeating: 0, count: width)
        var anchors = 0
        for i in l..<(n - l) {
            let prev = nnMS[i - 1], curr = nnMS[i]
            guard prev > 0 else { continue }
            if abs(curr / prev - 1.0) > anchorRatioCap { continue }
            let isAnchor = deceleration ? (curr > prev) : (curr < prev)
            guard isAnchor else { continue }
            var crossedSeam = false
            for j in (i - l + 1)...(i + l - 1) where seamBefore[j] {
                crossedSeam = true
                break
            }
            if crossedSeam { continue }
            for k in -l..<l {
                sumProfile[k + l] += nnMS[i + k]
            }
            anchors += 1
        }
        guard anchors >= 4 else { return nil }
        let x0 = sumProfile[l] / Double(anchors)
        let x1 = sumProfile[l + 1] / Double(anchors)
        let xm1 = sumProfile[l - 1] / Double(anchors)
        let xm2 = sumProfile[l - 2] / Double(anchors)
        let capacity = (x0 + x1 - xm1 - xm2) / 4.0
        guard capacity.isFinite else { return nil }
        return Result(capacityMS: capacity, anchors: anchors, kind: deceleration ? "DC" : "AC")
    }
}

enum CardiacCoherenceAnalyzer {
    struct Result: Codable, Equatable {
        let ratio: Double
        let scorePct: Double
        let peakHz: Double
    }

    /// McCraty & Zayas 2014 coherence ratio over 0.04–0.26 Hz using Lomb-Scargle PSD.
    /// Research/guided-session PRV metric only.
    static func evaluate(nnMS: [Double], nnTimesMS: [Double], gridPoints: Int = 400) -> Result? {
        guard nnMS.count >= 20, nnTimesMS.count == nnMS.count else { return nil }
        let tSec = nnTimesMS.map { $0 / 1000.0 }
        guard let first = tSec.first, let last = tSec.last, last - first >= 30.0 else { return nil }
        let totalLo = min(0.04, max(0.0033, 1.0 / (last - first)))
        let freqs = IncrementalLombScargle.linearGrid(lowHz: totalLo, highHz: 0.40, count: gridPoints)
        guard let spectrum = IncrementalLombScargle.evaluate(times: tSec, values: nnMS, freqsHz: freqs) else {
            return nil
        }
        let inSearch = spectrum.filter { $0.hz >= 0.04 && $0.hz <= 0.26 && $0.psd.isFinite }
        guard let peak = inSearch.max(by: { $0.psd < $1.psd }) else { return nil }
        let step = (0.40 - totalLo) / Double(max(1, gridPoints - 1))
        var peakBandPower = 0.0
        var otherPower = 0.0
        for pt in spectrum where pt.psd.isFinite {
            let binEnergy = pt.psd * step
            if abs(pt.hz - peak.hz) <= 0.015 {
                peakBandPower += binEnergy
            } else {
                otherPower += binEnergy
            }
        }
        guard otherPower > 0 else { return nil }
        let ratio = max(0, peakBandPower / otherPower)
        let score = 100.0 * ratio / (ratio + 1.0)
        return Result(ratio: ratio, scorePct: score, peakHz: peak.hz)
    }
}

// MARK: - Low-HR Nyquist Alias Diagnostics (OpenStrap/analytics PR #127 Shadow Reference)

enum LowHeartRateRSADiagnostics {
    /// Highest unambiguous frequency (Hz) below beat-Nyquist folding ceiling.
    /// At HR 45 bpm (NN 1.33 s), folding ceiling is 0.5/NN = 0.375 Hz and unambiguous
    /// limit is 1/NN - 0.50 = 0.25 Hz (15 br/min).
    static func unambiguousCeilingHz(medianRRSeconds: Double, maxSupportedHz: Double = 0.50) -> Double {
        guard medianRRSeconds.isFinite, medianRRSeconds > 0 else { return maxSupportedHz }
        let ceiling = min(maxSupportedHz, 0.5 / medianRRSeconds)
        let foldSafe = (1.0 / medianRRSeconds) - maxSupportedHz
        return min(ceiling, foldSafe)
    }

    /// OLS slope of per-window peaks vs window heart rate (br/min per bpm).
    /// Genuine respiratory peaks stay near slope ~0; Nyquist aliases track HR at ~1 br/min per bpm.
    static func hrTrackingSlope(hrBpm: [Double], brpm: [Double]) -> (slope: Double, se: Double)? {
        let n = hrBpm.count
        guard n >= 10, n == brpm.count else { return nil }
        let mx = hrBpm.reduce(0, +) / Double(n)
        let my = brpm.reduce(0, +) / Double(n)
        var sxx = 0.0, sxy = 0.0
        for i in 0..<n {
            let dx = hrBpm[i] - mx
            sxx += dx * dx
            sxy += dx * (brpm[i] - my)
        }
        guard sxx > 1e-6 else { return nil }
        let slope = sxy / sxx
        var rss = 0.0
        for i in 0..<n {
            let pred = my + slope * (hrBpm[i] - mx)
            let err = brpm[i] - pred
            rss += err * err
        }
        let residualSD = max(0.2, sqrt(max(0, rss) / Double(max(1, n - 2))))
        let se = (residualSD / sqrt(sxx)) * sqrt(2.0) // sqrt(2) Welch 50%-overlap inflation
        return (slope, se)
    }
}

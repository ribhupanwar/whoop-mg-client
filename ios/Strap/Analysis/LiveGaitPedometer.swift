import Foundation

/// Cadence-adaptive, 6-axis-aware high-rate gait pedometer.
///
/// Replaces the fixed `lag/fs >= 0.9` stride-halving heuristic (which halved
/// slow-to-moderate walking cadences < 67 SPM and dropped half of valid gait
/// windows) with rotation-invariant bandpass acceleration peak detection,
/// parabolic sub-sample timing, stride-disambiguated autocorrelation cadence
/// estimation, spectral gait-band purity, adaptive short-bout qualification,
/// confidence-adaptive accel/gyro fusion, and invalid-gyroscope-rail exclusion.
///
/// This is an optional 50–100 Hz IMU cross-check, NOT a replacement for the
/// band's decoded historical V18 step counter and NOT a 1 Hz step estimator.
enum LiveGaitPedometer {
    static let gyroRailThresholdDPS = 1999.9

    struct WindowCredit: Equatable {
        // Relative second index inside the analyzed buffer (0..<numSeconds).
        let endSecond: Int
        let steps: Double
        // Exact sub-sample peak timestamps (seconds relative to buffer start) inside this second.
        var peakRelativeSeconds: [Double] = []
    }

    struct Result: Equatable {
        let steps: Int
        let durationSeconds: Double
        let cadenceSPM: Double
        let confidence: Double
        var fractionalSteps: Double = 0
        var qualifiedWindows: [WindowCredit] = []
        var verifiedPeakSeconds: [Double] = []
        var interStepIntervalsSeconds: [Double] = []
    }

    static func isValidGyroSample(gx: Double, gy: Double, gz: Double) -> Bool {
        gx.isFinite && gy.isFinite && gz.isFinite &&
            abs(gx) < gyroRailThresholdDPS &&
            abs(gy) < gyroRailThresholdDPS &&
            abs(gz) < gyroRailThresholdDPS
    }

    static func parabolicOffset(ym: Double, y0: Double, yp: Double) -> Double {
        let denom = ym - 2.0 * y0 + yp
        guard denom < -1e-12 else { return 0 }
        let delta = 0.5 * (ym - yp) / denom
        return min(0.5, max(-0.5, delta))
    }

    /// Quantization-free cadence estimator from within-bout inter-step intervals (seconds).
    /// Filters isolated missed-beat gaps or split double peaks via [0.65*m0, 1.45*m0]
    /// trimmed interquartile mean so alternating asymmetric gait and real pauses do not
    /// bias session cadence toward 60/120/180/240 SPM boundaries.
    static func robustCadenceSPM(from ipis: [Double]) -> Double {
        let valid = ipis.filter { $0.isFinite && (0.24...2.0).contains($0) }
        guard !valid.isEmpty else { return 0 }
        if valid.count == 1 { return 60.0 / valid[0] }
        let sorted = valid.sorted()
        let midIdx = sorted.count / 2
        let m0 = sorted.count.isMultiple(of: 2)
            ? 0.5 * (sorted[midIdx - 1] + sorted[midIdx])
            : sorted[midIdx]
        var filtered = sorted.filter { $0 >= 0.65 * m0 && $0 <= 1.45 * m0 }
        if filtered.count < 2 { filtered = sorted }
        let ipi: Double
        if filtered.count >= 4 {
            let q1 = filtered.count / 4
            let q3 = filtered.count - q1
            let slice = filtered[q1..<q3]
            ipi = slice.reduce(0, +) / Double(slice.count)
        } else {
            let m = filtered.count / 2
            ipi = filtered.count.isMultiple(of: 2)
                ? 0.5 * (filtered[m - 1] + filtered[m])
                : filtered[m]
        }
        return ipi > 0 ? 60.0 / ipi : 0
    }

    static func correlation(_ values: [Double], lag: Int) -> Double {
        guard lag > 0, lag < values.count else { return 0 }
        let n = values.count - lag
        var dot = 0.0, left = 0.0, right = 0.0
        for i in 0..<n {
            let a = values[i]
            let b = values[i + lag]
            dot += a * b
            left += a * a
            right += b * b
        }
        let denominator = sqrt(left * right)
        return denominator > 0 ? dot / denominator : 0
    }

    static func centeredMean(_ values: [Double], halfWindow: Int) -> [Double] {
        guard !values.isEmpty else { return [] }
        let n = values.count
        let half = max(0, halfWindow)
        var prefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n {
            prefix[i + 1] = prefix[i] + values[i]
        }
        var output = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let lo = max(0, i - half)
            let hi = min(n, i + half + 1)
            output[i] = (prefix[hi] - prefix[lo]) / Double(hi - lo)
        }
        return output
    }

    /// Sliding 4-second autocorrelation period estimator (downsampled to ~25 Hz with O(1)
    /// stationary window skipping and parabolic lag interpolation across 40–220 SPM).
    static func estimateLocalPeriods(
        signal: [Double],
        sampleRateHz: Double
    ) -> [(periodSeconds: Double?, confidence: Double)] {
        let block = max(1, Int((sampleRateHz / 25.0).rounded()))
        let fs = sampleRateHz / Double(block)
        var downsampled: [Double] = []
        downsampled.reserveCapacity(signal.count / block)
        for start in stride(from: 0, to: signal.count - block + 1, by: block) {
            var sum = 0.0
            for j in start..<(start + block) { sum += signal[j] }
            downsampled.append(sum / Double(block))
        }
        let win = min(downsampled.count, Int((4.0 * fs).rounded()))
        let hop = max(1, Int(fs.rounded()))
        guard downsampled.count >= Int((2.5 * fs).rounded()), win >= 15 else { return [] }

        var p1 = [Double](repeating: 0, count: downsampled.count + 1)
        var p2 = [Double](repeating: 0, count: downsampled.count + 1)
        for i in downsampled.indices {
            p1[i + 1] = p1[i] + downsampled[i]
            p2[i + 1] = p2[i] + downsampled[i] * downsampled[i]
        }

        var raw: [(period: Double?, conf: Double)] = []
        raw.reserveCapacity((downsampled.count - win) / hop + 1)
        for start in stride(from: 0, through: downsampled.count - win, by: hop) {
            let mean = (p1[start + win] - p1[start]) / Double(win)
            let variance = (p2[start + win] - p2[start]) / Double(win) - mean * mean
            guard variance >= 0.025 * 0.025 else {
                raw.append((nil, 0))
                continue
            }
            var centered = [Double](repeating: 0, count: win)
            for idx in 0..<win { centered[idx] = downsampled[start + idx] - mean }

            let lo = max(2, Int(0.24 * fs))
            let hi = min(Int(1.65 * fs), centered.count - max(6, Int(0.32 * fs)) - 1)
            guard hi > lo + 2 else {
                raw.append((nil, 0))
                continue
            }
            let ac = (lo - 1...hi + 1).map { correlation(centered, lag: $0) }
            var candidates: [(lag: Int, fracLag: Double, ac: Double)] = []
            for lag in lo...hi {
                let idx = lag - lo + 1
                if ac[idx] >= ac[idx - 1] && ac[idx] >= ac[idx + 1] && ac[idx] > 0.20 {
                    let frac = parabolicOffset(ym: ac[idx - 1], y0: ac[idx], yp: ac[idx + 1])
                    candidates.append((lag, Double(lag) + frac, ac[idx]))
                }
            }
            guard let best = candidates.map(\.ac).max(),
                  let chosen = candidates.first(where: { $0.ac >= 0.80 * best }) else {
                raw.append((nil, 0))
                continue
            }
            let half1 = chosen.lag / 2
            let half2 = chosen.lag - half1
            let ac1 = half1 >= lo ? correlation(centered, lag: half1) : -1.0
            let ac2 = (half2 >= lo && half2 != half1) ? correlation(centered, lag: half2) : -1.0
            let (half, halfAC) = ac2 > ac1 ? (half2, ac2) : (half1, ac1)
            let isStride = (half >= lo && (halfAC >= 0.15 || (chosen.ac >= 0.60 && halfAC >= 0.05))) ||
                (chosen.fracLag / fs > 1.25 && halfAC > 0.0)
            let stepLag: Double
            let conf: Double
            if isStride {
                let hm1 = correlation(centered, lag: max(lo - 1, half - 1))
                let hp1 = correlation(centered, lag: min(hi + 1, half + 1))
                stepLag = Double(half) + parabolicOffset(ym: hm1, y0: halfAC, yp: hp1)
                conf = halfAC > 0 ? 0.5 * (chosen.ac + halfAC) : chosen.ac
            } else {
                stepLag = chosen.fracLag
                conf = chosen.ac
            }
            raw.append((stepLag / fs, conf))
        }

        return raw.indices.map { i in
            let lo = max(0, i - 2)
            let hi = min(raw.count - 1, i + 2)
            let neighbors = (lo...hi).compactMap { j -> Double? in
                guard let p = raw[j].period, raw[j].conf >= 0.22 else { return nil }
                return p
            }.sorted()
            if !neighbors.isEmpty {
                return (neighbors[neighbors.count / 2], raw[i].conf)
            }
            return (raw[i].period, raw[i].conf)
        }
    }

    static func estimate(
        magnitude: [Double],
        sampleRateHz: Double,
        latestSecondOnly: Bool = false,
        recentGaitContext: Bool = false,
        includeTrailingEdge: Bool = false
    ) -> Result {
        estimate(
            magnitude: magnitude,
            gyroSpeedDPS: nil,
            gyroValid: nil,
            sampleRateHz: sampleRateHz,
            latestSecondOnly: latestSecondOnly,
            recentGaitContext: recentGaitContext,
            includeTrailingEdge: includeTrailingEdge
        )
    }

    static func estimate(x: [Double], y: [Double], z: [Double], sampleRateHz: Double) -> Result {
        let count = min(x.count, min(y.count, z.count))
        var magnitude = [Double]()
        magnitude.reserveCapacity(count)
        for i in 0..<count {
            let xx = x[i] * x[i]
            let yy = y[i] * y[i]
            let zz = z[i] * z[i]
            magnitude.append(sqrt(xx + yy + zz))
        }
        return estimate(magnitude: magnitude, sampleRateHz: sampleRateHz)
    }

    /// Six-axis overload: uses accelerometer magnitude for rotation-invariant step peaks
    /// and valid (non-rail) gyroscope angular speed in confidence-adaptive fusion.
    static func estimate(
        accelerationG: [[Double]],
        angularVelocityDPS: [[Double]]?,
        sampleRateHz: Double,
        latestSecondOnly: Bool = false,
        recentGaitContext: Bool = false,
        includeTrailingEdge: Bool = false
    ) -> Result {
        guard accelerationG.count == 3, let n = accelerationG.first?.count, n > 0,
              accelerationG.allSatisfy({ $0.count == n && $0.allSatisfy(\.isFinite) }) else {
            return Result(steps: 0, durationSeconds: 0, cadenceSPM: 0, confidence: 0)
        }
        var magnitude = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let x = accelerationG[0][i]
            let y = accelerationG[1][i]
            let z = accelerationG[2][i]
            magnitude[i] = sqrt(x * x + y * y + z * z)
        }

        var gyroSpeed: [Double]?
        var gyroValid: [Bool]?
        if let gyro = angularVelocityDPS, gyro.count == 3,
           gyro.allSatisfy({ $0.count == n }) {
            var speeds = [Double](repeating: 0, count: n)
            var valid = [Bool](repeating: false, count: n)
            for i in 0..<n {
                let gx = gyro[0][i], gy = gyro[1][i], gz = gyro[2][i]
                if isValidGyroSample(gx: gx, gy: gy, gz: gz) {
                    speeds[i] = sqrt(gx * gx + gy * gy + gz * gz)
                    valid[i] = true
                }
            }
            gyroSpeed = speeds
            gyroValid = valid
        }

        return estimate(
            magnitude: magnitude,
            gyroSpeedDPS: gyroSpeed,
            gyroValid: gyroValid,
            sampleRateHz: sampleRateHz,
            latestSecondOnly: latestSecondOnly,
            recentGaitContext: recentGaitContext,
            includeTrailingEdge: includeTrailingEdge
        )
    }

    static func estimate(
        magnitude: [Double],
        gyroSpeedDPS: [Double]?,
        gyroValid: [Bool]?,
        sampleRateHz: Double,
        latestSecondOnly: Bool = false,
        recentGaitContext: Bool = false,
        includeTrailingEdge: Bool = false
    ) -> Result {
        guard sampleRateHz.isFinite, (20...200).contains(sampleRateHz),
              magnitude.count >= max(50, Int((2.5 * sampleRateHz).rounded())),
              magnitude.allSatisfy({ $0.isFinite }) else {
            return Result(steps: 0, durationSeconds: 0, cadenceSPM: 0, confidence: 0)
        }

        let n = magnitude.count
        let duration = Double(n) / sampleRateHz
        let fast = centeredMean(magnitude, halfWindow: max(1, Int((0.07 * sampleRateHz).rounded())))
        let slow = centeredMean(magnitude, halfWindow: max(1, Int((0.60 * sampleRateHz).rounded())))
        var sig = [Double](repeating: 0, count: n)
        var broad = [Double](repeating: 0, count: n)
        for i in 0..<n {
            sig[i] = fast[i] - slow[i]
            broad[i] = magnitude[i] - slow[i]
        }

        let perSec = estimateLocalPeriods(signal: sig, sampleRateHz: sampleRateHz)
        func periodAt(_ index: Int) -> (period: Double?, conf: Double) {
            guard !perSec.isEmpty else { return (nil, 0) }
            let secIdx = min(perSec.count - 1, max(0, Int(Double(index) / sampleRateHz) - 2))
            if let period = perSec[secIdx].periodSeconds, perSec[secIdx].confidence >= 0.20 {
                return (period, perSec[secIdx].confidence)
            }
            return (nil, 0)
        }

        var prefixSq = [Double](repeating: 0, count: n + 1)
        var prefixBroadSq = [Double](repeating: 0, count: n + 1)
        for i in 0..<n {
            prefixSq[i + 1] = prefixSq[i] + sig[i] * sig[i]
            prefixBroadSq[i + 1] = prefixBroadSq[i] + broad[i] * broad[i]
        }

        let hasGyroInputs: Bool
        var prefixGyro: [Double] = []
        var prefixValidGyro: [Int] = []
        if let gyroSpeedDPS, let gyroValid,
           gyroSpeedDPS.count == n, gyroValid.count == n {
            hasGyroInputs = true
            prefixGyro = [Double](repeating: 0, count: n + 1)
            prefixValidGyro = [Int](repeating: 0, count: n + 1)
            for i in 0..<n {
                prefixGyro[i + 1] = prefixGyro[i] + (gyroValid[i] ? gyroSpeedDPS[i] : 0)
                prefixValidGyro[i + 1] = prefixValidGyro[i] + (gyroValid[i] ? 1 : 0)
            }
        } else {
            hasGyroInputs = false
        }

        struct PeakMeta {
            let rms: Double
            let purity: Double
            let gyroMean: Double?
            let broadRMS: Double
            let promFloorAbs: Double
            let promFloorRel: Double
        }

        let halfRMS = max(1, Int(sampleRateHz.rounded()))
        var rawPeaks: [Int] = []
        var peakMeta: [Int: PeakMeta] = [:]
        for i in 1..<(n - 1) {
            guard sig[i] > sig[i - 1], sig[i] >= sig[i + 1] else { continue }
            let lo = max(0, i - halfRMS)
            let hi = min(n, i + halfRMS + 1)
            let cnt = Double(hi - lo)
            let eSig = (prefixSq[hi] - prefixSq[lo]) / cnt
            let eBrd = (prefixBroadSq[hi] - prefixBroadSq[lo]) / cnt
            let rms = sqrt(eSig)
            let broadRMS = sqrt(eBrd)
            let purity = eBrd > 1e-9 ? eSig / eBrd : 0.0
            guard rms >= 0.034 else { continue }

            var gMean: Double?
            if hasGyroInputs {
                let validCount = prefixValidGyro[hi] - prefixValidGyro[lo]
                if validCount > 0 {
                    gMean = (prefixGyro[hi] - prefixGyro[lo]) / Double(validCount)
                }
            }
            // Restricted-arm gait (low/absent gyro + high spectral purity) admits gentler 0.034g/0.36*rms steps,
            // while free-swing gait keeps 0.040g/0.40*rms to reject noisy arm ripples.
            let isRestrictedPureGait = (gMean.map { $0 < 12.0 } ?? true) && purity >= 0.45
            let ampAbs = isRestrictedPureGait ? 0.034 : 0.040
            let ampRel = isRestrictedPureGait ? 0.36 : 0.40
            guard sig[i] >= max(ampAbs, ampRel * rms) else { continue }

            let lConf = periodAt(i).conf
            let highImpactRunningPass = (broadRMS >= 0.25 && lConf >= 0.40 && purity >= 0.14)
            let minPurity = (gMean.map { $0 >= 12.0 } ?? false) ? 0.24 : 0.38
            guard purity >= minPurity || highImpactRunningPass else { continue }

            rawPeaks.append(i)
            peakMeta[i] = PeakMeta(
                rms: rms,
                purity: purity,
                gyroMean: gMean,
                broadRMS: broadRMS,
                promFloorAbs: isRestrictedPureGait ? 0.038 : 0.045,
                promFloorRel: isRestrictedPureGait ? 0.38 : 0.45
            )
        }

        // Cadence-adaptive non-maximum suppression (largest peaks first), floored at 0.24s (<= 250 SPM).
        let sortedRaw = rawPeaks.sorted { sig[$0] > sig[$1] }
        var kept: [Int] = []
        kept.reserveCapacity(sortedRaw.count)
        for p in sortedRaw {
            let tLocal = periodAt(p).period
            let minDist = Int((max(0.24, 0.45 * (tLocal ?? 0.72)) * sampleRateHz).rounded())
            var conflict = false
            for k in kept {
                let tk = periodAt(k).period
                let minDistK = Int((max(0.24, 0.45 * (tk ?? 0.72)) * sampleRateHz).rounded())
                if abs(p - k) < max(minDist, minDistK) {
                    conflict = true
                    break
                }
            }
            if !conflict {
                kept.append(p)
            }
        }
        kept.sort()

        let maxLook = Int((1.5 * sampleRateHz).rounded())
        var promPeaks: [Int] = []
        for idx in kept.indices {
            let p = kept[idx]
            let lb = idx > 0 ? kept[idx - 1] : max(0, p - maxLook)
            let rb = idx + 1 < kept.count ? kept[idx + 1] : min(n - 1, p + maxLook)
            var leftMin = sig[p]
            for j in lb...p { if sig[j] < leftMin { leftMin = sig[j] } }
            var rightMin = sig[p]
            for j in p...rb { if sig[j] < rightMin { rightMin = sig[j] } }
            let prom = sig[p] - max(leftMin, rightMin)
            let meta = peakMeta[p]
            let rms = meta?.rms ?? 0
            let pAbs = meta?.promFloorAbs ?? 0.045
            let pRel = meta?.promFloorRel ?? 0.45
            if prom >= max(pAbs, pRel * rms) {
                promPeaks.append(p)
            }
        }

        var peakTimes: [Int: Double] = [:]
        peakTimes.reserveCapacity(promPeaks.count)
        for p in promPeaks {
            let frac = parabolicOffset(ym: sig[p - 1], y0: sig[p], yp: sig[p + 1])
            peakTimes[p] = min(duration, max(0.0, (Double(p) + frac) / sampleRateHz))
        }

        var bouts: [[Int]] = []
        for p in promPeaks {
            if let last = bouts.last?.last,
               let tp = peakTimes[p], let tl = peakTimes[last],
               tp - tl <= 2.2 {
                bouts[bouts.count - 1].append(p)
            } else {
                bouts.append([p])
            }
        }

        var verified: [Int] = []
        var priorGait = recentGaitContext
        var priorEndTime = -100.0

        for bout in bouts {
            guard let firstP = bout.first, let lastP = bout.last,
                  let tFirst = peakTimes[firstP], let tLast = peakTimes[lastP] else { continue }
            let k = bout.count
            let hasContext = priorGait || (!verified.isEmpty && (tFirst - priorEndTime <= 8.0))
            let metas = bout.compactMap { peakMeta[$0] }
            guard metas.count == k else { continue }
            let meanPurity = metas.map(\.purity).reduce(0, +) / Double(k)
            let meanBroadRMS = metas.map(\.broadRMS).reduce(0, +) / Double(k)
            let amps = bout.map { sig[$0] }
            let meanAmp = amps.reduce(0, +) / Double(k)
            let ampCV = meanAmp > 0
                ? sqrt(amps.reduce(0.0) { $0 + ($1 - meanAmp) * ($1 - meanAmp) } / Double(k)) / meanAmp
                : 1.0
            let gmeans = metas.compactMap(\.gyroMean)
            let meanGyro = gmeans.isEmpty ? nil : gmeans.reduce(0, +) / Double(gmeans.count)
            let confs = bout.map { periodAt($0).conf }.sorted()
            let medConf = confs[k / 2]

            var ipis: [Double] = []
            if k >= 2 {
                ipis.reserveCapacity(k - 1)
                for j in 0..<(k - 1) {
                    if let ta = peakTimes[bout[j]], let tb = peakTimes[bout[j + 1]] {
                        ipis.append(tb - ta)
                    }
                }
            }
            let meanIPI = ipis.isEmpty ? 0 : ipis.reduce(0, +) / Double(ipis.count)
            let sdIPI = ipis.isEmpty ? 0 : sqrt(ipis.reduce(0.0) { $0 + ($1 - meanIPI) * ($1 - meanIPI) } / Double(ipis.count))
            let cvIPI = meanIPI > 0 ? sdIPI / meanIPI : 1.0

            var qualifies = false
            if k >= 6 && (tLast - tFirst) >= 1.4 {
                let highRun = (meanBroadRMS >= 0.25 && medConf >= 0.40 && cvIPI <= 0.18)
                if let meanGyro, meanGyro >= 12.0 {
                    qualifies = (meanPurity >= 0.30 || highRun) &&
                        (medConf >= 0.22 || (cvIPI <= 0.24 && meanPurity >= 0.45))
                } else {
                    qualifies = (meanPurity >= 0.45 || highRun) &&
                        (medConf >= 0.28 || cvIPI <= 0.20)
                }
            } else if k == 4 || k == 5 {
                if ipis.count == k - 1 && ipis.allSatisfy({ (0.25...1.60).contains($0) }) &&
                    meanPurity >= 0.48 && cvIPI <= 0.20 && ampCV <= 0.38 {
                    if hasContext || medConf >= 0.28 || (meanGyro.map { $0 >= 14.0 } ?? false) ||
                        (cvIPI <= 0.14 && ampCV <= 0.25) {
                        qualifies = true
                    }
                }
            } else if k == 3 {
                if ipis.count == 2 && ipis.allSatisfy({ (0.26...1.50).contains($0) }) {
                    if hasContext && meanPurity >= 0.45 && cvIPI <= 0.22 && ampCV <= 0.35 {
                        qualifies = true
                    } else if meanPurity >= 0.58 && cvIPI <= 0.14 && ampCV <= 0.26 &&
                                (medConf >= 0.28 || meanAmp >= 0.10) {
                        qualifies = true
                    }
                }
            } else if k == 2 && hasContext, ipis.count == 1 {
                if (0.30...1.25).contains(ipis[0]) && meanPurity >= 0.55 && ampCV <= 0.25 &&
                    (tFirst - priorEndTime <= 6.0) {
                    qualifies = true
                }
            }

            if qualifies {
                verified.append(contentsOf: bout)
                priorGait = true
                priorEndTime = tLast
            }
        }

        let numSeconds = max(1, Int((Double(n) / sampleRateHz).rounded()))
        var perSecCounts = [Int](repeating: 0, count: numSeconds)
        var perSecPeaks = [[Double]](repeating: [], count: numSeconds)
        for p in verified {
            let secIdx = min(numSeconds - 1, Int(Double(p) / sampleRateHz))
            perSecCounts[secIdx] += 1
            if let tp = peakTimes[p] {
                perSecPeaks[secIdx].append(tp)
            }
        }

        let creditRange: Range<Int> = (includeTrailingEdge || numSeconds != 11) ? (0..<numSeconds) : (2..<10)
        var qualifiedWindows: [WindowCredit] = []
        for secIdx in creditRange {
            let count = perSecCounts[secIdx]
            if count > 0 {
                qualifiedWindows.append(
                    WindowCredit(endSecond: secIdx, steps: Double(count), peakRelativeSeconds: perSecPeaks[secIdx])
                )
            }
        }

        let totalCount: Double
        if latestSecondOnly {
            totalCount = Double(numSeconds == 11 ? perSecCounts[9] : (perSecCounts.last ?? 0))
        } else {
            totalCount = Double(verified.count)
        }
        let steps = max(0, Int(totalCount.rounded()))
        let verifiedTimes = verified.compactMap { peakTimes[$0] }
        var withinBoutIPIs: [Double] = []
        if verifiedTimes.count >= 2 {
            withinBoutIPIs.reserveCapacity(verifiedTimes.count - 1)
            for j in 0..<(verifiedTimes.count - 1) {
                let dt = verifiedTimes[j + 1] - verifiedTimes[j]
                if (0.24...2.0).contains(dt) {
                    withinBoutIPIs.append(dt)
                }
            }
        }
        let cadence = robustCadenceSPM(from: withinBoutIPIs)
        let confSum = verified.reduce(0.0) { $0 + max(0, min(1, periodAt($1).conf)) }
        let confidence = verified.isEmpty ? 0 : min(1, max(0, confSum / Double(verified.count)))
        return Result(
            steps: steps,
            durationSeconds: duration,
            cadenceSPM: cadence,
            confidence: confidence,
            fractionalSteps: totalCount,
            qualifiedWindows: qualifiedWindows,
            verifiedPeakSeconds: verifiedTimes,
            interStepIntervalsSeconds: withinBoutIPIs
        )
    }
}

struct LiveWorkoutStepReading: Equatable {
    let count: Int
    let observedAt: Date
    var sessionCadenceSPM: Int? = nil
    var gaitObservedSeconds: Int = 0
    var deliveredSampleRateHz: Double? = nil
    var exactSessionCadenceSPM: Double? = nil
}

/// The rolling estimator may reclassify overlapping windows. Never credit a
/// previously credited absolute window end, even after a gap or reconnect.
struct LiveGaitCreditLedger {
    private var lastCreditedEnd: UInt32?
    var latestCreditedSecond: UInt32? { lastCreditedEnd }

    mutating func accept(
        _ windows: [LiveGaitPedometer.WindowCredit],
        endingAt end: UInt32,
        bufferSeconds: Int = 11
    ) -> [(second: UInt32, steps: Double, peakRelativeSeconds: [Double])] {
        var accepted: [(second: UInt32, steps: Double, peakRelativeSeconds: [Double])] = []
        let maxIndex = max(0, bufferSeconds - 1)
        let validRange = bufferSeconds == 11 ? (2...10) : (0...maxIndex)
        for window in windows.sorted(by: { $0.endSecond < $1.endSecond }) {
            guard validRange.contains(window.endSecond), window.steps.isFinite, window.steps > 0 else { continue }
            let age = UInt32(maxIndex - window.endSecond)
            guard end >= age else { continue }
            let second = end - age
            guard lastCreditedEnd.map({ second > $0 }) ?? true else { continue }
            accepted.append((second, window.steps, window.peakRelativeSeconds))
            lastCreditedEnd = second
        }
        return accepted
    }

    mutating func accept(_ windows: [LiveGaitPedometer.WindowCredit], endingAt end: UInt32) -> [(second: UInt32, steps: Double)] {
        accept(windows, endingAt: end, bufferSeconds: 11).map { ($0.second, $0.steps) }
    }
}

/// Owns each decoded second exactly once. Gaps reset estimation context.
/// Step-count accounting uses unique per-second ledger credits, while cadence
/// uses continuous sub-sample peak timestamps so 1s integer bin counts never
/// quantize cadence toward 60/120/180/240 SPM.
struct LiveWorkoutStepAccumulator {
    struct GaitRun: Equatable {
        let startUnix: UInt32
        var endUnixInclusive: UInt32
        var estimatedSteps: Double
    }
    private var lastBlock: Gen5IMUBuffer?
    private var highWaterUnix: UInt32?
    private var magnitude: [Double] = []
    private var gyroSpeed: [Double] = []
    private var gyroValid: [Bool] = []
    private var blockSampleCounts: [Int] = []
    private var receipts: [Date] = []
    private var total = 0.0
    private var credits = LiveGaitCreditLedger()
    private(set) var gaitRuns: [GaitRun] = []
    private(set) var omittedCoverageRuns = 0
    private(set) var gaitObservedSeconds = 0
    // Bounded ring of verified within-bout inter-step intervals (seconds) for continuous cadence.
    private var recentIPIs: [Double] = []
    private var lastAcceptedPeakUnix: Double?
    private var latestReceiptDate: Date?
    private var creditedLeadingEdgeForCurrentRun = false

    mutating func interrupt() {
        magnitude.removeAll(keepingCapacity: true)
        gyroSpeed.removeAll(keepingCapacity: true)
        gyroValid.removeAll(keepingCapacity: true)
        blockSampleCounts.removeAll(keepingCapacity: true)
        receipts.removeAll(keepingCapacity: true)
        creditedLeadingEdgeForCurrentRun = false
    }

    mutating func reconnect() {
        interrupt()
        lastBlock = nil
        // Keep the session high-water mark: reconnect replay is not new gait.
    }

    static func deliveredRate(_ receipts: [Date]) -> Double? {
        guard receipts.count == 11, let first = receipts.first, let last = receipts.last,
              zip(receipts.dropFirst(), receipts).allSatisfy({ $0.0 >= $0.1 }) else { return nil }
        let span = last.timeIntervalSince(first)
        guard span.isFinite, span > 0 else { return nil }
        let hz = 1000 / span
        return (50...200).contains(hz) ? hz : nil
    }

    var exactSessionCadenceSPM: Double? {
        guard recentIPIs.count >= 2 else { return nil }
        let spm = LiveGaitPedometer.robustCadenceSPM(from: recentIPIs)
        return (35...240).contains(spm) ? spm : nil
    }

    var sessionCadenceSPM: Int? {
        exactSessionCadenceSPM.map { Int($0.rounded()) }
    }

    private mutating func recordPeakTimestamps(_ relativePeaks: [Double], bufferStartUnix: Double) {
        for rel in relativePeaks {
            let absUnix = bufferStartUnix + rel
            if let prev = lastAcceptedPeakUnix {
                guard absUnix - prev >= 0.20 else { continue }
                let dt = absUnix - prev
                if (0.24...2.0).contains(dt) {
                    if recentIPIs.count >= 512 { recentIPIs.removeFirst() }
                    recentIPIs.append(dt)
                }
            }
            lastAcceptedPeakUnix = absUnix
        }
    }

    private mutating func recordGait(end: UInt32, seconds: Int, steps: Double) {
        guard seconds > 0, steps.isFinite, steps > 0, end >= UInt32(seconds - 1) else { return }
        let start = end - UInt32(seconds - 1)
        if let last = gaitRuns.last, start <= last.endUnixInclusive { return }
        gaitObservedSeconds += seconds
        if let last = gaitRuns.last, UInt64(last.endUnixInclusive) + 1 == UInt64(start) {
            gaitRuns[gaitRuns.count - 1].endUnixInclusive = end
            gaitRuns[gaitRuns.count - 1].estimatedSteps += steps
        } else {
            if gaitRuns.count == 512 {
                gaitRuns.removeFirst()
                omittedCoverageRuns += 1
            }
            gaitRuns.append(GaitRun(startUnix: start, endUnixInclusive: end, estimatedSteps: steps))
        }
    }

    mutating func ingest(_ block: Gen5IMUBuffer, at date: Date) -> LiveWorkoutStepReading? {
        guard block.version == 21, block.accelerationG.count == 3,
              let accelCount = block.accelerationG.first?.count,
              (95...100).contains(accelCount),
              block.accelerationG.allSatisfy({ $0.count == accelCount && $0.allSatisfy(\.isFinite) }) else {
            interrupt()
            return nil
        }
        if let highWaterUnix, block.unix <= highWaterUnix { return nil }
        // A clipped signed ADC vector is not a trustworthy gait waveform.
        // Break continuity without modifying previously credited steps.
        guard block.accelRailSampleCount == 0 else {
            interrupt()
            highWaterUnix = block.unix
            lastBlock = nil
            return nil
        }
        if let previous = lastBlock {
            let subsecDelta = abs(Int(block.rawSubsecond) - Int(previous.rawSubsecond))
            let allowedStartupShift = (previous.accelerationG.first?.count ?? 100) < 100 && subsecDelta <= 655
            if block.unix - previous.unix != 1 || block.recordIndex != previous.recordIndex &+ 1
                || (block.rawSubsecond != previous.rawSubsecond && !allowedStartupShift) {
                interrupt()
            }
        }
        highWaterUnix = block.unix
        lastBlock = block
        latestReceiptDate = date
        let axes = block.accelerationG
        let hasAlignedGyro = block.angularVelocityDPS.count == 3 &&
            block.angularVelocityDPS.allSatisfy { $0.count == accelCount }
        for i in 0..<accelCount {
            let (x, y, z) = (axes[0][i], axes[1][i], axes[2][i])
            magnitude.append(sqrt(x * x + y * y + z * z))
            if hasAlignedGyro {
                let gx = block.angularVelocityDPS[0][i]
                let gy = block.angularVelocityDPS[1][i]
                let gz = block.angularVelocityDPS[2][i]
                if LiveGaitPedometer.isValidGyroSample(gx: gx, gy: gy, gz: gz) {
                    gyroSpeed.append(sqrt(gx * gx + gy * gy + gz * gz))
                    gyroValid.append(true)
                } else {
                    gyroSpeed.append(0)
                    gyroValid.append(false)
                }
            } else {
                gyroSpeed.append(0)
                gyroValid.append(false)
            }
        }
        blockSampleCounts.append(accelCount)
        receipts.append(date)
        if receipts.count > 11 { receipts.removeFirst() }
        while blockSampleCounts.count > 11 {
            let dropCount = blockSampleCounts.removeFirst()
            magnitude.removeFirst(dropCount)
            gyroSpeed.removeFirst(dropCount)
            gyroValid.removeFirst(dropCount)
        }
        guard blockSampleCounts.count == 11 else { return nil }
        guard let delivered = Self.deliveredRate(receipts) else {
            interrupt()
            return nil
        }
        let sampleRate = Double(magnitude.count) / Double(blockSampleCounts.count)
        let bufferStartUnix = Double(block.unix) - Double(blockSampleCounts.count - 1)
        let recentContext = lastAcceptedPeakUnix.map { (bufferStartUnix - $0) <= 8.0 } ?? false
        let estimate = LiveGaitPedometer.estimate(
            magnitude: magnitude,
            gyroSpeedDPS: gyroSpeed,
            gyroValid: gyroValid,
            sampleRateHz: sampleRate,
            recentGaitContext: recentContext
        )
        if !creditedLeadingEdgeForCurrentRun {
            let priorCredited = credits.latestCreditedSecond
            for rp in estimate.verifiedPeakSeconds where rp < 2.0 {
                let secOffset = UInt32(max(0, min(1, Int(floor(rp)))))
                let startUnixU32 = UInt32(max(0, Int(bufferStartUnix.rounded())))
                let secUnix = startUnixU32 &+ secOffset
                guard priorCredited.map({ secUnix > $0 }) ?? true else { continue }
                let absUnix = bufferStartUnix + rp
                if let prev = lastAcceptedPeakUnix, absUnix - prev < 0.20 {
                    continue
                }
                recordPeakTimestamps([rp], bufferStartUnix: bufferStartUnix)
                total += 1.0
            }
            creditedLeadingEdgeForCurrentRun = true
        }
        for credit in credits.accept(estimate.qualifiedWindows, endingAt: block.unix, bufferSeconds: 11) {
            recordGait(end: credit.second, seconds: 1, steps: credit.steps)
            recordPeakTimestamps(credit.peakRelativeSeconds, bufferStartUnix: bufferStartUnix)
            total += credit.steps
        }
        return LiveWorkoutStepReading(
            count: Int(total.rounded()),
            observedAt: date,
            sessionCadenceSPM: sessionCadenceSPM,
            gaitObservedSeconds: gaitObservedSeconds,
            deliveredSampleRateHz: delivered,
            exactSessionCadenceSPM: exactSessionCadenceSPM
        )
    }

    /// Flushes any uncredited trailing seconds buffered at workout end without
    /// double-counting previously credited timestamps.
    mutating func finalize(at date: Date = Date()) -> LiveWorkoutStepReading {
        let effectiveDate = date
        if blockSampleCounts.count >= 3, let endBlock = lastBlock {
            let numSeconds = blockSampleCounts.count
            let sampleRate = Double(magnitude.count) / Double(numSeconds)
            let bufferStartUnix = Double(endBlock.unix) - Double(numSeconds - 1)
            let recentContext = lastAcceptedPeakUnix.map { (bufferStartUnix - $0) <= 8.0 } ?? false
            let estimate = LiveGaitPedometer.estimate(
                magnitude: magnitude,
                gyroSpeedDPS: gyroSpeed,
                gyroValid: gyroValid,
                sampleRateHz: sampleRate,
                recentGaitContext: recentContext,
                includeTrailingEdge: true
            )
            for credit in credits.accept(estimate.qualifiedWindows, endingAt: endBlock.unix, bufferSeconds: numSeconds) {
                recordGait(end: credit.second, seconds: 1, steps: credit.steps)
                recordPeakTimestamps(credit.peakRelativeSeconds, bufferStartUnix: bufferStartUnix)
                total += credit.steps
            }
        }
        interrupt()
        return LiveWorkoutStepReading(
            count: Int(total.rounded()),
            observedAt: effectiveDate,
            sessionCadenceSPM: sessionCadenceSPM,
            gaitObservedSeconds: gaitObservedSeconds,
            deliveredSampleRateHz: nil,
            exactSessionCadenceSPM: exactSessionCadenceSPM
        )
    }
}

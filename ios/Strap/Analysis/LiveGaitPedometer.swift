import Foundation

/// Cadence-adaptive, 6-axis-aware high-rate gait pedometer.
///
/// Replaces the fixed `lag/fs >= 0.9` stride-halving heuristic (which halved
/// slow-to-moderate walking cadences < 67 SPM and dropped half of valid gait
/// windows) with rotation-invariant bandpass acceleration peak detection,
/// stride-disambiguated autocorrelation cadence estimation, adaptive refractory
/// and prominence gating, and invalid-gyroscope-rail exclusion.
///
/// This is an optional 50–100 Hz IMU cross-check, NOT a replacement for the
/// band's decoded historical V18 step counter and NOT a 1 Hz step estimator.
enum LiveGaitPedometer {
    static let gyroRailThresholdDPS = 1999.9

    struct WindowCredit: Equatable {
        // Relative second index inside the analyzed buffer (0..<numSeconds).
        let endSecond: Int
        let steps: Double
    }

    struct Result: Equatable {
        let steps: Int
        let durationSeconds: Double
        let cadenceSPM: Double
        let confidence: Double
        var fractionalSteps: Double = 0
        var qualifiedWindows: [WindowCredit] = []
    }

    static func isValidGyroSample(gx: Double, gy: Double, gz: Double) -> Bool {
        gx.isFinite && gy.isFinite && gz.isFinite &&
            abs(gx) < gyroRailThresholdDPS &&
            abs(gy) < gyroRailThresholdDPS &&
            abs(gz) < gyroRailThresholdDPS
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

    /// Sliding 4-second autocorrelation period estimator (downsampled to ~50 Hz),
    /// with positive half-lag stride disambiguation and 5-second median smoothing.
    static func estimateLocalPeriods(
        signal: [Double],
        sampleRateHz: Double
    ) -> [(periodSeconds: Double?, confidence: Double)] {
        let block = max(1, Int((sampleRateHz / 50.0).rounded()))
        let fs = sampleRateHz / Double(block)
        var downsampled: [Double] = []
        downsampled.reserveCapacity(signal.count / block)
        for start in stride(from: 0, to: signal.count - block + 1, by: block) {
            var sum = 0.0
            for j in start..<(start + block) { sum += signal[j] }
            downsampled.append(sum / Double(block))
        }
        let win = Int(4.0 * fs)
        let hop = max(1, Int(fs.rounded()))
        guard downsampled.count >= win else { return [] }

        var raw: [(period: Double?, conf: Double)] = []
        for start in stride(from: 0, through: downsampled.count - win, by: hop) {
            let slice = Array(downsampled[start..<(start + win)])
            let mean = slice.reduce(0, +) / Double(slice.count)
            let centered = slice.map { $0 - mean }
            let sd = sqrt(centered.reduce(0.0) { $0 + $1 * $1 } / Double(centered.count))
            guard sd >= 0.03 else {
                raw.append((nil, 0))
                continue
            }
            let lo = max(2, Int(0.28 * fs))
            let hi = min(Int(1.40 * fs), centered.count - Int(0.4 * fs) - 1)
            guard hi > lo + 2 else {
                raw.append((nil, 0))
                continue
            }
            let ac = (lo - 1...hi + 1).map { correlation(centered, lag: $0) }
            var candidates: [(lag: Int, ac: Double)] = []
            for lag in lo...hi {
                let idx = lag - lo + 1
                if ac[idx] >= ac[idx - 1] && ac[idx] >= ac[idx + 1] && ac[idx] > 0.20 {
                    candidates.append((lag, ac[idx]))
                }
            }
            guard let best = candidates.map(\.ac).max(),
                  let chosen = candidates.first(where: { $0.ac >= 0.80 * best }) else {
                raw.append((nil, 0))
                continue
            }
            let half = chosen.lag / 2
            let halfAC = half >= lo ? correlation(centered, lag: half) : -1.0
            // Only halve when the half-lag itself exhibits positive step-to-step periodicity,
            // or when the period exceeds 1.25s (< 48 SPM) with non-negative half-lag correlation.
            let isStride = (half >= lo && halfAC >= 0.15) ||
                (Double(chosen.lag) / fs > 1.25 && halfAC > 0.0)
            let stepLag = isStride ? Double(chosen.lag) / 2.0 : Double(chosen.lag)
            let conf = (isStride && halfAC > 0) ? min(chosen.ac, halfAC) : chosen.ac
            raw.append((stepLag / fs, conf))
        }

        // Median-smooth confident periods over +/- 2s neighborhood to suppress single-window subharmonic jumps.
        return raw.indices.map { i in
            let lo = max(0, i - 2)
            let hi = min(raw.count - 1, i + 2)
            let neighbors = (lo...hi).compactMap { j -> Double? in
                guard let p = raw[j].period, raw[j].conf >= 0.25 else { return nil }
                return p
            }.sorted()
            if !neighbors.isEmpty {
                return (neighbors[neighbors.count / 2], raw[i].conf)
            }
            return (raw[i].period, raw[i].conf)
        }
    }

    /// Takes raw accelerometer magnitude in g. A minimum 4-second buffer and
    /// sustained rhythmic gait bout (>= 6 steps, >= 3.5s) reject isolated wrist motion.
    static func estimate(magnitude: [Double], sampleRateHz: Double, latestSecondOnly: Bool = false) -> Result {
        estimate(magnitude: magnitude, gyroSpeedDPS: nil, gyroValid: nil,
                 sampleRateHz: sampleRateHz, latestSecondOnly: latestSecondOnly)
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
    /// and valid (non-rail) gyroscope angular speed to reject passive/tremor noise.
    static func estimate(
        accelerationG: [[Double]],
        angularVelocityDPS: [[Double]]?,
        sampleRateHz: Double,
        latestSecondOnly: Bool = false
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

        return estimate(magnitude: magnitude, gyroSpeedDPS: gyroSpeed, gyroValid: gyroValid,
                        sampleRateHz: sampleRateHz, latestSecondOnly: latestSecondOnly)
    }

    static func estimate(
        magnitude: [Double],
        gyroSpeedDPS: [Double]?,
        gyroValid: [Bool]?,
        sampleRateHz: Double,
        latestSecondOnly: Bool = false
    ) -> Result {
        guard sampleRateHz.isFinite, (20...200).contains(sampleRateHz),
              magnitude.count >= Int(sampleRateHz * 4),
              magnitude.allSatisfy({ $0.isFinite }) else {
            return Result(steps: 0, durationSeconds: 0, cadenceSPM: 0, confidence: 0)
        }

        let n = magnitude.count
        let duration = Double(n) / sampleRateHz
        let fast = centeredMean(magnitude, halfWindow: max(1, Int((0.07 * sampleRateHz).rounded())))
        let slow = centeredMean(magnitude, halfWindow: max(1, Int((0.60 * sampleRateHz).rounded())))
        var sig = [Double](repeating: 0, count: n)
        for i in 0..<n { sig[i] = fast[i] - slow[i] }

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
        for i in 0..<n { prefixSq[i + 1] = prefixSq[i] + sig[i] * sig[i] }

        let useGyroGate: Bool
        var prefixGyro: [Double] = []
        var prefixValidGyro: [Int] = []
        if let gyroSpeedDPS, let gyroValid,
           gyroSpeedDPS.count == n, gyroValid.count == n,
           (0..<n).contains(where: { gyroValid[$0] && gyroSpeedDPS[$0] > 0 }) {
            useGyroGate = true
            prefixGyro = [Double](repeating: 0, count: n + 1)
            prefixValidGyro = [Int](repeating: 0, count: n + 1)
            for i in 0..<n {
                prefixGyro[i + 1] = prefixGyro[i] + (gyroValid[i] ? gyroSpeedDPS[i] : 0)
                prefixValidGyro[i + 1] = prefixValidGyro[i] + (gyroValid[i] ? 1 : 0)
            }
        } else {
            useGyroGate = false
        }

        let halfRMS = max(1, Int(sampleRateHz.rounded()))
        var rawPeaks: [Int] = []
        for i in 1..<(n - 1) {
            guard sig[i] > sig[i - 1], sig[i] >= sig[i + 1] else { continue }
            let lo = max(0, i - halfRMS)
            let hi = min(n, i + halfRMS + 1)
            let rms = sqrt((prefixSq[hi] - prefixSq[lo]) / Double(hi - lo))
            guard rms >= 0.035, sig[i] >= max(0.04, 0.40 * rms) else { continue }
            if useGyroGate {
                let validCount = prefixValidGyro[hi] - prefixValidGyro[lo]
                if validCount > 0 {
                    let gMean = (prefixGyro[hi] - prefixGyro[lo]) / Double(validCount)
                    guard gMean >= 12.0 else { continue }
                }
            }
            rawPeaks.append(i)
        }

        // Cadence-adaptive non-maximum suppression (largest peaks first).
        let sortedRaw = rawPeaks.sorted { sig[$0] > sig[$1] }
        var kept: [Int] = []
        kept.reserveCapacity(sortedRaw.count)
        for p in sortedRaw {
            let tLocal = periodAt(p).period
            let minDist = Int((max(0.28, 0.45 * (tLocal ?? 0.72)) * sampleRateHz).rounded())
            var conflict = false
            for k in kept {
                let tk = periodAt(k).period
                let minDistK = Int((max(0.28, 0.45 * (tk ?? 0.72)) * sampleRateHz).rounded())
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

        // Local valley prominence filter.
        let maxLook = Int((1.2 * sampleRateHz).rounded())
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
            let lo = max(0, p - halfRMS)
            let hi = min(n, p + halfRMS + 1)
            let rms = sqrt((prefixSq[hi] - prefixSq[lo]) / Double(hi - lo))
            if prom >= max(0.045, 0.45 * rms) {
                promPeaks.append(p)
            }
        }

        // Rhythmic bout gate: group peaks <= 2.2s apart; require >= 6 steps, >= 3.5s, and periodicity.
        var bouts: [[Int]] = []
        for p in promPeaks {
            if let last = bouts.last?.last, Double(p - last) / sampleRateHz <= 2.2 {
                bouts[bouts.count - 1].append(p)
            } else {
                bouts.append([p])
            }
        }

        var verified: [Int] = []
        for bout in bouts {
            guard bout.count >= 6, let first = bout.first, let last = bout.last,
                  Double(last - first) / sampleRateHz >= 3.5 else { continue }
            let confs = bout.map { periodAt($0).conf }.sorted()
            let medConf = confs[confs.count / 2]
            var ipis: [Double] = []
            ipis.reserveCapacity(bout.count - 1)
            for j in 0..<(bout.count - 1) {
                ipis.append(Double(bout[j + 1] - bout[j]) / sampleRateHz)
            }
            let meanIPI = ipis.reduce(0, +) / Double(ipis.count)
            let sdIPI = sqrt(ipis.reduce(0.0) { $0 + ($1 - meanIPI) * ($1 - meanIPI) } / Double(ipis.count))
            let cvIPI = meanIPI > 0 ? sdIPI / meanIPI : 1.0
            if medConf >= 0.22 || cvIPI <= 0.30 {
                verified.append(contentsOf: bout)
            }
        }

        let numSeconds = max(1, Int((Double(n) / sampleRateHz).rounded()))
        var perSecCounts = [Int](repeating: 0, count: numSeconds)
        for p in verified {
            let secIdx = min(numSeconds - 1, Int(Double(p) / sampleRateHz))
            perSecCounts[secIdx] += 1
        }

        let creditRange: Range<Int> = numSeconds == 11 ? (2..<10) : (0..<numSeconds)
        var qualifiedWindows: [WindowCredit] = []
        for secIdx in creditRange {
            let count = perSecCounts[secIdx]
            if count > 0 {
                qualifiedWindows.append(WindowCredit(endSecond: secIdx, steps: Double(count)))
            }
        }

        let totalCount: Double
        if latestSecondOnly {
            totalCount = Double(numSeconds == 11 ? perSecCounts[9] : (perSecCounts.last ?? 0))
        } else {
            totalCount = Double(verified.count)
        }
        let steps = max(0, Int(totalCount.rounded()))
        let confSum = verified.reduce(0.0) { $0 + max(0, min(1, periodAt($1).conf)) }
        let confidence = verified.isEmpty ? 0 : min(1, max(0, confSum / Double(verified.count)))
        return Result(
            steps: steps,
            durationSeconds: duration,
            cadenceSPM: duration > 0 ? Double(steps) * 60.0 / duration : 0,
            confidence: confidence,
            fractionalSteps: totalCount,
            qualifiedWindows: qualifiedWindows
        )
    }
}

struct LiveWorkoutStepReading: Equatable {
    let count: Int
    let observedAt: Date
    var sessionCadenceSPM: Int? = nil
    var gaitObservedSeconds: Int = 0
    var deliveredSampleRateHz: Double? = nil
}

/// The rolling estimator may reclassify overlapping windows. Never credit a
/// previously credited absolute window end, even after a gap or reconnect.
struct LiveGaitCreditLedger {
    private var lastCreditedEnd: UInt32?

    mutating func accept(_ windows: [LiveGaitPedometer.WindowCredit], endingAt end: UInt32) -> [(second: UInt32, steps: Double)] {
        var accepted: [(second: UInt32, steps: Double)] = []
        // Live buffers contain eleven one-second blocks; interior seconds 2...9
        // carry >=1s right lookahead while legacy callers may emit 3...10.
        for window in windows.sorted(by: { $0.endSecond < $1.endSecond }) {
            guard (2...10).contains(window.endSecond), window.steps.isFinite, window.steps > 0 else { continue }
            let age = UInt32(10 - window.endSecond)
            guard end >= age else { continue }
            let second = end - age
            guard lastCreditedEnd.map({ second > $0 }) ?? true else { continue }
            accepted.append((second, window.steps))
            lastCreditedEnd = second
        }
        return accepted
    }
}

/// Owns each decoded second exactly once. Gaps reset estimation context.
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
    // Bounded histogram of observed positive gait cadence (1 SPM bins).
    private var cadenceHistogram: [Int: Int] = [:]

    mutating func interrupt() {
        magnitude.removeAll(keepingCapacity: true)
        gyroSpeed.removeAll(keepingCapacity: true)
        gyroValid.removeAll(keepingCapacity: true)
        blockSampleCounts.removeAll(keepingCapacity: true)
        receipts.removeAll(keepingCapacity: true)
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
        // Ten inter-block intervals, each associated with 100 samples.
        let hz = 1000 / span
        return (50...200).contains(hz) ? hz : nil
    }

    var sessionCadenceSPM: Int? {
        let count = cadenceHistogram.values.reduce(0, +)
        guard count >= 180 else { return nil }
        var running = 0
        for key in cadenceHistogram.keys.sorted() {
            running += cadenceHistogram[key, default: 0]
            if running >= (count + 1) / 2 { return key }
        }
        return nil
    }

    private mutating func recordGait(end: UInt32, seconds: Int, steps: Double) {
        guard seconds > 0, steps.isFinite, steps > 0, end >= UInt32(seconds - 1) else { return }
        let start = end - UInt32(seconds - 1)
        // Counting intervals are disjoint even after pause/reconnect.
        if let last = gaitRuns.last, start <= last.endUnixInclusive { return }
        gaitObservedSeconds += seconds
        let spm = Int((steps * 60 / Double(seconds)).rounded())
        if (60...240).contains(spm) { cadenceHistogram[spm, default: 0] += seconds }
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
        // Delivery duty is a separate gate, not the device's ADC rate.
        // No resampling of delayed frames or fabricated missing steps.
        guard let delivered = Self.deliveredRate(receipts) else {
            interrupt()
            return nil
        }
        let sampleRate = Double(magnitude.count) / Double(blockSampleCounts.count)
        let estimate = LiveGaitPedometer.estimate(
            magnitude: magnitude,
            gyroSpeedDPS: gyroSpeed,
            gyroValid: gyroValid,
            sampleRateHz: sampleRate
        )
        for credit in credits.accept(estimate.qualifiedWindows, endingAt: block.unix) {
            recordGait(end: credit.second, seconds: 1, steps: credit.steps)
            total += credit.steps
        }
        return LiveWorkoutStepReading(count: Int(total.rounded()), observedAt: date,
            sessionCadenceSPM: sessionCadenceSPM, gaitObservedSeconds: gaitObservedSeconds,
            deliveredSampleRateHz: delivered)
    }
}

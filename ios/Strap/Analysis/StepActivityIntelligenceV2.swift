import Foundation

/// Shadow-mode Step Intelligence & Automatic Activity V2 research candidates.
///
/// Unvalidated candidates remain strictly isolated here and never feed production
/// health tiles, daily step ledgers, workout auto-saves, or band commands.
/// HR-assisted activity confirmation explicitly reports `.unavailable` when
/// simultaneous heart-rate evidence is absent (never fabricated from IMU).
enum StepActivityIntelligenceV2 {
    enum MovementClass: String, Codable, Equatable {
        case stationary
        case nonGaitHandMotion = "non_gait_hand_motion"
        case walking
        case running
    }

    enum HRConfirmationStatus: String, Codable, Equatable {
        case unavailable
        case notElevated = "not_elevated"
        case confirmed
    }

    struct ShadowStepComparison: Equatable {
        let adaptivePeakSteps: Int
        let spectralSteps: Int
        let complementary6AxisSteps: Int
        let excludedGyroRailSamples: Int
    }

    struct ActivitySummary: Equatable {
        let movementClass: MovementClass
        let hrConfirmation: HRConfirmationStatus
        let durationSeconds: Double
        let activeMotionSeconds: Int
        let periodicGaitSeconds: Int
        let onsetUnix: UInt32?
        let terminationUnix: UInt32?
        let estimatedSteps: Int
        let medianCadenceSPM: Double?
        let ipiCV: Double?
        let meanDynamicRMSG: Double
        let meanGyroSpeedDPS: Double
    }

    /// Shadow candidate 1: Spectral DFT step estimator in [0.65, 3.30] Hz (39–198 SPM).
    /// Useful as an independent frequency-domain cross-check against peak counting.
    static func spectralEstimate(magnitude: [Double], sampleRateHz: Double) -> Int {
        guard sampleRateHz.isFinite, (20...200).contains(sampleRateHz),
              magnitude.count >= Int(sampleRateHz * 5),
              magnitude.allSatisfy(\.isFinite) else { return 0 }
        let block = max(1, Int((sampleRateHz / 25.0).rounded()))
        let fs = sampleRateHz / Double(block)
        var raw: [Double] = []
        for s in stride(from: 0, to: magnitude.count - block + 1, by: block) {
            var sum = 0.0
            for j in s..<(s + block) { sum += magnitude[j] }
            raw.append(sum / Double(block))
        }
        let fast = LiveGaitPedometer.centeredMean(raw, halfWindow: max(1, Int((0.06 * fs).rounded())))
        let slow = LiveGaitPedometer.centeredMean(raw, halfWindow: max(1, Int((0.60 * fs).rounded())))
        let filt = zip(fast, slow).map { $0 - $1 }
        let win = Int((5.0 * fs).rounded())
        let hop = max(1, Int(fs.rounded()))
        guard filt.count >= win else { return 0 }

        var freqs: [Double] = []
        var f = 0.65
        while f <= 3.3001 { freqs.append(f); f += 0.05 }

        var total = 0.0
        var run = 0
        var runSteps = 0.0
        for start in stride(from: 0, through: filt.count - win, by: hop) {
            let slice = Array(filt[start..<(start + win)])
            let mean = slice.reduce(0, +) / Double(slice.count)
            let c = slice.map { $0 - mean }
            let energy = c.reduce(0.0) { $0 + $1 * $1 }
            let sd = sqrt(energy / Double(c.count))
            guard sd >= 0.035, energy > 1e-9 else {
                if run >= 4 { total += runSteps }
                run = 0
                runSteps = 0
                continue
            }
            var bestF = 0.0, bestP = 0.0
            for freq in freqs {
                let w = 2.0 * Double.pi * freq / fs
                var sv = 0.0, cv = 0.0
                for i in c.indices {
                    let angle = w * Double(i)
                    sv += c[i] * sin(angle)
                    cv += c[i] * cos(angle)
                }
                let p = (sv * sv + cv * cv) * 2.0 / (Double(c.count) * energy)
                if p > bestP {
                    bestP = p
                    bestF = freq
                }
            }
            if bestP >= (run > 0 ? 0.20 : 0.30) {
                run += 1
                runSteps += bestF * (Double(hop) / fs)
            } else {
                if run >= 4 { total += runSteps }
                run = 0
                runSteps = 0
            }
        }
        if run >= 4 { total += runSteps }
        return max(0, Int(total.rounded()))
    }

    /// Shadow candidate 2: 6-axis complementary gravity separation (Mahony-style).
    /// Kept in shadow mode because sustained pure wrist rotation without translation
    /// introduces small gravity-tracking lag artifacts.
    static func complementaryVerticalAcceleration(
        ax: [Double], ay: [Double], az: [Double],
        gx: [Double], gy: [Double], gz: [Double],
        gyroValid: [Bool], sampleRateHz: Double
    ) -> [Double] {
        let n = min(ax.count, min(ay.count, min(az.count, min(gx.count, min(gy.count, min(gz.count, gyroValid.count))))))
        guard n > 0, sampleRateHz > 0 else { return [] }
        let dt = 1.0 / sampleRateHz
        let d2r = Double.pi / 180.0
        let initCount = min(10, n)
        var ghx = ax.prefix(initCount).reduce(0, +) / Double(initCount)
        var ghy = ay.prefix(initCount).reduce(0, +) / Double(initCount)
        var ghz = az.prefix(initCount).reduce(0, +) / Double(initCount)
        let initNorm = sqrt(ghx * ghx + ghy * ghy + ghz * ghz)
        if initNorm > 1e-6 { ghx /= initNorm; ghy /= initNorm; ghz /= initNorm }

        var vert = [Double](repeating: 0, count: n)
        for i in 0..<n {
            if i > 0 && gyroValid[i] {
                let wx = gx[i] * d2r * dt
                let wy = gy[i] * d2r * dt
                let wz = gz[i] * d2r * dt
                let cx = wy * ghz - wz * ghy
                let cy = wz * ghx - wx * ghz
                let cz = wx * ghy - wy * ghx
                ghx -= cx; ghy -= cy; ghz -= cz
            }
            let am = sqrt(ax[i] * ax[i] + ay[i] * ay[i] + az[i] * az[i])
            if (0.6...1.5).contains(am) {
                let alpha = abs(am - 1.0) < 0.15 ? 0.03 : 0.01
                ghx = (1.0 - alpha) * ghx + alpha * (ax[i] / am)
                ghy = (1.0 - alpha) * ghy + alpha * (ay[i] / am)
                ghz = (1.0 - alpha) * ghz + alpha * (az[i] / am)
            }
            let gn = sqrt(ghx * ghx + ghy * ghy + ghz * ghz)
            if gn > 1e-6 { ghx /= gn; ghy /= gn; ghz /= gn }
            let dx = ax[i] - ghx
            let dy = ay[i] - ghy
            let dz = az[i] - ghz
            vert[i] = dx * ghx + dy * ghy + dz * ghz
        }
        return vert
    }

    static func compareAlgorithms(blocks: [Gen5IMUBuffer]) -> ShadowStepComparison {
        var ax: [Double] = [], ay: [Double] = [], az: [Double] = []
        var gx: [Double] = [], gy: [Double] = [], gz: [Double] = []
        var mag: [Double] = [], gyroSpeed: [Double] = [], gyroValid: [Bool] = []
        var railCount = 0

        for block in blocks where block.version == 21 && block.accelerationG.count == 3 {
            let ac = block.accelerationG[0].count
            guard (95...100).contains(ac),
                  block.accelerationG.allSatisfy({ $0.count == ac && $0.allSatisfy(\.isFinite) }) else { continue }
            let hasGyro = block.angularVelocityDPS.count == 3 &&
                block.angularVelocityDPS.allSatisfy { $0.count == ac }
            for i in 0..<ac {
                let x = block.accelerationG[0][i]
                let y = block.accelerationG[1][i]
                let z = block.accelerationG[2][i]
                ax.append(x); ay.append(y); az.append(z)
                mag.append(sqrt(x * x + y * y + z * z))
                if hasGyro {
                    let vx = block.angularVelocityDPS[0][i]
                    let vy = block.angularVelocityDPS[1][i]
                    let vz = block.angularVelocityDPS[2][i]
                    gx.append(vx); gy.append(vy); gz.append(vz)
                    if LiveGaitPedometer.isValidGyroSample(gx: vx, gy: vy, gz: vz) {
                        gyroSpeed.append(sqrt(vx * vx + vy * vy + vz * vz))
                        gyroValid.append(true)
                    } else {
                        railCount += 1
                        gyroSpeed.append(0)
                        gyroValid.append(false)
                    }
                } else {
                    gx.append(0); gy.append(0); gz.append(0)
                    gyroSpeed.append(0); gyroValid.append(false)
                }
            }
        }
        guard !blocks.isEmpty, mag.count >= 400 else {
            return ShadowStepComparison(adaptivePeakSteps: 0, spectralSteps: 0,
                                        complementary6AxisSteps: 0, excludedGyroRailSamples: railCount)
        }
        let fs = Double(mag.count) / Double(blocks.count)
        let adaptive = LiveGaitPedometer.estimate(magnitude: mag, gyroSpeedDPS: gyroSpeed,
                                                  gyroValid: gyroValid, sampleRateHz: fs)
        let spectral = spectralEstimate(magnitude: mag, sampleRateHz: fs)
        let vert = complementaryVerticalAcceleration(ax: ax, ay: ay, az: az, gx: gx, gy: gy, gz: gz,
                                                   gyroValid: gyroValid, sampleRateHz: fs)
        let comp = LiveGaitPedometer.estimate(magnitude: vert, gyroSpeedDPS: gyroSpeed,
                                              gyroValid: gyroValid, sampleRateHz: fs)
        return ShadowStepComparison(adaptivePeakSteps: adaptive.steps,
                                    spectralSteps: spectral,
                                    complementary6AxisSteps: comp.steps,
                                    excludedGyroRailSamples: railCount)
    }

    /// Shadow 100 Hz activity classification separating stationary, non-gait random hand motion,
    /// walking, and running. HR confirmation stays `.unavailable` unless simultaneous HR is supplied.
    static func classifyActivity(
        blocks: [Gen5IMUBuffer],
        liveHeartRateBPM: [Int: Int] = [:],
        baselineHeartRateBPM: Double? = nil
    ) -> ActivitySummary {
        let ordered = blocks.filter {
            $0.version == 21 && $0.accelerationG.count == 3 &&
                ($0.accelerationG.first.map { (95...100).contains($0.count) } ?? false)
        }.sorted { $0.unix < $1.unix }

        guard !ordered.isEmpty else {
            return ActivitySummary(movementClass: .stationary, hrConfirmation: .unavailable,
                                   durationSeconds: 0, activeMotionSeconds: 0, periodicGaitSeconds: 0,
                                   onsetUnix: nil, terminationUnix: nil, estimatedSteps: 0,
                                   medianCadenceSPM: nil, ipiCV: nil, meanDynamicRMSG: 0, meanGyroSpeedDPS: 0)
        }

        var mag: [Double] = []
        var gyroSpeed: [Double] = []
        var gyroValid: [Bool] = []
        var blockUnix: [UInt32] = []
        for b in ordered {
            let ac = b.accelerationG[0].count
            let hasGyro = b.angularVelocityDPS.count == 3 && b.angularVelocityDPS.allSatisfy { $0.count == ac }
            blockUnix.append(b.unix)
            for i in 0..<ac {
                let x = b.accelerationG[0][i], y = b.accelerationG[1][i], z = b.accelerationG[2][i]
                mag.append(sqrt(x * x + y * y + z * z))
                if hasGyro {
                    let vx = b.angularVelocityDPS[0][i], vy = b.angularVelocityDPS[1][i], vz = b.angularVelocityDPS[2][i]
                    if LiveGaitPedometer.isValidGyroSample(gx: vx, gy: vy, gz: vz) {
                        gyroSpeed.append(sqrt(vx * vx + vy * vy + vz * vz))
                        gyroValid.append(true)
                    } else {
                        gyroSpeed.append(0); gyroValid.append(false)
                    }
                } else {
                    gyroSpeed.append(0); gyroValid.append(false)
                }
            }
        }

        let fs = Double(mag.count) / Double(ordered.count)
        let fast = LiveGaitPedometer.centeredMean(mag, halfWindow: max(1, Int((0.07 * fs).rounded())))
        let slow = LiveGaitPedometer.centeredMean(mag, halfWindow: max(1, Int((0.60 * fs).rounded())))
        let sig = zip(fast, slow).map { $0 - $1 }
        let perSec = LiveGaitPedometer.estimateLocalPeriods(signal: sig, sampleRateHz: fs)

        var activeSecs = 0
        var onsetUnix: UInt32?
        var terminationUnix: UInt32?
        var rmsValues: [Double] = []
        var gyroMeans: [Double] = []
        var offset = 0
        for b in ordered {
            let ac = b.accelerationG[0].count
            let sl = Array(sig[offset..<(offset + ac)])
            let rms = sqrt(sl.reduce(0.0) { $0 + $1 * $1 } / Double(ac))
            rmsValues.append(rms)
            var gSum = 0.0, gCnt = 0
            for j in offset..<(offset + ac) where gyroValid[j] {
                gSum += gyroSpeed[j]; gCnt += 1
            }
            if gCnt > 0 { gyroMeans.append(gSum / Double(gCnt)) }
            if rms >= 0.035 {
                activeSecs += 1
                if onsetUnix == nil { onsetUnix = b.unix }
                terminationUnix = b.unix
            }
            offset += ac
        }

        let periodicSecs = perSec.filter { $0.periodSeconds != nil && $0.confidence >= 0.25 }.count
        let ped = LiveGaitPedometer.estimate(magnitude: mag, gyroSpeedDPS: gyroSpeed,
                                             gyroValid: gyroValid, sampleRateHz: fs)
        let spms = perSec.compactMap { row -> Double? in
            guard let p = row.periodSeconds, p > 0, row.confidence >= 0.22 else { return nil }
            return 60.0 / p
        }.sorted()
        let medianCadence = spms.isEmpty ? nil : spms[spms.count / 2]

        let movementClass: MovementClass
        if activeSecs == 0 || Double(activeSecs) / Double(ordered.count) < 0.15 && ped.steps == 0 {
            movementClass = .stationary
        } else if ped.steps >= 6 && (periodicSecs >= 3 || Double(periodicSecs) / Double(max(1, perSec.count)) >= 0.30) {
            let cad = medianCadence ?? ped.cadenceSPM
            movementClass = cad >= 140.0 ? .running : .walking
        } else {
            movementClass = .nonGaitHandMotion
        }

        let pairedHRs = ordered.compactMap { liveHeartRateBPM[Int($0.unix)] }.filter { (35...220).contains($0) }
        let hrConfirmation: HRConfirmationStatus
        if pairedHRs.count < max(3, ordered.count / 4) {
            hrConfirmation = .unavailable
        } else {
            let floor = max(100.0, (baselineHeartRateBPM ?? 80.0) + 20.0)
            let elevated = pairedHRs.filter { Double($0) >= floor }.count
            hrConfirmation = Double(elevated) / Double(pairedHRs.count) >= 0.5 ? .confirmed : .notElevated
        }

        return ActivitySummary(
            movementClass: movementClass,
            hrConfirmation: hrConfirmation,
            durationSeconds: Double(ordered.count),
            activeMotionSeconds: activeSecs,
            periodicGaitSeconds: periodicSecs,
            onsetUnix: onsetUnix,
            terminationUnix: terminationUnix,
            estimatedSteps: ped.steps,
            medianCadenceSPM: medianCadence,
            ipiCV: nil,
            meanDynamicRMSG: rmsValues.isEmpty ? 0 : rmsValues.reduce(0, +) / Double(rmsValues.count),
            meanGyroSpeedDPS: gyroMeans.isEmpty ? 0 : gyroMeans.reduce(0, +) / Double(gyroMeans.count)
        )
    }
}

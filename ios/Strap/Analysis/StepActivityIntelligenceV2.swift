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
        case uncertain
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
        var classificationConfidence: Double = 0
        var verticalRMSG: Double = 0
        var jerkRMSG: Double = 0
        var peakImpactG: Double = 0
        var unloadFraction: Double = 0
        var meanRunScore: Double = 0
    }

    private static func linearRamp(_ x: Double, lo: Double, hi: Double) -> Double {
        guard hi > lo else { return 0 }
        return min(1.0, max(0.0, (x - lo) / (hi - lo)))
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
        guard !blocks.isEmpty, mag.count >= 250 else {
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

    /// Shadow 100 Hz activity classification separating stationary, non-gait hand motion,
    /// walking, running, and uncertain overlap states using multi-feature biomechanics
    /// (dynamic RMS, vertical accel RMS, jerk RMS, impact p95, flight unload fraction,
    /// IPI cadence with transition hysteresis, and optional live HR confirmation).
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
                                   medianCadenceSPM: nil, ipiCV: nil, meanDynamicRMSG: 0, meanGyroSpeedDPS: 0,
                                   classificationConfidence: 0.95)
        }

        var ax: [Double] = [], ay: [Double] = [], az: [Double] = []
        var mag: [Double] = [], gyroSpeed: [Double] = [], gyroValid: [Bool] = []
        for b in ordered {
            let ac = b.accelerationG[0].count
            let hasGyro = b.angularVelocityDPS.count == 3 && b.angularVelocityDPS.allSatisfy { $0.count == ac }
            for i in 0..<ac {
                let x = b.accelerationG[0][i], y = b.accelerationG[1][i], z = b.accelerationG[2][i]
                ax.append(x); ay.append(y); az.append(z)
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

        let n = mag.count
        let fs = Double(n) / Double(ordered.count)
        let halfSlow = max(1, Int((0.60 * fs).rounded()))
        let slowX = LiveGaitPedometer.centeredMean(ax, halfWindow: halfSlow)
        let slowY = LiveGaitPedometer.centeredMean(ay, halfWindow: halfSlow)
        let slowZ = LiveGaitPedometer.centeredMean(az, halfWindow: halfSlow)
        let slowMag = LiveGaitPedometer.centeredMean(mag, halfWindow: halfSlow)
        let fastMag = LiveGaitPedometer.centeredMean(mag, halfWindow: max(1, Int((0.07 * fs).rounded())))
        let sig = zip(fastMag, slowMag).map { $0 - $1 }
        let broad = zip(mag, slowMag).map { $0 - $1 }

        var vert = [Double](repeating: 0, count: n)
        var jerk = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let gn = sqrt(slowX[i] * slowX[i] + slowY[i] * slowY[i] + slowZ[i] * slowZ[i])
            if gn > 1e-6 {
                vert[i] = ((ax[i] - slowX[i]) * slowX[i] +
                           (ay[i] - slowY[i]) * slowY[i] +
                           (az[i] - slowZ[i]) * slowZ[i]) / gn
            }
            if i > 0 {
                let jx = (ax[i] - ax[i - 1]) * fs
                let jy = (ay[i] - ay[i - 1]) * fs
                let jz = (az[i] - az[i - 1]) * fs
                jerk[i] = sqrt(jx * jx + jy * jy + jz * jz)
            }
        }

        let perSec = LiveGaitPedometer.estimateLocalPeriods(signal: sig, sampleRateHz: fs)
        var activeSecs = 0
        var onsetUnix: UInt32?
        var terminationUnix: UInt32?
        var rmsValues: [Double] = []
        var gyroMeans: [Double] = []
        var offset = 0
        for b in ordered {
            let ac = b.accelerationG[0].count
            var sq = 0.0
            for j in offset..<(offset + ac) { sq += sig[j] * sig[j] }
            let rms = sqrt(sq / Double(ac))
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

        let ipis = ped.interStepIntervalsSeconds
        let ipiCV: Double?
        if ipis.count >= 2 {
            let mu = ipis.reduce(0, +) / Double(ipis.count)
            let sd = sqrt(ipis.reduce(0.0) { $0 + ($1 - mu) * ($1 - mu) } / Double(ipis.count))
            ipiCV = mu > 0 ? sd / mu : nil
        } else {
            ipiCV = nil
        }
        let medianCadence: Double? = ped.cadenceSPM > 0 ? ped.cadenceSPM : nil

        // Simultaneous HR evaluation: NEVER fabricated when missing.
        let pairedHRs = ordered.compactMap { liveHeartRateBPM[Int($0.unix)] }.filter { (35...220).contains($0) }
        let hrConfirmation: HRConfirmationStatus
        var hrDeltaScore = 0.0
        if pairedHRs.count < max(3, ordered.count / 4) {
            hrConfirmation = .unavailable
        } else {
            let base = baselineHeartRateBPM ?? 75.0
            let floor = max(100.0, base + 20.0)
            let elevated = pairedHRs.filter { Double($0) >= floor }.count
            hrConfirmation = Double(elevated) / Double(pairedHRs.count) >= 0.5 ? .confirmed : .notElevated
            let meanHR = Double(pairedHRs.reduce(0, +)) / Double(pairedHRs.count)
            if meanHR >= base + 55.0 || meanHR >= 152.0 {
                hrDeltaScore = 0.10
            } else if meanHR < floor {
                hrDeltaScore = -0.08
            }
        }

        // Biomechanical features over 2s overlapping gait windows
        let peaksT = ped.verifiedPeakSeconds
        var winScores: [Double] = []
        var vertList: [Double] = [], jerkList: [Double] = [], peak95List: [Double] = [], unloadList: [Double] = []
        if !peaksT.isEmpty {
            let durS = Int(Double(n) / fs)
            let maxStart = max(0, durS - 2)
            for ws in 0...maxStart {
                let loT = Double(ws), hiT = loT + 2.0
                guard peaksT.contains(where: { $0 >= loT && $0 < hiT }) else { continue }
                let i0 = max(0, Int(loT * fs))
                let i1 = min(n, Int(hiT * fs))
                guard i1 > i0 + 10 else { continue }
                let cnt = i1 - i0
                var bSq = 0.0, vSq = 0.0, jSq = 0.0, unld = 0
                var devs: [Double] = []
                devs.reserveCapacity(cnt)
                for k in i0..<i1 {
                    bSq += broad[k] * broad[k]
                    vSq += vert[k] * vert[k]
                    if k > 0 { jSq += jerk[k] * jerk[k] }
                    if mag[k] < 0.72 { unld += 1 }
                    devs.append(abs(mag[k] - 1.0))
                }
                devs.sort()
                let dynRMS = sqrt(bSq / Double(cnt))
                let vertRMS = sqrt(vSq / Double(cnt))
                let jRMS = sqrt(jSq / Double(max(1, cnt - 1)))
                let p95 = devs[min(devs.count - 1, Int(0.95 * Double(cnt)))]
                let unldFrac = Double(unld) / Double(cnt)

                var wIPIs: [Double] = []
                for idx in 0..<max(0, peaksT.count - 1) {
                    if peaksT[idx] >= loT - 0.5 && peaksT[idx] <= hiT + 0.5 {
                        let dt = peaksT[idx + 1] - peaksT[idx]
                        if (0.24...2.0).contains(dt) { wIPIs.append(dt) }
                    }
                }
                let localCad = wIPIs.isEmpty ? ped.cadenceSPM : LiveGaitPedometer.robustCadenceSPM(from: wIPIs)

                let sDyn = linearRamp(dynRMS, lo: 0.24, hi: 0.42)
                let sVert = linearRamp(vertRMS, lo: 0.22, hi: 0.42)
                let sJrk = linearRamp(jRMS, lo: 7.0, hi: 15.0)
                let sPk = linearRamp(p95, lo: 0.72, hi: 1.25)
                let sUn = linearRamp(unldFrac, lo: 0.06, hi: 0.16)
                let sCad = linearRamp(localCad, lo: 125.0, hi: 178.0)

                let pBio = 0.24 * sDyn + 0.20 * sVert + 0.22 * sJrk + 0.14 * sPk + 0.20 * sUn
                let pRun = min(1.0, max(0.0, 0.85 * pBio + 0.15 * sCad + hrDeltaScore))
                winScores.append(pRun)
                vertList.append(vertRMS); jerkList.append(jRMS); peak95List.append(p95); unloadList.append(unldFrac)
            }
        }

        // Transition hysteresis state machine (prevents single-window boundary flickering)
        var hystState: MovementClass?
        var hiStreak = 0
        var loStreak = 0
        var hystVotes: [MovementClass] = []
        for pr in winScores {
            if hystState == nil {
                hystState = pr >= 0.60 ? .running : (pr <= 0.38 ? .walking : .uncertain)
            } else if hystState == .walking {
                if pr >= 0.60 {
                    hiStreak += 1
                    if hiStreak >= 3 { hystState = .running; hiStreak = 0 }
                } else {
                    hiStreak = 0
                }
            } else if hystState == .running {
                if pr <= 0.38 {
                    loStreak += 1
                    if loStreak >= 3 { hystState = .walking; loStreak = 0 }
                } else {
                    loStreak = 0
                }
            } else {
                if pr >= 0.60 {
                    hiStreak += 1; loStreak = 0
                    if hiStreak >= 2 { hystState = .running; hiStreak = 0 }
                } else if pr <= 0.38 {
                    loStreak += 1; hiStreak = 0
                    if loStreak >= 2 { hystState = .walking; loStreak = 0 }
                } else {
                    hiStreak = 0; loStreak = 0
                }
            }
            if let s = hystState { hystVotes.append(s) }
        }

        let meanGyro = gyroMeans.isEmpty ? 0 : gyroMeans.reduce(0, +) / Double(gyroMeans.count)
        let meanRunScore = winScores.isEmpty ? 0 : winScores.reduce(0, +) / Double(winScores.count)
        let movementClass: MovementClass
        let classConf: Double

        if activeSecs == 0 || (Double(activeSecs) / Double(ordered.count) < 0.10 && meanGyro < 10.0 && ped.steps == 0) {
            movementClass = .stationary
            classConf = 0.95
        } else if ped.steps >= 2 && !hystVotes.isEmpty {
            let runFrac = Double(hystVotes.filter { $0 == .running }.count) / Double(hystVotes.count)
            let walkFrac = Double(hystVotes.filter { $0 == .walking }.count) / Double(hystVotes.count)
            if runFrac >= 0.60 && meanRunScore >= 0.56 {
                movementClass = .running
                classConf = min(0.98, 0.55 + (meanRunScore - 0.50) * 0.90)
            } else if walkFrac >= 0.60 && meanRunScore <= 0.42 {
                movementClass = .walking
                classConf = min(0.98, 0.55 + (0.50 - meanRunScore) * 0.90)
            } else {
                movementClass = .uncertain
                classConf = max(0.30, min(0.54, 0.55 - abs(meanRunScore - 0.50)))
            }
        } else if ped.steps >= 2 {
            movementClass = .walking
            classConf = 0.65
        } else {
            movementClass = .nonGaitHandMotion
            classConf = 0.85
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
            ipiCV: ipiCV,
            meanDynamicRMSG: rmsValues.isEmpty ? 0 : rmsValues.reduce(0, +) / Double(rmsValues.count),
            meanGyroSpeedDPS: meanGyro,
            classificationConfidence: classConf,
            verticalRMSG: vertList.isEmpty ? 0 : vertList.reduce(0, +) / Double(vertList.count),
            jerkRMSG: jerkList.isEmpty ? 0 : jerkList.reduce(0, +) / Double(jerkList.count),
            peakImpactG: peak95List.isEmpty ? 0 : peak95List.reduce(0, +) / Double(peak95List.count),
            unloadFraction: unloadList.isEmpty ? 0 : unloadList.reduce(0, +) / Double(unloadList.count),
            meanRunScore: meanRunScore
        )
    }
}

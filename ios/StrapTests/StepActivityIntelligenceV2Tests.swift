import XCTest
@testable import Strap

final class StepActivityIntelligenceV2Tests: XCTestCase {
    private func syntheticWalkBlocks(
        count: Int,
        cadenceSPM: Double,
        startUnix: UInt32 = 1_800_000_000,
        startup95And99Samples: Bool = false,
        injectStartupGyroRail: Bool = false,
        accelAmp: Double = 0.20,
        gyroAmp: Double = 90.0,
        asym: Double = 0.06
    ) -> [Gen5IMUBuffer] {
        let freq = cadenceSPM / 60.0
        var blocks: [Gen5IMUBuffer] = []
        for s in 0..<count {
            let n: Int
            if startup95And99Samples && s == 0 {
                n = 95
            } else if startup95And99Samples && s == 1 {
                n = 99
            } else {
                n = 100
            }
            let subsec: UInt16 = (startup95And99Samples && s == 0) ? 15073 : 15400
            let ax = (0..<n).map { i in
                let t = Double(s) + Double(i) / 100.0
                return 0.94 + accelAmp * sin(2 * Double.pi * freq * t) + asym * sin(2 * Double.pi * (freq / 2.0) * t)
            }
            let ay = (0..<n).map { i in
                let t = Double(s) + Double(i) / 100.0
                return 0.35 + 0.12 * sin(2 * Double.pi * (freq / 2.0) * t)
            }
            let az = (0..<n).map { i in
                let t = Double(s) + Double(i) / 100.0
                return 0.08 * cos(2 * Double.pi * (freq / 2.0) * t)
            }
            var gx = (0..<n).map { i in
                let t = Double(s) + Double(i) / 100.0
                return (gyroAmp * 0.33) * sin(2 * Double.pi * (freq / 2.0) * t)
            }
            var gy = [Double](repeating: 10.0, count: n)
            var gz = (0..<n).map { i in
                let t = Double(s) + Double(i) / 100.0
                return gyroAmp * sin(2 * Double.pi * freq * t)
            }
            if injectStartupGyroRail && s == 0 {
                for r in 0..<min(4, n) {
                    gx[r] = -2000.0
                    gy[r] = -2000.0
                    gz[r] = -2000.0
                }
            }
            blocks.append(Gen5IMUBuffer(
                version: 21,
                recordIndex: UInt32(100 + s),
                unix: startUnix + UInt32(s),
                rawSubsecond: subsec,
                accelerationG: [ax, ay, az],
                angularVelocityDPS: [gx, gy, gz]
            ))
        }
        return blocks
    }

    private func biomechBlocks(
        seconds: Int,
        cadenceSPM: Double,
        mode: String,
        startUnix: UInt32 = 1_800_000_000
    ) -> [Gen5IMUBuffer] {
        let freq = cadenceSPM / 60.0
        var blocks: [Gen5IMUBuffer] = []
        for s in 0..<seconds {
            var ax: [Double] = [], ay: [Double] = [], az: [Double] = []
            var gx: [Double] = [], gy: [Double] = [], gz: [Double] = []
            for i in 0..<100 {
                let t = Double(s) + Double(i) / 100.0
                let rawPhase = t * freq
                let phase = rawPhase - floor(rawPhase)
                if mode == "walk" {
                    let impulse = 0.28 * exp(-0.5 * pow((phase - 0.2) / 0.14, 2)) -
                        0.14 * exp(-0.5 * pow((phase - 0.65) / 0.18, 2))
                    ax.append(0.92 + impulse + 0.06 * sin(Double.pi * freq * t))
                    ay.append(0.36 + 0.10 * sin(Double.pi * freq * t))
                    az.append(0.06 * cos(Double.pi * freq * t))
                    gx.append(35.0 * sin(Double.pi * freq * t))
                    gy.append(15.0)
                    gz.append(95.0 * sin(2 * Double.pi * freq * t))
                } else if mode == "run" {
                    let unload = -0.58 * exp(-0.5 * pow((phase - 0.18) / 0.13, 2))
                    let impact = 1.45 * exp(-0.5 * pow((phase - 0.52) / 0.065, 2))
                    ax.append(0.90 + unload + impact)
                    ay.append(0.28 + 0.35 * sin(2 * Double.pi * freq * t))
                    az.append(0.22 * cos(Double.pi * freq * t))
                    gx.append(65.0 * sin(Double.pi * freq * t))
                    gy.append(25.0)
                    gz.append(190.0 * sin(2 * Double.pi * freq * t))
                } else {
                    let unload = -0.44 * exp(-0.5 * pow((phase - 0.18) / 0.13, 2))
                    let impact = 1.15 * exp(-0.5 * pow((phase - 0.52) / 0.07, 2))
                    ax.append(0.91 + unload + impact)
                    ay.append(0.30 + 0.28 * sin(2 * Double.pi * freq * t))
                    az.append(0.16 * cos(Double.pi * freq * t))
                    gx.append(52.0 * sin(Double.pi * freq * t))
                    gy.append(20.0)
                    gz.append(145.0 * sin(2 * Double.pi * freq * t))
                }
            }
            blocks.append(Gen5IMUBuffer(
                version: 21,
                recordIndex: UInt32(200 + s),
                unix: startUnix + UInt32(s),
                rawSubsecond: 15400,
                accelerationG: [ax, ay, az],
                angularVelocityDPS: [gx, gy, gz]
            ))
        }
        return blocks
    }

    private func shortBoutArrays(numSteps: Int, cadenceSPM: Double = 105.0, preGait: Bool = false) -> (mag: [Double], gyro: [Double], valid: [Bool]) {
        let fs = 100.0
        let n = 2000
        let period = 60.0 / cadenceSPM
        var mag = [Double](repeating: 1.0, count: n)
        var gs = [Double](repeating: 1.5, count: n)
        let gv = [Bool](repeating: true, count: n)
        var timestamps: [Double] = []
        if preGait {
            let pre = (0..<8).map { 0.6 + Double($0) * period }
            timestamps.append(contentsOf: pre)
            let resumeStart = (pre.last ?? 4.5) + 3.2
            timestamps.append(contentsOf: (0..<numSteps).map { resumeStart + Double($0) * period })
        } else {
            timestamps.append(contentsOf: (0..<numSteps).map { 5.0 + Double($0) * period })
        }
        for ts in timestamps {
            let center = Int((ts * fs).rounded())
            for k in max(0, center - 25)..<min(n, center + 26) {
                let dt = Double(k - center) / fs
                mag[k] += 0.24 * exp(-0.5 * pow(dt / 0.08, 2)) - 0.05 * exp(-0.5 * pow((dt - 0.16) / 0.10, 2))
                gs[k] = max(gs[k], 75.0 * exp(-0.5 * pow(dt / 0.15, 2)))
            }
        }
        return (mag, gs, gv)
    }

    func testCadenceSweep40To220SPMAndQuantizationFreeStreamingCadence() {
        let cadences = [40.0, 50.0, 67.0, 83.0, 97.0, 113.0, 137.0, 153.0, 167.0, 173.0, 185.0, 197.0, 210.0, 220.0]
        var totalCadErr = 0.0
        for spm in cadences {
            let blocks = syntheticWalkBlocks(count: 60, cadenceSPM: spm)
            var mag: [Double] = [], gs: [Double] = [], gv: [Bool] = []
            for b in blocks {
                for i in 0..<b.accelerationG[0].count {
                    let x = b.accelerationG[0][i], y = b.accelerationG[1][i], z = b.accelerationG[2][i]
                    mag.append(sqrt(x * x + y * y + z * z))
                    let vx = b.angularVelocityDPS[0][i], vz = b.angularVelocityDPS[2][i]
                    gs.append(sqrt(vx * vx + vz * vz))
                    gv.append(true)
                }
            }
            let res = LiveGaitPedometer.estimate(magnitude: mag, gyroSpeedDPS: gs, gyroValid: gv, sampleRateHz: 100.0)
            let stepErrPct = abs(Double(res.steps) - spm) / spm * 100.0
            XCTAssertLessThanOrEqual(stepErrPct, 2.0, "Step error exceeded 2% at \(spm) SPM: got \(res.steps)")
            let cadErr = abs(res.cadenceSPM - spm)
            XCTAssertLessThanOrEqual(cadErr, 2.0, "Cadence MAE > 2 at \(spm) SPM: got \(res.cadenceSPM)")
            totalCadErr += cadErr
        }
        XCTAssertLessThanOrEqual(totalCadErr / Double(cadences.count), 1.0)

        // Streaming accumulator must use continuous peak IPIs rather than 60/120/180/240 bins.
        for spm in [67.0, 83.0, 97.0, 113.0, 137.0, 153.0, 167.0, 173.0, 185.0, 197.0] {
            let blocks = syntheticWalkBlocks(count: 35, cadenceSPM: spm)
            var acc = LiveWorkoutStepAccumulator()
            let t0 = Date(timeIntervalSince1970: 1_800_000_000)
            for (idx, b) in blocks.enumerated() {
                _ = acc.ingest(b, at: t0.addingTimeInterval(Double(idx)))
            }
            let fin = acc.finalize(at: t0.addingTimeInterval(35))
            let exact = fin.exactSessionCadenceSPM ?? -1
            XCTAssertLessThanOrEqual(abs(exact - spm), 2.0, "Streaming cadence \(spm) got \(exact)")
        }
    }

    func testShortWalkingBoutsOneToSixStepsAndRetrospectiveContext() {
        for k in [1, 2] {
            let s = shortBoutArrays(numSteps: k, preGait: false)
            XCTAssertEqual(LiveGaitPedometer.estimate(magnitude: s.mag, gyroSpeedDPS: s.gyro, gyroValid: s.valid, sampleRateHz: 100.0).steps, 0)
        }
        for k in [3, 4, 5, 6] {
            let s = shortBoutArrays(numSteps: k, preGait: false)
            XCTAssertEqual(LiveGaitPedometer.estimate(magnitude: s.mag, gyroSpeedDPS: s.gyro, gyroValid: s.valid, sampleRateHz: 100.0).steps, k)
        }
        let sCtx = shortBoutArrays(numSteps: 2, preGait: true)
        XCTAssertEqual(LiveGaitPedometer.estimate(magnitude: sCtx.mag, gyroSpeedDPS: sCtx.gyro, gyroValid: sCtx.valid, sampleRateHz: 100.0).steps, 10)
    }

    func testRestrictedArmScenariosAndNonGaitArtifactRejection() {
        let scenarios: [(String, Double, Double, Bool)] = [
            ("shopping_trolley", 0.11, 4.0, true),
            ("holding_smartphone", 0.13, 6.5, true),
            ("carrying_bags", 0.14, 7.5, true),
            ("hands_in_pockets", 0.16, 9.0, true),
            ("treadmill_rails", 0.10, 2.5, true),
            ("minimal_arm_swing", 0.12, 8.0, true),
            ("holding_water_bottle", 0.13, 6.0, true),
            ("missing_gyro", 0.18, 0.0, false)
        ]
        for (label, amp, gamp, hasGyro) in scenarios {
            let blocks = syntheticWalkBlocks(count: 30, cadenceSPM: 105.0, accelAmp: amp, gyroAmp: gamp, asym: 0.02)
            var mag: [Double] = [], gs: [Double] = [], gv: [Bool] = []
            for b in blocks {
                for i in 0..<b.accelerationG[0].count {
                    let x = b.accelerationG[0][i], y = b.accelerationG[1][i], z = b.accelerationG[2][i]
                    mag.append(sqrt(x * x + y * y + z * z))
                    let vx = b.angularVelocityDPS[0][i], vz = b.angularVelocityDPS[2][i]
                    gs.append(hasGyro ? sqrt(vx * vx + vz * vz) : 0.0)
                    gv.append(hasGyro)
                }
            }
            let res = LiveGaitPedometer.estimate(magnitude: mag, gyroSpeedDPS: gs, gyroValid: gv, sampleRateHz: 100.0)
            let errPct = abs(Double(res.steps) - 52.0) / 52.0 * 100.0
            XCTAssertLessThanOrEqual(errPct, 2.0, "\(label) failed: got \(res.steps)/52")
        }

        // Vehicle vibration (8.3 Hz + 14.1 Hz buzz + bumps) with low gyro -> 0 steps.
        let vehMag = (0..<3000).map { i -> Double in
            let bump = (i % 413) < 100 ? 0.4 * exp(-pow(Double((i % 413) - 50), 2) / 8.0) : 0.0
            return 1.0 + 0.09 * sin(2 * Double.pi * 8.3 * Double(i) / 100.0) +
                0.07 * cos(2 * Double.pi * 14.1 * Double(i) / 100.0) + bump
        }
        let vehGs = [Double](repeating: 3.5, count: 3000)
        XCTAssertEqual(LiveGaitPedometer.estimate(magnitude: vehMag, gyroSpeedDPS: vehGs, gyroValid: [Bool](repeating: true, count: 3000), sampleRateHz: 100.0).steps, 0)

        // Keyboard typing high-frequency taps -> 0 steps.
        let typMag: [Double] = (0..<3000).map { (i: Int) -> Double in
            let tap: Double = (i % 11 == 0) ? 0.14 : 0.005 * sin(Double(i))
            return 1.0 + tap
        }
        let typGs = [Double](repeating: 5.0, count: 3000)
        XCTAssertEqual(LiveGaitPedometer.estimate(magnitude: typMag, gyroSpeedDPS: typGs, gyroValid: [Bool](repeating: true, count: 3000), sampleRateHz: 100.0).steps, 0)

        // Pure rotation + stationary + short hand shake -> 0 steps.
        let zero = [Double](repeating: 0, count: 4000)
        let one = [Double](repeating: 1.0, count: 4000)
        XCTAssertEqual(LiveGaitPedometer.estimate(magnitude: one, sampleRateHz: 100).steps, 0)
        let rotAx = (0..<4000).map { cos(0.7 * sin(2 * Double.pi * 0.8 * (Double($0) / 100.0))) }
        let rotAy = (0..<4000).map { sin(0.7 * sin(2 * Double.pi * 0.8 * (Double($0) / 100.0))) }
        let rotAz = [Double](repeating: 0.05, count: 4000)
        let rotGz = (0..<4000).map { 200.0 * cos(2 * Double.pi * 0.8 * (Double($0) / 100.0)) }
        XCTAssertEqual(LiveGaitPedometer.estimate(accelerationG: [rotAx, rotAy, rotAz], angularVelocityDPS: [zero, zero, rotGz], sampleRateHz: 100).steps, 0)
        let burstMag = (0..<3000).map { i in (1000..<1150).contains(i) ? 1.0 + 0.35 * sin(Double(i) / 5.0) : 1.0 }
        XCTAssertEqual(LiveGaitPedometer.estimate(magnitude: burstMag, sampleRateHz: 100).steps, 0)
    }

    func testGyroStartupRailExclusion95To99SamplesAndFinalizeNoLoss() throws {
        let blocks = syntheticWalkBlocks(
            count: 30,
            cadenceSPM: 108.0,
            startup95And99Samples: true,
            injectStartupGyroRail: true
        )
        let comparison = StepActivityIntelligenceV2.compareAlgorithms(blocks: blocks)
        XCTAssertEqual(comparison.excludedGyroRailSamples, 4)

        var accumulator = LiveWorkoutStepAccumulator()
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        var lastReading: LiveWorkoutStepReading?
        for (idx, block) in blocks.enumerated() {
            if let reading = accumulator.ingest(block, at: baseDate.addingTimeInterval(Double(idx))) {
                lastReading = reading
            }
        }
        let preCount = try XCTUnwrap(lastReading).count
        // Replay duplicate after reconnect must not add steps.
        accumulator.reconnect()
        XCTAssertNil(accumulator.ingest(blocks[20], at: baseDate.addingTimeInterval(31)))

        // Append 5 more valid seconds and finalize() to flush trailing steps cleanly without double counting.
        let tail = syntheticWalkBlocks(count: 5, cadenceSPM: 108.0, startUnix: 1_800_000_030)
        for (idx, b) in tail.enumerated() {
            _ = accumulator.ingest(b, at: baseDate.addingTimeInterval(32.0 + Double(idx)))
        }
        let fin = accumulator.finalize(at: baseDate.addingTimeInterval(37.0))
        XCTAssertGreaterThan(fin.count, preCount)
        let finAgain = accumulator.finalize(at: baseDate.addingTimeInterval(38.0))
        XCTAssertEqual(finAgain.count, fin.count)
        XCTAssertFalse(LiveGaitPedometer.isValidGyroSample(gx: -2000.0, gy: -2000.0, gz: -2000.0))
        XCTAssertTrue(LiveGaitPedometer.isValidGyroSample(gx: 120.0, gy: -45.0, gz: 88.0))
    }

    func testShadowClassifierOverlappingWalkRunUncertainHysteresisAndHR() {
        for spm in [120.0, 150.0, 170.0] {
            let walk = biomechBlocks(seconds: 20, cadenceSPM: spm, mode: "walk", startUnix: 1000)
            let imuOnly = StepActivityIntelligenceV2.classifyActivity(blocks: walk)
            XCTAssertEqual(imuOnly.movementClass, .walking, "walk@\(spm) runScore=\(imuOnly.meanRunScore)")
            XCTAssertEqual(imuOnly.hrConfirmation, .unavailable)
            XCTAssertGreaterThanOrEqual(imuOnly.classificationConfidence, 0.70)
        }
        for spm in [120.0, 140.0, 160.0] {
            let run = biomechBlocks(seconds: 20, cadenceSPM: spm, mode: "run", startUnix: 1000)
            let summary = StepActivityIntelligenceV2.classifyActivity(blocks: run)
            XCTAssertEqual(summary.movementClass, .running, "run@\(spm) runScore=\(summary.meanRunScore)")
            XCTAssertGreaterThanOrEqual(summary.classificationConfidence, 0.70)
        }
        let ambig = biomechBlocks(seconds: 20, cadenceSPM: 148.0, mode: "ambig", startUnix: 1000)
        let ambigSummary = StepActivityIntelligenceV2.classifyActivity(blocks: ambig)
        XCTAssertEqual(ambigSummary.movementClass, .uncertain, "ambig runScore=\(ambigSummary.meanRunScore)")
        XCTAssertLessThan(ambigSummary.classificationConfidence, 0.60)

        var hrMap: [Int: Int] = [:]
        for u in 1000..<1020 { hrMap[u] = 145 }
        let hrConfirmed = StepActivityIntelligenceV2.classifyActivity(
            blocks: biomechBlocks(seconds: 20, cadenceSPM: 120.0, mode: "walk", startUnix: 1000),
            liveHeartRateBPM: hrMap,
            baselineHeartRateBPM: 65.0
        )
        XCTAssertEqual(hrConfirmed.hrConfirmation, .confirmed)

        var erraticBlocks: [Gen5IMUBuffer] = []
        for s in 0..<20 {
            let isBurst = (s == 2 || s == 5 || s == 9 || s == 13 || s == 17)
            let ax = (0..<100).map { i in 1.0 + (isBurst ? 0.35 * sin(Double(i) * 0.18) : 0.002) }
            let zero = [Double](repeating: 0, count: 100)
            let gz = (0..<100).map { i in isBurst ? 140.0 * cos(Double(i) * 0.18) : 1.0 }
            erraticBlocks.append(Gen5IMUBuffer(
                version: 21, recordIndex: UInt32(s), unix: UInt32(2000 + s),
                rawSubsecond: 0, accelerationG: [ax, zero, zero], angularVelocityDPS: [zero, zero, gz]
            ))
        }
        let erratic = StepActivityIntelligenceV2.classifyActivity(blocks: erraticBlocks)
        XCTAssertEqual(erratic.movementClass, .nonGaitHandMotion)
        XCTAssertEqual(erratic.estimatedSteps, 0)
    }

    func testCrossLanguageSwiftPythonNumericalParityOnSharedFixtures() {
        // Exact reference outputs verified against Python `whoop.step_intelligence_v2`:
        // 30s@67->34(67.1037), 30s@97->48(97.2038), 30s@137->68(137.4291), 30s@173->86(173.2913)
        let expected: [(Double, Int, Double)] = [
            (67.0, 34, 67.1037),
            (97.0, 48, 97.2038),
            (137.0, 68, 137.4291),
            (173.0, 86, 173.2913)
        ]
        for (spm, expSteps, expCad) in expected {
            let blocks = syntheticWalkBlocks(count: 30, cadenceSPM: spm)
            var mag: [Double] = [], gs: [Double] = [], gv: [Bool] = []
            for b in blocks {
                for i in 0..<b.accelerationG[0].count {
                    let x = b.accelerationG[0][i], y = b.accelerationG[1][i], z = b.accelerationG[2][i]
                    mag.append(sqrt(x * x + y * y + z * z))
                    let vx = b.angularVelocityDPS[0][i], vz = b.angularVelocityDPS[2][i]
                    gs.append(sqrt(vx * vx + vz * vz))
                    gv.append(true)
                }
            }
            let res = LiveGaitPedometer.estimate(magnitude: mag, gyroSpeedDPS: gs, gyroValid: gv, sampleRateHz: 100.0)
            XCTAssertEqual(res.steps, expSteps, "Swift/Python parity mismatch on steps for \(spm)")
            XCTAssertEqual(res.cadenceSPM, expCad, accuracy: 0.05, "Swift/Python parity mismatch on cadence for \(spm)")
        }

        let clsWalk = StepActivityIntelligenceV2.classifyActivity(blocks: biomechBlocks(seconds: 20, cadenceSPM: 150.0, mode: "walk"))
        XCTAssertEqual(clsWalk.movementClass, .walking)
        XCTAssertEqual(clsWalk.estimatedSteps, 50)
        XCTAssertEqual(clsWalk.meanRunScore, 0.0717, accuracy: 0.01)

        let clsRun = StepActivityIntelligenceV2.classifyActivity(blocks: biomechBlocks(seconds: 20, cadenceSPM: 150.0, mode: "run"))
        XCTAssertEqual(clsRun.movementClass, .running)
        XCTAssertEqual(clsRun.estimatedSteps, 50)
        XCTAssertEqual(clsRun.meanRunScore, 0.9208, accuracy: 0.01)
    }
}

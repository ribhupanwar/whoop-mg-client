import XCTest
@testable import Strap

final class StepActivityIntelligenceV2Tests: XCTestCase {
    private func syntheticWalkBlocks(
        count: Int,
        cadenceSPM: Double,
        startUnix: UInt32 = 1_800_000_000,
        startup99Samples: Bool = false,
        injectStartupGyroRail: Bool = false
    ) -> [Gen5IMUBuffer] {
        let freq = cadenceSPM / 60.0
        var blocks: [Gen5IMUBuffer] = []
        for s in 0..<count {
            let n = (startup99Samples && s < 2) ? 99 : 100
            let subsec: UInt16 = (startup99Samples && s == 0) ? 15073 : 15400
            let ax = (0..<n).map { i in
                let t = Double(s) + Double(i) / 100.0
                return 0.94 + 0.20 * sin(2 * Double.pi * freq * t) + 0.06 * sin(2 * Double.pi * (freq / 2.0) * t)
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
                return 30.0 * sin(2 * Double.pi * (freq / 2.0) * t)
            }
            var gy = [Double](repeating: 10.0, count: n)
            var gz = (0..<n).map { i in
                let t = Double(s) + Double(i) / 100.0
                return 90.0 * sin(2 * Double.pi * freq * t)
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

    func testSlowAndBriskAsymmetricCadencesStayWithinTwoPercent() {
        for spm in [65.0, 100.0, 120.0, 160.0, 180.0] {
            let blocks = syntheticWalkBlocks(count: 60, cadenceSPM: spm)
            let comparison = StepActivityIntelligenceV2.compareAlgorithms(blocks: blocks)
            let expected = Int(spm)
            let errorPct = abs(Double(comparison.adaptivePeakSteps - expected)) / Double(expected) * 100.0
            XCTAssertLessThanOrEqual(errorPct, 2.0, "Cadence \(spm) exceeded 2% error: got \(comparison.adaptivePeakSteps)")
        }
    }

    func testGyroStartupRailExclusionAndNinetyNineSampleStartupBlocks() throws {
        let blocks = syntheticWalkBlocks(
            count: 30,
            cadenceSPM: 68.0,
            startup99Samples: true,
            injectStartupGyroRail: true
        )
        let comparison = StepActivityIntelligenceV2.compareAlgorithms(blocks: blocks)
        XCTAssertEqual(comparison.excludedGyroRailSamples, 4)
        XCTAssertEqual(comparison.adaptivePeakSteps, 34, accuracy: 2)

        var accumulator = LiveWorkoutStepAccumulator()
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        var lastReading: LiveWorkoutStepReading?
        for (idx, block) in blocks.enumerated() {
            if let reading = accumulator.ingest(block, at: baseDate.addingTimeInterval(Double(idx))) {
                lastReading = reading
            }
        }
        let finalReading = try XCTUnwrap(lastReading)
        XCTAssertGreaterThanOrEqual(finalReading.count, 29)
        XCTAssertLessThanOrEqual(finalReading.count, 35)
        XCTAssertFalse(LiveGaitPedometer.isValidGyroSample(gx: -2000.0, gy: -2000.0, gz: -2000.0))
        XCTAssertTrue(LiveGaitPedometer.isValidGyroSample(gx: 120.0, gy: -45.0, gz: 88.0))
    }

    func testStationaryPureRotationAndShortHandShakesProduceZeroFalseSteps() {
        // 1. Stationary wrist
        let zero = [Double](repeating: 0, count: 4000)
        let one = [Double](repeating: 1.0, count: 4000)
        XCTAssertEqual(LiveGaitPedometer.estimate(magnitude: one, sampleRateHz: 100).steps, 0)

        // 2. Pure wrist rotation without translation (magnitude remains ~1g)
        let rotAx = (0..<4000).map { cos(0.7 * sin(2 * Double.pi * 0.8 * (Double($0) / 100.0))) }
        let rotAy = (0..<4000).map { sin(0.7 * sin(2 * Double.pi * 0.8 * (Double($0) / 100.0))) }
        let rotAz = [Double](repeating: 0.05, count: 4000)
        let rotGz = (0..<4000).map { 200.0 * cos(2 * Double.pi * 0.8 * (Double($0) / 100.0)) }
        let rotResult = LiveGaitPedometer.estimate(
            accelerationG: [rotAx, rotAy, rotAz],
            angularVelocityDPS: [zero, zero, rotGz],
            sampleRateHz: 100
        )
        XCTAssertEqual(rotResult.steps, 0)

        // 3. Short 1.5s hand-shake burst inside 30s stationary
        let burstMag = (0..<3000).map { i -> Double in
            (1000..<1150).contains(i) ? 1.0 + 0.35 * sin(Double(i) / 5.0) : 1.0
        }
        XCTAssertEqual(LiveGaitPedometer.estimate(magnitude: burstMag, sampleRateHz: 100).steps, 0)
    }

    func testShadowActivityClassifierSeparatesWalkingAndNonGaitAndGuardsHRConfirmation() {
        let walkBlocks = syntheticWalkBlocks(count: 30, cadenceSPM: 112.0, startUnix: 1000)
        let imuOnly = StepActivityIntelligenceV2.classifyActivity(blocks: walkBlocks)
        XCTAssertEqual(imuOnly.movementClass, .walking)
        XCTAssertEqual(imuOnly.hrConfirmation, .unavailable)
        XCTAssertEqual(imuOnly.onsetUnix, 1000)
        XCTAssertEqual(imuOnly.terminationUnix, 1029)

        var hrMap: [Int: Int] = [:]
        for u in 1000..<1030 { hrMap[u] = 132 }
        let hrConfirmed = StepActivityIntelligenceV2.classifyActivity(
            blocks: walkBlocks,
            liveHeartRateBPM: hrMap,
            baselineHeartRateBPM: 68.0
        )
        XCTAssertEqual(hrConfirmed.movementClass, .walking)
        XCTAssertEqual(hrConfirmed.hrConfirmation, .confirmed)

        // Erratic non-periodic hand gestures: high RMS / gyro in brief bursts, non-periodic
        var erraticBlocks: [Gen5IMUBuffer] = []
        for s in 0..<20 {
            let isBurst = (s == 4 || s == 11)
            let ax = (0..<100).map { i in 1.0 + (isBurst ? 0.3 * sin(Double(i) * 0.7) : 0.002) }
            let zero = [Double](repeating: 0, count: 100)
            let gz = [Double](repeating: isBurst ? 140.0 : 1.0, count: 100)
            erraticBlocks.append(Gen5IMUBuffer(
                version: 21, recordIndex: UInt32(s), unix: UInt32(2000 + s),
                rawSubsecond: 0, accelerationG: [ax, zero, zero], angularVelocityDPS: [zero, zero, gz]
            ))
        }
        let erratic = StepActivityIntelligenceV2.classifyActivity(blocks: erraticBlocks)
        XCTAssertEqual(erratic.movementClass, .nonGaitHandMotion)
        XCTAssertEqual(erratic.estimatedSteps, 0)
    }
}

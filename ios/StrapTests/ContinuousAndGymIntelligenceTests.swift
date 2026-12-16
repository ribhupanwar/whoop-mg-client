import XCTest
@testable import Strap

final class ContinuousAndGymIntelligenceTests: XCTestCase {
    private func sample(
        _ unix: Int,
        hr: Int = 62,
        dyn: Double = 0.01,
        gx: Double = 0.0,
        gy: Double = 0.0,
        gz: Double = 1.0,
        steps: Int = 0,
        gait: Int = 0,
        swOverride: UInt8 = 0,
        spectralBin: Int = 0,
        optQ: UInt8 = 210,
        psnrA: Int = 20
    ) -> V18Sample {
        var inner = [UInt8](repeating: 0, count: 112)
        inner[0] = 0x2F; inner[1] = 18
        inner[32] = optQ
        inner[56] = swOverride
        inner[97] = UInt8(spectralBin)
        return V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
            heartRate: hr,
            rrIntervalsMS: [Int((60_000.0 / Double(max(40, hr))).rounded())],
            dynamicAccelG: dyn,
            gravityXG: gx,
            gravityYG: gy,
            gravityZG: gz,
            stepCounter: steps,
            activityClass: gait,
            skinTempC: 34.0,
            psnrB: 20,
            psnrA: psnrA,
            statusWord: 0,
            statusWord1: 1,
            statusWord2: 2,
            auxiliaryDiagnostics: V18AuxiliaryDiagnostics(inner: inner)
        )
    }

    private func synthGymWave(
        seconds: Double, hz: Double, repHz: Double,
        gxDC: Double, gyDC: Double, gzDC: Double,
        axAmp: Double, ayAmp: Double, azAmp: Double, gyroAmpDPS: Double
    ) -> (ax: [Double], ay: [Double], az: [Double], gx: [Double], gy: [Double], gz: [Double]) {
        let n = Int((seconds * hz).rounded())
        let w = 2.0 * .pi * repHz
        var ax: [Double] = [], ay: [Double] = [], az: [Double] = []
        var gx: [Double] = [], gy: [Double] = [], gz: [Double] = []
        for i in 0..<n {
            let t = Double(i) / hz
            let s = sin(w * t)
            ax.append(gxDC + axAmp * s); ay.append(gyDC + ayAmp * s); az.append(gzDC + azAmp * s)
            gx.append(gyroAmpDPS * cos(w * t))
            gy.append(0.3 * gyroAmpDPS * s)
            gz.append(0.2 * gyroAmpDPS * cos(w * t))
        }
        return (ax, ay, az, gx, gy, gz)
    }

    func testProvenanceIsolatedStepRateIgnoresOverrideReset() {
        var rows: [V18Sample] = (0..<10).map { sample($0, steps: 500 + $0, swOverride: 0) }
        rows.append(contentsOf: (0..<10).map { sample(10 + $0, steps: 5 + $0, swOverride: 0x10) })
        let spm = ContinuousActivityIntelligence.provenanceIsolatedStepRateSPM(rows)
        XCTAssertEqual(spm, 60.0, accuracy: 1.5)
    }

    func testPauseResumeContinuousWalkAndDailyBurstRejection() {
        let burst = (0..<120).map { sample($0, hr: 62, dyn: 0.01) }
            + (0..<60).map { sample(120 + $0, hr: 95, dyn: 0.14, steps: $0 * 2, gait: 1) }
            + (0..<180).map { sample(180 + $0, hr: 64, dyn: 0.01) }
        XCTAssertTrue(ContinuousActivityIntelligence.detect(samples: burst, restingHR: 62.0).isEmpty)

        var stream: [V18Sample] = []
        var steps = 0
        for t in 0..<180 {
            if t % 2 == 0 { steps += 3 }
            stream.append(sample(1000 + t, hr: 118, dyn: 0.14, steps: steps, gait: 1))
        }
        for t in 0..<60 { stream.append(sample(1180 + t, hr: 82, dyn: 0.01, steps: steps, gait: 0)) }
        for t in 0..<180 {
            if t % 2 == 0 { steps += 3 }
            stream.append(sample(1240 + t, hr: 122, dyn: 0.14, steps: steps, gait: 1))
        }
        for t in 0..<180 { stream.append(sample(1420 + t, hr: 62, dyn: 0.01, steps: steps, gait: 0)) }

        let v22Map = Dictionary(uniqueKeysWithValues: (0..<600).map { t -> (Int, PhysiologicalFeatureProvider.V22SecondSummary) in
            let dyn = (t < 180 || (240 <= t && t < 420)) ? 0.14 : 0.01
            return (1000 + t, PhysiologicalFeatureProvider.V22SecondSummary(
                unix: 1000 + t, tag: 6, hasKnownLayout: true, hasOpticalWindow: false,
                ambiguousOpticalWindows: 0, accelCenteredRMSG: dyn,
                motionDeltaRaw: nil, channelStateRaw: nil, primaryFlagsRaw: nil, tag6PeakJerkG: dyn
            ))
        })
        let sessions = ContinuousActivityIntelligence.detect(samples: stream, v22ByUnix: v22Map, restingHR: 62.0)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions[0].sport, .walking)
        XCTAssertGreaterThanOrEqual(sessions[0].pausedSeconds, 60)
        XCTAssertEqual(sessions[0].provenance, .r22Tag6Fallback)
    }

    func testGymExerciseClassificationSetSegmentationAndRestDetection() {
        let sp = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.15, gyDC: 0.90, gzDC: 0.25, axAmp: 0.05, ayAmp: 0.55, azAmp: 0.05, gyroAmpDPS: 22)
        let bp = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.15, gyDC: 0.20, gzDC: 0.92, axAmp: 0.05, ayAmp: 0.05, azAmp: 0.55, gyroAmpDPS: 22)
        let bc = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.18, gyDC: 0.55, gzDC: 0.72, axAmp: 0.05, ayAmp: 0.25, azAmp: 0.25, gyroAmpDPS: 130)
        let sq = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.20, gyDC: 0.92, gzDC: 0.20, axAmp: 0.04, ayAmp: 0.30, azAmp: 0.10, gyroAmpDPS: 8)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz).exercise, .shoulderPress)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: bp.ax, ay: bp.ay, az: bp.az, gxDPS: bp.gx, gyDPS: bp.gy, gzDPS: bp.gz).exercise, .benchPress)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: bc.ax, ay: bc.ay, az: bc.az, gxDPS: bc.gx, gyDPS: bc.gy, gzDPS: bc.gz).exercise, .bicepCurl)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: sq.ax, ay: sq.ay, az: sq.az, gxDPS: sq.gx, gyDPS: sq.gy, gzDPS: sq.gz).exercise, .squat)

        let rest = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0, gyDC: 0, gzDC: 1.0, axAmp: 0.004, ayAmp: 0.004, azAmp: 0.004, gyroAmpDPS: 0.5)
        let summary = GymExerciseIntelligence.analyzeSession(
            ax: sp.ax + rest.ax + sp.ax,
            ay: sp.ay + rest.ay + sp.ay,
            az: sp.az + rest.az + sp.az,
            gxDPS: sp.gx + rest.gx + sp.gx,
            gyDPS: sp.gy + rest.gy + sp.gy,
            gzDPS: sp.gz + rest.gz + sp.gz,
            sampleRateHz: 50.0
        )
        XCTAssertEqual(summary.sets.count, 2)
        XCTAssertEqual(summary.rests.count, 1)
        XCTAssertGreaterThanOrEqual(summary.rests[0].durationSeconds, 10.0)
        XCTAssertEqual(summary.sets[0].exercise, .shoulderPress)
        XCTAssertEqual(Double(summary.totalReps), 12.0, accuracy: 2.0)
    }

    func testHistoryDatabasePersistsAndDeduplicatesContinuousWorkouts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))

        let s1 = ContinuousActivityIntelligence.ContinuousSession(
            startUnix: 10_000, endUnix: 10_600, sport: .walking, confidence: 0.86,
            provenance: .r21Primary, meanHRBPM: 112, meanDynAccelG: 0.14,
            pausedSeconds: 0, orientationChanges: 2, spectralConsistencyCPM: nil,
            confirmedUnix: 10_120, detectionLatencyS: 120
        )
        let overlapBetter = ContinuousActivityIntelligence.ContinuousSession(
            startUnix: 10_010, endUnix: 10_720, sport: .walking, confidence: 0.91,
            provenance: .r21Primary, meanHRBPM: 114, meanDynAccelG: 0.15,
            pausedSeconds: 30, orientationChanges: 2, spectralConsistencyCPM: nil,
            confirmedUnix: 10_120, detectionLatencyS: 110
        )
        try db.persistContinuousWorkouts(source: "band-test", sessions: [s1])
        try db.persistContinuousWorkouts(source: "band-test", sessions: [overlapBetter])
        let loaded = try db.queryContinuousWorkouts(source: "band-test")
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].endUnix, 10_720)
        XCTAssertEqual(loaded[0].pausedSeconds, 30)

        // Verify unbounded >72h & >256-row historical user workout retention (Item 7)
        let batch = (0..<270).map { i in
            ContinuousActivityIntelligence.ContinuousSession(
                startUnix: 100_000 + i * 3_600, endUnix: 100_000 + i * 3_600 + 600,
                sport: i % 2 == 0 ? .walking : .strengthTraining, confidence: 0.85,
                provenance: .v18Only, meanHRBPM: 118, meanDynAccelG: 0.16,
                pausedSeconds: 0, orientationChanges: 4, spectralConsistencyCPM: nil,
                confirmedUnix: 100_000 + i * 3_600 + 75, detectionLatencyS: 75
            )
        }
        try db.persistContinuousWorkouts(source: "band-test", sessions: batch)
        let retained = try db.queryContinuousWorkouts(source: "band-test")
        XCTAssertEqual(retained.count, 271)
        XCTAssertEqual(retained.first?.startUnix, 10_010)

        // Unvalidated sport labels remain in shadow mode ("workout" for user UI, "walk"/"run" for ambulatory)
        let mappedWalk = AppStore.userFacingActivitySession(from: overlapBetter)
        let mappedShadow = AppStore.userFacingActivitySession(from: batch[1])
        XCTAssertEqual(mappedWalk?.kind, "walk")
        XCTAssertEqual(mappedShadow?.kind, "workout")
    }
}

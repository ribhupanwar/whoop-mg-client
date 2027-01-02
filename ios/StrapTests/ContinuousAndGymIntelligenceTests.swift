import SQLite3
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

    func testMissingSecondAndReconnectAreNotObservedPauses() {
        let rows = (0..<265).map { sample($0, hr: 125, dyn: 0.14, steps: $0 * 2, gait: 1) }
        let fragments = Array(rows.prefix(75)) + Array(rows[76..<151])
        XCTAssertTrue(ContinuousActivityIntelligence.detect(samples: fragments).isEmpty)
        let separate = ContinuousActivityIntelligence.detect(samples: Array(rows.prefix(131)))
            + ContinuousActivityIntelligence.detect(samples: Array(rows.dropFirst(131)))
        XCTAssertEqual(separate.count, 2)
        XCTAssertEqual(ContinuousActivityIntelligence.detect(samples: rows, reconnectUnix: [131]), separate)
    }

    func testTrailingMotionRequiresFreshCompletePacketsAndChecksSequenceWrap() {
        typealias Detector = ContinuousActivityIntelligence
        let rows = (0..<10).map { sample($0) }
        let axis = Array(repeating: 0.0, count: 25)
        var raw: [Int: Detector.RawIMUSecondWindow] = [:]
        for i in 0..<10 {
            raw[i] = Detector.RawIMUSecondWindow(
                unix: i, ax: axis, ay: axis, az: axis,
                gxDPS: nil, gyDPS: nil, gzDPS: nil,
                accelRailSamples: 0, gyroRailSamples: 0,
                recordIndex: UInt32(truncatingIfNeeded: i - 5), subsecQ15: 0
            )
        }
        XCTAssertEqual(Detector.trailingMotion(rows, raw: raw).count, 10)
        raw[5]?.recordIndex = 100
        XCTAssertEqual(Detector.trailingMotion(rows, raw: raw).count, 4)
        raw[5]?.recordIndex = 0
        raw[5]?.subsecQ15 = 327
        XCTAssertEqual(Detector.trailingMotion(rows, raw: raw).count, 4)
        raw[6] = nil
        XCTAssertTrue(Detector.trailingMotion(rows, raw: raw).isEmpty)
        raw[9] = nil
        XCTAssertTrue(Detector.trailingMotion(rows, raw: raw).isEmpty)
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

    func testFisherCentroidCardinalityDeterminismAndParity() {
        // Cardinality contract: per-class centroids must be exactly min(n, kPerClass).
        // The legacy stride (n / k) over-produced groups for ragged counts (e.g. n=9, k=4 -> 5).
        var seed: UInt64 = 11
        func rnd() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) % 10000) / 10000.0
        }
        for n in [1, 2, 3, 4, 5, 6, 7, 9, 11, 25] {
            let samples: [String: [[Double]]] = [
                "class_a": (0..<n).map { _ in (0..<8).map { _ in rnd() } },
                "class_b": (0..<n).map { _ in (0..<8).map { _ in rnd() } },
            ]
            let fisher = GymExerciseIntelligence.fitFisherCenteredMultiCentroid(samplesByLabel: samples, kPerClass: 4)
            let canon = GymExerciseIntelligence.fitCanonicalMultiCentroid(samplesByLabel: samples, kPerClass: 4)
            for cents in [fisher.centroids, canon.centroids] {
                XCTAssertEqual(cents.keys.sorted(), ["class_a", "class_b"])
                for (_, subs) in cents {
                    XCTAssertEqual(subs.count, min(n, 4))
                }
            }
            // Reorder dictionary construction and keep the original exact comparison.
            let reversed: [String: [[Double]]] = Dictionary(uniqueKeysWithValues: samples.keys.sorted(by: >).compactMap { key in
                samples[key].map { (key, $0) }
            })
            let again = GymExerciseIntelligence.fitFisherCenteredMultiCentroid(samplesByLabel: reversed, kPerClass: 4)
            XCTAssertEqual(again.mu, fisher.mu)
            XCTAssertEqual(again.sd, fisher.sd)
            XCTAssertEqual(again.fw, fisher.fw)
            XCTAssertEqual(again.wg, fisher.wg)
            XCTAssertEqual(again.centroids, fisher.centroids)
        }
        // Production parity: n == kPerClass yields exactly k L2-normalized centroids per class
        let samples: [String: [[Double]]] = [
            "class_a": (0..<4).map { _ in (0..<8).map { _ in rnd() } },
            "class_b": (0..<4).map { _ in (0..<8).map { _ in rnd() } },
        ]
        let canon = GymExerciseIntelligence.fitCanonicalMultiCentroid(samplesByLabel: samples, kPerClass: 4)
        for (_, subs) in canon.centroids {
            XCTAssertEqual(subs.count, 4)
            for vec in subs {
                let norm = vec.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
                XCTAssertEqual(norm, 1.0, accuracy: 1e-9)
            }
        }
    }

    func testEllipticalSignatureRequiresObservedMotionEvidence() {
        let values = Array(repeating: [0.10, 0.12], count: 15).flatMap { $0 }
        let score = ContinuousActivityIntelligence.ellipticalSignatureScore
        XCTAssertEqual(score(values, 0, 110, 0.01), 0.25, accuracy: 1e-12)
        XCTAssertEqual(score([], 0, 110, 0), 0.15, accuracy: 1e-12)
        XCTAssertEqual(score([], 0, nil, 0), 0, accuracy: 1e-12)
        XCTAssertEqual(score(values, 0, 110, 0.08), 0.05, accuracy: 1e-12)
    }

    func testProvenanceIsolatedStepRateIgnoresOverrideReset() {
        var rows: [V18Sample] = (0..<10).map { sample($0, steps: 500 + $0, swOverride: 0) }
        rows.append(contentsOf: (0..<10).map { sample(10 + $0, steps: 5 + $0, swOverride: 0x10) })
        let spm = ContinuousActivityIntelligence.provenanceIsolatedStepRateSPM(rows)
        XCTAssertEqual(spm, 60.0, accuracy: 1.5)
    }

    func testOnsetBackscanCountsMissingSecondsWithoutLosingBriefPause() {
        let t = 10_000
        func row(_ unix: Int, active: Bool = false) -> V18Sample {
            let steps = min(358, max(0, unix - t) * 2)
            return sample(unix, hr: active ? 120 : 62, dyn: active ? 0.14 : 0.01,
                          steps: steps, gait: active ? 1 : 0)
        }

        let boutAndTail = (t..<(t + 180)).map { row($0, active: true) }
            + ((t + 180)..<(t + 360)).map { row($0) }
        let prefix = ((t - 54)..<(t - 40)).map { row($0) } + [row(t - 40, active: true)]
        let cases: [(name: String, prelude: [V18Sample], start: Int, confirmation: Int)] = [
            ("missing", prefix, t, t + 74),
            ("quiet", prefix + ((t - 39)..<t).map { row($0) }, t, t + 65),
            ("short pause", [row(t - 5, active: true)] + ((t - 4)..<t).map { row($0) }, t - 5, t + 69),
        ]
        for fixture in cases {
            let result = ContinuousActivityIntelligence.detect(samples: fixture.prelude + boutAndTail)
            XCTAssertEqual(result.count, 1, fixture.name)
            guard let session = result.first else { continue }
            XCTAssertEqual(session.startUnix, fixture.start, fixture.name)
            XCTAssertEqual(session.endUnix, t + 179, fixture.name)
            XCTAssertEqual(session.confirmedUnix, fixture.confirmation, fixture.name)
            XCTAssertEqual(session.sport, .walking, fixture.name)
        }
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

        // Verify remaining 8 of 12 exercises, partial-rep rejection & superset transition splitting
        let cp = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.25, gyDC: 0.85, gzDC: 0.35, axAmp: 0.05, ayAmp: 0.05, azAmp: 0.55, gyroAmpDPS: 22)
        let te = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.14, gyDC: 0.80, gzDC: 0.48, axAmp: 0.08, ayAmp: 0.55, azAmp: 0.20, gyroAmpDPS: 95)
        let dl = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.22, gyDC: 0.88, gzDC: 0.38, axAmp: 0.05, ayAmp: 0.42, azAmp: 0.26, gyroAmpDPS: 8)
        let lg = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.16, gyDC: 0.95, gzDC: 0.18, axAmp: 0.24, ayAmp: 0.48, azAmp: 0.06, gyroAmpDPS: 10)
        let dr = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.36, gyDC: 0.68, gzDC: 0.62, axAmp: 0.45, ayAmp: 0.24, azAmp: 0.18, gyroAmpDPS: 34)
        let lr = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.76, gyDC: 0.54, gzDC: 0.28, axAmp: 0.55, ayAmp: 0.22, azAmp: 0.08, gyroAmpDPS: 66)
        let pu = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.58, gyDC: 0.18, gzDC: 0.78, axAmp: 0.08, ayAmp: 0.08, azAmp: 0.48, gyroAmpDPS: 4)
        let pl = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.36, gyDC: 0.90, gzDC: 0.22, axAmp: 0.12, ayAmp: 0.48, azAmp: 0.08, gyroAmpDPS: 30)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: cp.ax, ay: cp.ay, az: cp.az, gxDPS: cp.gx, gyDPS: cp.gy, gzDPS: cp.gz).exercise, .chestPress)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: te.ax, ay: te.ay, az: te.az, gxDPS: te.gx, gyDPS: te.gy, gzDPS: te.gz).exercise, .tricepExtension)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: dl.ax, ay: dl.ay, az: dl.az, gxDPS: dl.gx, gyDPS: dl.gy, gzDPS: dl.gz).exercise, .deadlift)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: lg.ax, ay: lg.ay, az: lg.az, gxDPS: lg.gx, gyDPS: lg.gy, gzDPS: lg.gz).exercise, .lunge)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: dr.ax, ay: dr.ay, az: dr.az, gxDPS: dr.gx, gyDPS: dr.gy, gzDPS: dr.gz).exercise, .dumbbellRow)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: lr.ax, ay: lr.ay, az: lr.az, gxDPS: lr.gx, gyDPS: lr.gy, gzDPS: lr.gz).exercise, .lateralRaise)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: pu.ax, ay: pu.ay, az: pu.az, gxDPS: pu.gx, gyDPS: pu.gy, gzDPS: pu.gz).exercise, .pushUp)
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: pl.ax, ay: pl.ay, az: pl.az, gxDPS: pl.gx, gyDPS: pl.gy, gzDPS: pl.gz).exercise, .pullUp)

        let sup = GymExerciseIntelligence.analyzeSession(
            ax: bp.ax + lr.ax, ay: bp.ay + lr.ay, az: bp.az + lr.az,
            gxDPS: bp.gx + lr.gx, gyDPS: bp.gy + lr.gy, gzDPS: bp.gz + lr.gz,
            sampleRateHz: 50.0
        )
        XCTAssertEqual(sup.sets.count, 2)
        XCTAssertEqual(sup.sets[0].exercise, .benchPress)
        XCTAssertEqual(sup.sets[1].exercise, .lateralRaise)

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

    private func persistedWorkout(
        _ start: Int, _ end: Int,
        provenance: FirmwareMotionTelemetry.MotionSourceProvenance = .r21Primary,
        sport: ContinuousActivityIntelligence.SportKind = .walking
    ) -> ContinuousActivityIntelligence.ContinuousSession {
        .init(startUnix: start, endUnix: end, sport: sport, confidence: 0.86,
              provenance: provenance, meanHRBPM: 112, meanDynAccelG: 0.14,
              pausedSeconds: 0, orientationChanges: 2, spectralConsistencyCPM: nil)
    }

    func testContinuousWorkoutDelayedReplayBeyondFixedLookback() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        let db = try HistoryDatabase(url: url)
        let old = persistedWorkout(10_000, 13_600, provenance: .unavailable)
        let other = persistedWorkout(13_601, 14_800)
        for shift in [600, 601, 900] {
            let source = "device-\(shift)"
            let corrected = persistedWorkout(10_000 + shift, 13_600, sport: .running)
            try db.persistContinuousWorkouts(source: source, sessions: [old, other])
            try db.persistContinuousWorkouts(source: source, sessions: [corrected])
            // Read using a fresh connection and replay both revisions.
            let reopened = try HistoryDatabase(url: url)
            XCTAssertEqual(try reopened.queryContinuousWorkouts(source: source), [corrected, other])
            try reopened.persistContinuousWorkouts(source: source, sessions: [corrected, old])
            XCTAssertEqual(try reopened.queryContinuousWorkouts(source: source), [corrected, other])
        }
        try db.persistContinuousWorkouts(source: "independent", sessions: [old])
        XCTAssertEqual(try db.queryContinuousWorkouts(source: "independent"), [old])
    }

    func testContinuousWorkoutLookupRetainsDisjointAndExactKeySessions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))
        // Short adjacent durable fragments must not be collapsed merely because
        // their starts are within the legacy jitter tolerance.
        let a = persistedWorkout(1_000, 1_029)
        let b = persistedWorkout(1_030, 1_059)
        try db.persistContinuousWorkouts(source: "adjacent", sessions: [a, b])
        XCTAssertEqual(try db.queryContinuousWorkouts(source: "adjacent"), [a, b])

        // Legacy overlapping rows may be distinct. When a correction targets
        // one exact primary key, do not delete another overlapping session.
        let earlier = persistedWorkout(10_000, 20_000, provenance: .unavailable)
        let partial = persistedWorkout(12_000, 12_500)
        let corrected = persistedWorkout(12_000, 20_000, sport: .running)
        try db.persistContinuousWorkouts(source: "exact", sessions: [earlier, partial])
        XCTAssertEqual(try db.queryContinuousWorkouts(source: "exact"), [earlier, partial])
        try db.persistContinuousWorkouts(source: "exact", sessions: [corrected])
        XCTAssertEqual(try db.queryContinuousWorkouts(source: "exact"), [earlier, corrected])
    }

    func testContinuousWorkoutLookupBoundCoversAllQualifyingStarts() throws {
        // Independently compute integer intersection/union; a matching row
        // cannot fall outside the indexed lookup. Exercise boundary and
        // very long workouts without constructing any sensor samples.
        for start in [0, 50, 200, 20_000] {
            for duration in [1, 30, 60, 120, 601, 2_700, 86_400] {
                let end = start + duration - 1
                let bounds = try HistoryDatabase.continuousWorkoutCandidateStarts(start: start, end: end)
                let starts = Set([0, start, max(0, start - duration), max(0, start - duration - 1),
                                  max(0, start - 60), max(0, start - 61), end, end + 1,
                                  start + 60, start + 61])
                for prevStart in starts {
                    for prevDuration in [1, duration / 2 + 1, duration, duration * 2] {
                        let prevEnd = prevStart + prevDuration - 1
                        let intersection = max(0, min(prevEnd, end) - max(prevStart, start) + 1)
                        let union = max(prevEnd, end) - min(prevStart, start) + 1
                        if intersection > 0 && (abs(prevStart - start) <= 60 || intersection * 2 >= union) {
                            XCTAssertTrue(bounds.contains(prevStart))
                        }
                    }
                }
            }
        }
        XCTAssertEqual(try HistoryDatabase.continuousWorkoutCandidateStarts(start: Int.max - 1, end: Int.max - 1),
                       (Int.max - 61)...Int.max)
        XCTAssertThrowsError(try HistoryDatabase.continuousWorkoutCandidateStarts(start: 0, end: Int.max))
        XCTAssertThrowsError(try HistoryDatabase.continuousWorkoutCandidateStarts(start: 20, end: 19))
    }

    func testContinuousWorkoutCorruptPayloadRollsBackBatchWithoutTouchingDistantRows() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        let db = try HistoryDatabase(url: url)
        let old = persistedWorkout(10_000, 13_600, provenance: .unavailable)
        let corrected = persistedWorkout(10_900, 13_600)
        try db.persistContinuousWorkouts(source: "device", sessions: [old])
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &rawDB), SQLITE_OK)
        let connection = try XCTUnwrap(rawDB)
        defer { sqlite3_close(connection) }
        let badPayload = #"{"startUnix":70000,"sport":"unknown"}"#
        let corruptSQL = "INSERT INTO continuous_activity_session VALUES ('device', 70000, 'unknown', CAST('\(badPayload)' AS BLOB))"
        XCTAssertEqual(sqlite3_exec(connection, corruptSQL, nil, nil, nil), SQLITE_OK)

        // The first candidate would replace old; the second must fail to
        // decode a possible match. Neither earlier replacement nor deletion
        // may survive the failed transaction, including after reopening.
        XCTAssertThrowsError(try db.persistContinuousWorkouts(
            source: "device", sessions: [corrected, persistedWorkout(70_000, 70_300)]))
        let reopened = try HistoryDatabase(url: url)
        XCTAssertEqual(try reopened.queryContinuousWorkouts(source: "device", beforeStartUnix: 70_000), [old])
        // A disjoint valid replay should not decode or erase a distant row.
        try reopened.persistContinuousWorkouts(source: "device", sessions: [corrected])
        XCTAssertEqual(try reopened.queryContinuousWorkouts(source: "device", beforeStartUnix: 70_000), [corrected])
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(connection,
            "SELECT payload FROM continuous_activity_session WHERE source='device' AND start_unix=70000",
            -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_bytes(statement, 0), Int32(badPayload.utf8.count))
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

        // Verify unbounded >72h & >256-row historical retention via bounded keyset pagination
        let batch = (0..<270).map { i in
            ContinuousActivityIntelligence.ContinuousSession(
                startUnix: 100_000 + i * 3_600, endUnix: 100_000 + i * 3_600 + 600,
                sport: i % 2 == 0 ? .walking : .outdoorCycling, confidence: 0.85,
                provenance: .unavailable, meanHRBPM: 118, meanDynAccelG: 0.16,
                pausedSeconds: 0, orientationChanges: 4, spectralConsistencyCPM: nil,
                confirmedUnix: 100_000 + i * 3_600 + 75, detectionLatencyS: 75
            )
        }
        try db.persistContinuousWorkouts(source: "band-test", sessions: batch)
        let page1 = try db.queryContinuousWorkouts(source: "band-test", limit: 200)
        let page2 = try db.queryContinuousWorkouts(source: "band-test", limit: 200, beforeStartUnix: page1.first?.startUnix)
        XCTAssertEqual(page1.count, 200)
        XCTAssertEqual(page2.count, 71)
        XCTAssertEqual(page2.first?.startUnix, 10_010)

        // Unvalidated sport labels remain in shadow mode ("workout" for user UI, "walk"/"run" for ambulatory)
        let mappedWalk = AppStore.userFacingActivitySession(from: overlapBetter)
        let mappedShadow = AppStore.userFacingActivitySession(from: batch[1])
        XCTAssertEqual(mappedWalk?.kind, "walk")
        XCTAssertEqual(mappedShadow?.kind, "workout")

        // Verify clean-room 14-D unit-norm embedding + chaotic overhead rejection + >15 min R21 chunk coverage
        let sp = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.15, gyDC: 0.90, gzDC: 0.25, axAmp: 0.05, ayAmp: 0.55, azAmp: 0.05, gyroAmpDPS: 22)
        let (emb, dynRMS, _, _) = GymExerciseIntelligence.embedMotionWindow(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz)
        XCTAssertEqual(emb.count, 14)
        let norm = emb.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
        XCTAssertEqual(norm, 1.0, accuracy: 1e-6)
        XCTAssertGreaterThan(dynRMS, 0.1)

        let nChaotic = 750
        let cAx = (0..<nChaotic).map { 0.15 + ($0 % 47 == 0 ? 0.65 : -0.02) }
        let cAy = (0..<nChaotic).map { 0.90 + ($0 % 31 == 0 ? 0.65 : -0.02) }
        let cAz = (0..<nChaotic).map { 0.25 + ($0 % 59 == 0 ? 0.65 : -0.02) }
        let cGx = (0..<nChaotic).map { $0 % 29 == 0 ? 80.0 : 5.0 }
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: cAx, ay: cAy, az: cAz, gxDPS: cGx, gyDPS: cGx, gzDPS: cGx).exercise, .unknown)

        // Verify 64-D L2 unit embedding, 11-ch causal temporal builder & shadow gym set SQLite persistence
        let e64 = GymExerciseIntelligence.embedMotionWindow64D(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz, sampleRateHz: 50.0)
        XCTAssertEqual(e64.count, 64)
        XCTAssertEqual(e64.reduce(0.0) { $0 + $1 * $1 }.squareRoot(), 1.0, accuracy: 1e-6)
        let w11 = GymExerciseIntelligence.buildTemporalRepWindow11Ch(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz, sampleRateHz: 50.0)
        XCTAssertEqual(w11.count, 750)
        XCTAssertEqual(w11.first?.count, 11)

        let sA = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 1000, endUnix: 1020, exercise: .shoulderPress, repCount: 8, confidence: 0.92, source: "r21_primary_100hz")
        let sB = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 1001, endUnix: 1022, exercise: .shoulderPress, repCount: 9, confidence: 0.94, source: "r21_primary_100hz")
        try db.persistShadowGymSets(source: "band-test", sets: [sA])
        try db.persistShadowGymSets(source: "band-test", sets: [sB])
        let gymLoaded = try db.queryShadowGymSets(source: "band-test")
        XCTAssertEqual(gymLoaded.count, 1)
        XCTAssertEqual(gymLoaded[0].repCount, 9)

        let e70 = GymExerciseIntelligence.embedMotionWindow70D(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz, sampleRateHz: 50.0)
        XCTAssertEqual(e70.count, 70)
        XCTAssertEqual(e70.reduce(0.0) { $0 + $1 * $1 }.squareRoot(), 1.0, accuracy: 1e-6)
        let shPred = GymExerciseIntelligence.classifyShadow70D(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz, sampleRateHz: 50.0)
        XCTAssertEqual(shPred.exercise, .shoulderPress)
        let spSess = GymExerciseIntelligence.analyzeSession(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz, sampleRateHz: 50.0)
        XCTAssertEqual(spSess.sets.first?.shadow70DExercise, .shoulderPress)
        XCTAssertEqual(spSess.sets.first?.shadowCanonicalExercise, .shoulderPress)
        XCTAssertFalse(spSess.sets.first?.repEvents.isEmpty ?? true)

        // Verify 56-D canonical temporal rotation invariance, slow 4s rep events, and legacy DB decode compatibility
        let e56 = GymExerciseIntelligence.embedCanonicalTemporal56D(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz, sampleRateHz: 50.0)
        XCTAssertEqual(e56.count, 56)
        let e56Rot = GymExerciseIntelligence.embedCanonicalTemporal56D(
            ax: sp.az, ay: sp.ax, az: sp.ay.map { -$0 },
            gxDPS: sp.gz, gyDPS: sp.gx, gzDPS: sp.gy.map { -$0 },
            sampleRateHz: 50.0
        )
        let dOrig = [e56[0]] + Array(e56.dropFirst(4))
        let dRot = [e56Rot[0]] + Array(e56Rot.dropFirst(4))
        let cosRot = zip(dOrig, dRot).reduce(0.0) { $0 + $1.0 * $1.1 } / (
            dOrig.reduce(0.0) { $0 + $1 * $1 }.squareRoot() * dRot.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
        )
        XCTAssertGreaterThan(cosRot, 0.995)

        let slowSp = synthGymWave(seconds: 24, hz: 50, repHz: 0.25, gxDC: 0.15, gyDC: 0.90, gzDC: 0.25, axAmp: 0.05, ayAmp: 0.55, azAmp: 0.05, gyroAmpDPS: 20)
        let repEvs = GymExerciseIntelligence.detectRepEvents(ax: slowSp.ax, ay: slowSp.ay, az: slowSp.az, gxDPS: slowSp.gx, gyDPS: slowSp.gy, gzDPS: slowSp.gz, sampleRateHz: 50.0, exerciseHint: .shoulderPress)
        XCTAssertLessThanOrEqual(abs(repEvs.count - 6), 1)
        for ev in repEvs {
            XCTAssertLessThanOrEqual(ev.onsetS, ev.peakS)
            XCTAssertLessThan(ev.peakS, ev.returnS)
            XCTAssertLessThanOrEqual(ev.returnS, ev.completionS)
        }

        let legacyJSON = #"{"startUnix":1,"endUnix":20,"exercise":"shoulder_press","repCount":6,"confidence":0.9,"source":"r21_primary_100hz"}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(GymExerciseIntelligence.ExerciseSetSegment.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.repEvents, [])
        XCTAssertNil(decodedLegacy.shadowCanonicalExercise)
        XCTAssertNil(decodedLegacy.shadowFamily)

        // Verify coordinate-free 62-D left/right mirror invariance, 65-D hierarchical classifier, & HIIT shadow mapping
        let e62 = GymExerciseIntelligence.embedCanonicalHierarchical62D(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz, sampleRateHz: 50.0)
        let e65 = GymExerciseIntelligence.embedHybrid65D(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz, sampleRateHz: 50.0)
        XCTAssertEqual(e62.count, 62)
        XCTAssertEqual(e65.count, 65)
        let e62Mir = GymExerciseIntelligence.embedCanonicalHierarchical62D(
            ax: sp.ax.map { -$0 }, ay: sp.ay, az: sp.az,
            gxDPS: sp.gx, gyDPS: sp.gy.map { -$0 }, gzDPS: sp.gz.map { -$0 },
            sampleRateHz: 50.0
        )
        let cosMir = zip(e62, e62Mir).reduce(0.0) { $0 + $1.0 * $1.1 } / (
            e62.reduce(0.0) { $0 + $1 * $1 }.squareRoot() * e62Mir.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
        )
        XCTAssertGreaterThan(cosMir, 0.995)

        let hPred = GymExerciseIntelligence.classifyHierarchicalShadow65D(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz, sampleRateHz: 50.0)
        XCTAssertEqual(hPred.family, .press)
        XCTAssertEqual(hPred.exercise, .shoulderPress)
        XCTAssertEqual(spSess.sets.first?.shadowFamily, .press)
        XCTAssertEqual(spSess.sets.first?.shadowHierarchicalExercise, .shoulderPress)

        // Delayed R21 backfill upgrades prior same-duration V18-only detection in SQLite
        let delayedV18 = ContinuousActivityIntelligence.ContinuousSession(
            startUnix: 200_000, endUnix: 200_600, sport: .strengthTraining, confidence: 0.90,
            provenance: .unavailable, meanHRBPM: 122, meanDynAccelG: 0.20,
            pausedSeconds: 0, orientationChanges: 4, spectralConsistencyCPM: nil
        )
        let delayedR21 = ContinuousActivityIntelligence.ContinuousSession(
            startUnix: 200_000, endUnix: 200_600, sport: .mixedHIIT, confidence: 0.84,
            provenance: .r21Primary, meanHRBPM: 148, meanDynAccelG: 0.25,
            pausedSeconds: 0, orientationChanges: 8, spectralConsistencyCPM: nil
        )
        try db.persistContinuousWorkouts(source: "band-delayed", sessions: [delayedV18])
        try db.persistContinuousWorkouts(source: "band-delayed", sessions: [delayedR21])
        let upgraded = try db.queryContinuousWorkouts(source: "band-delayed")
        XCTAssertEqual(upgraded.count, 1)
        XCTAssertEqual(upgraded[0].sport, .mixedHIIT)
        XCTAssertEqual(upgraded[0].provenance, .r21Primary)
        XCTAssertEqual(AppStore.userFacingActivitySession(from: upgraded[0])?.kind, "workout")

        // Fisher-centered centroids zero out dead axes & legacy JSON decodes observedSingleWristReps safely
        let eSPNoGyro = GymExerciseIntelligence.embedHybrid65D(ax: sp.ax, ay: sp.ay, az: sp.az, sampleRateHz: 50.0)
        let chWave = synthGymWave(seconds: 15, hz: 50, repHz: 0.4, gxDC: 0.25, gyDC: 0.85, gzDC: 0.35, axAmp: 0.05, ayAmp: 0.05, azAmp: 0.55, gyroAmpDPS: 22)
        let eCHNoGyro = GymExerciseIntelligence.embedHybrid65D(ax: chWave.ax, ay: chWave.ay, az: chWave.az, sampleRateHz: 50.0)
        let fc = GymExerciseIntelligence.fitFisherCenteredMultiCentroid(
            samplesByLabel: ["shoulder_press": [eSPNoGyro, eSPNoGyro], "chest_press": [eCHNoGyro, eCHNoGyro]]
        )
        XCTAssertEqual(fc.fw[25], 0.0)
        let fcPred = GymExerciseIntelligence.scoreFisherCenteredMultiCentroid(
            feats: eSPNoGyro, mu: fc.mu, sd: fc.sd, fw: fc.fw, wg: fc.wg, centroids: fc.centroids,
            rejectSim: 0.1, rejectMargin: 0.01
        )
        XCTAssertEqual(fcPred.label, "shoulder_press")
        XCTAssertEqual(decodedLegacy.observedSingleWristReps, 6)
        XCTAssertNil(decodedLegacy.inferredAlternatingTotalReps)
        XCTAssertEqual(spSess.sets.first?.observedSingleWristReps, spSess.sets.first?.repCount)

        // Phase 161-190: 78D cross-wrist invariance, 81D + z-radius OOD gate, and missing-gyro Elliptical + provenance switch
        let e78 = GymExerciseIntelligence.embedCanonicalHierarchical78D(
            ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz, sampleRateHz: 50.0
        )
        let e78Mir = GymExerciseIntelligence.embedCanonicalHierarchical78D(
            ax: sp.ax.map { -$0 }, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy.map { -$0 }, gzDPS: sp.gz.map { -$0 }, sampleRateHz: 50.0
        )
        XCTAssertEqual(e78.count, 78)
        let cos78 = zip(e78, e78Mir).reduce(0.0) { $0 + $1.0 * $1.1 } / (
            e78.reduce(0.0) { $0 + $1 * $1 }.squareRoot() * e78Mir.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
        )
        XCTAssertGreaterThan(cos78, 0.99)

        let e81SP = GymExerciseIntelligence.embedHybrid81D(ax: sp.ax, ay: sp.ay, az: sp.az, gxDPS: sp.gx, gyDPS: sp.gy, gzDPS: sp.gz, sampleRateHz: 50.0)
        let e81CH = GymExerciseIntelligence.embedHybrid81D(ax: chWave.ax, ay: chWave.ay, az: chWave.az, gxDPS: chWave.gx, gyDPS: chWave.gy, gzDPS: chWave.gz, sampleRateHz: 50.0)
        XCTAssertEqual(e81SP.count, 81)
        let fc81 = GymExerciseIntelligence.fitFisherCenteredMultiCentroid(
            samplesByLabel: ["shoulder_press": [e81SP, e81SP], "chest_press": [e81CH, e81CH]]
        )
        let jump = synthGymWave(seconds: 10, hz: 50, repHz: 1.5, gxDC: 0.1, gyDC: 0.9, gzDC: 0.1, axAmp: 1.2, ayAmp: 2.8, azAmp: 1.2, gyroAmpDPS: 220)
        let e81Jump = GymExerciseIntelligence.embedHybrid81D(ax: jump.ax, ay: jump.ay, az: jump.az, gxDPS: jump.gx, gyDPS: jump.gy, gzDPS: jump.gz, sampleRateHz: 50.0)
        let oodPred = GymExerciseIntelligence.scoreFisherCenteredMultiCentroid(
            feats: e81Jump, mu: fc81.mu, sd: fc81.sd, fw: fc81.fw, wg: fc81.wg, centroids: fc81.centroids,
            rejectSim: -1.0, rejectMargin: -1.0, maxZRadius: 3.0
        )
        XCTAssertNil(oodPred.label)

        let ellipNoGyro: [V18Sample] = (0..<180).map { t in
            sample(90_000 + t, hr: 64, dyn: 0.01, steps: 100, gait: 0)
        } + (0..<240).map { t in
            sample(
                90_180 + t, hr: 136, dyn: 0.17,
                steps: t < 150 ? (100 + 2 * t) : (t - 150) * 2,
                gait: 0, swOverride: t < 150 ? 0 : 0x10, spectralBin: 160
            )
        }
        let ellipDetected = ContinuousActivityIntelligence.detect(samples: ellipNoGyro, restingHR: 64.0)
        XCTAssertEqual(ellipDetected.count, 1)
        XCTAssertEqual(ellipDetected[0].sport, .elliptical)

        // Off-axis >8x unrack spike must not steal dominant squat axis when exerciseHint == .squat
        let hzS = 50.0
        var axO: [Double] = [], ayO: [Double] = [], azO: [Double] = []
        for i in 0..<900 {
            let t = Double(i) / hzS
            let vx = (t >= 0.3 && t <= 1.2) ? 2.6 * sin(.pi * (t - 0.3) / 0.9) : 0.05
            let ph = (t - 3.0).truncatingRemainder(dividingBy: 2.8)
            let vy = 1.0 + ((t >= 3.0 && t <= 17.0 && ph <= 2.4) ? 0.45 * sin(2.0 * .pi * ph / 2.4) : 0.0)
            axO.append(vx); ayO.append(vy); azO.append(0.10)
        }
        let offSquat = GymExerciseIntelligence.detectRepEvents(ax: axO, ay: ayO, az: azO, sampleRateHz: hzS, exerciseHint: .squat)
        XCTAssertGreaterThanOrEqual(offSquat.count, 4)
    }

    func testAdjacentSupersetOneToOneRepOwnershipAndAuthoritativePersistence() throws {
        // CP25: Half-open midpoint partitioning and <0.35s cross-boundary jitter reconciliation
        let caseA = GymExerciseIntelligence.partitionAdjacentSetRepTimestamps(
            clusters: [[1.0, 2.0, 3.0], [4.0, 5.0, 6.0]],
            perSetDetectedTimes: [[1.0, 2.0, 3.0, 4.0], [3.0, 4.0, 5.0, 6.0]]
        )
        XCTAssertEqual(caseA, [[1.0, 2.0, 3.0], [4.0, 5.0, 6.0]])

        let caseB = GymExerciseIntelligence.partitionAdjacentSetRepTimestamps(
            clusters: [[1.0, 2.5, 4.0], [5.0, 6.0, 7.0]],
            perSetDetectedTimes: [[1.0, 2.5, 4.0, 5.0], [4.0, 5.0, 6.0, 7.0]]
        )
        XCTAssertEqual(caseB, [[1.0, 2.5, 4.0], [5.0, 6.0, 7.0]])

        let jitter = GymExerciseIntelligence.partitionAdjacentSetRepTimestamps(
            clusters: [[1.0, 2.0, 3.0], [4.0, 5.0, 6.0]],
            perSetDetectedTimes: [[1.0, 2.0, 3.0, 3.45], [3.52, 5.0, 6.0]]
        )
        XCTAssertEqual(jitter.map(\.count), [3, 3])
        let flattened = jitter.flatMap { $0 }
        for i in 1..<flattened.count {
            XCTAssertGreaterThanOrEqual(flattened[i] - flattened[i - 1], 0.35)
        }

        // CP26: Native SQLite legacy migration, distinct adjacent/same-start exercises, downward corrections, and idempotence
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("cp26.sqlite")

        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &rawDB), SQLITE_OK)
        let createLegacySQL = """
            CREATE TABLE shadow_gym_set (
                source TEXT NOT NULL, start_unix INTEGER NOT NULL, exercise TEXT NOT NULL, payload BLOB NOT NULL,
                PRIMARY KEY(source, start_unix)
            ) WITHOUT ROWID;
            """
        XCTAssertEqual(sqlite3_exec(rawDB, createLegacySQL, nil, nil, nil), SQLITE_OK)
        let legacyJSON = #"{"startUnix":500,"endUnix":520,"exercise":"bench_press","repCount":7,"confidence":0.88,"source":"r21_primary_100hz"}"#
        let insertSQL = "INSERT INTO shadow_gym_set (source, start_unix, exercise, payload) VALUES ('dev1', 500, 'bench_press', CAST('\(legacyJSON)' AS BLOB));"
        XCTAssertEqual(sqlite3_exec(rawDB, insertSQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDB)

        let db = try HistoryDatabase(url: dbURL)
        let dbReopened = try HistoryDatabase(url: dbURL)
        let migrated = try dbReopened.queryShadowGymSets(source: "dev1")
        XCTAssertEqual(migrated.count, 1)
        XCTAssertEqual(migrated[0].repCount, 7)

        var checkDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &checkDB), SQLITE_OK)
        var ddlStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(checkDB, "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'shadow_gym_set'", -1, &ddlStmt, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(ddlStmt), SQLITE_ROW)
        if let ddlPtr = sqlite3_column_text(ddlStmt, 0) {
            let migratedDDL = String(cString: ddlPtr).lowercased().replacingOccurrences(of: " ", with: "")
            XCTAssertTrue(migratedDDL.contains("primarykey(source,start_unix,exercise)"))
        } else {
            XCTFail("Expected sqlite_master DDL row for shadow_gym_set")
        }
        sqlite3_finalize(ddlStmt)
        sqlite3_close(checkDB)

        let sBench0 = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 0, endUnix: 2, exercise: .benchPress, repCount: 4, confidence: 0.90, source: "r21_primary_100hz")
        let sSquat3 = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 3, endUnix: 6, exercise: .squat, repCount: 4, confidence: 0.90, source: "r21_primary_100hz")
        let sameA = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 1000, endUnix: 1015, exercise: .benchPress, repCount: 6, confidence: 0.91, source: "r21_primary_100hz")
        let sameB = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 1000, endUnix: 1015, exercise: .squat, repCount: 5, confidence: 0.89, source: "r21_primary_100hz")
        try db.persistShadowGymSets(source: "dev1", sets: [sBench0, sSquat3, sameA, sameB])
        XCTAssertEqual(try db.queryShadowGymSets(source: "dev1").count, 5)

        // CP33: Two disjoint same-exercise sets (0-2s and 3-5s bench press) stay distinct in both insertion orders and across replay
        for (idx, pair) in [
            [
                GymExerciseIntelligence.ExerciseSetSegment(startUnix: 0, endUnix: 2, exercise: .benchPress, repCount: 3, confidence: 0.90, source: "r21_primary_100hz"),
                GymExerciseIntelligence.ExerciseSetSegment(startUnix: 3, endUnix: 5, exercise: .benchPress, repCount: 3, confidence: 0.90, source: "r21_primary_100hz"),
            ],
            [
                GymExerciseIntelligence.ExerciseSetSegment(startUnix: 3, endUnix: 5, exercise: .benchPress, repCount: 3, confidence: 0.90, source: "r21_primary_100hz"),
                GymExerciseIntelligence.ExerciseSetSegment(startUnix: 0, endUnix: 2, exercise: .benchPress, repCount: 3, confidence: 0.90, source: "r21_primary_100hz"),
            ],
        ].enumerated() {
            let src = "cp33-\(idx)"
            try db.persistShadowGymSets(source: src, sets: [pair[0]])
            try db.persistShadowGymSets(source: src, sets: [pair[1]])
            try db.persistShadowGymSets(source: src, sets: pair)
            let loadedSameEx = try db.queryShadowGymSets(source: src)
            XCTAssertEqual(loadedSameEx.count, 2)
            XCTAssertEqual(loadedSameEx.map(\.startUnix), [0.0, 3.0])
            XCTAssertEqual(loadedSameEx.map(\.endUnix), [2.0, 5.0])
        }

        // CP34: Composite keyset pagination (limit: 1) retains all same-start exercises with zero skips or duplicates
        let cp34Curl = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 90, endUnix: 102, exercise: .bicepCurl, repCount: 8, confidence: 0.91, source: "r21_primary_100hz")
        let cp34Bench = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 100, endUnix: 112, exercise: .benchPress, repCount: 5, confidence: 0.90, source: "r21_primary_100hz")
        let cp34Squat = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 100, endUnix: 115, exercise: .squat, repCount: 6, confidence: 0.92, source: "r21_primary_100hz")
        try db.persistShadowGymSets(source: "cp34", sets: [cp34Curl, cp34Bench, cp34Squat])
        var pagedKeys: [(Int, GymExerciseIntelligence.ExerciseKind)] = []
        var curStart: Int? = nil
        var curEx: GymExerciseIntelligence.ExerciseKind? = nil
        while true {
            let page = try db.queryShadowGymSets(source: "cp34", limit: 1, beforeStartUnix: curStart, beforeExercise: curEx)
            if page.isEmpty { break }
            XCTAssertEqual(page.count, 1)
            pagedKeys.append((Int(page[0].startUnix.rounded()), page[0].exercise))
            curStart = Int(page[0].startUnix.rounded())
            curEx = page[0].exercise
        }
        XCTAssertEqual(pagedKeys.map { $0.0 }, [100, 100, 90])
        XCTAssertEqual(pagedKeys.map { $0.1 }, [.squat, .benchPress, .bicepCurl])

        // Higher-confidence downward correction replaces inflated count
        let benchDown = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 0, endUnix: 2, exercise: .benchPress, repCount: 3, confidence: 0.99, source: "r21_primary_100hz")
        try db.persistShadowGymSets(source: "dev1", sets: [benchDown])
        XCTAssertEqual(try db.queryShadowGymSets(source: "dev1").first(where: { $0.startUnix == 0 })?.repCount, 3)

        // Higher-provenance downward correction & authoritative replacement
        let r22Noisy = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 2000, endUnix: 2020, exercise: .shoulderPress, repCount: 6, confidence: 0.95, source: "r22_tag6_fallback")
        let r21Clean = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 2000, endUnix: 2020, exercise: .shoulderPress, repCount: 4, confidence: 0.85, source: "r21_primary_100hz")
        let r22Replay = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 2000, endUnix: 2020, exercise: .shoulderPress, repCount: 7, confidence: 0.99, source: "r22_tag6_fallback")
        let lowConf = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 2000, endUnix: 2020, exercise: .shoulderPress, repCount: 9, confidence: 0.55, source: "r21_primary_100hz")
        try db.persistShadowGymSets(source: "dev1", sets: [r22Noisy])
        try db.persistShadowGymSets(source: "dev1", sets: [r21Clean])
        try db.persistShadowGymSets(source: "dev1", sets: [r22Replay])
        try db.persistShadowGymSets(source: "dev1", sets: [lowConf])
        XCTAssertEqual(try db.queryShadowGymSets(source: "dev1").first(where: { $0.startUnix == 2000 })?.repCount, 4)

        let authFix = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 2000, endUnix: 2020, exercise: .shoulderPress, repCount: 3, confidence: 0.70, source: "r21_primary_100hz")
        try db.persistShadowGymSets(source: "dev1", sets: [authFix], authoritative: true)
        try db.persistShadowGymSets(source: "dev1", sets: [authFix], authoritative: true)
        XCTAssertEqual(try db.queryShadowGymSets(source: "dev1").first(where: { $0.startUnix == 2000 })?.repCount, 3)

        // Upward higher-confidence update on migrated row remains intact
        let benchUp = GymExerciseIntelligence.ExerciseSetSegment(startUnix: 500, endUnix: 522, exercise: .benchPress, repCount: 8, confidence: 0.94, source: "r21_primary_100hz")
        try db.persistShadowGymSets(source: "dev1", sets: [benchUp])
        XCTAssertEqual(try db.queryShadowGymSets(source: "dev1").first(where: { $0.startUnix == 500 })?.repCount, 8)
    }

    func testCP36ContinuousLabelPropagationAndProvenanceMerge() {
        let suite = "strap.cp36.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // Identical boundaries: V18 walk (conf 0.90) -> R21 run (conf 0.84) propagates "run"
        let v18Walk = ContinuousActivityIntelligence.ContinuousSession(
            startUnix: 200_000, endUnix: 200_600, sport: .walking, confidence: 0.90,
            provenance: .unavailable, meanHRBPM: 118, meanDynAccelG: 0.14,
            pausedSeconds: 0, orientationChanges: 2, spectralConsistencyCPM: nil
        )
        let r21RunIdent = ContinuousActivityIntelligence.ContinuousSession(
            startUnix: 200_000, endUnix: 200_600, sport: .running, confidence: 0.84,
            provenance: .r21Primary, meanHRBPM: 152, meanDynAccelG: 0.30,
            pausedSeconds: 0, orientationChanges: 4, spectralConsistencyCPM: nil
        )
        let actStore = ActivityStore(defaults: defaults)
        let projWalk = AppStore.userFacingActivitySession(from: v18Walk)!
        let projRun = AppStore.userFacingActivitySession(from: r21RunIdent)!
        XCTAssertEqual(projWalk.effectiveProvenanceRank, 1)
        XCTAssertEqual(projRun.effectiveProvenanceRank, 3)

        actStore.mergeDetected([projWalk])
        XCTAssertEqual(actStore.detectedActivities().first?.kind, "walk")
        actStore.mergeDetected([projRun])
        XCTAssertEqual(actStore.detectedActivities().count, 1)
        XCTAssertEqual(actStore.detectedActivities().first?.kind, "run")

        // Stale V18 / R22 replay (even longer duration) must not downgrade R21; restart retains R21
        let staleV18Long = ActivitySession(
            startUnix: 200_000, endUnix: 200_700, kind: "walk", steps: 1200,
            meanHR: 118, walkTicks: 700, runTicks: 0, provenanceRank: 1, confidence: 0.95
        )
        let staleR22Long = AppStore.userFacingActivitySession(from: ContinuousActivityIntelligence.ContinuousSession(
            startUnix: 200_000, endUnix: 200_700, sport: .cycling, confidence: 0.96,
            provenance: .r22Tag6Fallback, meanHRBPM: 132, meanDynAccelG: 0.18,
            pausedSeconds: 0, orientationChanges: 2, spectralConsistencyCPM: nil
        ))!
        actStore.mergeDetected([staleV18Long, staleR22Long])
        XCTAssertEqual(actStore.detectedActivities().first?.kind, "run")
        XCTAssertEqual(ActivityStore(defaults: defaults).detectedActivities().first?.kind, "run")

        // Changed boundaries & unvalidated sports map to shadow-safe "workout"
        for shadowSport in [ContinuousActivityIntelligence.SportKind.cycling, .elliptical, .rowing] {
            let sSuite = "strap.cp36.shadow.\(shadowSport.rawValue).\(UUID().uuidString)"
            let sDef = UserDefaults(suiteName: sSuite)!
            defer { sDef.removePersistentDomain(forName: sSuite) }
            let sAct = ActivityStore(defaults: sDef)
            let v18Base = AppStore.userFacingActivitySession(from: v18Walk)!
            let r21Up = AppStore.userFacingActivitySession(from: ContinuousActivityIntelligence.ContinuousSession(
                startUnix: 200_020, endUnix: 200_580, sport: shadowSport, confidence: 0.84,
                provenance: .r21Primary, meanHRBPM: 145, meanDynAccelG: 0.22,
                pausedSeconds: 0, orientationChanges: 5, spectralConsistencyCPM: nil
            ))!
            XCTAssertEqual(r21Up.kind, "workout")
            sAct.mergeDetected([v18Base])
            sAct.mergeDetected([r21Up])
            XCTAssertEqual(sAct.detectedActivities().count, 1)
            XCTAssertEqual(sAct.detectedActivities().first?.kind, "workout")

            // Deletion tombstone blocks R21 backfill resurrection
            if let victim = sAct.detectedActivities().first {
                sAct.deleteDetected(victim)
                sAct.mergeDetected([r21Up])
                XCTAssertTrue(sAct.detectedActivities().isEmpty)
            }
        }
    }

    func testCP37UserCorrectionDeterministicIdentityAndNoLeakage() {
        let suite = "strap.cp37.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // Legacy equidistant v1 ambiguity must not depend on dictionary order
        defaults.set(["band-100": "walk", "band-160": "run"], forKey: AppStore.detectedLabelOverrideKey)
        let store = AppStore(defaults: defaults)
        let refinedAmbig = ActivitySession(
            startUnix: 130, endUnix: 430, kind: "workout", steps: 0, meanHR: 120, walkTicks: 0, runTicks: 0
        )
        XCTAssertNil(store.userCorrectedActivityKind(for: refinedAmbig))
        defaults.set(["band-160": "run", "band-100": "walk"], forKey: AppStore.detectedLabelOverrideKey)
        XCTAssertNil(store.userCorrectedActivityKind(for: refinedAmbig))

        // A unique unowned v1 timestamp still supports legacy boundary refinement.
        defaults.set(["band-160": "run"], forKey: AppStore.detectedLabelOverrideKey)
        XCTAssertEqual(store.userCorrectedActivityKind(for: refinedAmbig)?.rawValue, "run")

        // Start the independent adjacency scenario without synthetic ambiguity keys.
        // In particular band-160 lies inside adjB and could be its genuine legacy edit.
        defaults.removeObject(forKey: AppStore.detectedLabelOverrideKey)
        // Adjacent non-overlapping session cannot steal another session's correction
        let adjA = ActivitySession(startUnix: 100, endUnix: 140, kind: "walk", steps: 100, meanHR: 112, walkTicks: 40, runTicks: 0)
        let adjB = ActivitySession(startUnix: 145, endUnix: 200, kind: "run", steps: 150, meanHR: 142, walkTicks: 0, runTicks: 55)
        store.activities.mergeDetected([adjA, adjB])
        store.setUserCorrectedActivity(adjA, kind: .cycling)
        XCTAssertEqual(store.userCorrectedActivityKind(for: adjA), .cycling)
        XCTAssertNil(store.userCorrectedActivityKind(for: adjB))

        // Boundary shift >60s on same session preserves v2 correction and keeps legacy v1 key intact
        let orig = ActivitySession(startUnix: 1000, endUnix: 1600, kind: "walk", steps: 500, meanHR: 116, walkTicks: 600, runTicks: 0, provenanceRank: 1)
        let shiftedR21 = ActivitySession(startUnix: 1080, endUnix: 1640, kind: "run", steps: 900, meanHR: 144, walkTicks: 0, runTicks: 560, provenanceRank: 3)
        store.activities.mergeDetected([orig])
        store.setUserCorrectedActivity(orig, kind: .cycling)
        store.activities.mergeDetected([shiftedR21])
        let mergedRow = store.activities.detectedActivities().first(where: { $0.startUnix >= 1000 })!
        XCTAssertEqual(mergedRow.kind, "run")
        XCTAssertEqual(store.userCorrectedActivityKind(for: mergedRow), .cycling)
        let v1Dict = defaults.dictionary(forKey: AppStore.detectedLabelOverrideKey) as? [String: String]
        XCTAssertEqual(v1Dict?["band-1000"], "cycling")

        // Relaunch retains corrections across sync
        let relaunched = AppStore(defaults: defaults)
        XCTAssertEqual(relaunched.userCorrectedActivityKind(for: mergedRow), .cycling)
    }

    func testCP37V2MirrorCannotLeakWhenOriginalSessionIsAbsent() {
        let suite = "strap.cp37.mirror.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults)
        let original = ActivitySession(startUnix: 5000, endUnix: 5040, kind: "walk", steps: 100, meanHR: 112, walkTicks: 40, runTicks: 0)
        let adjacent = ActivitySession(startUnix: 5045, endUnix: 5100, kind: "run", steps: 150, meanHR: 142, walkTicks: 0, runTicks: 55)
        // The original activity row need not still be in the detector's persisted list.
        store.setUserCorrectedActivity(original, kind: .cycling)
        XCTAssertEqual(store.userCorrectedActivityKind(for: original), .cycling)
        XCTAssertNil(store.userCorrectedActivityKind(for: adjacent))

        var legacy = defaults.dictionary(forKey: AppStore.detectedLabelOverrideKey) as? [String: String] ?? [:]
        XCTAssertEqual(legacy["band-5000"], "cycling")
        // An unrelated legacy-only edit must remain readable.
        legacy["band-5050"] = "run"
        defaults.set(legacy, forKey: AppStore.detectedLabelOverrideKey)
        XCTAssertEqual(store.userCorrectedActivityKind(for: adjacent)?.rawValue, "run")
        let relaunched = AppStore(defaults: defaults)
        XCTAssertEqual(relaunched.userCorrectedActivityKind(for: original), .cycling)
        XCTAssertEqual(relaunched.userCorrectedActivityKind(for: adjacent)?.rawValue, "run")
    }

    func testCP84ToCP96GapResetOrderedLowerBoundAndDeterministicTie() {
        func mkRow(_ t: Int, dyn: Double = 0.10, steps: Int = 0, spectral: Int = 123) -> V18Sample {
            sample(100_000 + t, hr: 110, dyn: dyn, steps: steps, gait: 0, spectralBin: spectral)
        }
        func mkIMU(_ rows: [V18Sample], switchAt: Int? = nil) -> [Int: PhysiologicalFeatureProvider.V21SecondSummary] {
            Dictionary(uniqueKeysWithValues: rows.map { r in
                let isPost = switchAt.map { r.unix >= 100_000 + $0 } ?? false
                return (r.unix, PhysiologicalFeatureProvider.V21SecondSummary(
                    unix: r.unix,
                    centeredAccelerationRMSG: isPost ? 0.17 : 0.10,
                    angularVelocityRMSDPS: isPost ? 50.0 : 20.0,
                    magnitudeVariationG: nil, adjacentChangeRMSG: nil,
                    meanGravityXG: nil, meanGravityYG: nil, meanGravityZG: nil,
                    accelSampleCount: 100, gyroSampleCount: 100,
                    gyroRailSampleCount: 0, accelRailSampleCount: 0
                ))
            })
        }

        // 1. CP84/CP95: 4x120s blocks separated by 300s missing gaps -> 4 independent sessions with 0 bridging
        let rows4x120 = (0..<4).flatMap { i in (i * 420)..<(i * 420 + 120) }.map { mkRow($0) }
        let res4 = ContinuousActivityIntelligence.detect(samples: rows4x120, imuByUnix: mkIMU(rows4x120))
        XCTAssertEqual(res4.count, 4)
        XCTAssertEqual(res4.map { $0.startUnix - 100_000 }, [0, 420, 840, 1260])
        XCTAssertEqual(res4.map { $0.endUnix - 100_000 }, [119, 539, 959, 1379])
        XCTAssertTrue(res4.allSatisfy { $0.pausedSeconds == 0 })

        // 2. CP85: 30s and 60s worn blocks separated by 300s/3600s gaps never bridge into a workout
        for blk in [30, 60] {
            for gap in [300, 3600] {
                let shortRows = (0..<4).flatMap { i in (i * (blk + gap))..<(i * (blk + gap) + blk) }.map { mkRow($0) }
                XCTAssertTrue(ContinuousActivityIntelligence.detect(samples: shortRows, imuByUnix: mkIMU(shortRows)).isEmpty)
            }
        }

        // 3. Configurable maxPauseS < 30s window width still splits on 15s gap
        let subRows = (0..<125).map { mkRow($0) } + (140..<270).map { mkRow($0) }
        let subRes = ContinuousActivityIntelligence.detect(samples: subRows, imuByUnix: mkIMU(subRows), maxPauseS: 10)
        XCTAssertEqual(subRes.count, 2)
        if subRes.count == 2 { XCTAssertLessThan(subRes[0].endUnix, subRes[1].startUnix) }

        // 4. CP88: Omitted boundary seconds must not reopen prior claimed workout span
        for missing: [Int] in [[], [194], [195], [196], Array(195..<200), Array(195..<210)] {
            let missSet = Set(missing)
            let bRows = (0..<480).filter { !missSet.contains($0) }.map { t in
                mkRow(t, dyn: t >= 180 ? 0.17 : 0.10, steps: t >= 180 ? 2 * (t - 180) : 0)
            }
            let bRes = ContinuousActivityIntelligence.detect(samples: bRows, imuByUnix: mkIMU(bRows, switchAt: 180))
            XCTAssertEqual(bRes.count, 2)
            if bRes.count == 2 { XCTAssertLessThan(bRes[0].endUnix, bRes[1].startUnix) }
        }
    }

    func testR21BoundaryUsesFifthElapsedSecondWithoutCrossingGap() {
        let start = 100_000
        let active = (0..<120).map { sample(start + $0, hr: 110, dyn: 0.10, spectralBin: 123) }
        func imuRow(_ unix: Int, quiet: Bool) -> PhysiologicalFeatureProvider.V21SecondSummary {
            PhysiologicalFeatureProvider.V21SecondSummary(
                unix: unix,
                centeredAccelerationRMSG: quiet ? 0.01 : 0.10,
                angularVelocityRMSDPS: quiet ? 2.0 : 20.0,
                magnitudeVariationG: nil, adjacentChangeRMSG: nil,
                meanGravityXG: nil, meanGravityYG: nil, meanGravityZG: nil,
                accelSampleCount: 100, gyroSampleCount: 100,
                gyroRailSampleCount: 0, accelRailSampleCount: 0
            )
        }
        let activeIMU = Dictionary(uniqueKeysWithValues: active.map { ($0.unix, imuRow($0.unix, quiet: false)) })
        for (gap, expectedEnd) in [(0, 124), (50, 119), (300, 119)] {
            let quiet = (120..<125).map { sample(start + gap + $0, spectralBin: 123) }
            let fifthUnix = start + gap + 124
            var imu = activeIMU
            imu[fifthUnix] = imuRow(fifthUnix, quiet: true)
            let workouts = ContinuousActivityIntelligence.detect(samples: active + quiet, imuByUnix: imu)
            XCTAssertEqual(workouts.map(\.startUnix), [start], "gap=\(gap)")
            XCTAssertEqual(workouts.map(\.endUnix), [start + expectedEnd], "gap=\(gap)")
        }
    }

    func testCP105PostGapGridResetAllOffsetsDurationsAndConsecutiveGaps() throws {
        func mkRow(_ t: Int, hr: Int = 110, dyn: Double = 0.10) -> V18Sample {
            sample(100_000 + t, hr: hr, dyn: dyn, steps: 0, gait: 0, spectralBin: 123)
        }
        func mkIMU(_ rows: [V18Sample], restRanges: [ClosedRange<Int>] = []) -> [Int: PhysiologicalFeatureProvider.V21SecondSummary] {
            Dictionary(uniqueKeysWithValues: rows.map { r in
                let rel = r.unix - 100_000
                let isRest = restRanges.contains { $0.contains(rel) }
                return (r.unix, PhysiologicalFeatureProvider.V21SecondSummary(
                    unix: r.unix,
                    centeredAccelerationRMSG: isRest ? 0.01 : 0.10,
                    angularVelocityRMSDPS: isRest ? 2.0 : 20.0,
                    magnitudeVariationG: nil, adjacentChangeRMSG: nil,
                    meanGravityXG: nil, meanGravityYG: nil, meanGravityZG: nil,
                    accelSampleCount: 100, gyroSampleCount: 100,
                    gyroRailSampleCount: 0, accelRailSampleCount: 0
                ))
            })
        }

        // 1. All 15 modulo-15 alignment offsets x post-gap durations 119..150s match isolated-session output
        for offset in 0..<15 {
            let preLen = 30 + offset
            let preRows = (0..<preLen).map { mkRow($0, hr: 62, dyn: 0.01) }
            for dur in 119...150 {
                let segStart = preLen + 300
                let segRows = (0..<dur).map { mkRow(segStart + $0) }
                let combined = ContinuousActivityIntelligence.detect(
                    samples: preRows + segRows,
                    imuByUnix: mkIMU(preRows + segRows, restRanges: [0...(preLen - 1)])
                )
                let isolated = ContinuousActivityIntelligence.detect(samples: segRows, imuByUnix: mkIMU(segRows))
                if dur == 119 {
                    XCTAssertTrue(isolated.isEmpty)
                    XCTAssertTrue(combined.isEmpty)
                } else {
                    XCTAssertEqual(isolated.count, 1)
                    XCTAssertEqual(combined.count, isolated.count, "offset=\(offset) dur=\(dur)")
                    if let c = combined.first, let iso = isolated.first {
                        XCTAssertEqual(c.startUnix, iso.startUnix)
                        XCTAssertEqual(c.endUnix, iso.endUnix)
                        XCTAssertEqual(c.sport, iso.sport)
                        XCTAssertEqual(c.confidence, iso.confidence, accuracy: 1e-9)
                        XCTAssertEqual(try XCTUnwrap(c.meanHRBPM), try XCTUnwrap(iso.meanHRBPM), accuracy: 1e-9)
                        XCTAssertEqual(c.meanDynAccelG, iso.meanDynAccelG, accuracy: 1e-9)
                        XCTAssertEqual(c.pausedSeconds, iso.pausedSeconds)
                        XCTAssertEqual(c.confirmedUnix, iso.confirmedUnix)
                        XCTAssertEqual(c.detectionLatencyS, iso.detectionLatencyS)
                    }
                }
            }
        }

        // 2. Consecutive gaps across intermediate short fragments match isolated evaluation of final segment
        let p0 = (0..<127).map { mkRow($0) }
        for midLen in [1, 5, 14, 15, 29] {
            let p1 = (0..<midLen).map { mkRow(500 + $0, hr: 62, dyn: 0.01) }
            let p2 = (0..<midLen).map { mkRow(900 + $0, hr: 62, dyn: 0.01) }
            for dur in [119, 120, 125, 134, 135, 150] {
                let seg = (0..<dur).map { mkRow(1500 + $0) }
                let allRows = p0 + p1 + p2 + seg
                let combined = ContinuousActivityIntelligence.detect(
                    samples: allRows,
                    imuByUnix: mkIMU(allRows, restRanges: [500...1399])
                )
                let expected = ContinuousActivityIntelligence.detect(samples: p0, imuByUnix: mkIMU(p0))
                    + ContinuousActivityIntelligence.detect(samples: seg, imuByUnix: mkIMU(seg))
                XCTAssertEqual(combined.map(\.startUnix), expected.map(\.startUnix))
                XCTAssertEqual(combined.map(\.endUnix), expected.map(\.endUnix))
                XCTAssertEqual(combined.map(\.sport), expected.map(\.sport))
            }
        }

        // 3. Sub-window gap (maxPauseS=10 < 30) consecutive splits preserve isolated equivalence
        let subFrag = (0..<7).map { mkRow(145 + $0, hr: 62, dyn: 0.01) }
        let subSeg = (0..<125).map { mkRow(170 + $0) }
        let subAll = p0 + subFrag + subSeg
        let subCombined = ContinuousActivityIntelligence.detect(
            samples: subAll,
            imuByUnix: mkIMU(subAll, restRanges: [145...159]),
            maxPauseS: 10
        )
        let subExpected = ContinuousActivityIntelligence.detect(samples: p0, imuByUnix: mkIMU(p0), maxPauseS: 10)
            + ContinuousActivityIntelligence.detect(samples: subSeg, imuByUnix: mkIMU(subSeg), maxPauseS: 10)
        XCTAssertEqual(subCombined.map(\.startUnix), subExpected.map(\.startUnix))
        XCTAssertEqual(subCombined.map(\.endUnix), subExpected.map(\.endUnix))
        XCTAssertEqual(subCombined.map(\.sport), subExpected.map(\.sport))
    }

    func testRowingStrokeRateDoesNotCountFlatSamplesOrGaps() {
        func score(_ values: [Double], stride: Int = 1) -> Double {
            let rows: [PhysiologicalFeatureProvider.V21SecondSummary] = values.enumerated().map { pair in
                PhysiologicalFeatureProvider.V21SecondSummary(
                    unix: 90_000 + pair.offset * stride,
                    centeredAccelerationRMSG: pair.element, angularVelocityRMSDPS: 55.0,
                    magnitudeVariationG: nil, adjacentChangeRMSG: nil,
                    meanGravityXG: nil, meanGravityYG: nil, meanGravityZG: nil,
                    accelSampleCount: 100, gyroSampleCount: 100,
                    gyroRailSampleCount: 0, accelRailSampleCount: 0
                )
            }
            return ContinuousActivityIntelligence.rowingSignatureScore(
                r21Rows: rows, spectralCPM: nil, zcX: 0, zcZ: 0, stepSPM: 0
            )
        }

        let flat = Array(repeating: 0.25, count: 30)
        let plateau = Array(repeating: [0.125, 0.25, 0.375, 0.25], count: 8).flatMap { $0 }
        let alternating = Array(repeating: [0.125, 0.375], count: 15).flatMap { $0 }
        XCTAssertEqual(score(flat), 0.0)
        XCTAssertEqual(score(plateau), 0.0)
        XCTAssertEqual(score(alternating, stride: 2), 0.0)
        XCTAssertEqual(score(alternating), 0.30, accuracy: 0.000001)
    }

    func testBatch89RowingStrokeRateEllipticalSymmetryRunningAndGymRestQuiescence() throws {
        // 1. Fixed rowing stroke rate (~30 SPM across 30s R21 window)
        let rowV18 = (0..<180).map { t in
            sample(50_000 + t, hr: 136, dyn: 0.16, gx: 0.8, gy: 0.1, gz: 0.5, steps: 2, gait: 0)
        }
        let rowR21 = Dictionary(uniqueKeysWithValues: (0..<180).map { t in
            (50_000 + t, PhysiologicalFeatureProvider.V21SecondSummary(
                unix: 50_000 + t, centeredAccelerationRMSG: t % 2 == 0 ? 0.22 : 0.12,
                angularVelocityRMSDPS: 55.0, magnitudeVariationG: nil, adjacentChangeRMSG: nil,
                meanGravityXG: nil, meanGravityYG: nil, meanGravityZG: nil,
                accelSampleCount: 100, gyroSampleCount: 100,
                gyroRailSampleCount: 0, accelRailSampleCount: 0
            ))
        })
        let rowSessions = ContinuousActivityIntelligence.detect(samples: rowV18, imuByUnix: rowR21, restingHR: 60.0)
        XCTAssertEqual(rowSessions.count, 1)
        XCTAssertEqual(rowSessions[0].sport, .rowing)

        // 2. Normal running with high gyro + high steps must not be rejected as a conflict
        let runV18 = (0..<150).map { t in
            sample(51_000 + t, hr: 70, dyn: 0.32, gx: 0.2, gy: 0.9, gz: 0.3, steps: t * 3, gait: 2)
        }
        let runR21 = Dictionary(uniqueKeysWithValues: (0..<150).map { t in
            (51_000 + t, PhysiologicalFeatureProvider.V21SecondSummary(
                unix: 51_000 + t, centeredAccelerationRMSG: 0.32,
                angularVelocityRMSDPS: 95.0, magnitudeVariationG: nil, adjacentChangeRMSG: nil,
                meanGravityXG: nil, meanGravityYG: nil, meanGravityZG: nil,
                accelSampleCount: 100, gyroSampleCount: 100,
                gyroRailSampleCount: 0, accelRailSampleCount: 0
            ))
        })
        let runSessions = ContinuousActivityIntelligence.detect(samples: runV18, imuByUnix: runR21, restingHR: 62.0)
        XCTAssertEqual(runSessions.count, 1)
        XCTAssertEqual(runSessions[0].sport, .running)

        // 3. Gym post-sets rest quiescence matches finalized set boundaries cleanly
        let squat = synthGymWave(seconds: 14.0, hz: 50.0, repHz: 0.4, gxDC: 0.20, gyDC: 0.92, gzDC: 0.20, axAmp: 0.04, ayAmp: 0.35, azAmp: 0.10, gyroAmpDPS: 8.0)
        let quiet = synthGymWave(seconds: 14.0, hz: 50.0, repHz: 0.4, gxDC: 0.0, gyDC: 0.0, gzDC: 1.0, axAmp: 0.004, ayAmp: 0.004, azAmp: 0.004, gyroAmpDPS: 1.0)
        func workoutAxis(_ active: [Double], _ rest: [Double]) -> [Double] {
            var axis = active
            axis.append(contentsOf: rest)
            axis.append(contentsOf: active)
            return axis
        }
        let ax = workoutAxis(squat.ax, quiet.ax)
        let ay = workoutAxis(squat.ay, quiet.ay)
        let az = workoutAxis(squat.az, quiet.az)
        let gx = workoutAxis(squat.gx, quiet.gx)
        let gy = workoutAxis(squat.gy, quiet.gy)
        let gz = workoutAxis(squat.gz, quiet.gz)
        let summary = GymExerciseIntelligence.analyzeSession(
            ax: ax, ay: ay, az: az,
            gxDPS: gx, gyDPS: gy, gzDPS: gz,
            sampleRateHz: 50.0
        )
        XCTAssertEqual(summary.sets.count, 2)
        XCTAssertEqual(summary.rests.count, 1)
        let rest = try XCTUnwrap(summary.rests.first)
        let firstSet = try XCTUnwrap(summary.sets.first)
        let nextSet = try XCTUnwrap(summary.sets.dropFirst().first)
        XCTAssertEqual(rest.startUnix, firstSet.endUnix, accuracy: 0.02)
        XCTAssertEqual(rest.endUnix, nextSet.startUnix, accuracy: 0.02)
    }

    func testContinuousSessionStepDeltaPropagatesAndLegacyJSONDefaultsToZero() throws {
        // Legacy persisted JSON without stepDelta must still decode cleanly.
        let legacyJSON = """
        {
          "startUnix": 1770000000,
          "endUnix": 1770000300,
          "sport": "walking",
          "confidence": 0.91,
          "provenance": "r21_primary_100hz",
          "meanHRBPM": 115.0,
          "meanDynAccelG": 0.14,
          "pausedSeconds": 0,
          "orientationChanges": 2
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ContinuousActivityIntelligence.ContinuousSession.self, from: legacyJSON)
        XCTAssertEqual(decoded.stepDelta, 0)

        // Real continuous walk detection computes and propagates non-zero steps to ActivitySession.
        let start = 1_770_100_000
        let walkSamples = (0..<180).map { i in
            sample(start + i, hr: 118, dyn: 0.15, steps: i * 2, gait: 1, spectralBin: 123)
        }
        let detected = ContinuousActivityIntelligence.detect(samples: walkSamples)
        let first = try XCTUnwrap(detected.first)
        XCTAssertGreaterThan(first.stepDelta, 0)
        let projected = try XCTUnwrap(AppStore.userFacingActivitySession(from: first))
        XCTAssertEqual(projected.steps, first.stepDelta)

        // DailyStepLedger minimum reconciliation matches across Home and HealthView paths.
        XCTAssertEqual(DailyStepLedger.bestRecordedMinimum(archive: 900, ledger: 1240), 1240)
        XCTAssertEqual(DailyStepLedger.bestRecordedMinimum(archive: nil, ledger: 320), 320)
        XCTAssertEqual(DailyStepLedger.bestRecordedMinimum(archive: 500, ledger: nil), 500)
    }

    func testV8UnavailableMotionDoesNotBecomeAHoldOrEmbedding() {
        typealias Gym = GymExerciseIntelligence
        let zeros = [Double](repeating: 0, count: 12)
        let ones = [Double](repeating: 1, count: 12)
        let invalid: [([Double], [Double], [Double], Double)] = [
            ([], [], [], 50),
            (zeros, Array(zeros.dropLast()), ones, 50),
            (zeros, zeros, ones, 0),
            (zeros, zeros, ones, .infinity),
            (Array(zeros.dropLast()) + [.nan], zeros, ones, 50),
            (zeros, zeros, zeros, 50),
        ]
        for (ax, ay, az, hz) in invalid {
            let f = Gym.extractStationaryHandFeatures(ax: ax, ay: ay, az: az, sampleRateHz: hz,
                                                       hrBPM: 108, restingHRBPM: 62)
            XCTAssertEqual(Gym.classifyStationaryVsRest(f), .unavailable)
            XCTAssertFalse(f.hasUsableMotion)
            XCTAssertTrue(f.asVector.isEmpty)
            XCTAssertTrue(Gym.embedBiomechHybrid79D(ax: ax, ay: ay, az: az, sampleRateHz: hz).isEmpty)
            XCTAssertEqual(Gym.countLowAmplitudeReps(ax: ax, ay: ay, az: az, sampleRateHz: hz), 0)
        }
        let rest = synthGymWave(seconds: 8.0, hz: 50.0, repHz: 0.4, gxDC: 0.0, gyDC: 0.0, gzDC: 1.0, axAmp: 0.002, ayAmp: 0.002, azAmp: 0.002, gyroAmpDPS: 0.5)
        let badGyro = [Double](repeating: .nan, count: rest.ax.count)
        let f = Gym.extractStationaryHandFeatures(ax: rest.ax, ay: rest.ay, az: rest.az,
                                                   gxDPS: badGyro, gyDPS: rest.gy, gzDPS: rest.gz,
                                                   hrBPM: .infinity, restingHRBPM: 62)
        XCTAssertTrue(f.hasUsableMotion)
        XCTAssertFalse(f.hasGyro)
        XCTAssertNil(f.hrDeltaBPM)
        XCTAssertEqual(Gym.classifyStationaryVsRest(f), .stationaryRest)
        XCTAssertEqual(Gym.embedBiomechHybrid79D(ax: rest.ax, ay: rest.ay, az: rest.az,
                                                 gxDPS: badGyro, gyDPS: rest.gy, gzDPS: rest.gz),
                       Gym.embedBiomechHybrid79D(ax: rest.ax, ay: rest.ay, az: rest.az))
    }

    func testV8HierarchyAbstainsOnIncompleteModelAndCrossFamilyTie() {
        typealias Gym = GymExerciseIntelligence
        func score(_ centroids: [String: [[Double]]], _ families: [String: String])
            -> (family: String?, label: String?, familySim: Double, exactSim: Double) {
            Gym.scoreBiomechHierarchical(feats: [1], mu: [0], sd: [1], fw: [1], wg: [0],
                                         centroids: centroids, familyByLabel: families)
        }
        let invalid: [([String: [[Double]]], [String: String])] = [
            (["triband": [[1]]], [:]),
            (["row": []], ["row": "horizontal_pull"]),
            (["row": [[1, 0]]], ["row": "horizontal_pull"]),
            (["row": [[.nan]]], ["row": "horizontal_pull"]),
            (["row": [[1]]], ["row": "unknown"]),
        ]
        for (centroids, families) in invalid {
            let result = score(centroids, families)
            XCTAssertNil(result.family)
            XCTAssertNil(result.label)
        }
        let badShape = Gym.scoreBiomechHierarchical(feats: [1], mu: [0], sd: [], fw: [1], wg: [0],
                                                     centroids: ["row": [[1]]], familyByLabel: ["row": "horizontal_pull"])
        XCTAssertNil(badShape.family)
        XCTAssertNil(badShape.label)
        let families = ["row": "horizontal_pull", "press": "horizontal_push"]
        for centroids in [["row": [[1.0]], "press": [[1.0]]], ["press": [[1.0]], "row": [[1.0]]]] {
            let result = score(centroids, families)
            XCTAssertNil(result.family)
            XCTAssertNil(result.label)
        }
        let valid = score(["row": [[1]], "press": [[0.5]]], families)
        XCTAssertEqual(valid.family, "horizontal_pull")
        XCTAssertEqual(valid.label, "row")
    }

    func testV8StationaryHandLowAmpRepsAndBiomechHierarchy() {
        typealias Gym = GymExerciseIntelligence

        let rest = synthGymWave(seconds: 8.0, hz: 50.0, repHz: 0.4, gxDC: 0.0, gyDC: 0.0, gzDC: 1.0, axAmp: 0.002, ayAmp: 0.002, azAmp: 0.002, gyroAmpDPS: 0.5)
        let fRest = Gym.extractStationaryHandFeatures(ax: rest.ax, ay: rest.ay, az: rest.az, gxDPS: rest.gx, gyDPS: rest.gy, gzDPS: rest.gz, sampleRateHz: 50.0)
        XCTAssertEqual(Gym.classifyStationaryVsRest(fRest), .stationaryRest)
        XCTAssertEqual(Gym.countLowAmplitudeReps(ax: rest.ax, ay: rest.ay, az: rest.az, gxDPS: rest.gx, gyDPS: rest.gy, gzDPS: rest.gz, sampleRateHz: 50.0), 0)

        let fIso = Gym.extractStationaryHandFeatures(ax: rest.ax, ay: rest.ay, az: rest.az, gxDPS: rest.gx, gyDPS: rest.gy, gzDPS: rest.gz, sampleRateHz: 50.0, hrBPM: 108.0, restingHRBPM: 62.0)
        XCTAssertEqual(Gym.classifyStationaryVsRest(fIso), .isometricStaticHold)

        let low = synthGymWave(seconds: 12.0, hz: 50.0, repHz: 0.5, gxDC: 0.0, gyDC: 0.98, gzDC: 0.10, axAmp: 0.0, ayAmp: 0.056, azAmp: 0.0, gyroAmpDPS: 6.0)
        let fLow = Gym.extractStationaryHandFeatures(ax: low.ax, ay: low.ay, az: low.az, gxDPS: low.gx, gyDPS: low.gy, gzDPS: low.gz, sampleRateHz: 50.0)
        XCTAssertGreaterThanOrEqual(fLow.dynRMSG, 0.025)
        XCTAssertLessThan(fLow.dynRMSG, 0.06)
        XCTAssertEqual(Gym.classifyStationaryVsRest(fLow), .lowAmpPeriodic)
        let lowReps = Gym.countLowAmplitudeReps(ax: low.ax, ay: low.ay, az: low.az, gxDPS: low.gx, gyDPS: low.gy, gzDPS: low.gz, sampleRateHz: 50.0)
        XCTAssertTrue((4...7).contains(lowReps), "Expected 4...7 low-amp reps, got \(lowReps)")

        let dyn = synthGymWave(seconds: 10.0, hz: 50.0, repHz: 1.0, gxDC: 0.0, gyDC: 0.9, gzDC: 0.2, axAmp: 0.3, ayAmp: 0.5, azAmp: 0.3, gyroAmpDPS: 90.0)
        XCTAssertEqual(Gym.classifyStationaryVsRest(Gym.extractStationaryHandFeatures(ax: dyn.ax, ay: dyn.ay, az: dyn.az, gxDPS: dyn.gx, gyDPS: dyn.gy, gzDPS: dyn.gz, sampleRateHz: 50.0)), .dynamicExercise)
        XCTAssertEqual(Gym.countLowAmplitudeReps(ax: dyn.ax, ay: dyn.ay, az: dyn.az, gxDPS: dyn.gx, gyDPS: dyn.gy, gzDPS: dyn.gz, sampleRateHz: 50.0), 0)

        XCTAssertEqual(Gym.biomechanicalFamily(for: .benchPress), .horizontalPush)
        XCTAssertEqual(Gym.biomechanicalFamily(for: .chestPress), .horizontalPush)
        XCTAssertEqual(Gym.biomechanicalFamily(for: .shoulderPress), .verticalPush)
        XCTAssertEqual(Gym.biomechanicalFamily(for: .bicepCurl), .elbowFlexionExtension)
        XCTAssertEqual(Gym.biomechanicalFamily(for: .dumbbellRow), .horizontalPull)
        XCTAssertEqual(Gym.biomechanicalFamily(for: .pullUp), .verticalPull)

        let e79 = Gym.embedBiomechHybrid79D(ax: low.ax, ay: low.ay, az: low.az, gxDPS: low.gx, gyDPS: low.gy, gzDPS: low.gz, sampleRateHz: 50.0)
        XCTAssertEqual(e79.count, 79)

        let scored = Gym.scoreBiomechHierarchical(
            feats: [1.0, 0.0, 0.0, 0.0],
            mu: [0.0, 0.0, 0.0, 0.0],
            sd: [1.0, 1.0, 1.0, 1.0],
            fw: [1.0, 1.0, 1.0, 1.0],
            wg: [0.0, 0.0, 0.0, 0.0],
            centroids: ["bench_press": [[1.0, 0.0, 0.0, 0.0]], "chest_press": [[1.0, 0.0, 0.0, 0.0]]],
            familyByLabel: ["bench_press": "horizontal_push", "chest_press": "horizontal_push"],
            famMinSim: 0.5,
            exactMinMargin: 0.05
        )
        XCTAssertEqual(scored.family, "horizontal_push")
        XCTAssertNil(scored.label)
        XCTAssertEqual(scored.familySim, 1.0, accuracy: 1e-6)
    }

    func testV9InvalidModelRejectsWithoutScoringOrLabels() throws {
        typealias Gym = GymExerciseIntelligence
        let model = try XCTUnwrap(Gym.defaultV9SubspaceOODModel)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(model)) as? [String: Any])
        let wave = synthGymWave(seconds: 4, hz: 25, repHz: 0.45, gxDC: 0.15, gyDC: 0.90, gzDC: 0.25,
                                axAmp: 0.05, ayAmp: 0.55, azAmp: 0.05, gyroAmpDPS: 22)
        func score(_ m: Gym.SubspaceOODModel) -> Gym.SubspaceOODDecision {
            Gym.scoreSubspaceOODGate(ax: wave.ax, ay: wave.ay, az: wave.az,
                                      gxDPS: wave.gx, gyDPS: wave.gy, gzDPS: wave.gz, model: m, sampleRateHz: 25)
        }
        let invalid: [String: Any] = [
            "family_by_label": [String: String](),
            "fisher_sd": [Double](),
            "pca_proj": [[Double]()],
            "diag_cls_stats": [String: Any](),
            "gate_weights": [Double](),
            "fisher_centroids": ["bad": [[Double]]()],
            "gate_threshold": "NaN",
        ]
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        for (field, value) in invalid {
            var json = original
            json[field] = value
            let decoded = try decoder.decode(Gym.SubspaceOODModel.self, from: JSONSerialization.data(withJSONObject: json))
            let result = score(decoded)
            XCTAssertFalse(result.accepted, field)
            XCTAssertEqual(result.rejectedReason, "invalid_model", field)
            XCTAssertNil(result.topExercise, field)
            XCTAssertNil(result.topFamily, field)
            XCTAssertNil(result.hierarchicalExercise, field)
        }
        let valid = score(model)
        XCTAssertTrue(valid.oodProb.isFinite)
        XCTAssertEqual(valid.rejectedReason, "subspace_ood")
        let zero = [Double](repeating: 0, count: 100)
        let missing = Gym.scoreSubspaceOODGate(ax: zero, ay: zero, az: zero, model: model, sampleRateHz: 25)
        XCTAssertFalse(missing.accepted)
        XCTAssertEqual(missing.rejectedReason, "unavailable_motion")

        var tie = original
        let center = try XCTUnwrap(model.fisherCentroids["pushups"]?.first)
        tie["fisher_centroids"] = ["pushups": [center], "dumbbell_rows": [center]]
        tie["gate_weights"] = [Double](repeating: 0, count: 11)
        tie["gate_bias"] = 30.0
        let tied = score(try decoder.decode(Gym.SubspaceOODModel.self, from: JSONSerialization.data(withJSONObject: tie)))
        XCTAssertTrue(tied.accepted)
        XCTAssertNil(tied.topExercise)
        XCTAssertNil(tied.topFamily)
        XCTAssertNil(tied.hierarchicalExercise)
    }

    func testV9ShadowDiscardsMalformedAccelRecords() {
        typealias Detector = ContinuousActivityIntelligence
        let axis = [Double](repeating: 1, count: 25)
        let rows = (1000..<1004).map { sample($0) }
        var raw: [Int: Detector.RawIMUSecondWindow] = [:]
        for i in 1000..<1004 {
            raw[i] = Detector.RawIMUSecondWindow(
                unix: i, ax: axis, ay: i == 1001 ? Array(axis.dropLast()) : axis, az: axis,
                gxDPS: nil, gyDPS: nil, gzDPS: nil, accelRailSamples: 0, gyroRailSamples: 0
            )
        }
        let result = Detector.evaluateShadowGymOOD(spanSamples: rows, rawIMUByUnix: raw)
        XCTAssertEqual(result.acceptedWindows, 0)
        XCTAssertEqual(result.rejectedWindows, 0)
        XCTAssertEqual(result.setCount, 0)
        XCTAssertEqual(result.repCount, 0)
    }

    func testV9SubspaceOODGateAndShadowContinuousIntegration() throws {
        typealias Gym = GymExerciseIntelligence
        let model = try XCTUnwrap(Gym.defaultV9SubspaceOODModel)
        XCTAssertEqual(model.pcaProj.count, 20)
        XCTAssertEqual(model.fisherMu.count, 79)

        let rest = synthGymWave(seconds: 4.0, hz: 25.0, repHz: 0.4, gxDC: 0.0, gyDC: 0.0, gzDC: 1.0, axAmp: 0.002, ayAmp: 0.002, azAmp: 0.002, gyroAmpDPS: 0.5)
        let decRest = Gym.scoreSubspaceOODGate(ax: rest.ax, ay: rest.ay, az: rest.az, gxDPS: rest.gx, gyDPS: rest.gy, gzDPS: rest.gz, model: model, sampleRateHz: 25.0)
        XCTAssertFalse(decRest.accepted)
        XCTAssertEqual(decRest.rejectedReason, "low_motion")

        let oodN = 100
        let oodAx: [Double] = (0..<oodN).map { i -> Double in
            let time = Double(i) / 25.0
            let phase = 2.0 * Double.pi * 2.4 * time
            let wave = 0.45 * sin(phase)
            let sign: Double = i % 3 == 0 ? 1.0 : -1.0
            return wave + 0.35 * sign
        }
        let oodAy = (0..<oodN).map { i in -0.2 + 0.55 * cos(2.0 * .pi * 2.2 * (Double(i) / 25.0)) }
        let oodAz = (0..<oodN).map { i in 0.8 + 0.40 * sin(2.0 * .pi * 2.7 * (Double(i) / 25.0)) }
        let oodGx = (0..<oodN).map { i in 140.0 * sin(2.0 * .pi * 2.6 * (Double(i) / 25.0)) }
        let oodGy = (0..<oodN).map { i in 110.0 * cos(2.0 * .pi * 2.4 * (Double(i) / 25.0)) }
        let oodGz = (0..<oodN).map { i in 95.0 * sin(2.0 * .pi * 2.9 * (Double(i) / 25.0)) }
        let decOOD = Gym.scoreSubspaceOODGate(ax: oodAx, ay: oodAy, az: oodAz, gxDPS: oodGx, gyDPS: oodGy, gzDPS: oodGz, model: model, sampleRateHz: 25.0)
        XCTAssertFalse(decOOD.accepted)
        XCTAssertEqual(decOOD.rejectedReason, "subspace_ood")
        XCTAssertGreaterThan(decOOD.dffs, 0.0)

        // Legacy ContinuousSession JSON without V9 shadow fields still decodes cleanly.
        let legacyJSON = """
        {
          "startUnix": 1770000000,
          "endUnix": 1770000300,
          "sport": "strength_training",
          "confidence": 0.88,
          "provenance": "r21_primary_100hz",
          "meanHRBPM": 120.0,
          "meanDynAccelG": 0.16,
          "pausedSeconds": 0,
          "orientationChanges": 4
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ContinuousActivityIntelligence.ContinuousSession.self, from: legacyJSON)
        XCTAssertEqual(decoded.shadowGymOODAcceptedWindows, 0)
        XCTAssertEqual(decoded.shadowGymOODRejectedWindows, 0)
        XCTAssertEqual(decoded.shadowGymSetCount, 0)
        XCTAssertEqual(decoded.shadowGymRepCount, 0)
    }

    func testAutomaticContinuousWalkAdmissionUsesExistingFloorWithoutChangingMotionEvidence() throws {
        typealias Continuous = ContinuousActivityIntelligence
        let floor = ActivityDetect.walkWorkoutMinSessionS
        XCTAssertEqual(floor, 600)

        func candidate(seconds: Int, sport: Continuous.SportKind = .walking,
                       provenance: FirmwareMotionTelemetry.MotionSourceProvenance) -> Continuous.ContinuousSession {
            Continuous.ContinuousSession(
                startUnix: 100_000, endUnix: 100_000 + seconds - 1,
                sport: sport, confidence: 0.90, provenance: provenance,
                meanHRBPM: 110, meanDynAccelG: 0.18,
                pausedSeconds: 0, orientationChanges: 2, spectralConsistencyCPM: nil,
                stepDelta: 2 * seconds
            )
        }

        // Synthetic office-to-parking movement, not a claim about the person's
        // cadence or sensors. Even good motion evidence is not automatically a workout.
        for provenance in [FirmwareMotionTelemetry.MotionSourceProvenance.unavailable,
                           .r22Tag6Fallback, .r21Primary] {
            for seconds in [120, 420, floor - 1] {
                let movement = candidate(seconds: seconds, provenance: provenance)
                let original = movement
                let projected = try XCTUnwrap(AppStore.userFacingActivitySession(from: movement))
                XCTAssertEqual(projected.kind, "walk")
                XCTAssertEqual(projected.durationS, seconds)
                XCTAssertEqual(projected.steps, movement.stepDelta)
                XCTAssertTrue(AppStore.automaticContinuousWorkoutsForAdmission(from: [movement]).isEmpty)
                XCTAssertEqual(movement, original, "Motion analysis evidence must not be rewritten")
            }

            for seconds in [floor, floor + 1, 900] {
                let walking = candidate(seconds: seconds, provenance: provenance)
                let admissions = AppStore.automaticContinuousWorkoutsForAdmission(from: [walking])
                let admitted = try XCTUnwrap(admissions.first)
                let projection = try XCTUnwrap(AppStore.userFacingActivitySession(from: walking))
                XCTAssertEqual(admissions, [projection])
                XCTAssertEqual(admitted, projection)
                XCTAssertEqual(admitted.durationS, seconds)
                XCTAssertEqual(admitted.steps, walking.stepDelta)
            }
        }

        // This existing walking rule is not a new floor for any other sport.
        for sport in Continuous.SportKind.allCases where sport != .walking {
            let movement = candidate(seconds: 420, sport: sport, provenance: .r21Primary)
            let projected = AppStore.userFacingActivitySession(from: movement).map { [$0] } ?? []
            XCTAssertEqual(AppStore.automaticContinuousWorkoutsForAdmission(from: [movement]), projected)
        }
    }

    func testAutomaticWalkAdmissionNeverPromotesAnOverlapLoser() throws {
        typealias Continuous = ContinuousActivityIntelligence
        func movement(start: Int = 100_000, seconds: Int, sport: Continuous.SportKind = .walking,
                      provenance: FirmwareMotionTelemetry.MotionSourceProvenance) -> Continuous.ContinuousSession {
            .init(startUnix: start, endUnix: start + seconds - 1, sport: sport,
                  confidence: 0.90, provenance: provenance, meanHRBPM: 110,
                  meanDynAccelG: 0.18, pausedSeconds: 0, orientationChanges: 2,
                  spectralConsistencyCPM: nil, stepDelta: 2 * seconds)
        }
        let shortWinner = movement(seconds: 420, provenance: .r21Primary)
        let longerLoser = movement(start: 100_030, seconds: 600, provenance: .r22Tag6Fallback)
        let otherKindLoser = movement(start: 100_030, seconds: 420, sport: .running,
                                      provenance: .r22Tag6Fallback)
        let disjoint = movement(start: 102_000, seconds: 420, sport: .running, provenance: .r21Primary)
        let projectedShort = try XCTUnwrap(AppStore.userFacingActivitySession(from: shortWinner))
        let projectedDisjoint = try XCTUnwrap(AppStore.userFacingActivitySession(from: disjoint))

        // The old rank/overlap reducer chooses the short walk in either
        // input order. A duration gate must not let the prior loser through.
        for loser in [longerLoser, otherKindLoser] {
            for overlapOrder in [[shortWinner, loser], [loser, shortWinner]] {
                let original = AppStore.deduplicateContinuousCandidates(
                    overlapOrder.compactMap(AppStore.userFacingActivitySession(from:)))
                XCTAssertEqual(original, [projectedShort])
                XCTAssertTrue(AppStore.automaticContinuousWorkoutsForAdmission(from: overlapOrder).isEmpty)

                let withDisjoint = overlapOrder + [disjoint]
                let allOriginal = AppStore.deduplicateContinuousCandidates(
                    withDisjoint.compactMap(AppStore.userFacingActivitySession(from:)))
                XCTAssertEqual(allOriginal, [projectedShort, projectedDisjoint])
                XCTAssertEqual(AppStore.automaticContinuousWorkoutsForAdmission(from: withDisjoint), [projectedDisjoint])
            }
        }

        // Preserve eligible original winners, even where a short walk was
        // present: neither rank priority nor nonwalking admission changes.
        let weakerShort = movement(seconds: 420, provenance: .unavailable)
        for winner in [longerLoser, otherKindLoser] {
            let projectedWinner = try XCTUnwrap(AppStore.userFacingActivitySession(from: winner))
            for ordered in [[weakerShort, winner], [winner, weakerShort]] {
                let original = AppStore.deduplicateContinuousCandidates(
                    ordered.compactMap(AppStore.userFacingActivitySession(from:)))
                XCTAssertEqual(original, [projectedWinner])
                XCTAssertEqual(AppStore.automaticContinuousWorkoutsForAdmission(from: ordered), original)
            }
        }
    }

    func testAutomaticContinuousAdmissionPreservesRetainedCorrectedAndExplicitActivityArchives() throws {
        func verifyIsolatedArchive() throws {
            let suite = "strap.continuous.walk.admission.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = ActivityStore(defaults: defaults)
            let start = 1_800_000_000

            func movement(_ offset: Int, seconds: Int,
                          sport: ContinuousActivityIntelligence.SportKind = .walking,
                          provenance: FirmwareMotionTelemetry.MotionSourceProvenance = .r21Primary) -> ContinuousActivityIntelligence.ContinuousSession {
                ContinuousActivityIntelligence.ContinuousSession(
                    startUnix: start + offset, endUnix: start + offset + seconds - 1,
                    sport: sport, confidence: 0.90, provenance: provenance,
                    meanHRBPM: 110, meanDynAccelG: 0.18, pausedSeconds: 0,
                    orientationChanges: 2, spectralConsistencyCPM: nil, stepDelta: 2 * seconds
                )
            }

            // A short detection already saved on an older build and explicitly edited.
            let oldMovement = movement(0, seconds: 420, provenance: .unavailable)
            var retained = try XCTUnwrap(AppStore.userFacingActivitySession(from: oldMovement))
            retained.correctionID = "fixture-correction"
            store.mergeDetected([retained])
            let correction = AppStore.DetectedActivityCorrection(
                sessionKey: retained.effectiveCorrectionKey,
                startUnix: retained.startUnix, endUnix: retained.endUnix,
                kindRaw: ActivityKind.walk.rawValue, updatedAtUnix: Double(start + 600)
            )
            let correctionBytes = try JSONEncoder().encode([correction])
            let legacyLabels = ["band-\(retained.startUnix)": ActivityKind.walk.rawValue]
            defaults.set(correctionBytes, forKey: AppStore.detectedLabelCorrectionsV2Key)
            defaults.set(legacyLabels, forKey: AppStore.detectedLabelOverrideKey)

            let manual = ManualActivity(dateKey: "synthetic", kind: .walk,
                                        name: "Intentional short walk", minutes: 7)
            XCTAssertTrue(store.save(manual))
            let measured = LiveActivityRecord(dateKey: "synthetic", startedUnix: start + 1_000,
                                              endedUnix: start + 1_420, meanHR: 110, maxHR: 130,
                                              beats: 20, hrv: .empty, zoneSeconds: [])
            XCTAssertEqual(store.saveLive(measured), .persisted(measured.id))
            let imported = WhoopWorkout(id: "fixture-import", sportName: "Walk",
                                        startUnix: start + 2_000, endUnix: start + 2_420,
                                        strain: nil, averageHeartRate: nil)
            store.mergeWhoopWorkouts([imported])

            let sourceKeys = ["strap.activities.v1", "strap.live.sessions.v1",
                              "strap.whoop.official.workouts.v1"]
            let originalSourceBytes = try sourceKeys.map { try XCTUnwrap(defaults.data(forKey: $0)) }
            let retainedBytes = try XCTUnwrap(defaults.data(forKey: "strap.detected.activities.v1"))
            let highShort = movement(0, seconds: 420)
            let hiddenLong = movement(30, seconds: 600, provenance: .r22Tag6Fallback)
            let hiddenRun = movement(30, seconds: 420, sport: .running, provenance: .r22Tag6Fallback)
            let highProjection = try XCTUnwrap(AppStore.userFacingActivitySession(from: highShort))

            // A short high-rank winner can mask an overlapping lower-rank
            // candidate; admitting that loser would risk rewriting this
            // previously retained corrected lower-rank record in mergeDetected.
            for loser in [hiddenLong, hiddenRun] {
                let overlapBatch = [highShort, loser]
                XCTAssertEqual(AppStore.deduplicateContinuousCandidates(
                    overlapBatch.compactMap(AppStore.userFacingActivitySession(from:))), [highProjection])
                let admitted = AppStore.automaticContinuousWorkoutsForAdmission(from: overlapBatch)
                XCTAssertTrue(admitted.isEmpty)
                store.mergeDetected(admitted)
                XCTAssertEqual(store.detectedActivities(), [retained])
                XCTAssertEqual(defaults.data(forKey: "strap.detected.activities.v1"), retainedBytes)
                XCTAssertEqual(defaults.data(forKey: AppStore.detectedLabelCorrectionsV2Key), correctionBytes)
                XCTAssertEqual(defaults.dictionary(forKey: AppStore.detectedLabelOverrideKey) as? [String: String],
                               legacyLabels)
            }

            let freshShort = movement(3_000, seconds: 420)
            let freshEligible = movement(5_000, seconds: ActivityDetect.walkWorkoutMinSessionS)

            // Same admission mapping and deduplication used by the production
            // persisted + fresh continuous-workout sync boundary.
            let shortOnly = AppStore.automaticContinuousWorkoutsForAdmission(from: [oldMovement, freshShort])
            XCTAssertTrue(shortOnly.isEmpty)
            store.mergeDetected(shortOnly)
            XCTAssertEqual(defaults.data(forKey: "strap.detected.activities.v1"), retainedBytes)

            let combined = AppStore.automaticContinuousWorkoutsForAdmission(
                from: [oldMovement, freshShort, freshEligible]
            )
            let eligible = try XCTUnwrap(AppStore.userFacingActivitySession(from: freshEligible))
            XCTAssertEqual(combined, [eligible])
            store.mergeDetected(combined)
            let relaunched = ActivityStore(defaults: defaults)
            XCTAssertEqual(relaunched.detectedActivities(), [retained, eligible])
            XCTAssertEqual(defaults.data(forKey: AppStore.detectedLabelCorrectionsV2Key), correctionBytes)
            XCTAssertEqual(defaults.dictionary(forKey: AppStore.detectedLabelOverrideKey) as? [String: String],
                           legacyLabels)
            XCTAssertEqual(relaunched.manualActivities(), [manual])
            XCTAssertEqual(relaunched.liveActivities(), [measured])
            XCTAssertEqual(relaunched.whoopWorkouts(), [imported])
            XCTAssertEqual(try sourceKeys.map { try XCTUnwrap(defaults.data(forKey: $0)) }, originalSourceBytes)

            // The measured/saved-history presentation has no automatic-duration gate.
            let recordedStart = Date(timeIntervalSince1970: Double(start + 7_000))
            var recorded = WorkoutSession(id: UUID(), activityKind: ActivityKind.walk.rawValue,
                                          activityLabel: "Walk", startedAt: recordedStart)
            recorded.endedAt = recordedStart.addingTimeInterval(420)
            recorded.phase = .saved
            recorded.metrics = WorkoutMetrics(elapsedSeconds: 420, distanceMeters: 500,
                                              averageHeartRate: 110, maximumHeartRate: 130,
                                              calories: 40, activityStrain: 1)
            XCTAssertEqual(SavedActivityHistory.entries(workouts: [recorded], live: [measured]),
                           [.workout(recorded), .live(measured)])
        }

        // ActivityStore's existing persistence publishes synchronously on main.
        // Exercise the real local store without racing its delivery queue.
        if Thread.isMainThread { try verifyIsolatedArchive() }
        else { try DispatchQueue.main.sync(execute: verifyIsolatedArchive) }
    }

    @MainActor
    func testAutomaticWalkAdmissionPreservesPersistedDailyStepEvidenceAcrossSyntheticReplay() async throws {
        // Reuse the existing short walking replay shape from
        // testOnsetBackscanCountsMissingSecondsWithoutLosingBriefPause.
        // Use yesterday's fixed UTC day so evidence admission stays within
        // the existing retention window even when this test runs at midnight.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1,
            to: calendar.startOfDay(for: Date())))
        let start = Int(yesterday.timeIntervalSince1970) + 12 * 3600
        let reference = Date(timeIntervalSince1970: Double(start + 3600))
        func row(_ unix: Int, active: Bool = false) -> V18Sample {
            let steps = min(358, max(0, unix - start) * 2)
            return sample(unix, hr: active ? 120 : 62, dyn: active ? 0.14 : 0.01,
                          steps: steps, gait: active ? 1 : 0)
        }
        let prefix = ((start - 54)..<(start - 40)).map { row($0) } + [row(start - 40, active: true)]
        let quiet = prefix + ((start - 39)..<start).map { row($0) }
        let bout = (start..<(start + 180)).map { row($0, active: true) }
        let tail = ((start + 180)..<(start + 360)).map { row($0) }
        let rows = quiet + bout + tail
        XCTAssertEqual(rows.count, 414)
        let last = try XCTUnwrap(rows.last).unix

        // A single actual detector result is shared by both admission paths.
        // It is synthetic replay evidence, not measured device activity.
        let detected = ContinuousActivityIntelligence.detect(samples: rows)
        XCTAssertEqual(detected.count, 1)
        let walking = try XCTUnwrap(detected.first)
        XCTAssertEqual(walking.sport, .walking)
        XCTAssertEqual(walking.startUnix, start)
        XCTAssertEqual(walking.endUnix, start + 179)
        XCTAssertEqual(walking.durationS, 180)
        XCTAssertGreaterThan(walking.stepDelta, 0)

        let oldAdmissions = AppStore.deduplicateContinuousCandidates(
            detected.compactMap(AppStore.userFacingActivitySession(from:)))
        let newAdmissions = AppStore.automaticContinuousWorkoutsForAdmission(from: detected)
        XCTAssertEqual(oldAdmissions.count, 1)
        XCTAssertEqual(oldAdmissions.first?.kind, "walk")
        XCTAssertEqual(oldAdmissions.first?.steps, walking.stepDelta)
        XCTAssertTrue(newAdmissions.isEmpty)

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("strap-short-walk-steps-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let source = "11111111-1111-1111-1111-111111111111"
        let absentSource = "22222222-2222-2222-2222-222222222222"
        let sourceEpoch = 1
        let ledgerKey = "strap.steps.counterObservations.v2.\(source).epoch\(sourceEpoch)"
        let absentKey = "strap.steps.counterObservations.v2.\(absentSource).epoch\(sourceEpoch)"

        struct StoredStepProof: Equatable {
            let unix: Int
            let source: String?
            let state: Int
            let counter: Int?
            let selector: Int?
        }
        let exactEvidence = DurableStepObservation.batch(rows, source: source)
        let expectedProof = exactEvidence.values.sorted { $0.unix < $1.unix }.map {
            StoredStepProof(unix: $0.unix, source: $0.source, state: $0.state.rawValue,
                            counter: $0.counter, selector: $0.selector)
        }
        XCTAssertEqual(expectedProof.count, rows.count)
        XCTAssertTrue(expectedProof.allSatisfy {
            $0.source == source && $0.state == DurableStepObservation.State.counter.rawValue && $0.counter != nil
        })

        // Inspect only the fixed, disposable fixture database's persisted proof
        // rows, through a bounded, read-only connection. No real archive or live
        // BandLink/AppStore is opened.
        func proofRows(at url: URL) throws -> [StoredStepProof] {
            var raw: OpaquePointer?
            let opened = sqlite3_open_v2(url.path, &raw, SQLITE_OPEN_READONLY, nil)
            defer { sqlite3_close(raw) }
            guard opened == SQLITE_OK else {
                throw NSError(domain: "SyntheticWalkStepFixture", code: Int(opened))
            }
            let connection = try XCTUnwrap(raw)
            var st: OpaquePointer?
            let prepared = sqlite3_prepare_v2(connection, """
                SELECT unix, device_identifier, state, counter, selector
                FROM durable_step_observation_v1 ORDER BY unix LIMIT ?
                """, -1, &st, nil)
            defer { sqlite3_finalize(st) }
            guard prepared == SQLITE_OK else {
                throw NSError(domain: "SyntheticWalkStepFixture", code: Int(prepared))
            }
            let statement = try XCTUnwrap(st)
            guard sqlite3_bind_int(statement, 1, Int32(rows.count + 1)) == SQLITE_OK else {
                throw NSError(domain: "SyntheticWalkStepFixture", code: 1)
            }
            func optionalInt(_ column: Int32) throws -> Int? {
                let type = sqlite3_column_type(statement, column)
                if type == SQLITE_NULL { return nil }
                guard type == SQLITE_INTEGER,
                      let value = Int(exactly: sqlite3_column_int64(statement, column)) else {
                    throw NSError(domain: "SyntheticWalkStepFixture", code: 2)
                }
                return value
            }
            var result: [StoredStepProof] = []
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW, result.count < rows.count else {
                    throw NSError(domain: "SyntheticWalkStepFixture", code: Int(status))
                }
                let sourceType = sqlite3_column_type(statement, 1)
                let persistedSource: String?
                if sourceType == SQLITE_NULL {
                    persistedSource = nil
                } else {
                    let length = Int(sqlite3_column_bytes(statement, 1))
                    guard sourceType == SQLITE_TEXT, length > 0, length <= 64,
                          let text = sqlite3_column_text(statement, 1),
                          let decoded = String(data: Data(bytes: text, count: length), encoding: .utf8) else {
                        throw NSError(domain: "SyntheticWalkStepFixture", code: 3)
                    }
                    persistedSource = decoded
                }
                result.append(StoredStepProof(unix: try XCTUnwrap(try optionalInt(0)),
                    source: persistedSource, state: try XCTUnwrap(try optionalInt(2)),
                    counter: try optionalInt(3), selector: try optionalInt(4)))
            }
            return result
        }

        struct StepState: Equatable {
            let durable: DailyStepLedger.TodaySnapshot
            let ledger: DailyStepLedger.TodaySnapshot
            let absentDurable: DailyStepLedger.TodaySnapshot
            let absentLedger: DailyStepLedger.TodaySnapshot
            let minimum: Int?
            let raw: [V18Sample]
            let proof: [StoredStepProof]
        }
        @MainActor
        func persistedState(at url: URL, defaults: UserDefaults) async throws -> StepState {
            let reader = try HistoryDatabase(url: url, readOnly: true)
            let durable = try reader.durableStepSnapshot(source: source, now: reference, calendar: calendar)
            let absentDurable = try reader.durableStepSnapshot(source: absentSource, now: reference, calendar: calendar)
            let ledger = DailyStepLedger(defaults: defaults, deviceID: source, sourceEpoch: sourceEpoch)
            let absentLedger = DailyStepLedger(defaults: defaults, deviceID: absentSource, sourceEpoch: sourceEpoch)
            let stored = await ledger.todaySnapshot(now: reference, calendar: calendar)
            let missing = await absentLedger.todaySnapshot(now: reference, calendar: calendar)
            return StepState(durable: durable, ledger: stored, absentDurable: absentDurable,
                absentLedger: missing,
                minimum: DailyStepLedger.bestRecordedMinimum(archive: durable.steps, ledger: stored.steps),
                raw: try reader.samples(from: start - 54, through: last), proof: try proofRows(at: url))
        }

        @MainActor
        func runLane(_ name: String, admissions: [ActivitySession]) async throws -> StepState {
            let url = root.appendingPathComponent(name + ".sqlite")
            let suite = "strap.walk.steps.admission.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defaults.removePersistentDomain(forName: suite)
            defer { defaults.removePersistentDomain(forName: suite) }
            let database = try HistoryDatabase(url: url)
            _ = try database.commitReportingProgress(rows, token: nil, stepEvidence: exactEvidence)
            // The actual step ledger only consumes the same rows after the
            // durable step-proof commit succeeds.
            let ledger = DailyStepLedger(defaults: defaults, deviceID: source, sourceEpoch: sourceEpoch)
            await ledger.ingest(rows, calendar: calendar, now: reference)
            let liveSnapshot = await ledger.todaySnapshot(now: reference, calendar: calendar)
            let before = try await persistedState(at: url, defaults: defaults)
            let ledgerBytes = try XCTUnwrap(defaults.data(forKey: ledgerKey))
            XCTAssertNil(defaults.data(forKey: absentKey))
            XCTAssertEqual(before.raw, rows)
            XCTAssertEqual(before.proof, expectedProof)
            XCTAssertEqual(before.ledger, liveSnapshot)
            XCTAssertEqual(before.durable.steps, 358)
            XCTAssertEqual(before.ledger.steps, 358)
            XCTAssertEqual(before.minimum, 358)
            XCTAssertEqual(before.durable.lastObservedAt, Date(timeIntervalSince1970: Double(last)))
            XCTAssertEqual(before.ledger.lastObservedAt, before.durable.lastObservedAt)
            XCTAssertEqual(before.durable.lastIncreaseAt, Date(timeIntervalSince1970: Double(start + 179)))
            XCTAssertEqual(before.ledger.lastIncreaseAt, before.durable.lastIncreaseAt)
            XCTAssertNil(before.absentDurable.steps)
            XCTAssertNil(before.absentDurable.lastObservedAt)
            XCTAssertNil(before.absentDurable.lastIncreaseAt)
            XCTAssertNil(before.absentLedger.steps)
            XCTAssertNil(before.absentLedger.lastObservedAt)
            XCTAssertNil(before.absentLedger.lastIncreaseAt)

            // The only A/B difference is the automatic workout admission
            // batch. Exercise the actual ActivityStore persistence boundary.
            let store = ActivityStore(defaults: defaults)
            XCTAssertTrue(store.detectedActivities().isEmpty)
            store.mergeDetected(admissions)
            XCTAssertEqual(ActivityStore(defaults: defaults).detectedActivities(), admissions)
            let after = try await persistedState(at: url, defaults: defaults)
            XCTAssertEqual(after, before)
            XCTAssertEqual(defaults.data(forKey: ledgerKey), ledgerBytes)
            XCTAssertNil(defaults.data(forKey: absentKey))
            return after
        }

        let old = try await runLane("prior", admissions: oldAdmissions)
        let corrected = try await runLane("corrected", admissions: newAdmissions)
        XCTAssertEqual(corrected, old, "Automatic workout admission must not alter persisted step evidence or availability")
    }
}

import XCTest
@testable import Strap

final class TitanActivityIntelligenceTests: XCTestCase {

    func testCardioQualityFollowsScoredSuffixWithoutShorteningContinuity() {
        typealias Detector = ContinuousActivityIntelligence
        // Equivalent to the Python wire-level fixture after 100->25 Hz block averaging.
        let rows = (0..<30).map { i in
            V18Sample(header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(i),
                                                unix: UInt32(i), subsecQ15: 0),
                      heartRate: 125, rrIntervalsMS: [480])
        }
        let zeros = Array(repeating: 0.0, count: 25)
        let gravity = Array(repeating: -1.0, count: 25)
        let cases: [(name: String, railsAt: Int?, rails: Int, missingGyroAt: Int?, missingLast: Bool,
                     accepted: Bool, sixAxis: Bool)] = [
            ("clean", nil, 0, nil, false, true, true),
            ("old rails", 0, 3, nil, false, true, true),
            ("recent rails", 29, 3, nil, false, false, true),
            ("dense recent rails", 29, 20, nil, false, false, true),
            ("old missing gyro", nil, 0, 0, false, true, true),
            ("recent missing gyro", nil, 0, 29, false, true, false),
            ("missing latest packet", nil, 0, nil, true, false, false)
        ]
        for c in cases {
            var raw: [Int: Detector.RawIMUSecondWindow] = [:]
            for i in 0..<30 where !(c.missingLast && i == 29) {
                let scale = 2000.0 / 32768.0
                let rails = c.railsAt == i ? c.rails : 0
                let gxBins = (0..<25).map { j -> Double in
                    let count = min(4, max(0, rails - 4 * j))
                    return (Double(count) * 32767.0 + Double(4 - count) * 10.0) * scale / 4.0
                }
                let missing = c.missingGyroAt == i
                raw[i] = .init(unix: i, ax: zeros, ay: gravity, az: zeros,
                               gxDPS: missing ? nil : gxBins,
                               gyDPS: missing ? nil : zeros, gzDPS: missing ? nil : zeros,
                               accelRailSamples: 0, gyroRailSamples: c.railsAt == i ? c.rails : 0,
                               recordIndex: UInt32(i), subsecQ15: 0)
            }
            let run = Detector.trailingMotion(rows, raw: raw)
            if c.missingLast {
                XCTAssertTrue(run.isEmpty, c.name)
                continue
            }
            XCTAssertEqual(run.count, 30, c.name)
            let full = Detector.assembleMotion(run)
            let cardio = Detector.assembleMotion(run, maxSeconds: 5)
            XCTAssertEqual(full.ax.count, 750, c.name)
            XCTAssertEqual(cardio.ax.count, 125, c.name)
            XCTAssertEqual(cardio.hasGyro, c.sixAxis, c.name)
            let q = TitanActivityIntelligence.assessR21WindowQualityV2(
                ax: cardio.ax, ay: cardio.ay, az: cardio.az,
                gxDPS: cardio.hasGyro ? cardio.gx : nil,
                gyDPS: cardio.hasGyro ? cardio.gy : nil,
                gzDPS: cardio.hasGyro ? cardio.gz : nil,
                accelRailSamples: cardio.accelRails, gyroRailSamples: cardio.gyroRails
            )
            XCTAssertEqual(q.ok, c.accepted, c.name)
            XCTAssertEqual(q.reason, c.accepted ? nil : "sensor_rail_saturated", c.name)
            if c.name == "old rails" {
                XCTAssertEqual(full.gyroRails, 3)
                XCTAssertEqual(cardio.gyroRails, 0)
                XCTAssertTrue(cardio.gx.allSatisfy { $0 == 10.0 * 2000.0 / 32768.0 })
            } else if c.name == "old missing gyro" {
                XCTAssertFalse(full.hasGyro)
                XCTAssertTrue(cardio.hasGyro)
            }
        }
        // A gyro hole between the two scored tails must reset six-axis HMM
        // state, but a pre-observation dropout cannot invalidate a later join.
        var raw = (0..<30).map { i in
            Detector.RawIMUSecondWindow(unix: i, ax: zeros, ay: gravity, az: zeros,
                gxDPS: zeros, gyDPS: zeros, gzDPS: zeros, accelRailSamples: 0,
                gyroRailSamples: 0, recordIndex: UInt32(i), subsecQ15: 0)
        }
        raw[14] = .init(unix: 14, ax: zeros, ay: gravity, az: zeros,
                        gxDPS: nil, gyDPS: nil, gzDPS: nil, accelRailSamples: 0,
                        gyroRailSamples: 0, recordIndex: 14, subsecQ15: 0)
        XCTAssertFalse(Detector.motionJoinIsContinuous(previousEnd: 10, previousHasGyro: true,
                       currentHasGyro: true, records: raw))
        XCTAssertTrue(Detector.motionJoinIsContinuous(previousEnd: 19, previousHasGyro: true,
                       currentHasGyro: true, records: raw))
        XCTAssertFalse(Detector.motionJoinIsContinuous(previousEnd: 19, previousHasGyro: false,
                       currentHasGyro: true, records: raw))
        XCTAssertFalse(Detector.motionJoinIsContinuous(previousEnd: 0, previousHasGyro: true,
                       currentHasGyro: true, records: Array(raw.suffix(5))))
    }

    func testInvalidActiveConfidenceCannotConsumeOrConfirmAWindow() {
        for bad in [Double.nan, .infinity, -0.1, 1.1] {
            let machine = TitanMultisportStateMachine()
            XCTAssertEqual(machine.step(windowStartUnix: 123, windowEndUnix: 200, active: true,
                                        sport: .running, confidence: bad), .stationaryRest)
            _ = machine.step(windowStartUnix: 123, windowEndUnix: 200, active: true,
                             sport: .rowing, confidence: 0.9)
            let segments = machine.finalize()
            XCTAssertEqual(segments.map(\.sport), [.rowing])
            XCTAssertEqual(segments.map(\.confidence), [0.9])
        }
    }

    private func schemaFixture(_ x: Double, size: Int = 1) -> TitanFeatureVector {
        TitanFeatureVector(features: Array(repeating: x, count: size), postureEg: (0, 0, 1),
                           hasGyro: size == 37, orientationMode: .wristStandard)
    }

    func testCalibratedModeAbstainsOnUncalibratedWinner() {
        let model = TitanPrototypeBundle(mu: [0], sd: [1], fw: [1], wGlobal: [0], prototypes: [
            "A": [TitanPrototype(unitEmb: [-1], weightedZ: [-1], postureEg: (0, 0, 1))],
            "B": [TitanPrototype(unitEmb: [1], weightedZ: [1], postureEg: (0, 0, 1))]
        ], distLambda: 0.08, gammaPosture: 0, topK: 1, limits: [:])
        for n in [0, 2, 3] {
            let rows = [-1.0, -1.1, -0.9].map { ("A", schemaFixture($0)) }
                + [1.0, 1.1, 0.9].prefix(n).map { ("B", schemaFixture($0)) }
            let negative = schemaFixture(8)
            let bundle = TitanActivityIntelligence.calibrateClassifier(
                bundle: model, calibrationRows: rows, oodRows: [negative]
            )
            let pred = TitanActivityIntelligence.scoreClassifier(sample: negative, bundle: bundle)
            XCTAssertEqual(pred.topLabel, "B")
            XCTAssertNil(pred.acceptedLabel)
            XCTAssertEqual(pred.rejectedReason, n < 3 ? "uncalibrated_class" : "low_similarity")
            let forced = TitanActivityIntelligence.scoreClassifier(
                sample: negative, bundle: bundle, useCalibratedLimits: false
            )
            XCTAssertEqual(forced.acceptedLabel, "B")
        }
    }

    func testMixedSensorShapesRejectInBothOrders() {
        for (a, b) in [(29, 37), (37, 29)] {
            let shortOrLong = schemaFixture(-1, size: a)
            let incompatible = schemaFixture(1, size: b)
            let mixed = TitanActivityIntelligence.fitClassifier(
                samplesByLabel: ["A": [shortOrLong], "B": [incompatible]]
            )
            XCTAssertTrue(mixed.prototypes.isEmpty)
            let fit = TitanActivityIntelligence.fitClassifier(
                samplesByLabel: ["A": [shortOrLong], "B": [schemaFixture(1, size: a)]]
            )
            let pred = TitanActivityIntelligence.scoreClassifier(
                sample: incompatible, bundle: fit, useCalibratedLimits: false
            )
            XCTAssertNil(pred.acceptedLabel)
            XCTAssertEqual(pred.rejectedReason, "feature_schema_mismatch")
        }
    }

    private func synthIMU(
        gxMean: Double, gyMean: Double, gzMean: Double,
        ampX: Double, ampY: Double, ampZ: Double, gyroAmp: Double,
        freqHz: Double = 0.45, hz: Double = 50.0, n: Int = 200
    ) -> ([Double], [Double], [Double], [Double], [Double], [Double]) {
        var ax = [Double](), ay = [Double](), az = [Double]()
        var gx = [Double](), gy = [Double](), gz = [Double]()
        for i in 0..<n {
            let t = Double(i) / hz
            let s = sin(2.0 * Double.pi * freqHz * t)
            let c = cos(2.0 * Double.pi * freqHz * t)
            ax.append(gxMean + ampX * s)
            ay.append(gyMean + ampY * s)
            az.append(gzMean + ampZ * s)
            gx.append(gyroAmp * c)
            gy.append(0.35 * gyroAmp * s)
            gz.append(0.20 * gyroAmp * c)
        }
        return (ax, ay, az, gx, gy, gz)
    }

    func testPythonSwiftNumericalParityGymAndCardio() {
        let (ax, ay, az, gx, gy, gz) = synthIMU(
            gxMean: -0.94, gyMean: 0.29, gzMean: 0.10,
            ampX: 0.32, ampY: 0.06, ampZ: 0.04, gyroAmp: 26.0,
            freqHz: 0.45, hz: 50.0, n: 200
        )
        let fv6 = TitanActivityIntelligence.extractGymFeatures(
            ax: ax, ay: ay, az: az, gxDps: gx, gyDps: gy, gzDps: gz, sampleRateHz: 50.0
        )
        let fv3 = TitanActivityIntelligence.extractGymFeatures(
            ax: ax, ay: ay, az: az, sampleRateHz: 50.0
        )
        XCTAssertEqual(fv6.features.count, 37)
        XCTAssertEqual(fv3.features.count, 29)
        XCTAssertEqual(Array(fv6.features.prefix(29)), fv3.features)

        // Complete 37-D golden vector (every dimension), shared verbatim with Python
        // tests/test_titan_activity_intelligence.py GOLDEN_GYM_37.
        let expectedGym37: [Double] = [
            0.9515860434, -0.9432469746, 0.3131126491, 0.1106599016, 0.9755372174,
            0.1829132283, 0.1219421522, 0.8494059769, 0.5277399800, 1.0000000000,
            0.8494059769, 0.2042527470, 0.1760371051, 0.1994920783, 0.0578965032,
            0.1272248741, -1.3980656222, 0.1062500000, 0.1978416064, 0.3725785980,
            0.7284997276, 0.4283300969, 0.5484000673, 0.0181596420, 0.0051101938,
            0.3469396009, -0.4954080304, -0.3719994706, 0.2551318183, 1.0953837043,
            0.8783135073, 0.8650757649, 0.9078556503, 0.9776319653, 0.9284826489,
            0.3216158726, 0.1856965298,
        ]
        XCTAssertEqual(fv6.features.count, expectedGym37.count)
        for (got, exp) in zip(fv6.features, expectedGym37) {
            XCTAssertEqual(got, exp, accuracy: 1e-8)
        }

        let cardio = synthIMU(
            gxMean: 0.2, gyMean: 0.9, gzMean: 0.3,
            ampX: 0.12, ampY: 0.28, ampZ: 0.10, gyroAmp: 45.0,
            freqHz: 1.4, hz: 10.0, n: 100
        )
        let fvc = TitanActivityIntelligence.extractCardioFeatures(
            ax: cardio.0, ay: cardio.1, az: cardio.2,
            gxDps: cardio.3, gyDps: cardio.4, gzDps: cardio.5,
            sampleRateHz: 10.0
        )
        XCTAssertEqual(fvc.features.count, 43)
        // Complete 43-D golden vector (every dimension), shared verbatim with Python
        // tests/test_titan_activity_intelligence.py GOLDEN_CARDIO_43.
        let expectedCardio43: [Double] = [
            0.9282791216, 0.3094263739, 0.2062842493, 0.6777979675, 0.6782510930,
            0.2043404200, 0.2014486594, 0.0391439150, 0.9843758316, 0.1424321019,
            1.2913279183, 3.5641064244, 2.6675696637, 0.3907240637, 2.8400007422,
            1.3376274937, 0.4809550695, 0.4932044112, 0.0000000000, 0.0258405193,
            0.1083577159, 0.1064676428, 0.4768233438, 0.3083512975, 0.0618351265,
            0.0498437817, 0.0740130941, 0.8143079977, -0.8460320666, -0.3014339684,
            0.6763142034, -0.3821711569, 0.2393457718, 0.4630509094, -0.7140016954,
            0.0267104653, -0.5310495732, -0.6048045621, 0.5083953745, -0.7532246809,
            0.0428520372, -0.5546147889, -0.6339950374,
        ]
        XCTAssertEqual(fvc.features.count, expectedCardio43.count)
        for (got, exp) in zip(fvc.features, expectedCardio43) {
            XCTAssertEqual(got, exp, accuracy: 1e-8)
        }
    }

    func testKMedoidsCardinalityBoundedAndCalibrationOODRejection() {
        var train: [String: [TitanFeatureVector]] = ["shoulder_press": [], "squat": [], "bicep_curl": []]
        var cal: [(String, TitanFeatureVector)] = []
        let specs: [(String, Double, Double, Double, Double, Double, Double, Double)] = [
            ("shoulder_press", -0.94, 0.29, 0.10, 0.30, 0.06, 0.04, 24.0),
            ("squat", 0.15, -0.08, 0.96, 0.08, 0.04, 0.36, 35.0),
            ("bicep_curl", 0.62, -0.43, 0.06, 0.38, 0.22, 0.12, 125.0),
        ]
        for (cls, mx, my, mz, axa, aya, aza, ga) in specs {
            for k in 0..<6 {
                let s = synthIMU(
                    gxMean: mx, gyMean: my, gzMean: mz,
                    ampX: axa * (0.9 + 0.05 * Double(k)), ampY: aya, ampZ: aza,
                    gyroAmp: ga * (0.9 + 0.04 * Double(k)),
                    freqHz: 0.38 + 0.03 * Double(k)
                )
                let fv = TitanActivityIntelligence.extractGymFeatures(
                    ax: s.0, ay: s.1, az: s.2, gxDps: s.3, gyDps: s.4, gzDps: s.5, sampleRateHz: 50.0
                )
                if k < 2 { cal.append((cls, fv)) } else { train[cls]?.append(fv) }
                if k == 0 { cal.append((cls, fv)) }
            }
        }
        let oodS = synthIMU(
            gxMean: 0.0, gyMean: 0.0, gzMean: 1.0,
            ampX: 2.2, ampY: 1.9, ampZ: 2.4, gyroAmp: 340.0, freqHz: 2.1
        )
        let oodFv = TitanActivityIntelligence.extractGymFeatures(
            ax: oodS.0, ay: oodS.1, az: oodS.2, gxDps: oodS.3, gyDps: oodS.4, gzDps: oodS.5, sampleRateHz: 50.0
        )

        let rawBundle = TitanActivityIntelligence.fitClassifier(samplesByLabel: train, kPerClass: 3)
        XCTAssertLessThanOrEqual(rawBundle.prototypes["squat"]?.count ?? 99, 3)
        let bundle = TitanActivityIntelligence.calibrateClassifier(
            bundle: rawBundle, calibrationRows: cal, oodRows: [oodFv]
        )

        let q = synthIMU(gxMean: 0.15, gyMean: -0.08, gzMean: 0.96, ampX: 0.08, ampY: 0.04, ampZ: 0.36, gyroAmp: 35.0, freqHz: 0.46)
        let qFv = TitanActivityIntelligence.extractGymFeatures(
            ax: q.0, ay: q.1, az: q.2, gxDps: q.3, gyDps: q.4, gzDps: q.5, sampleRateHz: 50.0
        )
        let pred = TitanActivityIntelligence.scoreClassifier(sample: qFv, bundle: bundle)
        XCTAssertEqual(pred.acceptedLabel, "squat")
        XCTAssertNil(TitanActivityIntelligence.scoreClassifier(sample: oodFv, bundle: bundle).acceptedLabel)

        let overlay = TitanPersonalizationOverlay(bundle: bundle, maxPerClass: 2)
        XCTAssertFalse(overlay.recordConfirmedExample(label: "squat", sample: qFv, userConfirmed: false))
        XCTAssertTrue(overlay.recordConfirmedExample(label: "squat", sample: qFv, userConfirmed: true))
        overlay.resetPersonalization()
        XCTAssertEqual(overlay.totalExemplars, 0)
    }

    func testMultisportFSMAlternatingStabilityAndGapSplit() {
        let fsm = TitanMultisportStateMachine(confirmActiveS: 60, pauseGraceS: 60, maxGapS: 90, transitionConfirmS: 60)
        var t = 1000
        for idx in 0..<10 {
            let sp: TitanSportSublabel = idx < 4 ? .elliptical : (idx % 2 == 0 ? .rowing : .elliptical)
            fsm.step(windowStartUnix: t, windowEndUnix: t + 29, active: true, sport: sp, confidence: 0.90)
            t += 30
        }
        t += 180
        for _ in 0..<4 {
            fsm.step(windowStartUnix: t, windowEndUnix: t + 29, active: true, sport: .running, confidence: 0.95)
            t += 30
        }
        let segs = fsm.finalize()
        XCTAssertEqual(segs.count, 2)
        XCTAssertEqual(segs[0].sport, .elliptical)
        XCTAssertEqual(segs[0].endUnix, 1299)
        XCTAssertEqual(segs[1].sport, .running)
        XCTAssertEqual(segs[1].startUnix, 1480)
        XCTAssertEqual(fsm.state, .endedWorkout)
    }

    func testReplayedReconnectDoesNotRepeatConfirmedSegment() {
        let tracker = TitanMultisportStateMachine(confirmActiveS: 60)
        for (start, end, reconnect) in [(0, 29, true), (30, 59, false),
                                        (0, 29, true), (30, 59, false),
                                        (45, 74, true),
                                        (75, 104, true), (105, 134, false)] {
            tracker.step(windowStartUnix: start, windowEndUnix: end, active: true,
                         sport: .walking, confidence: 0.875, reconnected: reconnect)
        }
        XCTAssertEqual(tracker.finalize().map { [$0.startUnix, $0.endUnix] },
                       [[0, 74], [75, 134]])
    }

    func testIncrementalGapPauseAndReplayedWindows() {
        let tracker = TitanMultisportStateMachine(confirmActiveS: 60, transitionConfirmS: 60)
        func feed(_ t: Int, _ sport: TitanSportSublabel = .running, active: Bool = true,
                  reconnect: Bool = false) -> TitanMultisportStateMachine.LifecycleState {
            tracker.step(windowStartUnix: t, windowEndUnix: t + 29, active: active,
                         sport: sport, confidence: 0.875, reconnected: reconnect)
        }
        for t in [0, 0, 15, 46] { XCTAssertEqual(feed(t), .candidateWorkout) }
        XCTAssertEqual(feed(76), .confirmedWorkout)
        XCTAssertEqual(feed(106, .walking), .transitionPending)
        XCTAssertEqual(feed(136, .walking, active: false), .temporaryPause)
        XCTAssertEqual(feed(166, .walking), .transitionPending)
        XCTAssertEqual(feed(196, reconnect: true), .candidateWorkout)
        let segments = tracker.finalize()
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments.first?.startUnix, 46)
        XCTAssertEqual(segments.first?.endUnix, 195)
        XCTAssertEqual(segments.first?.sport, .running)
    }

    func testIncrementalLongReplayMean() {
        let tracker = TitanMultisportStateMachine(confirmActiveS: 60)
        for i in 0..<2880 {
            tracker.step(windowStartUnix: i * 30, windowEndUnix: i * 30 + 29, active: true,
                         sport: i == 0 ? .running : .walking, confidence: i.isMultiple(of: 2) ? 0.75 : 1)
        }
        let segments = tracker.finalize()
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments.first?.sport, .walking)
        XCTAssertEqual(segments.first?.confidence ?? 0, (1440.0 + 1439.0 * 0.75) / 2879.0, accuracy: 1e-10)
    }

    func testShortGyroUsesAccelRouteBeforeDecimationAndSetSlicing() {
        let flat = Array(repeating: 0.0, count: 2000)
        let gravity = Array(repeating: -1.0, count: 2000)
        let short = (0..<1000).map { 150.0 * sin(Double($0) * .pi / 100.0) }
        let result = TitanActivityIntelligence.countRepsPhysicsV2(
            ax: flat, ay: gravity, az: flat, gxDPS: short, gyDPS: short, gzDPS: short, hz: 100)
        XCTAssertEqual(result, TitanActivityIntelligence.countRepsPhysicsV2(
            ax: flat, ay: gravity, az: flat, hz: 100))
        XCTAssertFalse(result.isPeriodicSet)
        let motion = (0..<2000).map { 1.0 + 0.55 * sin(Double($0) * .pi / 100.0) }
        let accel = GymExerciseIntelligence.analyzeSession(ax: flat, ay: motion, az: flat)
        XCTAssertFalse(accel.sets.isEmpty)
        XCTAssertEqual(GymExerciseIntelligence.analyzeSession(
            ax: flat, ay: motion, az: flat, gxDPS: flat, gyDPS: [0], gzDPS: flat), accel)
        XCTAssertTrue(GymExerciseIntelligence.analyzeSession(
            ax: flat, ay: Array(motion.dropLast()), az: flat).sets.isEmpty)
    }

    func testV2GoldenParityBundleStageEAndHardNegatives() {
        let axC = (0..<125).map { 0.18 * sin(2.0 * Double.pi * 1.15 * Double($0) / 25.0) + 0.05 }
        let ayC = (0..<125).map { 0.95 + 0.22 * cos(2.0 * Double.pi * 1.15 * Double($0) / 25.0) }
        let azC = (0..<125).map { 0.22 * sin(2.0 * Double.pi * 2.30 * Double($0) / 25.0) - 0.12 }
        let gxC = (0..<125).map { 55.0 * cos(2.0 * Double.pi * 1.15 * Double($0) / 25.0) }
        let gyC = (0..<125).map { 22.0 * sin(2.0 * Double.pi * 1.15 * Double($0) / 25.0) }
        let gzC = (0..<125).map { -18.0 * cos(2.0 * Double.pi * 1.15 * Double($0) / 25.0) }

        let fvC = TitanActivityIntelligence.extractCardioFeaturesV2(
            ax: axC, ay: ayC, az: azC, gxDPS: gxC, gyDPS: gyC, gzDPS: gzC, sampleRateHz: 25.0
        )
        XCTAssertEqual(fvC.features.count, 48)
        let goldenC48: [Double] = [
            0.99109539, 0.11966692, 0.05839319, 0.66953152, 0.22642342, 0.14457834, 0.1830979,
            0.61215344, 0.03783512, 1.20206553, 0.00495377, 0.6054895, 0.01201612, -1.46141257,
            0.0, 1.2, 0.25746433, 0.01047487, 0.95516763, 0.0291321, 4.6, 0.18292724, 0.00026915,
            0.01563121, 0.97928949, -0.62170843, -0.84397654, 0.73443015, -0.54423859, -0.18363222,
            0.87498268, 0.44, 0.41400036, 3.80403757, 0.36257953, 0.93195283, 2.10814239, 1.34984066,
            0.10508757, 0.1539612, -0.02588812, 1.72691456, 0.02990472, 2.4, 0.00060281, 0.03167522,
            0.92923733, 0.88969244,
        ]
        for (got, exp) in zip(fvC.features, goldenC48) {
            XCTAssertEqual(got, exp, accuracy: 1e-6)
        }

        // MEMS gyroscope DC zero-rate offset invariance (+65 / -42 / +18 dps)
        let fvCBias = TitanActivityIntelligence.extractCardioFeaturesV2(
            ax: axC, ay: ayC, az: azC,
            gxDPS: gxC.map { $0 + 65.0 },
            gyDPS: gyC.map { $0 - 42.0 },
            gzDPS: gzC.map { $0 + 18.0 },
            sampleRateHz: 25.0
        )
        for (got, exp) in zip(fvCBias.features, fvC.features) {
            XCTAssertEqual(got, exp, accuracy: 1e-9)
        }

        let fvCa = TitanActivityIntelligence.extractCardioFeaturesV2(
            ax: axC, ay: ayC, az: azC, sampleRateHz: 25.0
        )
        XCTAssertEqual(fvCa.features.count, 33)
        XCTAssertFalse(fvCa.hasGyro)
        for (got, exp) in zip(fvCa.features, goldenC48.prefix(33)) {
            XCTAssertEqual(got, exp, accuracy: 1e-6)
        }

        let axG = (0..<600).map { 0.12 + 0.28 * sin(2.0 * Double.pi * 0.5 * Double($0) / 50.0) }
        let ayG = (0..<600).map { -0.90 + 0.22 * cos(2.0 * Double.pi * 0.5 * Double($0) / 50.0) }
        let azG = (0..<600).map { 0.15 + 0.18 * sin(2.0 * Double.pi * 0.5 * Double($0) / 50.0) }
        let gxG = (0..<600).map { 110.0 * sin(2.0 * Double.pi * 0.5 * Double($0) / 50.0) }
        let gyG = (0..<600).map { 25.0 * cos(2.0 * Double.pi * 0.5 * Double($0) / 50.0) }
        let gzG = (0..<600).map { 15.0 * sin(2.0 * Double.pi * 0.5 * Double($0) / 50.0) }
        let fvG = TitanActivityIntelligence.extractGymFeaturesV2(
            ax: axG, ay: ayG, az: azG, gxDPS: gxG, gyDPS: gyG, gzDPS: gzG, sampleRateHz: 50.0, orientationMode: .wristStandard
        )
        XCTAssertEqual(fvG.features.count, 55)
        let goldenGTail = [
            0.9980687, 0.66338161, 0.786046, 1.98, 0.79773222, 1.98,
            0.16426649, 0.06781006, 0.2558042, 0.87228427, 0.41675456, 0.79784464,
            1.98, 0.95455075, 0.41067594, 0.64383023, 0.0, 0.8853681,
        ]
        for (got, exp) in zip(fvG.features.dropFirst(37), goldenGTail) {
            XCTAssertEqual(got, exp, accuracy: 1e-6)
        }

        guard let bundle = TitanV2DefaultBundles.decoded,
              let cMod = bundle.cardio6Axis,
              let gMod = bundle.gym6Axis else {
            XCTFail("Failed to decode embedded TitanV2DefaultBundles")
            return
        }
        let pc = TitanActivityIntelligence.scoreForestV2(sample: fvC, model: cMod)
        XCTAssertEqual(pc.topLabel, "walking")
        XCTAssertEqual(pc.probability, 0.45370455, accuracy: 1e-5)
        XCTAssertEqual(pc.zRms, 1.83921937, accuracy: 1e-4)
        XCTAssertEqual(pc.topCandidates.count, 3)
        XCTAssertFalse(pc.allProbabilities.isEmpty)
        XCTAssertEqual(pc.allProbabilities.values.reduce(0.0, +), 1.0, accuracy: 1e-2)

        let pg = TitanActivityIntelligence.scoreForestV2(sample: fvG, model: gMod)
        XCTAssertEqual(pg.topLabel, "dumbbell_row")
        XCTAssertEqual(pg.probability, 0.20011111, accuracy: 1e-5)

        let repRes = TitanActivityIntelligence.countRepsPhysicsV2(
            ax: axG, ay: ayG, az: azG, gxDPS: gxG, gyDPS: gyG, gzDPS: gzG, hz: 50.0, exerciseHint: "bicep_curl"
        )
        XCTAssertEqual(repRes.count, 6)
        XCTAssertEqual(repRes.channel, "theta_g")
        XCTAssertTrue(repRes.isPeriodicSet)
        let repResBias = TitanActivityIntelligence.countRepsPhysicsV2(
            ax: axG, ay: ayG, az: azG,
            gxDPS: gxG.map { $0 + 55.0 }, gyDPS: gyG.map { $0 - 40.0 }, gzDPS: gzG.map { $0 + 25.0 },
            hz: 50.0, exerciseHint: "bicep_curl"
        )
        XCTAssertEqual(repResBias.count, 6)

        let hnAx = (0..<1500).map { 0.05 + (($0 % 197 < 6) ? 0.45 : 0.0) }
        let hnAy = (0..<1500).map { 0.98 - (($0 % 197 < 6) ? 0.30 : 0.0) }
        let hnAz = (0..<1500).map { 0.10 + (($0 % 241 < 5) ? 0.25 : 0.0) }
        let hnGx = (0..<1500).map { ($0 % 197 < 6) ? 90.0 : 2.0 }
        let hnGy = (0..<1500).map { ($0 % 241 < 5) ? 30.0 : 1.5 }
        let hnGz = (0..<1500).map { ($0 % 197 < 6) ? 20.0 : 1.0 }
        XCTAssertTrue(GymExerciseIntelligence.analyzeSession(
            ax: hnAx, ay: hnAy, az: hnAz, gxDPS: hnGx, gyDPS: hnGy, gzDPS: hnGz, sampleRateHz: 50.0
        ).sets.isEmpty)

        let hmm = TitanCausalHMMFilter(states: ["walking", "running", "rest"], stayProb: 0.88)
        let s1 = hmm.step(["walking": 0.85, "running": 0.10, "rest": 0.05])
        let s2 = hmm.step(["walking": 0.80, "running": 0.15, "rest": 0.05])
        XCTAssertGreaterThan(s2["walking"] ?? 0.0, s1["walking"] ?? 1.0)
    }

    func testV2StationaryHandlebarCyclingWithMEMSBiasAndBLEGapResilience() {
        let cycU = 1_796_900_000
        let axCyc = (0..<25).map { 0.04 * sin(2.0 * Double.pi * 4.0 * Double($0) / 25.0) }
        let ayCyc = (0..<25).map { -0.96 + 0.03 * sin(2.0 * Double.pi * 1.0 * Double($0) / 25.0) }
        let azCyc = [Double](repeating: 0.26, count: 25)
        let gxCyc = (0..<25).map { 62.0 + 3.5 * cos(2.0 * Double.pi * 1.0 * Double($0) / 25.0) }
        let gyCyc = (0..<25).map { -38.0 + 2.0 * sin(2.0 * Double.pi * 4.0 * Double($0) / 25.0) }
        let gzCyc = [Double](repeating: 14.0, count: 25)
        let restA0 = [Double](repeating: 0.0, count: 25)
        let restAy0 = [Double](repeating: -1.0, count: 25)
        let restGx = [Double](repeating: 62.0, count: 25)
        let restGy = [Double](repeating: -38.0, count: 25)
        let restGz = [Double](repeating: 14.0, count: 25)

        var samples: [V18Sample] = []
        var rawByUnix: [Int: ContinuousActivityIntelligence.RawIMUSecondWindow] = [:]
        samples.reserveCapacity(480)
        for i in 0..<480 {
            let ux = cycU + i
            let hr = i < 240 ? 60 : 128
            samples.append(V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(i), unix: UInt32(ux), subsecQ15: 0),
                heartRate: hr,
                rrIntervalsMS: [i < 240 ? 1000 : 468],
                dynamicAccelG: i < 240 ? 0.01 : 0.05,
                gravityXG: 0.04,
                gravityYG: -0.96,
                gravityZG: 0.26,
                stepCounter: 0,
                activityClass: 0,
                skinTempC: 34.0
            ))
            rawByUnix[ux] = ContinuousActivityIntelligence.RawIMUSecondWindow(
                unix: ux,
                ax: i < 240 ? restA0 : axCyc,
                ay: i < 240 ? restAy0 : ayCyc,
                az: i < 240 ? restA0 : azCyc,
                gxDPS: i < 240 ? restGx : gxCyc,
                gyDPS: i < 240 ? restGy : gyCyc,
                gzDPS: i < 240 ? restGz : gzCyc,
                accelRailSamples: 0,
                gyroRailSamples: 0
            )
        }
        let sessions = ContinuousActivityIntelligence.detect(samples: samples, restingHR: 60.0, rawIMUByUnix: rawByUnix)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.sport, .indoorCycling)
    }
}

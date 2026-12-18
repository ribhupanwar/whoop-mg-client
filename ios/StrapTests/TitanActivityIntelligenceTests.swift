import XCTest
@testable import Strap

final class TitanActivityIntelligenceTests: XCTestCase {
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

        let expectedGymHead = [0.9515860434, -0.9432469746, 0.3131126491, 0.1106599016]
        let expectedGymTail = [0.9776319653, 0.9284826489, 0.3216158726, 0.1856965298]
        for (got, exp) in zip(fv6.features.prefix(4), expectedGymHead) {
            XCTAssertEqual(got, exp, accuracy: 1e-8)
        }
        for (got, exp) in zip(fv6.features.suffix(4), expectedGymTail) {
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
        let expectedCardioHead = [0.9282791216, 0.3094263739, 0.2062842493, 0.6777979675]
        let expectedCardioTail = [-0.7532246809, 0.0428520372, -0.5546147889, -0.6339950374]
        for (got, exp) in zip(fvc.features.prefix(4), expectedCardioHead) {
            XCTAssertEqual(got, exp, accuracy: 1e-8)
        }
        for (got, exp) in zip(fvc.features.suffix(4), expectedCardioTail) {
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
}

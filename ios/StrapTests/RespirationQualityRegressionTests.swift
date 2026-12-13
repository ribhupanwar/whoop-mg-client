import Foundation
import XCTest
@testable import Strap

final class RespirationQualityRegressionTests: XCTestCase {
    func testV18AccelerationByteCannotMasqueradeAsNativeRespiration() throws {
        var inner = [UInt8](repeating: 0, count: 112)
        inner[0] = 0x2F
        inner[1] = 18
        inner[14] = 60
        // Float32 little-endian 0x3D100000 = 0.03515625 g.
        // Its third byte looks like 16 rpm but is only acceleration.
        inner[35] = 16
        inner[36] = 0x3D
        let decoded = try XCTUnwrap(V18Decoder.decode(inner))
        XCTAssertNil(decoded.nativeRespRateRPM)
        XCTAssertEqual(decoded.dynamicAccelG ?? -1, 0.0352, accuracy: 0.0001)
        XCTAssertEqual(decoded.spo2CandidateKind, .absent)
        XCTAssertNil(decoded.spo2CandidatePct)
    }

    private func row(_ unix: Int, rr: [Int], hr: Int = 60, motion: Double? = 0.01) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
            recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: motion)
    }

    func testReplayPaddingCannotDisplaceValidBeats() {
        let valid = row(0, rr: [900, 920])
        let invalid = row(0, rr: [900, 0, 65535])
        for rows in [[invalid, valid], [valid, invalid]] {
            let segments = Respiration.beatSegments(rows)
            XCTAssertEqual(segments.count, 1)
            XCTAssertEqual(segments.first?.map { $0.rr }, [900, 920])
        }
    }

    func testRespirationRejectsOvercountedBeatTime() {
        let rows = (0..<600).map { second in
            row(second, rr: [800, second.isMultiple(of: 2) ? 840 : 880])
        }
        let result = Respiration.estimate(rows)
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertTrue(result.reason?.contains("exceeded elapsed") == true)
    }

    func testRespirationRejectsCompressedBeatTime() {
        let rows = (0..<900).map { second in
            row(second, rr: [500 + Int(40 * sin(Double(second) * .pi / 4))])
        }
        let result = Respiration.estimate(rows)
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertTrue(result.reason?.contains("insufficient RR beat-time coverage") == true)
    }

    func testDominantOutOfBandPeakCannotMasqueradeAsInBandRespiration() {
        let mixed = (0..<1200).map { index -> Double in
            let t = Double(index) / Respiration.resampleHz
            return 80 * sin(2 * .pi * 0.45 * t) + 20 * sin(2 * .pi * (17.0 / 60.0) * t)
        }
        XCTAssertTrue(Respiration.spectralWindowRates(mixed, medianRRSeconds: 0.8).isEmpty)
        let inBand = (0..<1200).map { index in
            80.0 * sin(2 * .pi * (17.0 / 60.0) * Double(index) / Respiration.resampleHz)
        }
        let result = Respiration.spectralWindowRates(inBand, medianRRSeconds: 0.8)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first ?? 0, 17, accuracy: 0.4)
    }

    func testSlowRespirationDoesNotDouble() throws {
        let rows = (0..<900).map { second in
            row(second, rr: [1000 + Int(80 * sin(2 * .pi * 11 * Double(second) / 60))])
        }
        let result = Respiration.estimate(rows)
        XCTAssertEqual(try XCTUnwrap(result.breathsPerMinute), 11, accuracy: 1)
    }

    func testSparseAcceptedPeaksDoNotRepresentWholeNight() {
        let convincing = (0..<900).map { second in
            row(second, rr: [1000 + Int(80 * sin(2 * .pi * 15 * Double(second) / 60))])
        }
        // Six additional well-covered windows carry no respiratory modulation.
        // They are evidence attempts, not silently removed from the denominator.
        let flat = (960..<2760).map { row($0, rr: [1000]) }
        let result = Respiration.estimate(convincing + flat)
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertTrue(result.reason?.contains("Insufficient RSA consensus") == true)
    }

    func testMissingRRAndInvalidMotionSplitSegments() {
        let left = row(0, rr: [900])
        let right = row(2, rr: [920])
        // Empty RR second: localGap = 2s - 0.9s = 1.1s < 3s tolerance.
        // Should preserve continuity at low heart rates.
        let emptyRR = row(1, rr: [])
        let emptySegments = Respiration.beatSegments([left, emptyRR, right])
        XCTAssertEqual(emptySegments.map { $0.map { $0.rr } }, [[900, 920]],
                       "Empty RR within 3s gap tolerance should preserve segment continuity")
        
        // Empty RR second at > 60 bpm must also break immediately so higher-HR RR-suppression
        // voids never inflate consensus windows.
        let highHREmpty = row(1, rr: [], hr: 75)
        XCTAssertEqual(Respiration.beatSegments([row(0, rr: [800], hr: 75), highHREmpty, row(2, rr: [800], hr: 75)]).map { $0.map { $0.rr } },
                       [[800], [800]])

        // Ten present-but-empty records are not a short physiological gap.
        let tenEmpty = [row(0, rr: [900])] + (1..<11).map { row($0, rr: []) } + [row(11, rr: [920])]
        XCTAssertEqual(Respiration.beatSegments(tenEmpty).map { $0.map { $0.rr } }, [[900], [920]])

        // Invalid motion or heart rate (V18Sample.wearing is false when heartRate <= 0)
        // must still break segments immediately.
        let rejected = [
            row(1, rr: [910], motion: nil),
            row(1, rr: [910], motion: -0.01),
            row(1, rr: [910], motion: .nan),
            row(1, rr: [910], motion: 0.5),
            row(1, rr: [910], hr: 0)
        ]
        for middle in rejected {
            let segments = Respiration.beatSegments([left, middle, right])
            XCTAssertEqual(segments.map { $0.map { $0.rr } }, [[900], [920]],
                           "Invalid motion/HR (motion \(middle.dynamicAccelG.map { "\($0)" } ?? "nil"), hr \(middle.heartRate)) should break segment")
        }
    }

    func testShortUnbrokenStretchReportsStretchDiagnostics() {
        // 100 beats (100 seconds) < 150 seconds (windowS / 2.0)
        let rows = (0..<100).map { second in
            row(second, rr: [1000])
        }
        let result = Respiration.estimate(rows)
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertTrue(result.reason?.contains("longest unbroken stretch 100 s, short of 150 s") == true)
    }

    func testCorroboratedMultiWindowConsensusRecoversLongSleepWithFlatPeriods() {
        // 16 coherent 5-min windows (4800 s) + 20 flat 5-min windows (6000 s) = 16/36 (44.4%).
        var rrsBySecond: [Int: [Int]] = [:]
        var t = 0.0
        let period = 60.0 / 19.0
        while t < 4800.0 {
            let rr = Int((900.0 + 45.0 * sin(2.0 * Double.pi * t / period)).rounded())
            rrsBySecond[Int(t), default: []].append(rr)
            t += Double(rr) / 1000.0
        }
        let coherent = rrsBySecond.keys.sorted().map { row($0, rr: rrsBySecond[$0] ?? []) }
        let flatOK = (4860..<10860).map { row($0, rr: [1000]) }
        let accepted = Respiration.estimate(coherent + flatOK)
        XCTAssertNotNil(accepted.breathsPerMinute)
        if let rpm = accepted.breathsPerMinute {
            XCTAssertEqual(rpm, 19.0, accuracy: 0.6)
        }
        XCTAssertGreaterThanOrEqual(accepted.windows, 15)

        // Negative control: < 40% attempted (16/42 = 38.1%) must still be rejected.
        let flatTooLong = (4860..<12660).map { row($0, rr: [1000]) }
        let rejected = Respiration.estimate(coherent + flatTooLong)
        XCTAssertNil(rejected.breathsPerMinute)
        XCTAssertTrue(rejected.reason?.contains("Insufficient RSA consensus") == true)
    }
}

import XCTest
@testable import Strap

final class SleepStagerV5ShadowTests: XCTestCase {

    private func makeSample(
        _ unix: Int,
        hr: Int,
        rr: [Int],
        accel: Double? = 0.01,
        gravity: (Double, Double, Double)? = (0.0, 0.0, 1.0),
        sleepState: Int? = 2,
        recordIndex: UInt32? = nil,
        subsecQ15: UInt16 = 0
    ) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18,
                flags: 0x80,
                recordIndex: recordIndex ?? UInt32(unix),
                unix: UInt32(unix),
                subsecQ15: subsecQ15
            ),
            heartRate: hr,
            rrIntervalsMS: rr,
            dynamicAccelG: accel,
            gravityXG: gravity?.0,
            gravityYG: gravity?.1,
            gravityZG: gravity?.2,
            stepCounter: nil,
            stepCadence: nil,
            activityClass: 0,
            skinTempC: nil,
            tempAux1C: nil,
            tempAux2C: nil,
            sleepStateByte: sleepState.map { $0 << 4 },
            sleepState: sleepState,
            cardiacFlags: nil,
            hrQualityFlags: nil,
            spo2CandidateRaw: nil,
            spo2CandidatePct: nil,
            spo2CandidateKind: .none,
            signalQualityLogVariance: nil,
            psnrB: nil,
            psnrA: nil
        )
    }

    /// Mirrors `make_shared_parity_fixture` in `tests/test_sleep_stage_v5_shadow.py` 1-to-1.
    private func makeSharedParityFixture(startUnix: Int = 1_795_000_020, durationS: Int = 3 * 3600) -> [V18Sample] {
        var samples: [V18Sample] = []
        samples.reserveCapacity(durationS)
        for s in 0..<durationS {
            if (1200..<1205).contains(s) { continue }
            let unix = startUnix + s
            var hr = 60
            var rr = [980 + (s.isMultiple(of: 2) ? -20 : 20)]
            var accel = 0.01
            var state = 2

            if (0..<600).contains(s) {
                hr = 76 + (s % 5) - 2
                rr = [780 + (s % 4) * 20]
            } else if (900..<3300).contains(s) {
                hr = 54
                rr = [1080 + (s.isMultiple(of: 2) ? -35 : 35)]
                if s == 1500 {
                    rr = [250]
                }
            } else if (4500..<4860).contains(s) {
                state = 3
                hr = s < 4680 ? 68 : 58
                accel = s < 4680 ? 0.25 : 0.01
            } else if (7200..<9600).contains(s) {
                hr = 66 + (s % 5)
                rr = [900 + Int(80.0 * sin(Double(s) / 15.0)) + (s.isMultiple(of: 2) ? -12 : 12)]
            }

            samples.append(makeSample(unix, hr: hr, rr: rr, accel: accel, sleepState: state, recordIndex: UInt32(s), subsecQ15: 0))
            if s == 2000 {
                samples.append(makeSample(unix, hr: 95, rr: [], accel: 0.5, sleepState: 3, recordIndex: UInt32(s + 1), subsecQ15: 1))
            }
        }
        return samples
    }

    func testCandidateV5OptionsAndSanitization() {
        let v5 = SleepStager.V2Options.candidateV5
        XCTAssertTrue(v5.missingFlatnessNeutral)
        XCTAssertTrue(v5.midrankFlatnessRank)
        XCTAssertEqual(v5.autonomicRatioWeight, 0.45, accuracy: 0.0001)
        XCTAssertTrue(v5.quietWakeCorroboratedV4)
        XCTAssertTrue(v5.strictRRContinuity)
        XCTAssertEqual(v5.minNNCoverage, 0.5, accuracy: 0.0001)
        XCTAssertTrue(v5.rmssdRequiresQuiescence)
        XCTAssertEqual(v5.lightToRemTransitionScale, 0.5, accuracy: 0.0001)
        XCTAssertEqual(v5.remClockPriorScale, 0.5, accuracy: 0.0001)
        XCTAssertEqual(v5.deepToLightTransitionScale, 0.75, accuracy: 0.0001)

        XCTAssertTrue(SleepStager.V2Options.ablations.contains { $0.name == "candidate_v5" })

        var invalid = SleepStager.V2Options()
        invalid.lightToRemTransitionScale = -2.0
        invalid.remClockPriorScale = .nan
        let clean = invalid.sanitized()
        XCTAssertEqual(clean.lightToRemTransitionScale, 1.0)
        XCTAssertEqual(clean.remClockPriorScale, 1.0)
    }

    func testTransitionProbabilitiesRenormalizeWithLightToRemScale() {
        let table = SleepStager.transitionProbabilities(
            lightToDeepScale: 1.0,
            deepToLightScale: 0.75,
            lightToRemScale: 0.5
        )
        for (source, row) in table {
            let sum = row.values.reduce(0.0, +)
            XCTAssertEqual(sum, 1.0, accuracy: 1e-9, "Row \(source) must sum to 1.0")
            for (_, value) in row {
                XCTAssertGreaterThanOrEqual(value, 0.0)
                XCTAssertLessThanOrEqual(value, 1.0)
            }
        }
        XCTAssertEqual(table[.light]?[.rem] ?? 0, 0.03, accuracy: 1e-9)
        XCTAssertEqual(table[.light]?[.light] ?? 0, 0.88, accuracy: 1e-9)
        XCTAssertEqual(table[.deep]?[.light] ?? 0, 0.0945, accuracy: 1e-9)

        let extreme = SleepStager.transitionProbabilities(
            lightToDeepScale: 50.0,
            deepToLightScale: 50.0,
            lightToRemScale: 50.0
        )
        for (_, row) in extreme {
            XCTAssertEqual(row.values.reduce(0.0, +), 1.0, accuracy: 1e-9)
            XCTAssertTrue(row.values.allSatisfy { $0 >= 0.0 && $0 <= 1.0 })
        }
    }

    func testDefaultV2OptionsReproduceProductionV1AndSharedParityFixtureMatchesV5() {
        let start = 1_795_000_020
        let duration = 3 * 3600
        let samples = makeSharedParityFixture(startUnix: start, durationS: duration)
        let period = SleepPeriod(
            startUnix: start,
            endUnix: start + duration - 1,
            quietFraction: 0.98,
            meanHR: 60.0,
            wakeEvents: 0
        )

        let v1 = SleepStager.stage(samples: samples, period: period)
        let v1Defaults = SleepStager.stage(samples: samples, period: period, decisionSink: nil, v2: SleepStager.V2Options())
        XCTAssertEqual(v1, v1Defaults, "Default V2Options must remain bit-for-bit identical to V1")

        let v4q = SleepStager.stage(samples: samples, period: period, decisionSink: nil, v2: .candidateV4QualityGated)
        let v5 = SleepStager.stage(samples: samples, period: period, decisionSink: nil, v2: .candidateV5)

        XCTAssertNil(v5.reason)
        XCTAssertEqual(v5.deepMinutes + v5.lightMinutes + v5.remMinutes + v5.wakeMinutes, 180.0, accuracy: 1e-6)
        XCTAssertGreaterThan(v5.deepMinutes, 0)
        XCTAssertGreaterThan(v5.remMinutes, 0)
        XCTAssertGreaterThan(v5.wakeMinutes, 0)
        XCTAssertLessThanOrEqual(v5.remMinutes, v4q.remMinutes + 0.5)

        func stageAt(_ offsetSeconds: Int) -> SleepStage? {
            let t = start + offsetSeconds
            return v5.segments.first { $0.startUnix <= t && t < $0.endUnix }?.stage
        }
        // Active half of sustained state-3 run is overridden to wake; quiet tail is preserved.
        XCTAssertEqual(stageAt(4560), .wake)
        XCTAssertNotEqual(stageAt(4800), .wake)

        // Exact epoch-by-epoch parity with Python `stage_sleep_shadow(..., candidate_v5())`
        var actualSeq = ""
        for seg in v5.segments {
            let ch: String
            switch seg.stage {
            case .deep: ch = "D"
            case .rem: ch = "R"
            case .light: ch = "L"
            case .wake: ch = "W"
            }
            var cur = seg.startUnix
            while cur < seg.endUnix {
                let grid = cur - ((cur % SleepStager.epochS + SleepStager.epochS) % SleepStager.epochS)
                let nxt = min(seg.endUnix, grid + SleepStager.epochS)
                actualSeq += ch
                cur = nxt
            }
        }
        let expectedSeq =
            String(repeating: "L", count: 41)
            + String(repeating: "D", count: 57)
            + String(repeating: "L", count: 52)
            + String(repeating: "W", count: 6)
            + String(repeating: "L", count: 80)
            + String(repeating: "R", count: 87)
            + String(repeating: "L", count: 37)
        XCTAssertEqual(actualSeq, expectedSeq)
    }
}

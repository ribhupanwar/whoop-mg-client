import XCTest
@testable import Strap

final class SleepStagerV5ShadowTests: XCTestCase {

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

        // Registered in ablations for shadow replay/diagnostics export
        XCTAssertTrue(SleepStager.V2Options.ablations.contains { $0.name == "candidate_v5" })

        // Non-finite / negative scales sanitize safely back to V1 neutral (1.0)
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

        // Extreme positive scales cannot produce negative Light self-transition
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

    func testDefaultV2OptionsReproduceProductionV1Exactly() {
        let start = 1_795_000_000
        let duration = 3 * 3600
        let samples: [V18Sample] = (0..<duration).map { offset in
            let hr = offset < 3600 ? 56 : (offset < 7200 ? 64 : 60)
            let rr = [Int(60_000 / hr)]
            return V18Sample(
                unix: start + offset,
                heartRate: hr,
                rrIntervalsMS: rr,
                dynamicAccelG: 0.01,
                gravityXG: 0.0,
                gravityYG: 0.0,
                gravityZG: 1.0,
                sleepState: 2
            )
        }
        let period = SleepPeriod(startUnix: start, endUnix: start + duration - 1, quietFraction: 1.0, meanHR: 60)
        let v1 = SleepStager.stage(samples: samples, period: period)
        let v2Default = SleepStager.stage(samples: samples, period: period, v2: SleepStager.V2Options())
        XCTAssertEqual(v1, v2Default)
    }
}

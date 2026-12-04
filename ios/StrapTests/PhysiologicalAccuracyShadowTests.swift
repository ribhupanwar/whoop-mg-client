import XCTest
@testable import Strap

final class PhysiologicalAccuracyShadowTests: XCTestCase {
    func testAdaptiveRejectsArtifactWithoutBridging() {
        let values = Array(repeating: 1000.0, count: 25) + [450] + Array(repeating: 1000.0, count: 25)
        let result = AdaptiveHRVShadow.evaluate(values.enumerated().map {
            .init(rrMS: $0.element, continuous: $0.offset > 0)
        })
        XCTAssertEqual(result.accepted, 50)
        XCTAssertEqual(result.rejected, 1)
        XCTAssertEqual(result.pairs, 48)
        XCTAssertEqual(result.rmssdMS, 0)
    }

    func testAdaptiveDoesNotBridgeRecordGap() {
        let beats: [AdaptiveHRVShadow.Beat] = (0..<50).map {
            .init(rrMS: $0 < 25 ? 800 : 1200, continuous: $0 != 0 && $0 != 25)
        }
        let r = AdaptiveHRVShadow.evaluate(beats)
        XCTAssertEqual(r.pairs, 48)
        XCTAssertEqual(r.rmssdMS, 0)
    }

    func testDriftUsesFrozenBaselineAndLatches() {
        let rows: [PhysiologicalDriftShadow.Observation] = (0..<80).map {
            .init(day: String(format: "%03d", $0), value: (28..<30).contains($0) ? 62 : 48)
        }
        let r = PhysiologicalDriftShadow.evaluate(rows, sigmaFloor: 1)
        XCTAssertEqual(r.status, .drift)
        XCTAssertEqual(r.firstDriftDay, "028")
        XCTAssertEqual(r.median, 48)
        XCTAssertEqual(r.sigma, 1)
        XCTAssertEqual(PhysiologicalDriftShadow.evaluate(Array(rows.prefix(28)), sigmaFloor: 1).status, .insufficient)
    }

    func testDriftDoesNotCountReplayAsNewNight() {
        let rows: [PhysiologicalDriftShadow.Observation] = (0..<28).map {
            .init(day: String(format: "%03d", $0), value: 48)
        }
        XCTAssertEqual(PhysiologicalDriftShadow.evaluate(rows + rows, sigmaFloor: 1).status, .insufficient)
    }

    func testQuietWakeCandidate() {
        XCTAssertGreaterThan(SleepStager.shadowQuietWake(zVar: 1.5, localHRZ: 2), 0)
        XCTAssertEqual(SleepStager.shadowQuietWake(zVar: 1.5, localHRZ: 0), 0)
    }

    func testRespirationCandidateDoesNotBridgeShortRuns() {
        let beats: [(t: Double, rr: Double)] = (0..<100).map {
            let time = Double($0) + ($0 >= 50 ? 100 : 0)
            return (time, 1000 + 50 * sin(2 * Double.pi * 0.2 * time))
        }
        XCTAssertNil(SleepStager.shadowRespRegularity(beats))
        let continuous: [(t: Double, rr: Double)] = (0..<180).map {
            (Double($0), 1000 + 50 * sin(2 * Double.pi * 0.12 * Double($0)))
        }
        XCTAssertNotNil(SleepStager.shadowRespRegularity(continuous))
    }
}

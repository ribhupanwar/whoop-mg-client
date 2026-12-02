import XCTest
@testable import Strap

final class SleepNightSensorCoverageTests: XCTestCase {
    private func row(_ second: Int, accel: Double?) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80,
                                     recordIndex: UInt32(second),
                                     unix: UInt32(second), subsecQ15: 0),
            heartRate: 60, rrIntervalsMS: [1000], dynamicAccelG: accel,
            gravityXG: nil, gravityYG: nil, gravityZG: nil,
            stepCounter: nil, stepCadence: nil, activityClass: nil,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 2,
            cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    func testPerNightCoverageExcludesAdjacentNightAndReplays() {
        let rows = [row(100, accel: 0.01), row(100, accel: 0.01),
                    row(101, accel: nil), row(102, accel: nil),
                    row(200, accel: 0.01)]
        let night = SleepNightSensorCoverage.summarize(rows, startUnix: 100, endUnix: 102)
        XCTAssertEqual(night.windowSeconds, 3)
        XCTAssertEqual(night.wornHRSeconds, 3)
        XCTAssertEqual(night.motionSeconds, 1)
        XCTAssertEqual(night.motionToHRRatio, 1.0 / 3.0, accuracy: 0.00001)
        XCTAssertFalse(night.missingMotion)
    }

    func testMissingMotionIsDiagnosticNotEntitlementProof() {
        let night = SleepNightSensorCoverage.summarize(
            [row(100, accel: nil), row(101, accel: nil)], startUnix: 100, endUnix: 101)
        XCTAssertTrue(night.missingMotion)
        XCTAssertEqual(night.wornHRSeconds, 2)
        XCTAssertEqual(night.motionSeconds, 0)
    }

    func testEmptyWindowDoesNotInventCoverage() {
        let night = SleepNightSensorCoverage.summarize([], startUnix: 200, endUnix: 100)
        XCTAssertEqual(night.windowSeconds, 0)
        XCTAssertEqual(night.motionToHRRatio, 0)
    }
}

import XCTest
@testable import Strap

final class HRVQualityProvenanceTests: XCTestCase {
    private func sample(_ unix: UInt32, rr: [Int], sq: Double, cf: Int?) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 1, flags: 0, recordIndex: unix, unix: unix, subsecQ15: 0),
            heartRate: 60,
            rrIntervalsMS: rr,
            cardiacFlags: cf,
            signalQualityLogVariance: sq
        )
    }

    func testPythonSwiftParityVector() {
        let samples = [
            sample(100, rr: [900], sq: -5.5, cf: 0x00),
            sample(101, rr: [920], sq: -5.5, cf: 0x00),
            sample(102, rr: [1300], sq: -4.2, cf: 0x01),
        ]
        let res = HRVQualityProvenance.audit(samples)
        XCTAssertEqual(res.totalPairs, 2)
        XCTAssertEqual(res.ultraCleanB0ClearPairs, 1)
        XCTAssertEqual(res.b0FlaggedPairs, 1)
        XCTAssertEqual(res.jumpGT250MSPairs, 1)
        XCTAssertEqual(res.b0JumpGT250MSPairs, 1)
        XCTAssertEqual(res.b0JumpShare, 1.0)
        XCTAssertEqual(res.trimmedLE250RMSSDMS ?? 0, 20.0, accuracy: 0.001)
        XCTAssertGreaterThan(res.rawRMSSDMS ?? 0, 250.0)
    }

    func testMissingCardiacFlagsNeverCountedAsUltraCleanB0Clear() {
        let samples = [
            sample(100, rr: [900], sq: -5.5, cf: nil),
            sample(101, rr: [915], sq: -5.5, cf: nil),
            sample(102, rr: [925], sq: -5.5, cf: 0x00),
        ]
        let res = HRVQualityProvenance.audit(samples)
        XCTAssertEqual(res.totalPairs, 2)
        XCTAssertEqual(res.ultraCleanB0ClearPairs, 0)
    }
}

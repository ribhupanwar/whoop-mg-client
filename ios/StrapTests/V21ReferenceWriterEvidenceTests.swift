import Foundation
import XCTest
@testable import Strap

final class V21ReferenceWriterEvidenceTests: XCTestCase {
    private func wire(_ route: UInt8, _ accel: Int, _ gyro: Int) -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: 1232)
        inner[0] = route; inner[1] = 21; inner[2] = 0x80
        inner[13] = 4; inner[14] = 100; inner[18] = 3
        inner[620] = 100; inner[624] = 5; inner[625] = 2
        inner[16] = UInt8(truncatingIfNeeded: accel)
        inner[17] = UInt8(truncatingIfNeeded: accel >> 8)
        inner[622] = UInt8(truncatingIfNeeded: gyro)
        inner[623] = UInt8(truncatingIfNeeded: gyro >> 8)
        return inner
    }

    func testIndependentCountsAndRoutes() {
        var evidence = V21ReferenceWriterEvidence()
        for n in 0...100 {
            evidence.record(wire(0x2b, n, 100 - n), writerAccepted: n % 2 == 0)
        }
        evidence.record(wire(0x2f, 100, 0), writerAccepted: false)
        XCTAssertEqual(evidence.live.received, 101)
        XCTAssertEqual(evidence.live.exactLength, 101)
        XCTAssertEqual(evidence.live.jsonlWriterAccepted, 51)
        XCTAssertEqual(evidence.live.matchingFixedMetadata, 101)
        XCTAssertEqual(evidence.live.optical25WithBoth100RateFields, 101)
        XCTAssertEqual(evidence.live.fullAccel, 1)
        XCTAssertEqual(evidence.live.shortAccel, 99)
        XCTAssertEqual(evidence.live.zeroAccel, 1)
        XCTAssertEqual(evidence.live.fullGyro, 1)
        XCTAssertEqual(evidence.live.shortGyro, 99)
        XCTAssertEqual(evidence.live.zeroGyro, 1)
        XCTAssertEqual(evidence.live.declaredAccelPositions, 5050)
        XCTAssertEqual(evidence.live.declaredGyroPositions, 5050)
        XCTAssertEqual(evidence.history.received, 1)
        XCTAssertEqual(evidence.history.zeroGyro, 1)
        XCTAssertEqual(evidence.history.jsonlWriterAccepted, 0)
    }

    func testUnknownMetadataAndNonzeroUnusedCapacityStayEvidence() {
        var evidence = V21ReferenceWriterEvidence()
        var inner = wire(0x2b, 99, 0)
        inner[2] = 0x81; inner[13] = 9; inner[626] = 1
        inner[219] = 0xff; inner[1231] = 0x80
        evidence.record(inner, writerAccepted: true)
        XCTAssertEqual(evidence.live.differingFixedMetadata, 1)
        XCTAssertEqual(evidence.live.otherHeaderBits, 1)
        XCTAssertEqual(evidence.live.nonzeroGyroBiasWords, 1)
        XCTAssertEqual(evidence.live.accelUnusedCapacityNonzero, 1)
        XCTAssertEqual(evidence.live.gyroUnusedCapacityNonzero, 1)
        XCTAssertEqual(evidence.live.declaredAccelPositions, 99)
        XCTAssertEqual(evidence.live.declaredGyroPositions, 0)
        inner = wire(0x2b, 100, 100)
        inner[219] = 0xff; inner[1231] = 0xff; inner[19] = 255; inner[625] = 255
        evidence.record(inner, writerAccepted: true)
        XCTAssertEqual(evidence.live.matchingFixedMetadata, 1)
        XCTAssertEqual(evidence.live.accelUnusedCapacityNonzero, 1)
        XCTAssertEqual(evidence.live.gyroUnusedCapacityNonzero, 1)
    }

    func testMalformedCountsAndRoutesRemainSeparate() {
        var evidence = V21ReferenceWriterEvidence()
        evidence.record(wire(0x2f, 256, 99), writerAccepted: false)
        evidence.record(wire(0x2f, 100, 65535), writerAccepted: true)
        evidence.record([0x2f, 21], writerAccepted: true)
        evidence.record([0x31, 21], writerAccepted: true)
        evidence.record([0x2b, 22], writerAccepted: true)
        evidence.record([0x2b], writerAccepted: true)
        evidence.record([], writerAccepted: true)
        XCTAssertEqual(evidence.history.received, 3)
        XCTAssertEqual(evidence.history.differentLength, 1)
        XCTAssertEqual(evidence.history.exactLength, 2)
        XCTAssertEqual(evidence.history.malformedAccelCount, 1)
        XCTAssertEqual(evidence.history.malformedGyroCount, 1)
        XCTAssertEqual(evidence.history.declaredAccelPositions, 100)
        XCTAssertEqual(evidence.history.declaredGyroPositions, 99)
        XCTAssertEqual(evidence.live.received, 0)
    }

    func testRateFieldsAreNotOpticalFlagAndCodable() throws {
        var evidence = V21ReferenceWriterEvidence()
        var inner = wire(0x2b, 100, 100)
        inner[2] = 0
        evidence.record(inner, writerAccepted: true)
        inner[2] = 0x80; inner[620] = 25
        evidence.record(inner, writerAccepted: true)
        evidence.record(wire(0x2b, 100, 100), writerAccepted: false)
        XCTAssertEqual(evidence.live.optical25Flag, 2)
        XCTAssertEqual(evidence.live.optical25WithBoth100RateFields, 1)
        XCTAssertEqual(evidence.live.matchingFixedMetadata, 2)
        XCTAssertEqual(evidence.live.differingFixedMetadata, 1)
        XCTAssertEqual(try JSONDecoder().decode(V21ReferenceWriterEvidence.self,
                         from: JSONEncoder().encode(evidence)), evidence)
    }
}

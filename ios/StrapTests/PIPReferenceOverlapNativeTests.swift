import XCTest
@testable import Strap

final class PIPReferenceOverlapNativeTests: XCTestCase {
    func testSharedReferenceIsDiagnosticWithoutChangingNativeRouteCounts() {
        var r26 = [UInt8](repeating: 0, count: 76)
        r26[0] = 47; r26[1] = 26; r26[2] = 0x80
        let unix: UInt32 = 1_796_000_000
        for i in 0..<4 { r26[7 + i] = UInt8(truncatingIfNeeded: unix >> (i * 8)) }
        r26[11] = 123; r26[15] = 1; r26[74] = 1
        var tag5 = [UInt8](repeating: 0, count: 176)
        tag5[0] = 47; tag5[1] = 22; tag5[2] = 0x80
        for i in 0..<4 { tag5[7 + i] = UInt8(truncatingIfNeeded: (unix + 30) >> (i * 8)) }
        tag5[13] = 5; tag5.replaceSubrange(15..<83, with: r26[7..<75])

        var telemetry = NativeDeepTelemetry()
        XCTAssertTrue(telemetry.ingest(tag5))
        XCTAssertTrue(telemetry.ingest(r26))
        XCTAssertTrue(telemetry.ingest(tag5))
        XCTAssertEqual(telemetry.v22Frames, 2)
        XCTAssertEqual(telemetry.v26Frames, 1)
        XCTAssertEqual(telemetry.pipReferenceOverlap.coverage.exactPairs, 1)
        XCTAssertEqual(telemetry.pipReferenceOverlap.tag5Observations, 2)
        XCTAssertEqual(telemetry.pipReferenceOverlap.r26Observations, 1)
        // A conflicting byte never changes the previously retained R26 sample.
        let prior = telemetry.pip
        tag5[82] ^= 1
        XCTAssertTrue(telemetry.ingest(tag5))
        XCTAssertEqual(telemetry.pipReferenceOverlap.coverage.exactPairs, 0)
        XCTAssertEqual(telemetry.pipReferenceOverlap.coverage.conflictingOrigins, 1)
        XCTAssertEqual(telemetry.pip, prior)
    }
}

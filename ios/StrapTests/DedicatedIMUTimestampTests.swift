import Foundation
import XCTest
@testable import Strap

final class DedicatedIMUTimestampTests: XCTestCase {
    func testCandidateReceiptDoesNotBecomeBandTimestamp() {
        var diagnostics = RawPipelineDiagnostics()
        diagnostics.recordDedicatedIMUCandidate(packetType: 51, receivedAtUnix: 2_000)
        XCTAssertNil(diagnostics.lastObservedRawIMUUnix)
        XCTAssertEqual(diagnostics.lastDedicatedIMUReceiptUnix, 2_000)
        diagnostics.recordDecoded("type43_imu", rawIMUUnix: 1_000)
        diagnostics.recordDedicatedIMUCandidate(packetType: 52, receivedAtUnix: 3_000)
        diagnostics.recordDedicatedIMUCandidate(packetType: 51, receivedAtUnix: 2_500)
        XCTAssertEqual(diagnostics.lastObservedRawIMUUnix, 1_000)
        XCTAssertEqual(diagnostics.lastDedicatedIMUReceiptUnix, 3_000)
        XCTAssertEqual(diagnostics.decodedByRoute, ["type51_raw": 2, "type52_raw": 1, "type43_imu": 1])
        diagnostics.recordDedicatedIMUCandidate(packetType: 43, receivedAtUnix: 4_000)
        XCTAssertEqual(diagnostics.lastDedicatedIMUReceiptUnix, 3_000)
        XCTAssertEqual(diagnostics.decodedByRoute["type43_imu"], 1)
    }

    func testReceiptFieldRoundTripsAndLegacyFieldAbsenceIsUnknown() throws {
        var diagnostics = RawPipelineDiagnostics()
        diagnostics.recordDedicatedIMUCandidate(packetType: 52, receivedAtUnix: 2_000)
        let encoded = try JSONEncoder().encode(diagnostics)
        XCTAssertEqual(try JSONDecoder().decode(RawPipelineDiagnostics.self, from: encoded), diagnostics)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "lastDedicatedIMUReceiptUnix")
        let previous = try JSONDecoder().decode(RawPipelineDiagnostics.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(previous.lastDedicatedIMUReceiptUnix)
        XCTAssertEqual(previous.decodedByRoute["type52_raw"], 1)
    }
}

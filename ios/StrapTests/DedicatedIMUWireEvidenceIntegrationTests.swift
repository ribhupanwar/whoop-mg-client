import Foundation
import XCTest
@testable import Strap

final class DedicatedIMUWireEvidenceIntegrationTests: XCTestCase {
    func testReceiptCannotReplaceBandTimeAndHypothesesDoNotChangeRouting() throws {
        let data = BandUUID.data.uuidString
        var diagnostics = RawPipelineDiagnostics()
        XCTAssertNil(diagnostics.dedicatedIMUWireEvidence)
        var inner = [UInt8](repeating: 0, count: 32)
        inner[0] = 51; inner[16] = 2; inner[20] = 1
        diagnostics.recordParsedInner(characteristicUUID: data, inner: inner, wroteJSONL: true)
        diagnostics.recordDedicatedIMUAccepted(packetType: 51, receivedAtUnix: 1_796_000_020)
        XCTAssertNil(diagnostics.lastObservedRawIMUUnix)
        XCTAssertEqual(diagnostics.dedicatedIMUWireEvidence?.type51.both, 1)
        XCTAssertEqual(diagnostics.dedicatedIMUWireEvidence?.type51.lastAcceptedPhoneUnix, 1_796_000_020)
        diagnostics.recordDecoded("type43_imu", rawIMUUnix: 1_796_000_010)
        inner[0] = 52
        diagnostics.recordParsedInner(characteristicUUID: data, inner: inner, wroteJSONL: true)
        diagnostics.recordDedicatedIMUAccepted(packetType: 52, receivedAtUnix: 1_796_000_030)
        XCTAssertEqual(diagnostics.lastObservedRawIMUUnix, 1_796_000_010)
        XCTAssertEqual(diagnostics.dedicatedIMUWireEvidence?.type52.lastAcceptedPhoneUnix, 1_796_000_030)
        XCTAssertEqual(diagnostics.decodedByRoute["type51_raw"], 1)
        XCTAssertEqual(diagnostics.decodedByRoute["type52_raw"], 1)

        // Non-data characteristic and wrong type must not create new evidence.
        diagnostics.recordParsedInner(characteristicUUID: BandUUID.events.uuidString, inner: inner, wroteJSONL: true)
        diagnostics.recordDedicatedIMUAccepted(packetType: 43, receivedAtUnix: 1_796_000_040)
        XCTAssertEqual(diagnostics.dedicatedIMUWireEvidence?.type52.observed, 1)
        XCTAssertEqual(diagnostics.lastObservedRawIMUUnix, 1_796_000_010)
        XCTAssertEqual(try JSONDecoder().decode(RawPipelineDiagnostics.self, from: JSONEncoder().encode(diagnostics)), diagnostics)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(diagnostics)) as? [String: Any])
        legacy.removeValue(forKey: "dedicatedIMUWireEvidence")
        let decoded = try JSONDecoder().decode(RawPipelineDiagnostics.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(decoded.dedicatedIMUWireEvidence)
        XCTAssertEqual(decoded.lastObservedRawIMUUnix, 1_796_000_010)
    }
}

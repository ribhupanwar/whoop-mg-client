import Foundation
import XCTest
@testable import Strap

final class V18ReferenceCardiacBit6IntegrationTests: XCTestCase {
    func testWriterComparisonReachesNativeWireSnapshotWithoutChangingHRRR() throws {
        var raw = [UInt8](repeating: 0, count: 112)
        raw[0] = 47; raw[1] = 18; raw[14] = 60; raw[15] = 1
        raw[16] = 0xE8; raw[17] = 0x03
        var evidence = V18FirmwareReferenceEvidence()
        for (first, second, expected) in [(UInt8(0x40), UInt8(0), V18ReferenceCardiacBit6.firstOnly),
                                           (UInt8(0), UInt8(0x40), .secondOnly)] {
            raw[24] = first; raw[28] = second
            let sample = try XCTUnwrap(V18Decoder.decode(raw))
            XCTAssertEqual(sample.heartRate, 60)
            XCTAssertEqual(sample.rrIntervalsMS, [1000])
            let wire = NativeSensorSnapshot.WireEvidence(sample)
            XCTAssertEqual(wire.cardiacBit6ReferenceComparison, expected)
            XCTAssertTrue(wire.cardiacSummary.contains(expected.diagnosticLabel))
            evidence.observe(raw)
        }
        XCTAssertEqual(evidence.cardiacBit6?.frames, 2)
        XCTAssertEqual(evidence.cardiacBit6?.referenceCompatibleFrames, 1)
        XCTAssertEqual(evidence.cardiacBit6?.secondOnly, 1)
    }

    func testLegacyExportStartsNewIndependentDenominator() throws {
        var raw = [UInt8](repeating: 0, count: 112)
        raw[0] = 47; raw[1] = 18
        var evidence = V18FirmwareReferenceEvidence()
        for _ in 0..<5 { evidence.observe(raw) }
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(evidence)) as? [String: Any])
        legacy.removeValue(forKey: "cardiacBit6")
        var decoded = try JSONDecoder().decode(V18FirmwareReferenceEvidence.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(decoded.frames, 5)
        XCTAssertNil(decoded.cardiacBit6)
        decoded.observe(raw)
        XCTAssertEqual(decoded.frames, 6)
        XCTAssertEqual(decoded.cardiacBit6?.frames, 1)
    }
}

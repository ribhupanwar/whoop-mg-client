import Foundation
import XCTest
@testable import Strap

final class DedicatedIMUWireEvidenceTests: XCTestCase {
    private func frame(_ type: UInt8, length: Int, primary: (Int, Int), alternate: (Int, Int)) -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: length)
        inner[0] = type
        for (offset, value) in [(16, primary.0), (18, primary.1), (20, alternate.0), (22, alternate.1)] {
            if offset + 1 < length {
                inner[offset] = UInt8(truncatingIfNeeded: value)
                inner[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
            }
        }
        return inner
    }

    func testPrimaryAlternateBothAndNeitherStayDistinct() throws {
        for type: UInt8 in [51, 52] {
            let primary = try XCTUnwrap(DedicatedIMUWireEvidence.inspect(frame(type, length: 28, primary: (1, 0), alternate: (0, 0))))
            XCTAssertEqual(primary.match, .primaryOnly)
            XCTAssertEqual(primary.primary?.sampleStart, 20)
            XCTAssertEqual(primary.primary?.sampleEnd, 26)
            XCTAssertEqual(primary.primary?.alignmentByteCount, 2)
            let alternate = try XCTUnwrap(DedicatedIMUWireEvidence.inspect(frame(type, length: 32, primary: (0, 0), alternate: (0, 1))))
            XCTAssertEqual(alternate.match, .alternateOnly)
            XCTAssertEqual(alternate.alternate?.sampleStart, 24)
            XCTAssertEqual(alternate.alternate?.sampleEnd, 30)
            XCTAssertEqual(alternate.alternate?.gyroscopeCount, 1)
            let both = try XCTUnwrap(DedicatedIMUWireEvidence.inspect(frame(type, length: 32, primary: (2, 0), alternate: (1, 0))))
            XCTAssertEqual(both.match, .both)
            XCTAssertEqual(both.primary?.alignmentByteCount, 0)
            XCTAssertEqual(both.alternate?.alignmentByteCount, 2)
            XCTAssertEqual(DedicatedIMUWireEvidence.inspect(frame(type, length: 32, primary: (3, 0), alternate: (2, 0)))?.match, .neither)
        }
    }

    func testBoundsAndNoCrossTypeCoercion() {
        XCTAssertNil(DedicatedIMUWireEvidence.inspect([]))
        XCTAssertNil(DedicatedIMUWireEvidence.inspect(frame(43, length: 32, primary: (2, 0), alternate: (1, 0))))
        for type: UInt8 in [51, 52] {
            for n in 1..<20 {
                XCTAssertEqual(DedicatedIMUWireEvidence.inspect(frame(type, length: n, primary: (1, 1), alternate: (1, 1)))?.match, .neither)
            }
            for n in [20, 21, 22, 23, 24, 25, 26, 27, 29, 31, 33, 65_521, 65_524] {
                XCTAssertEqual(DedicatedIMUWireEvidence.inspect(frame(type, length: n, primary: (1, 0), alternate: (1, 0)))?.match, .neither)
            }
            XCTAssertEqual(DedicatedIMUWireEvidence.inspect(frame(type, length: 32, primary: (65535, 65535), alternate: (65535, 65535)))?.match, .neither)
            XCTAssertEqual(DedicatedIMUWireEvidence.inspect(frame(type, length: 65_516, primary: (10_916, 0), alternate: (0, 0)))?.match, .primaryOnly)
            XCTAssertEqual(DedicatedIMUWireEvidence.inspect(frame(type, length: 65_520, primary: (10_916, 0), alternate: (0, 0)))?.match, .neither)
            XCTAssertEqual(DedicatedIMUWireEvidence.inspect(frame(type, length: 65_520, primary: (0, 0), alternate: (10_916, 0)))?.match, .alternateOnly)
        }
    }

    func testCountsAndPhoneReceiptAreSeparateAndRoundTrip() throws {
        var evidence = DedicatedIMUWireEvidence()
        evidence.record(frame(51, length: 28, primary: (1, 0), alternate: (0, 0)))
        evidence.record(frame(51, length: 32, primary: (2, 0), alternate: (1, 0)))
        evidence.record(frame(52, length: 32, primary: (0, 0), alternate: (1, 0)))
        evidence.record([52])
        evidence.record(frame(43, length: 28, primary: (1, 0), alternate: (0, 0)))
        XCTAssertEqual(evidence.type51.observed, 2)
        XCTAssertEqual(evidence.type51.primaryOnly, 1)
        XCTAssertEqual(evidence.type51.both, 1)
        XCTAssertEqual(evidence.type52.observed, 2)
        XCTAssertEqual(evidence.type52.alternateOnly, 1)
        XCTAssertEqual(evidence.type52.neither, 1)
        XCTAssertNil(evidence.type51.lastAcceptedPhoneUnix)
        XCTAssertNil(evidence.type52.lastAcceptedPhoneUnix)
        evidence.noteAccepted(packetType: 51, receivedAtUnix: 1_796_000_001)
        evidence.noteAccepted(packetType: 52, receivedAtUnix: 1_796_000_002)
        evidence.noteAccepted(packetType: 43, receivedAtUnix: 1_796_000_003)
        XCTAssertEqual(evidence.type51.observed, 2)
        XCTAssertEqual(evidence.type52.observed, 2)
        XCTAssertEqual(evidence.type51.lastAcceptedPhoneUnix, 1_796_000_001)
        XCTAssertEqual(evidence.type52.lastAcceptedPhoneUnix, 1_796_000_002)
        XCTAssertEqual(try JSONDecoder().decode(DedicatedIMUWireEvidence.self, from: JSONEncoder().encode(evidence)), evidence)
    }
}

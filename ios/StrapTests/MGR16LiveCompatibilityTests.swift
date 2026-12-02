import Foundation
import XCTest
@testable import Strap

/// Hardware-evidenced command 126 live R16 and command 127 stored R17 gates.
/// Source: https://github.com/ryanbr/noop/issues/2847#issuecomment-6450399418
/// These tests intentionally do not transmit experimental commands to a device.
final class MGR16LiveCompatibilityTests: XCTestCase {
    private func r16(type: UInt8, count: Int, statusByte: UInt8 = 3) -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: 1572)
        inner[0] = type
        inner[1] = 16
        inner[2] = statusByte
        inner[24] = UInt8(count & 255)
        inner[25] = UInt8((count >> 8) & 255)
        inner[21] = 0xFF
        inner[22] = 0xFF
        return inner
    }

    func testLiveType43AndStoredType47R16HaveSameWaveform() throws {
        for count in [0, 245, 500] {
            var live = r16(type: 43, count: count)
            var stored = r16(type: 47, count: count)
            if count > 0 {
                // Signed 18-bit negative sample -1, two flag bits set.
                live.replaceSubrange(26..<29, with: [0xFF, 0xFF, 0xFF])
                stored.replaceSubrange(26..<29, with: [0xFF, 0xFF, 0xFF])
            }
            let decodedLive = try XCTUnwrap(MGRawECGPacket.decodeVerifiedInner(live))
            let decodedStored = try XCTUnwrap(MGRawECGPacket.decodeVerifiedInner(stored))
            XCTAssertEqual(decodedLive.samples, decodedStored.samples)
            XCTAssertEqual(decodedLive.samples.count, count)
            XCTAssertNil(decodedLive.status.variabilityRaw)
            if count > 0 {
                XCTAssertEqual(decodedLive.samples[0].code, -1)
                XCTAssertEqual(decodedLive.samples[0].flagsAndReserved, 0xFC)
            }
        }
    }

    func testIdlePreStartR16HasZeroSamplesAndMustNotBeCountedAsActive() throws {
        let idle = r16(type: 43, count: 0, statusByte: 0x83)
        let packet = try XCTUnwrap(MGRawECGPacket.decodeVerifiedInner(idle))
        XCTAssertTrue(packet.samples.isEmpty)
        XCTAssertEqual(idle[2], 0x83)
    }

    func testMalformedR16CountAndTrailerAreRejected() {
        XCTAssertNil(MGRawECGPacket.decodeVerifiedInner(r16(type: 43, count: 501)))
        var malformed = r16(type: 43, count: 500)
        malformed[1571] = 1
        XCTAssertNil(MGRawECGPacket.decodeVerifiedInner(malformed))
    }

    func testNativeHrvSentinelNeverBecomesZero() throws {
        let packet = try XCTUnwrap(MGRawECGPacket.decodeVerifiedInner(r16(type: 43, count: 0)))
        XCTAssertEqual(packet.status.hrvRelatedRaw, UInt16.max)
        XCTAssertNil(packet.status.variabilityRaw)
    }
}

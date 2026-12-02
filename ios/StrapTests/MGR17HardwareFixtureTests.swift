import Foundation
import XCTest
@testable import Strap

/// Sanitized, CRC-recomputed real WHOOP MG WS50_r00 firmware 50.40.1.0 frames.
/// Source: https://github.com/ryanbr/noop/issues/891#issuecomment-6088310660
/// These are hardware observations, not synthetic waveform data or clinical evidence.
final class MGR17HardwareFixtureTests: XCTestCase {
    private struct Fixture {
        let second: Int
        let base64: String
        let first: Int16
        let last: Int16
        let progress: UInt8
        let flags: UInt8
    }

    private let fixtures: [Fixture] = [
        Fixture(second: 1012, base64: "qgHoAAEAEeErEQD0AwAA9AMAACgcAwoAAWAAAD7//wBkALL/Vv/i/63/gf+D/2P/DwDY/4f/jf/c/zkAv/+u/0r/QABVAIn/dv/W/xEAGgD8/4r/FADg/3H///9iAPz/AADy/5r/YgAbAMr/7f/O/0MAwP/u/2oAAwAvACIAdf9AALEA6P8EADIA3f+tAE8Axf8bAPr/+v9rAO7/Lv+FANMBQwMhAxYAPP9tAPT/W/9H/5b/ZP/g/wYAZP/X/7//Wv+O/zwALAADAOD//P+qAA0Azf9kAKcArQCBACcAVABhAAEApv+E/8D/AACzEpU2", first: -78, last: -64, progress: 96, flags: 10),
        Fixture(second: 1013, base64: "qgHoAAEAEeErEQD1AwAA9QMAACgcAwwCAmQCAD7//wBkAL7/3v9x/5D/8f/c/5b/sP+4/6P/AADi/4f/EwAeAK7/8P+z/93/HADV/8//sP8JAC8ArP/U/9H/5v9oAAkA2P/u/6n/8/96ABcA3P8uAJX/pf+XAEoA5P8aAOL/yf96AGMAHADC/9v/cQASAMf/sv/t/xoAFgH/Ac8CtAFL/1L/ZP+k/+D/cP+Z/8f/q/+U/77/i//H/zAAwP/k/43/qf+MAP//RADv/wMABAFwACwAfADy/1z/kQAyAG3/zv9H//n+CgAdAGz/AABvrbZH", first: -66, last: -148, progress: 100, flags: 12),
        Fixture(second: 1014, base64: "qgHoAAEAEeErEQD2AwAA9gMAACgcAwgCAmQCAD7//wBkAMj/K/98/+3/2f8xALr/av/N/8v/7P86AHj/uv9QAAYADgDY/5r/IAABAMD/6v+U//b/cQDi/5n/9P/8/1EAPgCx/9n/IADN/wMAUAAGABwA3f/G/2oANgAvAAgASwCaAL7/BADS/xcAiwCp/7L/hgAgApMDNgLt/5T/cP+C/9T/Zf9X/5z/XP8HAP3/fP+l/yn/6f9ZAMj/s//a/+L/cgBWAAgAewAcAI0AfAAHAGsACQAXAHr/cP9MAJj/uP+v/73+9v8JAIH/AAD/S4oO", first: -56, last: -127, progress: 100, flags: 8)
    ]

    func testRealR17FramesPassBothCRCsAndDecodeExactly100Samples() throws {
        for fixture in fixtures {
            let frame = try XCTUnwrap(Data(base64Encoded: fixture.base64)).map { $0 }
            XCTAssertEqual(frame.count, 240, "second \(fixture.second)")
            let reassembler = FrameReassembler()
            XCTAssertTrue(reassembler.feed(Array(frame.prefix(37))).isEmpty)
            let verified = try XCTUnwrap(reassembler.feed(Array(frame.dropFirst(37))).first)
            XCTAssertEqual(verified.count, 228)
            XCTAssertEqual(verified[0], 43)
            XCTAssertEqual(verified[1], 17)
            XCTAssertEqual(verified[24], 100)
            XCTAssertEqual(verified[25], 0)
            XCTAssertEqual(Array(verified[226...227]), [0, 0])
            let packet = try XCTUnwrap(MGEcgPacket.decodeVerifiedInner(verified))
            XCTAssertEqual(packet.samples.count, 100)
            XCTAssertEqual(packet.samples.first, fixture.first)
            XCTAssertEqual(packet.samples.last, fixture.last)
            XCTAssertEqual(packet.status?.progressRaw, fixture.progress)
            // Fixture flags are S2 contact/state bits at inner[14], not the unreadable-reason mask at inner[18].
            XCTAssertEqual(packet.status?.stateBits, fixture.flags)
            XCTAssertEqual(packet.status?.hrvRelatedRaw, UInt16.max)
            XCTAssertNil(packet.status?.variabilityRaw, "0xFFFF is unavailable, never zero HRV")
        }
    }

    func testRealR17CRCMutationIsRejectedBeforeDecoding() throws {
        var frame = try XCTUnwrap(Data(base64Encoded: fixtures[0].base64)).map { $0 }
        frame[234] ^= 1 // inner[226], without recomputing CRC32
        XCTAssertTrue(FrameReassembler().feed(frame).isEmpty)
    }

    func testDeclaredCountAndAlignmentRemainStrictlyBounded() throws {
        var inner = try XCTUnwrap(Data(base64Encoded: fixtures[0].base64)).map { $0 }
        inner = Array(inner[8..<236]) // CRC-verified source frame's inner record
        for count in [0, 1, 42, 99, 100] {
            var candidate = inner
            candidate[24] = UInt8(count)
            candidate[25] = 0
            XCTAssertEqual(MGEcgPacket.decodeVerifiedInner(candidate)?.samples.count, count)
        }
        inner[24] = 101
        XCTAssertNil(MGEcgPacket.decodeVerifiedInner(inner))
        inner[24] = 100
        inner[226] = 0xAA
        XCTAssertNil(MGEcgPacket.decodeVerifiedInner(inner))
    }
}

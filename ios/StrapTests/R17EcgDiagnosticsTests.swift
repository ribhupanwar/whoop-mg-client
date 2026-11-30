import XCTest
@testable import Strap

/// Research-only R17 diagnostics tests. Fixtures are synthetic (no paired real
/// capture exists here); they validate the decoder aliases and the internal
/// candidate relationship, not physiological correctness.
final class R17EcgDiagnosticsTests: XCTestCase {

    private func inner(samples: [Int16], variability: UInt16) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 228)
        b[0] = 43; b[1] = 17
        b[13] = 3; b[14] = 0x0A; b[15] = 1; b[16] = 1; b[17] = 3
        b[18] = 0x0F; b[19] = 77; b[20] = 78
        b[21] = UInt8(variability & 0xFF); b[22] = UInt8(variability >> 8)
        b[24] = UInt8(samples.count & 0xFF); b[25] = UInt8(samples.count >> 8)
        for (i, s) in samples.enumerated() {
            let raw = UInt16(bitPattern: s)
            b[26 + 2 * i] = UInt8(raw & 0xFF)
            b[26 + 2 * i + 1] = UInt8(raw >> 8)
        }
        return b
    }

    func testOpenStrapNamedAliasesMapToRawOffsets() throws {
        let packet = try XCTUnwrap(MGEcgPacket.decodeVerifiedInner(inner(samples: [1], variability: 29)))
        let s = try XCTUnwrap(packet.status)
        XCTAssertEqual(s.quality, 3)
        XCTAssertEqual(s.flags, 0x0A)
        XCTAssertEqual(s.result, 1)
        XCTAssertEqual(s.s2State, 1)
        XCTAssertEqual(s.progress, 3)
        XCTAssertEqual(s.unreadable, 0x0F)
        XCTAssertEqual(s.averageHR, 77)
        XCTAssertEqual(s.liveHR, 78)
        XCTAssertEqual(s.variabilityRaw, 29)
        XCTAssertTrue(s.presence)
        XCTAssertFalse(s.isTerminal)
        XCTAssertEqual(s.unreadableReasons,
                       ["low_amplitude", "significant_noise", "unstable_signal", "not_enough_data"])
    }

    func testVariabilityCandidateMatchesTwoTimesRmsSuccessiveDifference() throws {
        let samples = (0..<30).map { Int16($0 % 2 == 0 ? 0 : 10) }  // diffs +-10, RMS 10
        let packet = try XCTUnwrap(MGEcgPacket.decodeVerifiedInner(inner(samples: samples, variability: 20)))
        XCTAssertEqual(packet.rmsSuccessiveDifference ?? -1, 10.0, accuracy: 1e-9)
        let cand = packet.variabilityCandidate()
        XCTAssertEqual(cand.candidateValue ?? -1, 20.0, accuracy: 1e-9)
        XCTAssertTrue(cand.matches)
    }

    func testSentinelVariabilityIsUnavailableNotZero() throws {
        let unavailable = try XCTUnwrap(MGEcgPacket.decodeVerifiedInner(inner(samples: [1], variability: 0xFFFF)))
        XCTAssertNil(unavailable.status?.variabilityRaw)
        XCTAssertNil(unavailable.variabilityCandidate().variabilityRaw)
        let zero = try XCTUnwrap(MGEcgPacket.decodeVerifiedInner(inner(samples: [1], variability: 0)))
        XCTAssertEqual(zero.status?.variabilityRaw, 0)
    }

    func testIncompleteOrInvalidVariabilityWindowAbstains() throws {
        let packet = try XCTUnwrap(MGEcgPacket.decodeVerifiedInner(inner(samples: [0, 10], variability: 20)))
        XCTAssertNil(packet.variabilityCandidate().candidateValue)
        XCTAssertFalse(packet.variabilityCandidate().matches)
        XCTAssertNil(packet.variabilityCandidate(window: -1).candidateValue)
        XCTAssertNil(packet.variabilityCandidate(window: 2, scale: .infinity).candidateValue)
        XCTAssertTrue(packet.variabilityCandidate(window: 2).matches)
    }

    func testFlatlineHasZeroSuccessiveDifference() throws {
        let packet = try XCTUnwrap(MGEcgPacket.decodeVerifiedInner(inner(samples: [Int16](repeating: 5, count: 30), variability: 0)))
        XCTAssertEqual(packet.rmsSuccessiveDifference ?? -1, 0.0, accuracy: 1e-9)
    }
}
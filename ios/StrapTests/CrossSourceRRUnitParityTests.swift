import XCTest
@testable import Strap

/// STRAP Phase 3 P0.2 — identical beat sequences must decode to identical
/// millisecond R-R intervals across all three live/historical sources:
///   * Type-40 proprietary realtime (0x28)  — native unit is milliseconds.
///   * V18 historical summary (0x2F v18)    — native unit is milliseconds.
///   * Standard SIG 0x2A37 Heart Rate Measurement — native unit is 1/1024 s.
/// The 0x2A37 path must convert 1/1024 s -> ms; the other two are already ms.
final class CrossSourceRRUnitParityTests: XCTestCase {

    private let beatsMS = [800, 820, 840, 860]

    private func type40Inner(hr: Int, rrMS: [Int]) -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: 10 + rrMS.count * 2)
        inner[0] = 0x28
        inner[1] = 2
        inner[8] = UInt8(hr)
        inner[9] = UInt8(rrMS.count)
        for (i, ms) in rrMS.enumerated() {
            let raw = UInt16(ms)
            inner[10 + 2 * i] = UInt8(raw & 0xFF)
            inner[10 + 2 * i + 1] = UInt8(raw >> 8)
        }
        return inner
    }

    private func v18Inner(hr: Int, rrMS: [Int]) -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: 112)
        inner[0] = 0x2F
        inner[1] = 18
        inner[2] = 0x80
        inner[7] = 0x01
        inner[14] = UInt8(hr)
        inner[15] = UInt8(rrMS.count)
        for (i, ms) in rrMS.enumerated() {
            let raw = UInt16(ms)
            inner[16 + 2 * i] = UInt8(raw & 0xFF)
            inner[16 + 2 * i + 1] = UInt8(raw >> 8)
        }
        return inner
    }

    /// Standard 0x2A37 payload: flags bit4 (R-R present) + uint8 HR + R-R in
    /// 1/1024 s units. 800 ms -> 819 raw -> 800 ms after round-trip.
    private func sig2A37Payload(hr: Int, rrMS: [Int]) -> [UInt8] {
        var bytes: [UInt8] = [0x10, UInt8(hr)]
        for ms in rrMS {
            let raw = UInt16((Double(ms) * 1024.0 / 1000.0).rounded())
            bytes.append(UInt8(raw & 0xFF))
            bytes.append(UInt8(raw >> 8))
        }
        return bytes
    }

    func testType40RRIsInMilliseconds() {
        let reading = Type40HeartRate.parse(type40Inner(hr: 72, rrMS: beatsMS))
        XCTAssertEqual(reading?.bpm, 72)
        XCTAssertEqual(reading?.rrMS, beatsMS)
    }

    func testV18RRIsInMilliseconds() {
        let sample = V18Decoder.decode(v18Inner(hr: 72, rrMS: beatsMS))
        XCTAssertEqual(sample?.heartRate, 72)
        XCTAssertEqual(sample?.rrIntervalsMS, beatsMS)
    }

    func testSIG2A37RRConverts1024thsToMilliseconds() {
        let reading = StandardHeartRate.parse(Data(sig2A37Payload(hr: 72, rrMS: beatsMS)))
        XCTAssertEqual(reading?.heartRate, 72)
        XCTAssertEqual(reading?.rrMS, beatsMS)
    }

    func testAllThreeSourcesAgreeOnIdenticalBeats() {
        let type40 = Type40HeartRate.parse(type40Inner(hr: 72, rrMS: beatsMS))?.rrMS
        let v18 = V18Decoder.decode(v18Inner(hr: 72, rrMS: beatsMS))?.rrIntervalsMS
        let sig = StandardHeartRate.parse(Data(sig2A37Payload(hr: 72, rrMS: beatsMS)))?.rrMS
        XCTAssertEqual(type40, beatsMS)
        XCTAssertEqual(v18, beatsMS)
        XCTAssertEqual(sig, beatsMS)
        XCTAssertEqual(type40, v18)
        XCTAssertEqual(type40, sig)
    }

    func testType40HardeningRevisionsPaddingOffWristAndDiscontinuityRMSSD() throws {
        func make20(rev: UInt8 = 2, hr: UInt8 = 75, declared: UInt8, rrWords: [UInt16], wearing: UInt8 = 1) -> [UInt8] {
            var inner = [UInt8](repeating: 0, count: 20)
            inner[0] = 0x28
            inner[1] = rev
            inner[8] = hr
            inner[9] = declared
            for (idx, word) in rrWords.prefix(4).enumerated() {
                inner[10 + 2 * idx] = UInt8(word & 0xFF)
                inner[10 + 2 * idx + 1] = UInt8(word >> 8)
            }
            inner[18] = wearing
            return inner
        }

        // Valid rev 1 and rev 2 accepted
        XCTAssertEqual(Type40HeartRate.parseEnvelope(make20(rev: 1, declared: 2, rrWords: [800, 810]))?.rrMS, [800, 810])
        XCTAssertEqual(Type40HeartRate.parseEnvelope(make20(rev: 2, declared: 2, rrWords: [800, 810]))?.rrMS, [800, 810])

        // Unsupported revisions 0, 3, 255 rejected
        for badRev: UInt8 in [0, 3, 255] {
            XCTAssertNil(Type40HeartRate.parseEnvelope(make20(rev: badRev, declared: 2, rrWords: [800, 810])))
        }

        // Truncated declared RR rejected (never prefixed)
        let truncated: [UInt8] = [0x28, 2, 0, 0, 0, 0, 0, 0, 75, 2, 0x20, 0x03]
        let decTrunc = try XCTUnwrap(Type40HeartRate.parseEnvelope(truncated))
        XCTAssertEqual(decTrunc.rrMS, [])
        XCTAssertFalse(decTrunc.rrPaddingValid)
        XCTAssertEqual(decTrunc.rrRejectionReason, "truncated_rr")

        // Nonzero unused RR slot rejected
        var dirtyPad = make20(declared: 1, rrWords: [800])
        dirtyPad[12] = 0x2A
        dirtyPad[13] = 0x03
        let decPad = try XCTUnwrap(Type40HeartRate.parseEnvelope(dirtyPad))
        XCTAssertEqual(decPad.rrMS, [])
        XCTAssertFalse(decPad.rrPaddingValid)
        XCTAssertEqual(decPad.rrRejectionReason, "nonzero_unused_padding")

        // Explicit off-wrist with HR=75 and valid RR rejects wearing & RR
        let offWrist = make20(hr: 75, declared: 2, rrWords: [800, 810], wearing: 0)
        let decOff = try XCTUnwrap(Type40HeartRate.parseEnvelope(offWrist))
        XCTAssertEqual(decOff.wearing, false)
        XCTAssertEqual(decOff.rrMS, [])
        XCTAssertEqual(decOff.rrRejectionReason, "off_wrist")
        XCTAssertNil(Type40HeartRate.parse(offWrist))

        // Invalid middle slot [800, 0, 820] preserves discontinuity boundary for RMSSD
        let middleBad = make20(declared: 3, rrWords: [800, 0, 820])
        let decMid = try XCTUnwrap(Type40HeartRate.parseEnvelope(middleBad))
        XCTAssertEqual(decMid.rrMS, [800, 820])
        XCTAssertEqual(decMid.rrWithInvalidBoundaries, [800, 0, 820])

        let gappedSample = LiveSample(
            unix: 1_800_000_100,
            heartRate: 75,
            rrIntervalsMS: decMid.rrMS,
            rrDeclaredCount: decMid.rrDeclaredCount,
            rrInvalidSlotMask: decMid.rrInvalidSlotMask
        )
        let gappedHrv = Hrv.fromLiveSamples([gappedSample])
        XCTAssertNil(gappedHrv.rmssdMS, "Discontinuity between [800, 0, 820] must prevent bridging across missing beat")
        XCTAssertEqual(gappedSample.rrIntervalsMS.count, 2)
        XCTAssertEqual(gappedHrv.beats, 3, "Invalid slot remains an explicit boundary")
        XCTAssertEqual(gappedHrv.nnBeats, 0, "Neither isolated beat can seed a confirmed NN pair")

        // Clean same-second retransmission replaces discontinuous sample
        let cleanSample = LiveSample(unix: 1_800_000_100, heartRate: 75, rrIntervalsMS: [800, 820])
        XCTAssertTrue(Hrv.preferRetransmittedRR(cleanSample.rrWithInvalidBoundaries, over: gappedSample.rrWithInvalidBoundaries))
    }
}
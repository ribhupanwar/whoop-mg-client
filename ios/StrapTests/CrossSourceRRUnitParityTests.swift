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
}
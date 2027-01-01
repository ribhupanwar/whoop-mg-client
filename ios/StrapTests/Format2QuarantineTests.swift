import XCTest
@testable import Strap

final class Format2QuarantineTests: XCTestCase {
    private func format2(_ payload: [UInt8], inbound: Bool = true) -> [UInt8] {
        var frame = Gen5Frame.build(payload)
        frame[1] = 2
        if inbound { frame[4] = 1; frame[5] = 0 }
        let crc = BandChecksums.crc16Modbus(frame[0..<6])
        frame[6] = UInt8(truncatingIfNeeded: crc)
        frame[7] = UInt8(crc >> 8)
        return frame
    }

    func testValidFormat2NeverEmitsNestedFormat1AcrossEverySplit() {
        let embedded: [UInt8] = [0x2F, 18, 0, 1]
        let next: [UInt8] = [0x30, 0, 1, 0]
        let opaque = format2([0x40, 1, 0, 0] + Gen5Frame.build(embedded))
        XCTAssertNil(Gen5Frame.parse(opaque))
        for split in 1..<opaque.count {
            let r = FrameReassembler()
            XCTAssertTrue(r.feed(opaque.prefix(split)).isEmpty)
            XCTAssertEqual(r.feed(Array(opaque.dropFirst(split)) + Gen5Frame.build(next)), [next])
            XCTAssertEqual(r.pending, 0)
            XCTAssertEqual(r.droppedBytes, opaque.count)
            XCTAssertEqual(r.badFrames, 1)
            XCTAssertEqual(r.unsupportedFormatHeaders, 1)
            XCTAssertEqual(r.diagnostics.quarantinedFormat2Frames, 1)
            XCTAssertEqual(r.diagnostics.quarantinedFormat2Bytes, opaque.count)
        }
    }

    func testCorruptFormat2DoesNotConsumeFollowingValidFrame() {
        let next: [UInt8] = [0x30, 0, 1, 0]
        var broken = format2([0x40, 1, 0, 0])
        broken[broken.count - 1] ^= 1
        let r = FrameReassembler()
        XCTAssertEqual(r.feed(broken + Gen5Frame.build(next)), [next])
        XCTAssertEqual(r.diagnostics.quarantinedFormat2Frames, 0)
        XCTAssertEqual(r.diagnostics.payloadCRCFailures, 1)
        XCTAssertGreaterThan(r.droppedBytes, 0)
        XCTAssertGreaterThan(r.badFrames, 0)
    }

    func testPartialFormat2TimeoutRecoversNormalTraffic() {
        let next: [UInt8] = [0x30, 0, 1, 0]
        let opaque = format2([UInt8](repeating: 42, count: 120))
        let now = Date(timeIntervalSince1970: 100)
        let r = FrameReassembler(partialFrameTimeoutSeconds: 1)
        XCTAssertTrue(r.feed(opaque.prefix(20), now: now).isEmpty)
        XCTAssertEqual(r.pending, 20)
        XCTAssertEqual(r.feed(Gen5Frame.build(next), now: now.addingTimeInterval(2)), [next])
        XCTAssertEqual(r.diagnostics.partialTimeouts, 1)
        XCTAssertEqual(r.diagnostics.quarantinedFormat2Frames, 0)
        XCTAssertEqual(r.droppedBytes, 20)
    }

    func testOtherDirectionAndUnknownFormatRemainUnsupported() {
        let next: [UInt8] = [0x30, 0, 1, 0]
        let wrong = format2([0x40, 1, 0, 0], inbound: false)
        var unknown = format2([0x40, 1, 0, 0])
        unknown[1] = 3
        let crc = BandChecksums.crc16Modbus(unknown[0..<6])
        unknown[6] = UInt8(truncatingIfNeeded: crc)
        unknown[7] = UInt8(crc >> 8)
        let r = FrameReassembler()
        XCTAssertEqual(r.feed(wrong + unknown + Gen5Frame.build(next)), [next])
        XCTAssertEqual(r.unsupportedFormatHeaders, 2)
        XCTAssertEqual(r.diagnostics.quarantinedFormat2Frames, 0)
        XCTAssertEqual(r.droppedBytes, wrong.count + unknown.count)
    }
}

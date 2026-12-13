import XCTest
@testable import Strap

final class OpenStrapProtocolPerfTests: XCTestCase {

    private func scalarCRC32(_ bytes: [UInt8]) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var v = UInt32(i)
            for _ in 0..<8 {
                v = (v & 1) == 1 ? 0xEDB8_8320 ^ (v >> 1) : (v >> 1)
            }
            table[i] = v
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    func testSlicingBy4CRC32MatchesScalarAcrossAllAlignmentsAndSlices() {
        for length in [0, 1, 2, 3, 4, 5, 7, 8, 15, 16, 17, 63, 64, 65, 112, 255, 513] {
            let input = (0..<length).map { UInt8(($0 * 73 + 19) & 0xFF) }
            let expected = scalarCRC32(input)
            XCTAssertEqual(BandChecksums.crc32(input), expected, "Array mismatch at length \(length)")
            XCTAssertEqual(BandChecksums.crc32(Data(input)), expected, "Data mismatch at length \(length)")

            let padded = [UInt8](repeating: 0xAA, count: 5) + input + [0xBB, 0xCC]
            let slice = padded[5..<(5 + length)]
            XCTAssertEqual(BandChecksums.crc32(slice), expected, "Slice mismatch at length \(length)")
        }
    }

    func testPhantomHeaderGiveUpRecoversTrailingValidFrameAndAccountsLoss() {
        let validInner: [UInt8] = [0x2F, 0x12, 0x80, 0x01, 0x02, 0x03, 0x04]
        let validFrame = Gen5Frame.build(validInner)

        // Construct a phantom Gen5 header claiming a large 1024-byte length whose
        // header CRC16 matches, followed immediately by a complete valid frame.
        var phantomHeader: [UInt8] = [0xAA, 0x01, 0x00, 0x04, 0x01, 0x00, 0x00, 0x00]
        let hCRC = BandChecksums.crc16Modbus(Array(phantomHeader[0..<6]))
        phantomHeader[6] = UInt8(hCRC & 0xFF)
        phantomHeader[7] = UInt8(hCRC >> 8)

        // Default strict mode preserves wait-for-tail behavior (no trim without complete frame).
        let strict = FrameReassembler(giveUpTruncatedFrames: false)
        XCTAssertTrue(strict.feed(phantomHeader + validFrame).isEmpty)
        XCTAssertEqual(strict.truncatedFramesLost, 0)

        // Opt-in OpenStrap phantom-header recovery rescues the trailing valid frame and
        // records truncatedFramesLost so upstream refuses to ACK trim.
        let recoverable = FrameReassembler(giveUpTruncatedFrames: true)
        let recovered = recoverable.feed(phantomHeader + validFrame)
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered.first, Gen5Frame.padded(validInner))
        XCTAssertEqual(recoverable.truncatedFramesLost, 1)
        XCTAssertEqual(recoverable.diagnostics.truncatedFramesLost, 1)
    }

    func testProtocolGatesRejectNonHistoricalAndUndersizedRealtimePackets() {
        XCTAssertTrue(Gen5ProtocolGates.isHistoricalPacket([0x2F, 18, 0x80]))
        XCTAssertFalse(Gen5ProtocolGates.isHistoricalPacket([0x28, 18, 0x80]))
        XCTAssertFalse(Gen5ProtocolGates.isHistoricalPacket([]))

        XCTAssertFalse(Gen5ProtocolGates.isValidRealtime43Packet([0x2B, 0x14, 0x01]))
        XCTAssertFalse(Gen5ProtocolGates.isValidRealtime43Packet([0x28, 0x01, 0x02, 0x03]))
        XCTAssertTrue(Gen5ProtocolGates.isValidRealtime43Packet([0x2B, 0x14, 0x01, 0x00]))
    }

    func testValidFragmentedFrameNeverDiscardsBytesUnderGiveUpRecovery() {
        let largeInner = [UInt8](repeating: 0x2F, count: 1) + (0..<240).map { UInt8($0 & 0xFF) }
        let frame = Gen5Frame.build(largeInner)
        let reassembler = FrameReassembler(giveUpTruncatedFrames: true)

        let p1 = Array(frame[0..<80])
        let p2 = Array(frame[80..<160])
        let p3 = Array(frame[160..<frame.count])

        XCTAssertTrue(reassembler.feed(p1).isEmpty)
        XCTAssertEqual(reassembler.droppedBytes, 0)
        XCTAssertEqual(reassembler.truncatedFramesLost, 0)

        XCTAssertTrue(reassembler.feed(p2).isEmpty)
        XCTAssertEqual(reassembler.droppedBytes, 0)
        XCTAssertEqual(reassembler.truncatedFramesLost, 0)

        let decoded = reassembler.feed(p3)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded.first, Gen5Frame.padded(largeInner))
        XCTAssertEqual(reassembler.droppedBytes, 0)
        XCTAssertEqual(reassembler.badFrames, 0)
        XCTAssertEqual(reassembler.truncatedFramesLost, 0)
    }

    func testHistoryNotificationDecoderReportsPhantomRecoveryDropsAndTruncatedFrames() {
        let decoder = HistoryNotificationDecoder()
        let inner: [UInt8] = [0x2F, 0x12, 0x80, 0x01, 0x02, 0x03, 0x04]
        let validFrame = Gen5Frame.build(inner)
        var phantomHeader: [UInt8] = [0xAA, 0x01, 0x00, 0x04, 0x01, 0x00, 0x00, 0x00]
        let hCRC = BandChecksums.crc16Modbus(Array(phantomHeader[0..<6]))
        phantomHeader[6] = UInt8(hCRC & 0xFF)
        phantomHeader[7] = UInt8(hCRC >> 8)

        let exp = expectation(description: "decode phantom")
        var observed: HistoryNotificationDecoder.Result?
        decoder.submit(Data(phantomHeader + validFrame), at: Date()) { result in
            observed = result
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)
        XCTAssertEqual(observed?.frames.count, 1)
        XCTAssertGreaterThan(observed?.dropped ?? 0, 0)
        XCTAssertGreaterThan(observed?.bad ?? 0, 0)
        XCTAssertEqual(observed?.truncatedFrames, 1)
    }

    func testBoundedPhantomScanDoesNotRescuePastScanStepCap() {
        let reassembler = FrameReassembler(maxScanStepsPerChunk: 128, giveUpTruncatedFrames: true)
        var phantomHeader: [UInt8] = [0xAA, 0x01, 0x00, 0x04, 0x01, 0x00, 0x00, 0x00]
        let hCRC = BandChecksums.crc16Modbus(Array(phantomHeader[0..<6]))
        phantomHeader[6] = UInt8(hCRC & 0xFF)
        phantomHeader[7] = UInt8(hCRC >> 8)

        // Place valid frame beyond the 128-byte bounded scan offset inside a single chunk.
        let spacer = [UInt8](repeating: 0x00, count: 200)
        let validFrame = Gen5Frame.build([0x2F, 0x12, 0x80, 0x01])
        XCTAssertTrue(reassembler.feed(phantomHeader + spacer + validFrame).isEmpty)
        XCTAssertEqual(reassembler.truncatedFramesLost, 0)
    }
}

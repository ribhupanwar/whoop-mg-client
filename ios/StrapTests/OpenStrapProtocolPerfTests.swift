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

        // Opt-in phantom-header recovery holds during normal BLE chunk intervals (< dwell window),
        // then rescues the trailing valid frame and accounts `truncatedFramesLost` once stalled or flushed.
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let recoverable = FrameReassembler(phantomGiveUpDelaySeconds: 2.0, giveUpTruncatedFrames: true)
        XCTAssertTrue(recoverable.feed(phantomHeader + validFrame, now: t0).isEmpty)
        XCTAssertEqual(recoverable.truncatedFramesLost, 0)

        let recovered = recoverable.feed([], now: t0.addingTimeInterval(2.5))
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered.first, Gen5Frame.padded(validInner))
        XCTAssertEqual(recoverable.truncatedFramesLost, 1)
        XCTAssertEqual(recoverable.diagnostics.truncatedFramesLost, 1)
    }

    func testAdversarialFragmentedFrameWithEmbeddedCRCValidFrameNeverSplitsOrDrops() {
        // Construct a valid embedded CRC16+CRC32 Gen5 frame inside an outer frame's payload.
        let embeddedInner: [UInt8] = [0x2F, 0x12, 0x80, 0x11, 0x22, 0x33, 0x44]
        let embeddedFrame = Gen5Frame.build(embeddedInner)

        let outerInner = [UInt8]([0x31, 0x01, 0x00, 0x00])
            + [UInt8](repeating: 0xAA, count: 12)
            + embeddedFrame
            + [UInt8](repeating: 0x55, count: 96)
        let outerFrame = Gen5Frame.build(outerInner)

        // Chunk 1 ends past the embedded frame while still smaller than the outer frame total length.
        let split1 = min(outerFrame.count - 20, 8 + 16 + embeddedFrame.count + 4)
        let split2 = min(outerFrame.count - 8, split1 + 40)
        XCTAssertLessThan(split1, outerFrame.count)

        let t0 = Date(timeIntervalSince1970: 1_800_000_100)
        let reassembler = FrameReassembler(phantomGiveUpDelaySeconds: 2.0, giveUpTruncatedFrames: true)

        XCTAssertTrue(reassembler.feed(outerFrame[0..<split1], now: t0).isEmpty)
        XCTAssertEqual(reassembler.droppedBytes, 0)
        XCTAssertEqual(reassembler.truncatedFramesLost, 0)

        XCTAssertTrue(reassembler.feed(outerFrame[split1..<split2], now: t0.addingTimeInterval(0.02)).isEmpty)
        XCTAssertEqual(reassembler.droppedBytes, 0)
        XCTAssertEqual(reassembler.truncatedFramesLost, 0)

        let decoded = reassembler.feed(outerFrame[split2..<outerFrame.count], now: t0.addingTimeInterval(0.05))
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded.first, Gen5Frame.padded(outerInner))
        XCTAssertEqual(reassembler.droppedBytes, 0)
        XCTAssertEqual(reassembler.badFrames, 0)
        XCTAssertEqual(reassembler.truncatedFramesLost, 0)
    }

    func testPhantomRecoveryQuarantinesWholeOpaqueFormat2BeforeFollowingFrame() {
        let nested: [UInt8] = [0x2F, 18, 0, 1]
        let next: [UInt8] = [0x30, 0, 1, 0]
        var opaque = Gen5Frame.build([0x40, 1, 0, 0] + Gen5Frame.build(nested))
        opaque[1] = 2
        opaque[4] = 1
        opaque[5] = 0
        let crc = BandChecksums.crc16Modbus(opaque[0..<6])
        opaque[6] = UInt8(truncatingIfNeeded: crc)
        opaque[7] = UInt8(crc >> 8)
        var phantom: [UInt8] = [0xAA, 1, 0, 4, 1, 0, 0, 0]
        let phantomCRC = BandChecksums.crc16Modbus(phantom[0..<6])
        phantom[6] = UInt8(truncatingIfNeeded: phantomCRC)
        phantom[7] = UInt8(phantomCRC >> 8)
        let r = FrameReassembler(giveUpTruncatedFrames: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(r.feed(phantom + Array(opaque.dropLast(4)), now: now).isEmpty)
        XCTAssertTrue(r.flushTruncatedFrames(now: now).isEmpty)
        XCTAssertEqual(r.feed(Array(opaque.suffix(4)) + Gen5Frame.build(next),
                              now: now.addingTimeInterval(3)), [next])
        XCTAssertEqual(r.diagnostics.quarantinedFormat2Frames, 1)
        XCTAssertEqual(r.truncatedFramesLost, 1)
        XCTAssertEqual(r.droppedBytes, phantom.count + opaque.count)
    }

    func testCompletionFlushReportsUnresolvableTailInsteadOfSilentSuccess() {
        let decoder = HistoryNotificationDecoder()
        let partial = Data(Gen5Frame.build([0x2F, 18, 0, 1]).prefix(7))
        let submitted = expectation(description: "partial header queued")
        XCTAssertTrue(decoder.submit(partial, at: Date()) { result in
            XCTAssertTrue(result.frames.isEmpty)
            XCTAssertEqual(result.dropped, 0)
            XCTAssertTrue(decoder.hasTrailingBufferBytes)
            submitted.fulfill()
        })
        wait(for: [submitted], timeout: 5)
        let flushed = expectation(description: "tail integrity reported")
        decoder.flushTruncated { result in
            XCTAssertTrue(result.frames.isEmpty)
            XCTAssertEqual(result.dropped, partial.count)
            XCTAssertEqual(result.bad, 1)
            XCTAssertEqual(result.truncatedFrames, 1)
            XCTAssertFalse(decoder.hasTrailingBufferBytes)
            flushed.fulfill()
        }
        wait(for: [flushed], timeout: 5)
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

        let submitExp = expectation(description: "submit phantom")
        decoder.submit(Data(phantomHeader + validFrame), at: Date()) { initial in
            XCTAssertTrue(initial.frames.isEmpty)
            XCTAssertEqual(initial.truncatedFrames, 0)
            XCTAssertTrue(decoder.hasTrailingBufferBytes)
            submitExp.fulfill()
        }
        wait(for: [submitExp], timeout: 5)

        let flushExp = expectation(description: "flush phantom")
        var observed: HistoryNotificationDecoder.Result?
        decoder.flushTruncated { result in
            observed = result
            flushExp.fulfill()
        }
        wait(for: [flushExp], timeout: 5)
        XCTAssertEqual(observed?.frames.count, 1)
        XCTAssertGreaterThan(observed?.dropped ?? 0, 0)
        XCTAssertGreaterThan(observed?.bad ?? 0, 0)
        XCTAssertEqual(observed?.truncatedFrames, 1)
        XCTAssertFalse(decoder.hasTrailingBufferBytes)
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
        let t0 = Date(timeIntervalSince1970: 1_800_000_200)
        XCTAssertTrue(reassembler.feed(phantomHeader + spacer + validFrame, now: t0).isEmpty)
        XCTAssertTrue(reassembler.flushTruncatedFrames(now: t0.addingTimeInterval(3)).isEmpty)
        XCTAssertEqual(reassembler.truncatedFramesLost, 0)
    }

    func testAmbiguousPhantomFramingPreservesRawCaptureWithholdsAckAndRecoversOnReplay() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhantomReplay-\(UUID().uuidString)", isDirectory: true)
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let archive = dir.appendingPathComponent("history.json")
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archive)
        band.setPreferredBandIDForTesting("PHANTOM-TEST-BAND")

        var v18Inner = [UInt8](repeating: 0, count: 112)
        v18Inner[0] = 0x2F
        v18Inner[1] = 18
        v18Inner[2] = 0x80
        let unix: UInt32 = 1_768_100_000
        // The sequence is at 3..<7; the sample timestamp is at 7..<11.
        // A zero timestamp is deliberately rejected by the history pipeline.
        v18Inner[3] = 1
        v18Inner[7] = UInt8(unix & 0xFF)
        v18Inner[8] = UInt8((unix >> 8) & 0xFF)
        v18Inner[9] = UInt8((unix >> 16) & 0xFF)
        v18Inner[10] = UInt8((unix >> 24) & 0xFF)
        v18Inner[14] = 62
        let decodedFixture = try XCTUnwrap(V18Decoder.decode(v18Inner))
        XCTAssertEqual(decodedFixture.header.recordIndex, 1)
        XCTAssertEqual(decodedFixture.header.unix, unix)
        let v18Frame = Gen5Frame.build(v18Inner)

        var phantomHeader: [UInt8] = [0xAA, 0x01, 0x00, 0x04, 0x01, 0x00, 0x00, 0x00]
        let hCRC = BandChecksums.crc16Modbus(Array(phantomHeader[0..<6]))
        phantomHeader[6] = UInt8(hCRC & 0xFF)
        phantomHeader[7] = UInt8(hCRC >> 8)

        let historyStart = Gen5Frame.build([BandPacket.metadata, 0, BandPacket.historyStart, 0])
        var historyEndInner = [UInt8](repeating: 0, count: 21)
        historyEndInner[0] = BandPacket.metadata
        historyEndInner[2] = BandPacket.historyEnd
        historyEndInner[9] = 1
        let historyEnd = Gen5Frame.build(historyEndInner)

        var firstBgResult: Bool?
        band.setBackgroundSyncCompletionForTesting { firstBgResult = $0 }
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.feedHistoricalDataChunkForTesting(Data(historyStart + phantomHeader + v18Frame + historyEnd))
        band.feedHistoricalInnerForTesting([BandPacket.metadata, 0, 0x03, 0])

        let deadline = Date().addingTimeInterval(5)
        while firstBgResult == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertNotNil(firstBgResult)
        XCTAssertFalse(
            band.commandEmissionLogForTesting.contains { $0.opcode == BandCommand.historicalDataResult.rawValue },
            "Ambiguous phantom framing must NEVER emit destructive 0x17 trim ACK"
        )
        XCTAssertTrue(band.hasIncompleteHistoryForContract)
        XCTAssertGreaterThan(band.corruptFrameCountForContract, 0)

        let captureFiles = try FileManager.default.contentsOfDirectory(at: captures, includingPropertiesForKeys: [.fileSizeKey])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
        XCTAssertFalse(captureFiles.isEmpty)
        let totalRawBytes = try captureFiles.reduce(0) { acc, url in
            acc + ((try url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        XCTAssertGreaterThanOrEqual(totalRawBytes, phantomHeader.count + v18Frame.count)

        // Clean replay pass recovers cleanly without frame drops and persists the sample.
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.feedHistoricalDataChunkForTesting(Data(historyStart + v18Frame + historyEnd))
        band.feedHistoricalInnerForTesting([BandPacket.metadata, 0, 0x03, 0])
        let db = try HistoryDatabase(url: archive.deletingPathExtension().appendingPathExtension("sqlite"))
        let replayDeadline = Date().addingTimeInterval(5)
        while ((try? db.samples(from: Int(unix), through: Int(unix)).count) ?? 0) == 0 && Date() < replayDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(try db.samples(from: Int(unix), through: Int(unix)).count, 1)
    }
}

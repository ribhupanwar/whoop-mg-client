import Foundation
import XCTest
@testable import Strap

final class Gen5ProtocolReconstructionTests: XCTestCase {
    private func realV18Inner() -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: 112)
        inner[0] = 0x2F
        inner[1] = 18
        inner[2] = 0x80
        // recordIndex = 100, unix = 1780000000
        inner[3] = 100
        let unix: UInt32 = 1_780_000_000
        inner[7] = UInt8(unix & 0xFF)
        inner[8] = UInt8((unix >> 8) & 0xFF)
        inner[9] = UInt8((unix >> 16) & 0xFF)
        inner[10] = UInt8((unix >> 24) & 0xFF)
        inner[14] = 84       // heartRate
        inner[29] = 81       // heartRateAlt
        inner[15] = 1
        inner[16] = 0x20     // RR 800 ms = 0x0320
        inner[17] = 0x03
        // dynamicAccelG f32 at 33..36 where byte 35 == 0x1E (30) must NOT emit respiration
        let dynBits = Float(0.0001).bitPattern
        for i in 0..<4 { inner[33 + i] = UInt8((dynBits >> (8 * i)) & 0xFF) }
        // statusWord (0x0B40), statusWord1 (0x0C01), statusWord2 (0x2C06 -> saturated)
        inner[67] = 0x40; inner[68] = 0x0B
        inner[69] = 0x01; inner[70] = 0x0C
        inner[71] = 0x06; inner[72] = 0x2C
        inner[73] = 0b00_10_01_10
        return inner
    }

    func testV18ExtendedStatusAndFitFields() {
        let sample = V18Decoder.decode(realV18Inner())
        XCTAssertNotNil(sample)
        XCTAssertEqual(sample?.heartRateAlt, 81)
        XCTAssertEqual(sample?.statusWord, 0x0B40)
        XCTAssertEqual(sample?.statusWord1, 0x0C01)
        XCTAssertEqual(sample?.statusWord2, 0x2C06)
        XCTAssertEqual(sample?.opticalSaturated, true)
        XCTAssertEqual(sample?.strapFitStateRaw, 1)
        XCTAssertEqual(sample?.primaryFlagsRaw, 2)
        XCTAssertNil(sample?.nativeRespRateRPM)
    }

    func testV18AllOpticalStatusWordsRetainBitsAndDetectEachChannel() throws {
        var clean = realV18Inner()
        clean[72] = 0x0C
        let decoded = try XCTUnwrap(V18Decoder.decode(clean))
        // Two words match the writer's non-reporting branch. Clear flag
        // bits alone cannot establish that all channels reported status.
        XCTAssertNil(decoded.opticalSaturated)
        XCTAssertEqual(decoded.opticalStatusWords.compactMap { $0?.writerNonReportingPatternCompatible }, [false, true, true])
        var allReporting = clean
        allReporting[70] = 0x0B; allReporting[72] = 0x0B
        XCTAssertEqual(V18Decoder.decode(allReporting)?.opticalSaturated, false)
        XCTAssertEqual(decoded.opticalStatusWords.compactMap { $0?.channelIndex }, [0, 1, 2])
        XCTAssertEqual(decoded.opticalStatusWords[2]?.auxiliaryBitsRaw, 1)
        XCTAssertEqual(decoded.opticalStatusWords[0]?.agcOffsetIndexRaw, 4)
        XCTAssertEqual(decoded.opticalStatusWords[0]?.ledCurrentIndexRaw, 11)
        for offset in [68, 70, 72] {
            var saturated = clean
            saturated[offset] |= 0x20
            XCTAssertEqual(V18Decoder.decode(saturated)?.opticalSaturated, true)
        }
        var mismatched = clean
        mismatched[69] = 0
        XCTAssertNil(V18Decoder.decode(mismatched)?.opticalSaturated)
        mismatched[68] |= 0x20
        XCTAssertEqual(V18Decoder.decode(mismatched)?.opticalSaturated, true)
    }

    func testV18WriterOpticalGroupsAndQuantizedMeanBounds() throws {
        let word = try XCTUnwrap(V18OpticalStatusWord(0xAB90))
        XCTAssertEqual(word.writerBits4To5Raw, 1)
        XCTAssertEqual(word.writerBits6To7Raw, 2)
        XCTAssertEqual(word.agcOffsetIndexRaw, 9)
        for value in [0xC00, 0xC01, 0xC02, 0xC06] {
            XCTAssertTrue(try XCTUnwrap(V18OpticalStatusWord(value)).writerNonReportingPatternCompatible)
        }
        for value in [0xC03, 0xC04, 0xC05, 0xC0A, 0xC42, 0x2C06] {
            XCTAssertFalse(try XCTUnwrap(V18OpticalStatusWord(value)).writerNonReportingPatternCompatible)
        }
        for code in 1...254 {
            let q = try XCTUnwrap(V18OpticalMeanQuantization(code))
            XCTAssertEqual(q.sourceLowerInclusive, Double(code) / 8)
            XCTAssertEqual(q.sourceUpperExclusive, Double(code + 1) / 8)
        }
        XCTAssertNil(V18OpticalMeanQuantization(0)?.sourceLowerInclusive)
        XCTAssertEqual(V18OpticalMeanQuantization(0)?.sourceUpperExclusive, 0.125)
        XCTAssertEqual(V18OpticalMeanQuantization(255)?.sourceLowerInclusive, 31.875)
        XCTAssertNil(V18OpticalMeanQuantization(255)?.sourceUpperExclusive)
        XCTAssertNil(V18OpticalMeanQuantization(-1))
        XCTAssertNil(V18OpticalMeanQuantization(256))
        XCTAssertNil(V18OpticalMeanQuantization(nil))
        var bytes = realV18Inner()
        bytes[98] = 0; bytes[99] = 255
        let sample = try XCTUnwrap(V18Decoder.decode(bytes))
        XCTAssertEqual(sample.auxiliaryDiagnostics?.writerMeanBQuantization?.rawCode, 0)
        XCTAssertEqual(sample.auxiliaryDiagnostics?.writerMeanAQuantization?.rawCode, 255)
    }

    func testV26SignExtendsBoth20BitMaskedAnd32BitFirmwareNegativesAndRejectsCorruptUpperBits() {
        func baseV26(_ anchorBits: UInt32) -> [UInt8] {
            var b = [UInt8](repeating: 0, count: 76)
            b[0] = 0x2F; b[1] = 26; b[2] = 0x80
            let u: UInt32 = 1_780_000_000
            for i in 0..<4 { b[7 + i] = UInt8((u >> (8 * i)) & 0xFF) }
            for i in 0..<4 { b[15 + i] = UInt8((anchorBits >> (8 * i)) & 0xFF) }
            return b
        }

        let masked20 = Gen5V26Record.decode(baseV26((1 << 20) - 1))
        XCTAssertEqual(masked20?.firstSampleADC, -1)

        let fw32 = Gen5V26Record.decode(baseV26(UInt32(bitPattern: Int32(-12345))))
        XCTAssertEqual(fw32?.firstSampleADC, -12345)

        XCTAssertNil(Gen5V26Record.decode(baseV26(0x1230_0001)))
    }

    func testMGEcgPacketRetainsHeaderTailAndSupportsFlexibleLength() {
        var r17 = [UInt8](repeating: 0, count: 124)
        r17[0] = 0x2F
        r17[1] = 17
        r17[2] = 0x80
        // sequence = 0x01020304
        r17[3] = 0x04; r17[4] = 0x03; r17[5] = 0x02; r17[6] = 0x01
        r17[23] = 7
        r17[24] = 49; r17[25] = 0

        // Strict decodeVerifiedInner rejects compact/stored rules outside 228B,
        // while decodeFlexibleInner decodes with allowStored: true and retains metadata.
        XCTAssertNil(MGEcgPacket.decodeVerifiedInner(r17))
        XCTAssertNil(MGEcgPacket.decodeFlexibleInner(r17, allowStored: false))
        let flex = MGEcgPacket.decodeFlexibleInner(r17, allowStored: true)
        XCTAssertNotNil(flex)
        XCTAssertEqual(flex?.sequence, 0x01020304)
        XCTAssertEqual(flex?.headerSecondary, 0x80)
        XCTAssertEqual(flex?.status?.reserved, 7)
        XCTAssertEqual(flex?.samples.count, 49)
    }

    func testGen5HelloType40EnvelopeAndPuffinPackEvents() {
        var hello = [UInt8](repeating: 0, count: 109)
        hello[0] = 0x24; hello[2] = 0x91; hello[4] = 0x01
        hello[5] = 1 // rev
        // 845 tenths = 0x034D
        hello[6] = 0x4D; hello[7] = 0x03
        hello[10] = 0x01 // charging
        for (i, byte) in "5AG0240135".utf8.enumerated() { hello[19 + i] = byte }
        hello[92] = 10 // opticalDiscriminator (< 38 => Maverick)
        hello[107] = 1 // wristOn

        let parsedHello = Gen5HelloInfo.decodeFromCommandResponse(hello)
        XCTAssertEqual(parsedHello?.serial, "5AG0240135")
        XCTAssertEqual(parsedHello?.batteryPercent, 84.5)
        XCTAssertEqual(parsedHello?.isMaverick, true)
        XCTAssertEqual(parsedHello?.isWhoop5, false)
        XCTAssertEqual(parsedHello?.wristOn, true)

        let type40Off: [UInt8] = [0x28, 0x02, 0x53, 0xFD, 0xFB, 0x6A, 0x00, 0x20, 0, 0,
                                  0, 0, 0, 0, 0, 0, 0, 0, 0x00, 0x00]
        let env = Type40HeartRate.parseEnvelope(type40Off)
        XCTAssertEqual(env?.bpm, 0)
        XCTAssertEqual(env?.wearing, false)
        XCTAssertEqual(env?.hasValidHR, false)

        // PacketType 0x36 Puffin sub=2 (44.9%)
        let puffin: [UInt8] = [0x36, 0x00, 0x02, 0x00, 0x50, 0xBE, 0xFB, 0x6A, 0xA3, 0x70, 0x04, 0x00, 0x01, 0xC1, 0x01, 0x00]
        XCTAssertNil(BandHardwareEventPacket.decode(puffin))
        let pack = PuffinPackEvent.decode(puffin)
        XCTAssertEqual(pack?.subEventID, 2)
        XCTAssertEqual(pack?.batteryPercent, 44.9)
    }

    func testHistoricalCaptureRecoveryAcceptsFramesLargerThan4096HexChars() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("strap-recovery-v20-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var v20 = [UInt8](repeating: 0, count: 2128)
        v20[0] = 0x2F; v20[1] = 20
        let combinedChunk = Gen5Frame.build(v20) + Gen5Frame.build(realV18Inner())
        let chunkHex = combinedChunk.map { String(format: "%02x", $0) }.joined()
        XCTAssertGreaterThan(chunkHex.count, 4096)

        let jsonl = "{\"uuid\":\"fd4b0004\",\"chunk\":\"\(chunkHex)\"}\n"
        let file = dir.appendingPathComponent("capture.jsonl")
        try jsonl.write(to: file, atomically: true, encoding: .utf8)

        let recovered = HistoricalCaptureRecovery.read(directory: dir, now: Date())
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered.first?.unix, 1_780_000_000)
        XCTAssertEqual(recovered.first?.heartRate, 84)
    }
}


extension Gen5ProtocolReconstructionTests {
    func testPhase4NativeStepsOfflineVector() throws {
        let bytes: [UInt8] = [41,1,1,4,0,0,0,120,231,104,0,64,225,16,1,0,0,0,0,0,0,0,0,0]
        let packet = try XCTUnwrap(RealtimeStepsResearchPacket.decodeOffline(bytes))
        XCTAssertEqual(packet.sequence, 1025)
        XCTAssertEqual(packet.timestamp, 1760000000.5)
        XCTAssertEqual(packet.stepCount, 4321)
        XCTAssertTrue(packet.onBodyCandidate)
        var invalid = bytes
        invalid[0] = 0x31
        XCTAssertNil(RealtimeStepsResearchPacket.decodeOffline(invalid), "History metadata is not steps")
        invalid = bytes
        invalid[23] = 1
        XCTAssertNil(RealtimeStepsResearchPacket.decodeOffline(invalid))
        invalid = bytes; invalid[11] = 128
        XCTAssertNil(RealtimeStepsResearchPacket.decodeOffline(invalid))
        invalid = bytes; invalid[1] = 2
        XCTAssertNil(RealtimeStepsResearchPacket.decodeOffline(invalid))
        XCTAssertNil(RealtimeStepsResearchPacket.decodeOffline(Array(bytes.dropLast(2))))
    }

    func testPhase4NativeECGRawFieldsAndUnsignedWordView() throws {
        var inner = [UInt8](repeating: 0, count: 228)
        inner[0] = 0x2f; inner[1] = 17
        inner[13] = 3; inner[14] = 15
        inner[21] = 0x59; inner[22] = 1; inner[23] = 42
        inner[24] = 100
        inner[26] = 0xff; inner[27] = 0xff
        let packet = try XCTUnwrap(MGEcgPacket.decodeVerifiedInner(inner))
        XCTAssertEqual(packet.status?.heartKeyHRVRaw, 345)
        XCTAssertEqual(packet.status?.heartKeyStressRaw, 42)
        XCTAssertEqual(packet.rawSampleWords.first, UInt16.max)
        XCTAssertEqual(packet.samples.first, -1)
        inner[21] = 255; inner[22] = 255
        let unavailable = try XCTUnwrap(MGEcgPacket.decodeVerifiedInner(inner))
        XCTAssertNil(unavailable.status?.variabilityRaw)
        XCTAssertEqual(unavailable.status?.heartKeyHRVRaw, UInt16.max)
    }

    func testPhase4HelloRejectsUnsupportedRevision() {
        var body = [UInt8](repeating: 0, count: 104)
        body[0] = 1; body[98] = 3; body[99] = 4; body[100] = 5
        XCTAssertEqual(Gen5HelloInfo.decode(body: body)?.sigprocVersion, "3.4.5")
        body[0] = 2
        XCTAssertNil(Gen5HelloInfo.decode(body: body))
    }

    func testHelloRevision3LockFlagsAndCertCounterParity() throws {
        var body = [UInt8](repeating: 0, count: 111)
        body[0] = 3
        body[103] = 0x40 // locked
        body[107] = 0x80; body[108] = 0x51; body[109] = 0x01; body[110] = 0x00 // 86400s
        let locked = try XCTUnwrap(Gen5HelloInfo.decode(body: body))
        XCTAssertEqual(locked.helloRevision, 3)
        XCTAssertEqual(locked.lockFlags, 0x40)
        XCTAssertEqual(locked.certCounterSeconds, 86_400)
        XCTAssertEqual(locked.isDataLocked, true)
        XCTAssertFalse(locked.isMaverick)

        body[103] = 0xC0 // bit 0x80 uninitialized overrides 0x40
        XCTAssertNil(Gen5HelloInfo.decode(body: body)?.isDataLocked)

        body[103] = 0x00
        XCTAssertEqual(Gen5HelloInfo.decode(body: body)?.isDataLocked, false)

        XCTAssertNil(Gen5HelloInfo.decode(body: Array(body.prefix(110))))
    }

    func testOpenHoopVerifiedEventDiagnosticsAndOpacityParity() throws {
        func makeEvent(_ eid: UInt16, _ body: [UInt8]) -> BandHardwareEventPacket? {
            var inner: [UInt8] = [
                0x30, 0x01,
                UInt8(eid & 0xFF), UInt8(eid >> 8),
                0x00, 0x90, 0xFB, 0x6A,
                0x00, 0x40,
                UInt8(body.count & 0xFF), UInt8(body.count >> 8),
            ]
            inner.append(contentsOf: body)
            return BandHardwareEventPacket.decode(inner)
        }

        // Event 61: BOOT_DEVICE_INFO
        var b61 = [UInt8](repeating: 0, count: 40)
        b61[0] = 2; b61[26] = 50; b61[27] = 43; b61[28] = 2; b61[29] = 0
        b61[33] = 12; b61[34] = 0; b61[35] = 6
        XCTAssertEqual(makeEvent(61, b61)?.decodeDetail(), .bootDeviceInfo(firmwareVersion: "50.43.2.0", sigprocVersion: "12.0.6"))

        // Event 62: BOOT_COUNTER
        var b62 = [UInt8](repeating: 0, count: 28)
        b62[0] = 2; b62[20] = 31
        XCTAssertEqual(makeEvent(62, b62)?.decodeDetail(), .bootCounter(bootCount: 31))

        // Event 63: EXTENDED_BATTERY_INFORMATION (signed negative discharge currents)
        let cur = UInt16(bitPattern: Int16(-1234))
        let avg = UInt16(bitPattern: Int16(-450))
        let b63: [UInt8] = [
            3,
            UInt8(cur & 0xFF), UInt8(cur >> 8),
            UInt8(avg & 0xFF), UInt8(avg >> 8),
            0x27, 0x01, // 295 -> 29.5 C
            0x38, 0x01, // 312 -> 31.2 C
            0x9F, 0x01, // 415 -> 41.5 mAh
            0,
        ]
        XCTAssertEqual(
            makeEvent(63, b63)?.decodeDetail(),
            .extendedFuelGauge(currentMA: -12.34, averageCurrentMA: -4.5, tempAC: 29.5, tempBC: 31.2, remainingMAH: 41.5)
        )

        // Events 110, 112, 117
        XCTAssertEqual(makeEvent(110, [1, 0, 1, 2, 0, 3, 0, 0])?.decodeDetail(), .chargerStatusReport(charging: true, chargerStatus: 2))
        var b112 = [UInt8](repeating: 0, count: 20)
        b112[0] = 1; b112[12] = 0x01; b112[13] = 0x10
        XCTAssertEqual(makeEvent(112, b112)?.decodeDetail(), .rebootReason(preRebootReason: 0x1001))
        XCTAssertEqual(makeEvent(117, [1, 2, 0, 0])?.decodeDetail(), .chargerStatusChanged(chargerStatus: 2, charging: true))

        // Event 120: WEAR_DETECT_STATE
        var b120 = [UInt8](repeating: 0, count: 32)
        b120[0] = 1; b120[1] = 3; b120[2] = 1; b120[3] = 7
        b120[4] = 0xFF; b120[5] = 0xFF
        b120[28] = 0 // clamped <= 10C -> nil
        if case .wearDetect(let wd) = makeEvent(120, b120)?.decodeDetail() {
            XCTAssertEqual(wd.fromState, .offWrist)
            XCTAssertEqual(wd.toState, .onWristUnconfirmed)
            XCTAssertTrue(wd.secondsCapped)
            XCTAssertNil(wd.skinTempC)
        } else {
            XCTFail("Expected decoded Event 120 detail")
        }

        // Event 124: RAW_SESSION_STATE must remain opaque
        XCTAssertNil(makeEvent(124, [0x01, 0x01, 0x01, 0x03, 0xD9, 0x02, 0, 0, 0, 0, 0, 0x3F])?.decodeDetail())
    }
}


final class ConnectionTelemetryGuardianTests: XCTestCase {
    func testBatteryPrefersFreshVendorThenExpiresToGATT() {
        let now = Date(timeIntervalSince1970: 10000)
        var evidence = BandBatteryEvidence()
        evidence.record(39.2, source: .hello, at: now)
        evidence.record(81, source: .standardGATT, at: now.addingTimeInterval(60))
        XCTAssertNil(evidence.best(at: now.addingTimeInterval(60), authenticated: false))
        XCTAssertEqual(evidence.best(at: now.addingTimeInterval(60), authenticated: true)?.percent, 39)
        XCTAssertTrue(evidence.disagreement(at: now.addingTimeInterval(60), authenticated: true))
        XCTAssertEqual(evidence.best(at: now.addingTimeInterval(901), authenticated: true)?.source, .standardGATT)
        XCTAssertNil(evidence.best(at: now.addingTimeInterval(961), authenticated: true))
    }

    func testBatteryRejectsInvalidOutOfOrderAndFutureReadings() {
        let now = Date(timeIntervalSince1970: 10000)
        var evidence = BandBatteryEvidence()
        evidence.record(47, source: .statusPacket, at: now)
        evidence.record(12, source: .statusPacket, at: now.addingTimeInterval(-1))
        evidence.record(101, source: .statusPacket, at: now)
        evidence.record(.nan, source: .statusPacket, at: now)
        XCTAssertEqual(evidence.best(at: now, authenticated: true)?.percent, 47)
        XCTAssertNil(evidence.best(at: now.addingTimeInterval(-1), authenticated: true))
        XCTAssertNil(BandBatteryEvidence().best(at: now, authenticated: true))
    }

    func testHelloNonSuccessIsCorrelatedAndCannotConfirm() {
        var exchange = BandHelloExchange(sequence: 7)
        exchange.writeCompleted = true
        exchange.receive([0x24, 1, 0x91, 8, 2])
        exchange.receive([0x24, 1, 0x03, 7, 2])
        XCTAssertNil(exchange.lastNonSuccessResult)
        exchange.receive([0x24, 1, 0x91, 7, 2])
        XCTAssertEqual(exchange.lastNonSuccessResult, 2)
        XCTAssertFalse(exchange.isConfirmed)
        exchange.receive([0x24, 1, 0x91, 7, 1])
        XCTAssertTrue(exchange.isConfirmed)
    }
}


final class HyperSyncBoundedDrainTests: XCTestCase {
    func testAbsoluteOffsetsAndCapacityAcrossEvictions() {
        var buffer = HistoryDrainBuffer<Int>(capacity: 3)
        XCTAssertTrue(buffer.append(1))
        XCTAssertTrue(buffer.append(2))
        XCTAssertTrue(buffer.append(3))
        XCTAssertFalse(buffer.append(4))
        XCTAssertFalse(buffer.evictDurablePrefix(through: 4))
        XCTAssertEqual(buffer.suffix(from: 0), [1, 2, 3])
        XCTAssertTrue(buffer.evictDurablePrefix(through: 2))
        XCTAssertEqual(buffer.count, 3)
        XCTAssertEqual(buffer.retainedCount, 1)
        XCTAssertTrue(buffer.append(4))
        XCTAssertEqual(buffer.suffix(from: 2), [3, 4])
        XCTAssertEqual(buffer.suffix(from: 3), [4])
        XCTAssertFalse(buffer.evictDurablePrefix(through: 1))
        XCTAssertTrue(buffer.evictDurablePrefix(through: 4))
        XCTAssertEqual(buffer.count, 4)
        XCTAssertEqual(buffer.retainedCount, 0)
    }

    func testTenMillionSyntheticRecordsBoundedAcrossDurableBatches() {
        var buffer = HistoryDrainBuffer<Int>(capacity: 1024)
        let total = 10_000_000
        var peak = 0
        for index in 0..<total {
            guard buffer.append(index) else { XCTFail("unexpected overflow"); return }
            peak = max(peak, buffer.retainedCount)
            if buffer.retainedCount == 1024 {
                let batch = buffer.suffix(from: buffer.base)
                guard batch.first == index - 1023, batch.last == index else {
                    XCTFail("offset regression"); return
                }
                // This simulates a successful durable commit; no hardware ACK.
                guard buffer.evictDurablePrefix(through: buffer.count) else {
                    XCTFail("eviction failed"); return
                }
            }
        }
        XCTAssertEqual(buffer.count, total)
        XCTAssertLessThanOrEqual(peak, 1024)
        XCTAssertEqual(buffer.suffix(from: buffer.base).last, total - 1)
    }
}

extension Gen5ProtocolReconstructionTests {
    func testIncrementalHistoryCoverageRetainsDuplicateAndBackwardsEvidence() throws {
        let sample = try XCTUnwrap(V18Decoder.decode(realV18Inner()))
        var changed = realV18Inner()
        // Advance the little-endian unix timestamp by two seconds.
        changed[7] = changed[7] &+ 2
        let later = try XCTUnwrap(V18Decoder.decode(changed))
        var accumulator = HistoryCoverage.Accumulator()
        for row in [sample, later, sample] { accumulator.ingest(row) }
        let coverage = accumulator.snapshot
        XCTAssertEqual(coverage, HistoryCoverage([sample, later, sample]))
        XCTAssertEqual(coverage.observedSeconds, 2)
        XCTAssertEqual(coverage.missingSeconds, 1)
        XCTAssertEqual(coverage.repeatedSecondRecords, 1)
        XCTAssertEqual(coverage.backwardsTransitions, 1)
    }
}

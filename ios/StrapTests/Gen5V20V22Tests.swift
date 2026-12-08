import XCTest
@testable import Strap

final class Gen5V20V22Tests: XCTestCase {
    func testGen5V20RecordDecodesValidBuffer() {
        var bytes = [UInt8](repeating: 0, count: 2128)
        bytes[0] = 0x2F
        bytes[1] = 20
        bytes[2] = 0x80
        // recordIndex = 999
        bytes[3] = 0xE7
        bytes[4] = 0x03
        // unix = 1_800_000_000
        let unix: UInt32 = 1_800_000_000
        bytes[7] = UInt8(unix & 0xFF)
        bytes[8] = UInt8((unix >> 8) & 0xFF)
        bytes[9] = UInt8((unix >> 16) & 0xFF)
        bytes[10] = UInt8((unix >> 24) & 0xFF)

        let record = Gen5V20Record.decode(bytes)
        XCTAssertNotNil(record)
        XCTAssertEqual(record?.header.version, 20)
        XCTAssertEqual(record?.header.recordIndex, 999)
        XCTAssertEqual(record?.header.unix, 1_800_000_000)
        XCTAssertEqual(record?.rawBody.count, 2128 - 13)

        // Must not decode as V18 biometric summary
        XCTAssertNil(V18Decoder.decode(bytes))
    }

    func testGen5V20FifthBlockSignedADCAndDrainQuality() throws {
        var bytes = [UInt8](repeating: 0, count: 2128)
        bytes[0] = 47
        bytes[1] = 20
        bytes[15] = 25
        let blockStart = 18 + 4 * 422
        bytes.replaceSubrange(blockStart..<(blockStart + 14),
                              with: [3, 2, 200, 0, 4, 0, 0, 3, 32, 0, 0, 0, 224, 252])
        let a = blockStart + 21
        bytes.replaceSubrange(a..<(a + 12),
                              with: [0, 0, 248, 255, 255, 255, 7, 0, 0, 0, 8, 0])
        let b = blockStart + 221
        bytes.replaceSubrange(b..<(b + 12), with: [7, 0, 0, 0, 7, 0, 0, 0, 7, 0, 0, 0])
        bytes[blockStart + 421] = 0xA5

        let record = try XCTUnwrap(Gen5V20Record.decode(bytes))
        XCTAssertEqual(record.sampleRateHz, 25)
        XCTAssertTrue(record.blocks[0].detectorA.samples.isEmpty)
        let block = record.blocks[4]
        XCTAssertEqual(block.sourceA, 2)
        XCTAssertEqual(block.driveA, 200)
        XCTAssertTrue(block.hasActiveIllumination)
        XCTAssertEqual(block.driveAMicroamps, 2000)
        XCTAssertEqual(block.detectorA.offsetNanoamps, -8000)
        XCTAssertEqual(block.reserved, 0xA5)
        XCTAssertEqual(block.detectorA.selector, 3)
        XCTAssertEqual(block.detectorA.range, 32)
        XCTAssertEqual(block.detectorA.offset, -800)
        XCTAssertEqual(block.detectorA.samples, [-524_288, 524_287, nil])
        XCTAssertTrue(block.detectorB.isFlatline)
        var deep = NativeDeepTelemetry()
        XCTAssertTrue(deep.ingest(bytes))
        let quality = deep.opticalQuality
        XCTAssertEqual(quality.frames, 1)
        XCTAssertEqual(quality.declaredSamples, 6)
        XCTAssertEqual(quality.validSamples, 5)
        XCTAssertEqual(quality.emptyDetectorSlots, 8)
        XCTAssertEqual(quality.validSampleFraction ?? -1, 5.0 / 6.0, accuracy: 0.0001)
        XCTAssertEqual(quality.invalidSamples, 1)
        XCTAssertEqual(quality.saturatedSamples, 2)
        XCTAssertEqual(quality.flatlineSlots, 1)
        bytes[blockStart] = 51
        XCTAssertNil(Gen5V20Record.decode(bytes))
    }

    func testGen5V20RejectsInvalidLengthOrVersion() {
        var bytes = [UInt8](repeating: 0, count: 2128)
        bytes[0] = 0x2F
        bytes[1] = 20
        XCTAssertNil(Gen5V20Record.decode(Array(bytes.dropLast())))
        XCTAssertNil(Gen5V20Record.decode(bytes + [0x00]))

        // Invalid revisions
        for rev: UInt8 in [0, 10, 18, 21, 22, 26, 255] {
            bytes[1] = rev
            XCTAssertNil(Gen5V20Record.decode(bytes), "Revision \(rev) must be rejected")
        }
        bytes[1] = 20

        // Invalid packet types
        for pt: UInt8 in [0x00, 0x10, 0x24, 0x28, 0x2B, 0x30, 0x32, 0xFF] {
            bytes[0] = pt
            XCTAssertNil(Gen5V20Record.decode(bytes), "Packet type \(pt) must be rejected")
        }
        bytes[0] = 0x2F

        // Sample rate 0 yields nil sampleRateHz
        bytes[15] = 0
        bytes[16] = 0
        let rec = Gen5V20Record.decode(bytes)
        XCTAssertNotNil(rec)
        XCTAssertNil(rec?.sampleRateHz)

        // Block count exceeding capacity guard (> 50)
        for blockIdx in 0..<5 {
            var mutated = bytes
            let start = 18 + blockIdx * 422
            mutated[start] = 51
            XCTAssertNil(Gen5V20Record.decode(mutated), "Block \(blockIdx) with count 51 must be rejected")
        }
    }

    func testGen5V22RecordDecodesValidTelemetry() {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 0x2F
        bytes[1] = 22
        bytes[2] = 0x80
        bytes[3] = 42
        bytes[7] = 100
        bytes[13] = 3 // Tag 3

        let record = Gen5V22Record.decode(bytes)
        XCTAssertNotNil(record)
        XCTAssertEqual(record?.header.version, 22)
        XCTAssertEqual(record?.header.recordIndex, 42)
        XCTAssertEqual(record?.tag, 3)
        XCTAssertTrue(record?.hasKnownLayout == true)
        XCTAssertEqual(record?.rawBody.count, 176 - 13)

        // Must not decode as V18 biometric summary
        XCTAssertNil(V18Decoder.decode(bytes))
    }

    func testGen5V22KnownTagWithUnsupportedSubversionRemainsOpaque() throws {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 0x2F
        bytes[1] = 22
        bytes[13] = 3 // Known tag, but an unverified subversion.
        bytes[14] = 1
        let record = try XCTUnwrap(Gen5V22Record.decode(bytes))
        XCTAssertEqual(record.tag, 3)
        XCTAssertNil(record.taggedFields)
        XCTAssertNil(record.queuedOptical)
        XCTAssertFalse(record.hasKnownLayout)
        // The original body is retained for future capture-backed decoding.
        XCTAssertEqual(record.rawBody.count, 163)
    }

    func testGen5V22UnknownTagRemainsOpaque() throws {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 0x2F
        bytes[1] = 22
        bytes[13] = 0xFE
        let record = try XCTUnwrap(Gen5V22Record.decode(bytes))
        XCTAssertFalse(record.hasKnownLayout)
        XCTAssertEqual(record.tag, 0xFE)
    }

    func testGen5V22RejectsInvalidLengthOrVersion() {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 0x2F
        bytes[1] = 22
        XCTAssertNil(Gen5V22Record.decode(Array(bytes.dropLast())))
        bytes[1] = 18
        XCTAssertNil(Gen5V22Record.decode(bytes))
        bytes[1] = 22
        bytes[0] = 0x28
        XCTAssertNil(Gen5V22Record.decode(bytes))
    }

    func testGen5V26IncludesAccelDeltaG() {
        var bytes = [UInt8](repeating: 0, count: 76)
        bytes[0] = 0x2F
        bytes[1] = 26
        bytes[3] = 10
        bytes[7] = 20
        // Pack accel float at 67 (0.5g)
        let accelBytes = withUnsafeBytes(of: Float(0.5)) { Array($0) }
        for i in 0..<4 { bytes[67 + i] = accelBytes[i] }

        let record = Gen5V26Record.decode(bytes)
        XCTAssertNotNil(record)
        XCTAssertEqual(record?.accelDeltaG, 0.5)
    }
}


extension Gen5V20V22Tests {
    private func opticalFixture(_ second: UInt32, activeBlocks: Set<Int> = [0, 3],
                                changedRange: Bool = false, corruptBlock: Int? = nil,
                                darkBlocks: Set<Int> = []) -> Gen5V20Record {
        let header = BandRecordHeader(version: 20, flags: 0x80, recordIndex: second,
                                      unix: 1_800_000_000 + second, subsecQ15: 0)
        let blocks = (0..<5).map { index -> Gen5V20Record.Block in
            var samples: [Int32?] = []
            if activeBlocks.contains(index) {
                for i in 0..<25 {
                    let phase = Double(Int(second) * 25 + i) * 2 * Double.pi / 20
                    samples.append(Int32((1000 * sin(phase)).rounded()))
                }
                if corruptBlock == index { samples[0] = nil }
            }
            let detector = Gen5V20Record.Detector(selector: 1, range: changedRange ? 33 : 32,
                                                  offset: 0, samples: samples)
            return Gen5V20Record.Block(sourceA: 1, driveA: darkBlocks.contains(index) ? 0 : 100, sourceB: 0, driveB: 0,
                                       detectorA: detector, detectorB: detector, reserved: 0)
        }
        return Gen5V20Record(header: header, rawBody: [], sampleRateHz: 25, blocks: blocks)
    }

    func testV20MultiBlockPulseConsensusAndReplay() throws {
        var engine = V20MultiChannelPulseEvidence()
        for i in UInt32(0)..<12 {
            let record = opticalFixture(i)
            engine.ingest(record)
            engine.ingest(record)
        }
        XCTAssertEqual(engine.attemptedWindows, 1)
        XCTAssertEqual(engine.acceptedWindows, 1)
        let candidate = try XCTUnwrap(engine.lastAccepted)
        XCTAssertEqual(candidate.bpm, 75, accuracy: 1)
        XCTAssertEqual(candidate.agreeingBlocks, 2)
        XCTAssertEqual(candidate.agreeingSlots, 4)
        XCTAssertEqual(candidate.endUnix, 1_800_000_011)
    }

    func testV20RejectsSingleBlockEvenWithTwoDetectors() {
        var engine = V20MultiChannelPulseEvidence()
        for i in UInt32(0)..<12 { engine.ingest(opticalFixture(i, activeBlocks: [0])) }
        XCTAssertEqual(engine.attemptedWindows, 1)
        XCTAssertEqual(engine.acceptedWindows, 0)
        XCTAssertNil(engine.lastAccepted)
    }

    func testV20DarkReferenceCannotSupplyAnIndependentPulseVote() {
        // Even a pulse-shaped waveform on a dark block is not an independent
        // illuminated optical measurement. Real captures change dark block index.
        var dark = V20MultiChannelPulseEvidence()
        for i in UInt32(0)..<12 { dark.ingest(opticalFixture(i, darkBlocks: [3])) }
        XCTAssertEqual(dark.attemptedWindows, 1)
        XCTAssertEqual(dark.acceptedWindows, 0)
        XCTAssertNil(dark.lastAccepted)

        var lit = V20MultiChannelPulseEvidence()
        for i in UInt32(0)..<12 { lit.ingest(opticalFixture(i, activeBlocks: [0, 3, 4], darkBlocks: [3])) }
        XCTAssertEqual(lit.lastAccepted?.agreeingBlocks, 2)
        XCTAssertEqual(lit.lastAccepted?.agreeingSlots, 4)
    }

    func testV20DoesNotStitchAcrossMissingSecond() {
        var engine = V20MultiChannelPulseEvidence()
        for i in UInt32(0)..<12 where i != 6 { engine.ingest(opticalFixture(i)) }
        XCTAssertEqual(engine.attemptedWindows, 0)
        for i in UInt32(12)...18 { engine.ingest(opticalFixture(i)) }
        XCTAssertEqual(engine.attemptedWindows, 1)
        XCTAssertEqual(engine.acceptedWindows, 1)
    }

    func testV20ConfigurationChangeOrInvalidSlotRejectsWindow() {
        var changed = V20MultiChannelPulseEvidence()
        var corrupted = V20MultiChannelPulseEvidence()
        for i in UInt32(0)..<12 {
            changed.ingest(opticalFixture(i, changedRange: i == 5))
            corrupted.ingest(opticalFixture(i, corruptBlock: i == 5 ? 3 : nil))
        }
        XCTAssertEqual(changed.attemptedWindows, 1)
        XCTAssertEqual(changed.acceptedWindows, 0)
        XCTAssertEqual(corrupted.attemptedWindows, 1)
        XCTAssertEqual(corrupted.acceptedWindows, 0)
    }

    func testV26MorphologyDoesNotRequireRespiratoryConsensus() {
        var engine = V26RespiratoryEvidence()
        let codes = (0..<25).map { Int32((1000 * sin(Double($0) * 2 * Double.pi / 25)).rounded()) }
        let deltas = zip(codes.dropFirst(), codes).map { Int16($0.0 - $0.1) }
        for i in UInt32(0)..<40 {
            let header = BandRecordHeader(version: 26, flags: 0x80, recordIndex: i,
                                          unix: 1_800_000_000 + i, subsecQ15: 0)
            engine.ingest(Gen5V26Record(header: header, pipStateCounter: 0,
                                       firstSampleADC: codes[0], opticalDeltas: deltas,
                                       accelDeltaG: 0.01, channelStateWord: 1,
                                       primaryFlagsByte: 0, morphologyByte: 1, alignedTailByte: 0))
        }
        XCTAssertEqual(engine.attemptedBursts, 1)
        XCTAssertEqual(engine.morphologyBursts, 1)
        XCTAssertNotNil(engine.lastMorphology)
        XCTAssertEqual(engine.lastMorphologyEndUnix, 1_800_000_039)
        XCTAssertNil(engine.candidate)
    }
}

extension Gen5V20V22Tests {
    func testV22AdditionalMetadataRespectsTagGeometryAndStaleTail() throws {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 47; bytes[1] = 22; bytes[13] = 3
        bytes[118] = 0x11; bytes[120] = 0xA5
        bytes.replaceSubrange(127..<131, with: [0, 0, 128, 63])
        bytes.replaceSubrange(131..<135, with: [0, 0, 128, 127])
        bytes.replaceSubrange(135..<139, with: [0, 0, 0, 192])
        var metadata = try XCTUnwrap(Gen5V22Record.decode(bytes)?.metadata)
        XCTAssertEqual(metadata.flagsSnapshotRaw, 0xA5)
        XCTAssertEqual(metadata.unnamedFloats, [1, nil, -2])
        XCTAssertTrue(metadata.extendedMetricsRaw.isEmpty)
        bytes[13] = 2
        metadata = try XCTUnwrap(Gen5V22Record.decode(bytes)?.metadata)
        XCTAssertEqual(metadata.flagsSnapshotRaw, 0x11)
        XCTAssertEqual(metadata.extendedMetricsRaw, Array(bytes[144..<155]))
        bytes[13] = 5
        bytes[21] = 0x34; bytes[22] = 0x12; bytes[82] = 1
        metadata = try XCTUnwrap(Gen5V22Record.decode(bytes)?.metadata)
        XCTAssertEqual(metadata.embeddedPIPCounter, 0x1234)
        XCTAssertEqual(metadata.embeddedMorphologyRaw, 1)
        XCTAssertNil(metadata.flagsSnapshotRaw)
        XCTAssertTrue(metadata.unnamedFloats.isEmpty)
        XCTAssertTrue(metadata.extendedMetricsRaw.isEmpty)
        bytes[13] = 6
        bytes[168] = 42
        metadata = try XCTUnwrap(Gen5V22Record.decode(bytes)?.metadata)
        XCTAssertEqual(metadata.accelerationTailRaw, Array(bytes[168..<176]))
        XCTAssertNil(metadata.embeddedPIPCounter)
        bytes[14] = 1
        XCTAssertNil(Gen5V22Record.decode(bytes)?.metadata)
        bytes[14] = 0; bytes[13] = 99
        XCTAssertNil(Gen5V22Record.decode(bytes)?.metadata)
    }
}

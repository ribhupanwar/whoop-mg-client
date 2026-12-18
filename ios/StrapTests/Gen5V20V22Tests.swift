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
        bytes[blockStart - 1] = 0xA5
        bytes[2127] = 0x5A

        let record = try XCTUnwrap(Gen5V20Record.decode(bytes))
        XCTAssertEqual(record.sampleRateHz, 25)
        XCTAssertTrue(record.blocks[0].detectorA.samples.isEmpty)
        let block = record.blocks[4]
        XCTAssertEqual(block.sourceA, 2)
        XCTAssertEqual(block.driveA, 200)
        XCTAssertEqual(block.flags, 0xA5)
        XCTAssertEqual(block.reserved, 0xA5)
        XCTAssertTrue(block.hasActiveIllumination)
        XCTAssertEqual(block.driveAMicroamps, 2000)
        XCTAssertEqual(block.detectorA.offsetNanoamps, -8000)
        XCTAssertEqual(record.padding, 0x5A)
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

    func testV20LeadingFlagsAndMetadataPreserveEveryWaveformOffset() throws {
        var bytes = [UInt8](repeating: 0, count: 2128)
        bytes[0] = 0x2F
        bytes[1] = 20
        bytes[13] = 4
        bytes[14] = 7
        bytes[15] = 25
        bytes[2127] = 0xE9
        for index in 0..<5 {
            let start = 17 + index * 422
            bytes[start] = UInt8(0xA0 + index)
            bytes[start + 1] = 50
            bytes[start + 2] = 1
            bytes[start + 3] = index == 3 ? 0 : 100
            bytes[start + 5] = 2
            bytes[start + 8] = 3
            bytes[start + 15] = 4
            for sample in 0..<50 {
                let codeA = UInt32(1000 * (index + 1) + sample)
                let codeB = UInt32(2000 * (index + 1) + sample)
                for shift in 0..<4 {
                    bytes[start + 22 + sample * 4 + shift] = UInt8(truncatingIfNeeded: codeA >> (8 * shift))
                    bytes[start + 222 + sample * 4 + shift] = UInt8(truncatingIfNeeded: codeB >> (8 * shift))
                }
            }
        }
        let record = try XCTUnwrap(Gen5V20Record.decode(bytes))
        XCTAssertEqual(record.afePeripheral, 4)
        XCTAssertEqual(record.collectionConfiguration, 7)
        XCTAssertEqual(record.padding, 0xE9)
        XCTAssertEqual(record.rawBody, Array(bytes[13...]))
        XCTAssertEqual(record.sampleRateHz, 25)
        for index in 0..<5 {
            let block = record.blocks[index]
            XCTAssertEqual(block.flags, UInt8(0xA0 + index))
            XCTAssertEqual(block.detectorA.selector, 3)
            XCTAssertEqual(block.detectorB.selector, 4)
            XCTAssertEqual(block.detectorA.samples, (0..<50).map { Optional(Int32(1000 * (index + 1) + $0)) })
            XCTAssertEqual(block.detectorB.samples, (0..<50).map { Optional(Int32(2000 * (index + 1) + $0)) })
            XCTAssertEqual(block.isDarkBlock, index == 3)
        }
        var quality = Gen5V20DrainQuality()
        quality.record(record)
        XCTAssertEqual(quality.darkActiveBlocks, 1)
        XCTAssertEqual(quality.declaredSamples, 500)
        XCTAssertEqual(quality.validSamples, 500)
        XCTAssertEqual(quality.validSampleFraction, 1)
    }

    func testLiveV20ExplicitRouteAndSeparateQualityEvidence() throws {
        var wire = [UInt8](repeating: 0, count: 2128)
        wire[0] = 0x2B
        wire[1] = 20
        wire[15] = 25
        wire[18] = 25
        wire[19] = 1
        wire[20] = 100
        for i in 0..<25 { wire[39 + 4 * i] = UInt8(i) }
        let live = try XCTUnwrap(Gen5V20Record.decodeLive(wire))
        XCTAssertNil(Gen5V20Record.decode(wire))
        XCTAssertEqual(live.blocks[0].detectorA.samples.count, 25)
        XCTAssertTrue(live.hasCleanDriven25HzChannel)
        var history = wire
        history[0] = 0x2F
        XCTAssertNil(Gen5V20Record.decodeLive(history))
        XCTAssertEqual(Gen5V20Record.decode(history), live)
        var tooMany = wire
        tooMany[18] = 51
        XCTAssertNil(Gen5V20Record.decodeLive(tooMany))
        XCTAssertNil(Gen5V20Record.decodeLive(Array(wire.dropLast())))
        var wrongRevision = wire
        wrongRevision[1] = 21
        XCTAssertNil(Gen5V20Record.decodeLive(wrongRevision))
        var diagnostics = RawPipelineDiagnostics()
        XCTAssertNil(diagnostics.liveOpticalEvidence)
        diagnostics.recordLiveOptical(live)
        XCTAssertEqual(diagnostics.decodedByRoute["type43_v20"], 1)
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.quality.declaredSamples, 50)
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.cleanDriven25HzFrames, 1)
        XCTAssertNotEqual(diagnostics.diagnoseRawIMUPipeline(), .observed)
        let encoded = try JSONEncoder().encode(diagnostics)
        XCTAssertEqual(try JSONDecoder().decode(RawPipelineDiagnostics.self, from: encoded), diagnostics)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "liveOpticalEvidence")
        XCTAssertNil(try JSONDecoder().decode(RawPipelineDiagnostics.self,
            from: JSONSerialization.data(withJSONObject: legacy)).liveOpticalEvidence)
    }

    func testLiveV20CoverageSeparatesDrivenBlocksFromDarkControlAndLegacyTotals() throws {
        var wire = [UInt8](repeating: 0, count: 2128)
        wire[0] = 0x2B
        wire[1] = 20
        wire[15] = 25
        // Synthetic layout matching the observed three populated groups.
        // Raw personal ADC samples are not copied into fixtures.
        for block in [0, 3, 4] {
            let start = 17 + 422 * block
            wire[start + 1] = 25
            wire[start + 3] = block == 3 ? 0 : 100
            for i in 0..<25 {
                wire[start + 22 + i * 4] = UInt8(100 + i)
                wire[start + 222 + i * 4] = UInt8(200 + i)
            }
        }
        // One detector rails; its paired detector remains qualified.
        wire.replaceSubrange(239..<243, with: [0xFF, 0xFF, 0x07, 0])
        let driven = try XCTUnwrap(Gen5V20Record.decodeLive(wire))
        XCTAssertEqual(driven.clean25HzCoverage.drivenSlots, 3)
        XCTAssertEqual(driven.clean25HzCoverage.drivenBlocks, 2)
        XCTAssertEqual(driven.clean25HzCoverage.darkSlots, 2)
        XCTAssertTrue(driven.hasCleanDriven25HzChannel)

        var diagnostics = RawPipelineDiagnostics()
        diagnostics.recordLiveOptical(driven)
        wire[17 + 422 * 4 + 3] = 0
        let oneBlock = try XCTUnwrap(Gen5V20Record.decodeLive(wire))
        XCTAssertEqual(oneBlock.clean25HzCoverage.drivenBlocks, 1)
        diagnostics.recordLiveOptical(oneBlock)
        wire[17 + 3] = 0
        let darkOnly = try XCTUnwrap(Gen5V20Record.decodeLive(wire))
        XCTAssertFalse(darkOnly.hasCleanDriven25HzChannel)
        XCTAssertEqual(darkOnly.clean25HzCoverage.darkSlots, 5)
        diagnostics.recordLiveOptical(darkOnly)
        wire[15] = 50
        diagnostics.recordLiveOptical(try XCTUnwrap(Gen5V20Record.decodeLive(wire)))

        let evidence = try XCTUnwrap(diagnostics.liveOpticalEvidence)
        let coverage = try XCTUnwrap(evidence.slotCoverage)
        XCTAssertEqual(coverage.observedFrames, 4)
        XCTAssertEqual(coverage.frames25Hz, 3)
        XCTAssertEqual(coverage.cleanDrivenSlots, 4)
        XCTAssertEqual(coverage.cleanDarkSlots, 11)
        XCTAssertEqual(coverage.framesWithTwoDrivenBlocks, 1)
        XCTAssertEqual(evidence.cleanDriven25HzFrames, 2)
        let encoded = try JSONEncoder().encode(diagnostics)
        XCTAssertEqual(try JSONDecoder().decode(RawPipelineDiagnostics.self, from: encoded), diagnostics)

        var oldJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var oldOptical = try XCTUnwrap(oldJSON["liveOpticalEvidence"] as? [String: Any])
        oldOptical.removeValue(forKey: "slotCoverage")
        oldJSON["liveOpticalEvidence"] = oldOptical
        var restored = try JSONDecoder().decode(RawPipelineDiagnostics.self,
            from: JSONSerialization.data(withJSONObject: oldJSON))
        XCTAssertNil(restored.liveOpticalEvidence?.slotCoverage)
        restored.recordLiveOptical(driven)
        XCTAssertEqual(restored.liveOpticalEvidence?.quality.frames, 5)
        XCTAssertEqual(restored.liveOpticalEvidence?.cleanDriven25HzFrames, 3)
        XCTAssertEqual(restored.liveOpticalEvidence?.slotCoverage?.observedFrames, 1)
        XCTAssertEqual(restored.liveOpticalEvidence?.slotCoverage?.cleanDrivenSlots, 3)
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

    func testR22Version9PackedMetadataExtractsRawFieldsWithoutAvailabilityGuess() throws {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 0x2F; bytes[1] = 22; bytes[13] = 9
        bytes[129] = 0xE6; bytes[130] = 0xAB // body offset 116, little endian
        bytes[133] = 5 // numeric channel; physical mapping unknown
        let record = try XCTUnwrap(Gen5V22Record.decode(bytes))
        let q = try XCTUnwrap(record.queuedOptical)
        XCTAssertEqual(q.packedMetadata, 0xABE6)
        XCTAssertEqual(q.metadataGroupRaw, 2)
        XCTAssertEqual(q.metadataBit2Raw, 1)
        XCTAssertEqual(q.metadataBits4To5Raw, 2)
        XCTAssertEqual(q.metadataBits6To7Raw, 3)
        XCTAssertEqual(q.metadataBits8To11Raw, 11)
        XCTAssertEqual(q.metadataUpperNibbleRaw, 10)
        // The apparent unavailable pattern may also be emitted by valid metadata.
        bytes[129] = 2; bytes[130] = 0x0C
        XCTAssertNotNil(Gen5V22Record.decode(bytes)?.queuedOptical)
        bytes[14] = 1
        XCTAssertNil(Gen5V22Record.decode(bytes)?.queuedOptical)
    }

    func testV22QueuedWireFieldsRetainEveryBodyRegion() throws {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 47; bytes[1] = 22; bytes[13] = 9
        bytes.replaceSubrange(15..<23, with: [0x78, 0x56, 0x34, 0x12, 0xCD, 0xAB, 0xEF, 0xBE])
        bytes.replaceSubrange(23..<29, with: [0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x80])
        bytes.replaceSubrange(125..<134, with: [4, 3, 2, 1, 0x0A, 0x0C, 1, 0xA5, 5])
        bytes.replaceSubrange(134..<176, with: (0..<42).map { UInt8($0) })
        let record = try XCTUnwrap(Gen5V22Record.decode(bytes))
        let wire = try XCTUnwrap(record.queuedWireFields)
        XCTAssertEqual(wire.prefixWordRaw, 0x12345678)
        XCTAssertEqual(wire.prefixHalfwordRaw, 0xABCD)
        XCTAssertEqual(wire.numericFieldRaw, 0xBEEF)
        XCTAssertEqual(wire.anchorBits, UInt32.max)
        XCTAssertEqual(wire.deltasRaw.count, 49)
        XCTAssertEqual(wire.deltasRaw.first, Int16.min)
        XCTAssertEqual(wire.suffixWordRaw, 0x01020304)
        XCTAssertEqual(wire.packedMetadataRaw, 0x0C0A)
        XCTAssertEqual(wire.flagRaw, 1)
        XCTAssertEqual(wire.reservedByteRaw, 0xA5)
        XCTAssertEqual(wire.channelRaw, 5)
        XCTAssertEqual(wire.opaqueTail, (0..<42).map { UInt8($0) })
        XCTAssertEqual(record.queuedOptical?.metadataBit3Raw, 1)
        bytes[14] = 1
        XCTAssertNil(Gen5V22Record.decode(bytes)?.queuedWireFields)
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

    func testNativeDeepTelemetryRetainsSeparateR22ReferenceStatusCoverage() throws {
        var inner = [UInt8](repeating: 0, count: 176)
        inner[0] = 0x2F; inner[1] = 22; inner[7] = 20; inner[13] = 3
        // The reference writer leaves these halfwords unwritten. Legacy
        // decoding still observes both; the separate reference view must not.
        inner[65] = 0x00; inner[66] = 0x80
        inner[117] = 0xFF; inner[118] = 0x7F
        inner[122] = 0x40
        var deep = NativeDeepTelemetry()
        XCTAssertTrue(deep.ingest(inner))
        XCTAssertEqual(deep.v22Frames, 1)
        XCTAssertEqual(deep.v22ReferenceOpticalCoverage.observations, 1)
        XCTAssertEqual(deep.v22ReferenceOpticalCoverage.writtenPositions, 48)
        XCTAssertEqual(deep.v22ReferenceOpticalCoverage.unambiguousPrefixPositions, 48)
        XCTAssertEqual(deep.v22ReferenceOpticalCoverage.byTag[3]?.statusCodeCounts, [2: 1])
        XCTAssertEqual(deep.tagged?.ambiguousWindowCount, 0)
        XCTAssertEqual(deep.tagged?.legacyTag3AmbiguousWindowCount, 2)
        XCTAssertEqual(deep.v22WriterCoverage.tag3UnwrittenRailWords, 2)
        inner[14] = 1
        XCTAssertTrue(deep.ingest(inner))
        XCTAssertEqual(deep.v22Frames, 2)
        XCTAssertEqual(deep.v22ReferenceOpticalCoverage.observations, 1)
    }

    func testFirmwareTag3CandidateExcludesUnwrittenRailWords() throws {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 47
        bytes[1] = 22
        bytes[7] = 20
        bytes[13] = 3
        func put16(_ offset: Int, _ value: UInt16) {
            bytes[offset] = UInt8(truncatingIfNeeded: value)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        }
        func put32(_ offset: Int, _ value: UInt32) {
            put16(offset, UInt16(truncatingIfNeeded: value))
            put16(offset + 2, UInt16(truncatingIfNeeded: value >> 16))
        }
        for (offset, anchor, delta) in [(15, -12345, -2), (67, 67890, 3)] {
            put32(offset, UInt32(bitPattern: Int32(anchor)))
            for i in 0..<23 {
                put16(offset + 4 + i * 2, UInt16(bitPattern: Int16(delta)))
            }
            put16(offset + 50, 0x7FFF)
        }
        let signalWords: [UInt32] = [0x10203040, 0x11223344, 0x89ABCDEF, 0xFFFFFFFF, 0x80000000]
        for (i, word) in signalWords.enumerated() { put32(119 + 4 * i, word) }
        put16(139, 0xCAFE)
        put16(141, 0xBEEF)
        put16(143, 0xABCD)
        bytes[145] = 0xA1
        bytes[146] = 0x5A
        let tail = (1...29).map { UInt8($0) }
        bytes.replaceSubrange(147..<176, with: tail)
        let record = try XCTUnwrap(Gen5V22Record.decode(bytes))
        let layout = try XCTUnwrap(record.tag3FirmwareLayout)
        XCTAssertEqual(layout.windows.map(\.innerOffset), [15, 67])
        XCTAssertEqual(layout.windows.map(\.firstADC), [-12345, 67890])
        XCTAssertEqual(layout.windows.map { $0.deltas.count }, [23, 23])
        XCTAssertEqual(layout.windows.map { $0.approximateCodes.count }, [24, 24])
        XCTAssertTrue(layout.windows.allSatisfy { $0.firstAmbiguousIndex == nil })
        XCTAssertEqual(layout.unwrittenWordsRaw, [0x7FFF, 0x7FFF])
        XCTAssertEqual(layout.signalWordsRaw, signalWords)
        XCTAssertEqual(layout.metadataWordsRaw, [0xCAFE, 0xBEEF, 0xABCD])
        XCTAssertEqual(layout.flagsRaw, [0xA1, 0x5A])
        XCTAssertEqual(layout.opaqueTail, tail)
        XCTAssertEqual(record.rawBody, Array(bytes[13...]))
        XCTAssertEqual(record.taggedFields?.windows.map { $0.deltas.count }, [23, 23])
        XCTAssertEqual(record.legacyTag3Windows?.map { $0.deltas.count }, [24, 24])

        put16(19, 0x8000)
        XCTAssertEqual(Gen5V22Record.decode(bytes)?.tag3FirmwareLayout?.windows[0].firstAmbiguousIndex, 1)
        bytes[14] = 1
        XCTAssertNil(Gen5V22Record.decode(bytes)?.tag3FirmwareLayout)
        bytes[14] = 0
        bytes[13] = 6
        XCTAssertNil(Gen5V22Record.decode(bytes)?.tag3FirmwareLayout)
        XCTAssertNil(Gen5V22Record.decode(Array(bytes.dropLast())))
    }

    func testFirmwareTag5RawRingCopyAndOpaqueTail() throws {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 47; bytes[1] = 22; bytes[7] = 20; bytes[13] = 5
        func put16(_ offset: Int, _ value: UInt16) {
            bytes[offset] = UInt8(truncatingIfNeeded: value)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        }
        func put32(_ offset: Int, _ value: UInt32) {
            put16(offset, UInt16(truncatingIfNeeded: value))
            put16(offset + 2, UInt16(truncatingIfNeeded: value >> 16))
        }
        put32(15, 0x12345678); put16(19, 0xABCD); put16(21, 0xBEEF)
        put32(23, 0xFFFFFFFF)
        let deltas: [Int16] = [Int16.min, Int16.max] + (0..<22).map { Int16($0) }
        for (i, delta) in deltas.enumerated() {
            put16(27 + 2 * i, UInt16(bitPattern: delta))
        }
        put32(75, 0x01020304); put16(79, 0xFEDC)
        bytes[81] = 0xA5; bytes[82] = 0xFE
        for i in 83..<176 { bytes[i] = UInt8(i - 83) }
        let record = try XCTUnwrap(Gen5V22Record.decode(bytes))
        let fields = try XCTUnwrap(record.tag5WireFields)
        XCTAssertEqual(fields.embeddedWordRaw, 0x12345678)
        XCTAssertEqual(fields.prefixHalfwordsRaw, [0xABCD, 0xBEEF])
        XCTAssertEqual(fields.anchorBits, 0xFFFFFFFF)
        XCTAssertEqual(fields.deltasRaw, deltas)
        XCTAssertEqual(fields.suffixWordRaw, 0x01020304)
        XCTAssertEqual(fields.suffixHalfwordRaw, 0xFEDC)
        XCTAssertEqual(fields.sourceFlagRaw, 0xA5)
        XCTAssertEqual(fields.sourceProcessingResultRaw, 0xFE)
        XCTAssertEqual(fields.copiedRingSuffixRaw, Array(bytes[15..<83]))
        XCTAssertEqual(fields.opaqueTail, Array(bytes[83..<176]))
        XCTAssertTrue(record.hasKnownLayout)
        for value in [UInt8(0), 1, 2, 255] {
            bytes[82] = value
            XCTAssertEqual(Gen5V22Record.decode(bytes)?.tag5WireFields?.sourceProcessingResultRaw, value)
        }
        bytes[14] = 1
        XCTAssertNil(Gen5V22Record.decode(bytes)?.tag5WireFields)
        bytes[14] = 0; bytes[13] = 4
        XCTAssertNil(Gen5V22Record.decode(bytes)?.tag5WireFields)
    }

    func testFirmwareTag6RawWordsAndCounters() throws {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 0x2F
        bytes[1] = 22
        bytes[7] = 20
        bytes[13] = 6
        bytes[15] = 0xEF
        bytes[16] = 0xBE
        bytes[17] = 0xA2
        let axes: [[Int16]] = [
            (-12...12).map { Int16($0) },
            (100..<125).map { Int16($0) },
            [Int16.min, Int16.max] + Array(repeating: 0, count: 23)
        ]
        for (start, axis) in zip([18, 68, 118], axes) {
            for (index, value) in axis.enumerated() {
                let raw = UInt16(bitPattern: value)
                bytes[start + 2 * index] = UInt8(truncatingIfNeeded: raw)
                bytes[start + 2 * index + 1] = UInt8(truncatingIfNeeded: raw >> 8)
            }
        }
        bytes.replaceSubrange(168..<176, with: [4, 9, 21, 0xAB, 0xFE, 0, 0xA5, 0x5A])
        let record = try XCTUnwrap(Gen5V22Record.decode(bytes))
        let fields = try XCTUnwrap(record.tag6WireFields)
        XCTAssertEqual(fields.prefixHalfwordRaw, 0xBEEF)
        XCTAssertEqual(fields.prefixByteRaw, 0xA2)
        XCTAssertEqual(fields.accelerationAxesRaw, axes)
        XCTAssertEqual(fields.axisActivityCountersRaw, [4, 9, 21])
        XCTAssertEqual(fields.suffixByteRaw, 0xAB)
        XCTAssertEqual(fields.suffixHalfwordRaw, 0xFE)
        XCTAssertTrue(fields.suffixHighByteZero)
        XCTAssertEqual(fields.opaqueTail, [0xA5, 0x5A])
        XCTAssertEqual(record.rawBody, Array(bytes[13...]))
        XCTAssertEqual(record.taggedFields?.accelerationAxesG,
                       axes.map { $0.map { Double($0) / 4096.0 } })

        bytes[173] = 0xAB
        let other = try XCTUnwrap(Gen5V22Record.decode(bytes)?.tag6WireFields)
        XCTAssertEqual(other.suffixHalfwordRaw, 0xABFE)
        XCTAssertFalse(other.suffixHighByteZero)
        XCTAssertEqual(other.opaqueTail, [0xA5, 0x5A])
        bytes[14] = 1
        XCTAssertNil(Gen5V22Record.decode(bytes)?.tag6WireFields)
        bytes[14] = 0
        bytes[13] = 5
        XCTAssertNil(Gen5V22Record.decode(bytes)?.tag6WireFields)
        XCTAssertNil(Gen5V22Record.decode(Array(bytes.dropLast())))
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
                                darkBlocks: Set<Int> = [],
                                respiratoryModulation: Bool = false,
                                afe: UInt8 = 0, collection: UInt8 = 0,
                                fourthBlockFlags: UInt8 = 0,
                                headerFlags: Int = 0x80) -> Gen5V20Record {
        let header = BandRecordHeader(version: 20, flags: headerFlags, recordIndex: second,                                      unix: 1_800_000_000 + second, subsecQ15: 0)
        let blocks = (0..<5).map { index -> Gen5V20Record.Block in
            var samples: [Int32?] = []
            if activeBlocks.contains(index) {
                for i in 0..<25 {
                    if respiratoryModulation {
                        // Synthetic 12 rpm envelope on both baseline and amplitude.
                        let envelope = sin(2 * Double.pi * Double(second) * 8 / 40)
                        let phase = 2 * Double.pi * Double(i) / 25
                        let value = 10_000 + 1_000 * envelope
                            + (1_000 + 300 * envelope) * sin(phase)
                        samples.append(Int32(value.rounded()))
                    } else {
                        let phase = Double(Int(second) * 25 + i) * 2 * Double.pi / 20
                        samples.append(Int32((1000 * sin(phase)).rounded()))
                    }
                }
                if corruptBlock == index { samples[0] = nil }
            }
            let detector = Gen5V20Record.Detector(selector: 1, range: changedRange ? 33 : 32,
                                                  offset: 0, samples: samples)
            return Gen5V20Record.Block(sourceA: 1, driveA: darkBlocks.contains(index) ? 0 : 100,
                                       sourceB: 0, driveB: 0,
                                       detectorA: detector, detectorB: detector,
                                       flags: index == 3 ? fourthBlockFlags : 0)        }
        return Gen5V20Record(header: header, rawBody: [], sampleRateHz: 25, blocks: blocks,
                             afePeripheral: afe, collectionConfiguration: collection, padding: 0)
    }

    func testV20PulseConsensusExcludesDarkBlocksAndDoesNotRestartFailedSlots() throws {
        var darkOnly = V20MultiChannelPulseEvidence()
        var oneDriven = V20MultiChannelPulseEvidence()
        var twoDriven = V20MultiChannelPulseEvidence()
        var interrupted = V20MultiChannelPulseEvidence()
        for i in UInt32(0)..<12 {
            darkOnly.ingest(opticalFixture(i, darkBlocks: [0, 3]))
            oneDriven.ingest(opticalFixture(i, darkBlocks: [3]))
            twoDriven.ingest(opticalFixture(i, activeBlocks: [0, 3, 4], darkBlocks: [3]))
            interrupted.ingest(opticalFixture(i, darkBlocks: i == 5 ? [3] : []))
        }
        XCTAssertNil(darkOnly.lastAccepted)
        XCTAssertNil(oneDriven.lastAccepted)
        XCTAssertNil(interrupted.lastAccepted)
        let candidate = try XCTUnwrap(twoDriven.lastAccepted)
        XCTAssertEqual(candidate.agreeingBlocks, 2)
        XCTAssertEqual(candidate.agreeingSlots, 4)
        XCTAssertEqual(candidate.bpm, 75, accuracy: 1)
    }

    func testV20RespiratoryConsensusExcludesDarkBlocksAndRetainsDrivenEvidence() throws {
        var darkOnly = V20OpticalRespiratoryEvidence()
        var oneDriven = V20OpticalRespiratoryEvidence()
        var twoDriven = V20OpticalRespiratoryEvidence()
        var interrupted = V20OpticalRespiratoryEvidence()
        for i in UInt32(0)..<40 {
            darkOnly.ingest(opticalFixture(i, darkBlocks: [0, 3], respiratoryModulation: true))
            oneDriven.ingest(opticalFixture(i, darkBlocks: [3], respiratoryModulation: true))
            twoDriven.ingest(opticalFixture(i, activeBlocks: [0, 3, 4],
                                             darkBlocks: [3], respiratoryModulation: true))
            interrupted.ingest(opticalFixture(i, darkBlocks: i == 20 ? [3] : [],
                                               respiratoryModulation: true))
        }
        XCTAssertTrue(darkOnly.acceptedBursts.isEmpty)
        let single = try XCTUnwrap(oneDriven.lastAccepted)
        XCTAssertEqual(single.agreeingBlocks, 1)
        XCTAssertEqual(single.agreeingSlots, 2)
        let multiple = try XCTUnwrap(twoDriven.lastAccepted)
        XCTAssertEqual(multiple.agreeingBlocks, 2)
        XCTAssertEqual(multiple.agreeingSlots, 4)
        XCTAssertEqual(multiple.breathsPerMinute, 12, accuracy: 0.001)
        let remaining = try XCTUnwrap(interrupted.lastAccepted)
        XCTAssertEqual(remaining.agreeingBlocks, 1)
        XCTAssertEqual(remaining.agreeingSlots, 2)
        XCTAssertEqual(interrupted.resetCounters.channelOrConfigChangeResets, 1)
    }

    func testV20RawRoutingAndAcquisitionChangesCannotStitchWindows() throws {
        // The block marker and writer's header fallback route are separate.
        XCTAssertEqual(opticalFixture(0).fourthBlockFallbackMarkerRaw, false)
        XCTAssertEqual(opticalFixture(0, fourthBlockFlags: 1).fourthBlockFallbackMarkerRaw, true)
        XCTAssertEqual(opticalFixture(0, fourthBlockFlags: 0x80).fourthBlockFallbackMarkerRaw, false)

        XCTAssertFalse(opticalFixture(0, fourthBlockFlags: 1).writerFallbackRouteRaw)
        XCTAssertTrue(opticalFixture(0, headerFlags: 0x81).writerFallbackRouteRaw)
        for field in 0..<5 {
            var pulse = V20MultiChannelPulseEvidence()
            var respiration = V20OpticalRespiratoryEvidence()
            for i in UInt32(0)..<40 {
                let changed = i >= 6
                let afe: UInt8 = changed && field == 0 ? 4 : 0
                let collection: UInt8 = changed && field == 1 ? 1 : 0
                let marker: UInt8 = changed && field == 2 ? 1 : (changed && field == 3 ? 0x80 : 0)
                let headerFlags = changed && field == 4 ? 0x81 : 0x80
                if i < 12 {
                    pulse.ingest(opticalFixture(i, afe: afe, collection: collection,
                                               fourthBlockFlags: marker, headerFlags: headerFlags))
                }
                respiration.ingest(opticalFixture(i, respiratoryModulation: true,
                                                afe: afe, collection: collection,
                                                fourthBlockFlags: marker, headerFlags: headerFlags))
            }
            XCTAssertEqual(pulse.attemptedWindows, 1)
            XCTAssertNil(pulse.lastAccepted)
            XCTAssertEqual(respiration.attemptedWindows, 1)
            XCTAssertEqual(respiration.resetCounters.channelOrConfigChangeResets, 1)
            if field < 2 {
                XCTAssertTrue(respiration.acceptedBursts.isEmpty)
            } else {
                // Only the unchanged first block can still supply a
                // research respiratory candidate; never borrow block 3.
                let candidate = try XCTUnwrap(respiration.lastAccepted)
                XCTAssertEqual(candidate.agreeingBlocks, 1)
                XCTAssertEqual(candidate.agreeingSlots, 2)
            }
        }
        var stablePulse = V20MultiChannelPulseEvidence()
        var stableRespiration = V20OpticalRespiratoryEvidence()
        for i in UInt32(0)..<40 {
            if i < 12 {
                stablePulse.ingest(opticalFixture(i, afe: 4, collection: 1, fourthBlockFlags: 1))
            }
            stableRespiration.ingest(opticalFixture(i, respiratoryModulation: true,
                afe: 4, collection: 1, fourthBlockFlags: 1))
        }
        XCTAssertEqual(stablePulse.lastAccepted?.agreeingBlocks, 2)
        XCTAssertEqual(stableRespiration.lastAccepted?.agreeingBlocks, 2)
        XCTAssertEqual(stableRespiration.resetCounters.channelOrConfigChangeResets, 0)
    }

    func testV20CleanDrivenChannelRejectsDarkOnlyWithoutDroppingSamples() {
        let record = opticalFixture(0)
        XCTAssertTrue(record.hasCleanDriven25HzChannel)
        let blocks = record.blocks.map { block in
            Gen5V20Record.Block(sourceA: block.sourceA, driveA: 0,
                sourceB: block.sourceB, driveB: 0, detectorA: block.detectorA,
                detectorB: block.detectorB, flags: block.flags)
        }
        let dark = Gen5V20Record(header: record.header, rawBody: record.rawBody,
            sampleRateHz: record.sampleRateHz, blocks: blocks,
            afePeripheral: record.afePeripheral,
            collectionConfiguration: record.collectionConfiguration, padding: record.padding)
        XCTAssertFalse(dark.hasCleanDriven25HzChannel)
        var quality = Gen5V20DrainQuality()
        quality.record(dark)
        XCTAssertEqual(quality.darkActiveBlocks, 2)
        XCTAssertEqual(quality.declaredSamples, 100)
    }

    func testLivePulseVerificationPublishesBoundedSummaryAndClearsOnMalformedInput() throws {
        var verifier = V20MultiChannelPulseEvidence()
        var diagnostics = RawPipelineDiagnostics()
        for i in UInt32(0)..<12 {
            let frame = opticalFixture(i)
            verifier.ingest(frame)
            diagnostics.recordLiveOptical(frame, pulse: verifier)
        }
        let pulse = try XCTUnwrap(diagnostics.liveOpticalEvidence?.pulseVerification)
        XCTAssertEqual(pulse.attemptedWindows, 1)
        XCTAssertEqual(pulse.acceptedWindows, 1)
        XCTAssertEqual(pulse.lastAccepted?.endUnix, 1_800_000_011)
        XCTAssertEqual(pulse.lastAccepted?.agreeingBlocks, 2)
        XCTAssertEqual(try JSONDecoder().decode(RawPipelineDiagnostics.self,
            from: JSONEncoder().encode(diagnostics)).liveOpticalEvidence?.pulseVerification, pulse)
        verifier.interruptLiveStream()
        diagnostics.recordLiveOpticalInterruption(verifier)
        XCTAssertNil(diagnostics.liveOpticalEvidence?.pulseVerification?.lastAccepted)
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.pulseVerification?.acceptedWindows, 1)
        for i in UInt32(12)..<23 {
            verifier.ingest(opticalFixture(i))
        }
        XCTAssertNil(verifier.lastAccepted)
        verifier.ingest(opticalFixture(23))
        XCTAssertEqual(verifier.acceptedWindows, 2)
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

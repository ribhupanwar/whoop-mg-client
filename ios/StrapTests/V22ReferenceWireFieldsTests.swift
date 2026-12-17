import XCTest
@testable import Strap

final class V22ReferenceWireFieldsTests: XCTestCase {
    private func frame(_ tag: UInt8, subversion: UInt8 = 0) -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: 176)
        inner[0] = 47; inner[1] = 22; inner[13] = tag; inner[14] = subversion
        put32(1_796_000_000, at: 7, in: &inner)
        return inner
    }

    private func put16(_ value: UInt16, at i: Int, in bytes: inout [UInt8]) {
        bytes[i] = UInt8(truncatingIfNeeded: value)
        bytes[i + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    private func put32(_ value: UInt32, at i: Int, in bytes: inout [UInt8]) {
        put16(UInt16(truncatingIfNeeded: value), at: i, in: &bytes)
        put16(UInt16(truncatingIfNeeded: value >> 16), at: i + 2, in: &bytes)
    }

    func testWideTagsKeepDistinctWriterFootprintsAndRawContradictions() throws {
        for tag: UInt8 in [1, 2, 4] {
            var bytes = frame(tag)
            put32(0xFEDCBA98, at: 15, in: &bytes)
            put16(0x8000, at: 19, in: &bytes)
            put16(0x7FFF, at: 115, in: &bytes)
            for i in 0..<5 { put32(UInt32(0x80000000 + i), at: 117 + 4 * i, in: &bytes) }
            for i in 0..<3 { put16(UInt16(0xA100 + i), at: 137 + 2 * i, in: &bytes) }
            bytes[143] = 0x5A; bytes[144] = 0xA5
            bytes[145] = 255; bytes[146] = 254
            for i in 0..<4 { put16(UInt16(0xB200 + i), at: 147 + 2 * i, in: &bytes) }
            put16(0xA101, at: 159, in: &bytes)
            bytes[161] = 0xBE; bytes[162] = 0xEF
            bytes[163] = 0xED; bytes[175] = 0xCC
            guard case .wide(let fields)? = V22ReferenceWireFields.inspect(bytes) else {
                return XCTFail("Missing wide reference fields")
            }
            XCTAssertEqual(fields.tag, tag)
            XCTAssertEqual(fields.anchorBits, 0xFEDCBA98)
            XCTAssertEqual(fields.deltasRaw.count, 49)
            XCTAssertEqual(fields.deltasRaw.first, Int16.min)
            XCTAssertEqual(fields.deltasRaw.last, Int16.max)
            XCTAssertEqual(fields.signalWordsRaw, (0..<5).map { UInt32(0x80000000 + $0) })
            XCTAssertEqual(fields.metadataWordsRaw, [0xA100, 0xA101, 0xA102])
            XCTAssertEqual(fields.flagBytesRaw, [0x5A, 0xA5])
            XCTAssertEqual(fields.unwrittenTail.count, tag == 1 ? 31 : (tag == 2 ? 17 : 12))
            XCTAssertEqual(fields.unwrittenTail.last, 0xCC)
            XCTAssertEqual(Gen5V22Record.decode(bytes)?.referenceWriterWireFields, .wide(fields))
            if tag == 1 {
                XCTAssertNil(fields.extra)
                XCTAssertEqual(fields.unwrittenTail.first, 255)
            } else {
                XCTAssertEqual(fields.extra?.cappedBytesRaw, [255, 254])
                XCTAssertEqual(fields.extra?.convertedHalfwordsRaw, [0xB200, 0xB201, 0xB202, 0xB203])
                XCTAssertEqual(fields.extra?.zeroWritesMatch, true)
                bytes[158] = 1
                guard case .wide(let changed)? = V22ReferenceWireFields.inspect(bytes) else { return XCTFail("Lost contradictory evidence") }
                XCTAssertEqual(changed.extra?.zeroWritesMatch, false)
            }
            if tag == 4 {
                XCTAssertEqual(fields.tag4?.repeatedWordsMatch, true)
                XCTAssertEqual(fields.tag4?.suffixByteRaw, 0xED)
                XCTAssertEqual(fields.tag4?.interveningUnwrittenBytes, [0xBE, 0xEF])
                bytes[159] ^= 1
                guard case .wide(let changed)? = V22ReferenceWireFields.inspect(bytes) else { return XCTFail("Lost tag 4 evidence") }
                XCTAssertEqual(changed.tag4?.repeatedWordsMatch, false)
            } else {
                XCTAssertNil(fields.tag4)
            }
        }
    }

    func testTag5CopiesOnlyItsOwnFieldsAndRetainsOpaqueTail() throws {
        var bytes = frame(5)
        put32(0xDEADBEEF, at: 15, in: &bytes)
        put16(0x1234, at: 19, in: &bytes); put16(0x5678, at: 21, in: &bytes)
        put32(0x87654321, at: 23, in: &bytes)
        put16(0xFFFF, at: 27, in: &bytes); put16(0x8000, at: 73, in: &bytes)
        put32(0xFFFFFFFF, at: 75, in: &bytes)
        put16(0xBEEF, at: 79, in: &bytes)
        bytes[81] = 0x80; bytes[82] = 0x81; bytes[83] = 0xFE; bytes[175] = 0xFF
        guard case .embedded(let fields)? = V22ReferenceWireFields.inspect(bytes) else {
            return XCTFail("Missing embedded reference fields")
        }
        XCTAssertEqual(fields.prefixWordRaw, 0xDEADBEEF)
        XCTAssertEqual(fields.prefixHalfwordsRaw, [0x1234, 0x5678])
        XCTAssertEqual(fields.anchorBits, 0x87654321)
        XCTAssertEqual(fields.deltasRaw.count, 24)
        XCTAssertEqual(fields.deltasRaw.first, -1)
        XCTAssertEqual(fields.deltasRaw.last, Int16.min)
        XCTAssertEqual(fields.suffixWordRaw, 0xFFFFFFFF)
        XCTAssertEqual(fields.suffixHalfwordRaw, 0xBEEF)
        XCTAssertEqual(fields.flagBytesRaw, [0x80, 0x81])
        XCTAssertEqual(fields.unwrittenTail.count, 93)
        XCTAssertEqual(fields.unwrittenTail.first, 0xFE)
        XCTAssertEqual(fields.unwrittenTail.last, 0xFF)
        XCTAssertEqual(Gen5V22Record.decode(bytes)?.referenceWriterWireFields, .embedded(fields))
    }

    func testNativeReferenceRouteKeepsExistingGenericLayoutAndUnsupportedTagsOpaque() throws {
        for tag: UInt8 in [1, 2, 4, 5] {
            let bytes = frame(tag)
            let expected = try XCTUnwrap(V22ReferenceWireFields.inspect(bytes))
            var telemetry = NativeDeepTelemetry()
            XCTAssertTrue(telemetry.ingest(bytes))
            XCTAssertEqual(telemetry.tagged?.firmwareReferenceEvidence, .optical1245(expected))
            XCTAssertTrue(telemetry.tagged?.firmwareReferenceEvidence?.diagnosticSummary.contains("tag \(tag):") == true)
            XCTAssertEqual(Gen5V22Record.decode(bytes)?.taggedFields?.windows.first?.deltas.count, tag == 5 ? 24 : 49)
            XCTAssertNil(Gen5V22FirmwareStaticEvidence.decode(bytes, firmwareSHA256: "unverified"))
            XCTAssertNil(V22ReferenceWireFields.inspect(Array(bytes.dropLast())))
            XCTAssertNil(V22ReferenceWireFields.inspect(frame(tag, subversion: 1)))
            var wrong = bytes; wrong[0] = 43
            XCTAssertNil(V22ReferenceWireFields.inspect(wrong))
            wrong[0] = 47; wrong[1] = 18
            XCTAssertNil(V22ReferenceWireFields.inspect(wrong))
            XCTAssertNil(V22ReferenceWireFields.inspectBody(Array(bytes[13...]), tag: tag == 1 ? 2 : 1))
        }
        for tag: UInt8 in [0, 3, 6, 7, 8, 9, 255] {
            XCTAssertNil(V22ReferenceWireFields.inspect(frame(tag)))
        }
    }
}

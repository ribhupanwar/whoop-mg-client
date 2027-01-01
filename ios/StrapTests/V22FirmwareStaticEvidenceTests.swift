import XCTest
@testable import Strap

final class V22FirmwareStaticEvidenceTests: XCTestCase {
    private let sha = Gen5V22FirmwareStaticEvidence.pinnedSHA256

    private func fixture(_ tag: UInt8) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 0x2F; bytes[1] = 22; bytes[13] = tag
        return bytes
    }

    private func set16(_ value: UInt16, at offset: Int, in bytes: inout [UInt8]) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(value >> 8)
    }

    func testTag3KeepsUnassignedWordsOutsideDeltaArrays() throws {
        var bytes = fixture(3)
        for (start, extra): (Int, UInt16) in [(15, 0x7FFF), (67, 0x8000)] {
            set16(0xBA98, at: start, in: &bytes)
            set16(0xFEDC, at: start + 2, in: &bytes)
            set16(0x8000, at: start + 4, in: &bytes)
            for i in 1..<23 { set16(UInt16(i), at: start + 4 + 2 * i, in: &bytes) }
            set16(extra, at: start + 50, in: &bytes)
        }
        guard case .tag3(let windows) = Gen5V22FirmwareStaticEvidence.decode(bytes, firmwareSHA256: sha) else {
            return XCTFail("Missing static tag 3 view")
        }
        XCTAssertEqual(windows.map(\.anchorBits), [0xFEDCBA98, 0xFEDCBA98])
        XCTAssertEqual(windows.map { $0.deltasRaw.count }, [23, 23])
        XCTAssertEqual(windows.map { $0.deltasRaw.first }, [Int16.min, Int16.min])
        XCTAssertEqual(windows.map { $0.deltasRaw.last }, [22, 22])
        XCTAssertEqual(windows.map(\.unassignedWordRaw), [0x7FFF, 0x8000])
    }

    func testTag6RawAxesAndMetadata() throws {
        var bytes = fixture(6)
        set16(0xABCD, at: 15, in: &bytes); bytes[17] = 0xEF
        for (start, value): (Int, UInt16) in [(18, 0x8000), (68, 0x7FFF), (118, 0xFFFC)] {
            for i in 0..<25 { set16(value, at: start + 2 * i, in: &bytes) }
        }
        bytes.replaceSubrange(168..<176, with: [1, 2, 3, 4, 0xCD, 0xAB, 0xBE, 0xEF])
        guard case .tag6(let fields) = Gen5V22FirmwareStaticEvidence.decode(bytes, firmwareSHA256: sha) else {
            return XCTFail("Missing static tag 6 view")
        }
        XCTAssertEqual(fields.prefixWordRaw, 0xABCD)
        XCTAssertEqual(fields.prefixByteRaw, 0xEF)
        XCTAssertEqual(fields.axesRaw, [[Int16](repeating: .min, count: 25),
                                        [Int16](repeating: .max, count: 25),
                                        [Int16](repeating: -4, count: 25)])
        XCTAssertEqual(fields.axisCounterBytesRaw, [1, 2, 3])
        XCTAssertEqual(fields.suffixByteRaw, 4)
        XCTAssertEqual(fields.suffixWordRaw, 0xABCD)
        XCTAssertEqual(fields.opaqueTail, [0xBE, 0xEF])
    }

    func testTag6ReferencePedometerLabelsAndCadenceZeroExtension() throws {
        for raw: UInt8 in [0, 1, 2, 3, 255] {
            var bytes = fixture(6)
            set16(0x1234, at: 15, in: &bytes)
            bytes[17] = raw
            set16(80, at: 172, in: &bytes)
            guard case .tag6(let fields) = Gen5V22FirmwareStaticEvidence.decode(bytes, firmwareSHA256: sha) else {
                return XCTFail("Missing reference tag 6")
            }
            XCTAssertEqual(fields.hardwareStepCountRaw, 0x1234)
            XCTAssertEqual(fields.activityClassRaw, raw)
            XCTAssertEqual(fields.cadenceRegisterRaw, 80)
            let expected = [UInt8(0): "unknown", UInt8(1): "walk", UInt8(2): "run"][raw] ?? "reserved"
            XCTAssertEqual(fields.activityClassReferenceLabel, expected)
            XCTAssertTrue(Gen5V22FirmwareStaticEvidence.tag6(fields).diagnosticSummary.contains("cadence register 80"))
        }
        var bytes = fixture(6)
        set16(0x1234, at: 172, in: &bytes)
        guard case .tag6(let fields) = Gen5V22FirmwareStaticEvidence.decode(bytes, firmwareSHA256: sha) else {
            return XCTFail("Missing reference tag 6")
        }
        XCTAssertEqual(fields.suffixWordRaw, 0x1234)
        XCTAssertNil(fields.cadenceRegisterRaw)
        XCTAssertTrue(Gen5V22FirmwareStaticEvidence.tag6(fields).diagnosticSummary.contains("word mismatch"))
    }

    func testNativeIngestionPreservesBothTag3InterpretationsAndClearsUnknownLayout() throws {
        var bytes = fixture(3)
        set16(0x7FFF, at: 65, in: &bytes)
        set16(0x8000, at: 117, in: &bytes)
        bytes[7] = 2
        var deep = NativeDeepTelemetry()
        XCTAssertTrue(deep.ingest(bytes))
        let generic = try XCTUnwrap(Gen5V22Record.decode(bytes)?.taggedFields)
        // The integrated writer-backed decoder now keeps the final raw word
        // outside the 23 written deltas. A rail-valued trailing word must not
        // create an extra reconstructed sample or mark the waveform ambiguous.
        XCTAssertEqual(generic.windows.map { $0.deltas.count }, [23, 23])
        XCTAssertEqual(generic.windows.map { $0.approximateCodes.count }, [24, 24])
        XCTAssertEqual(generic.windows.compactMap(\.unassignedTrailingWordRaw), [0x7FFF, 0x8000])
        XCTAssertTrue(generic.windows.allSatisfy { $0.firstAmbiguousIndex == nil })
        let evidence = try XCTUnwrap(deep.tagged?.firmwareReferenceEvidence)
        guard case .tag3(let windows) = evidence else { return XCTFail("Missing native tag 3 evidence") }
        XCTAssertEqual(windows.map { $0.deltasRaw.count }, [23, 23])
        XCTAssertEqual(windows.map(\.unassignedWordRaw), [0x7FFF, 0x8000])
        XCTAssertTrue(evidence.diagnosticSummary.contains("23+23"))
        XCTAssertEqual(deep.v22Frames, 1)

        var older = fixture(6)
        older[7] = 1
        XCTAssertTrue(deep.ingest(older))
        XCTAssertEqual(deep.tagged?.firmwareReferenceEvidence, evidence)
        bytes[7] = 3; bytes[14] = 1
        XCTAssertTrue(deep.ingest(bytes))
        XCTAssertNil(deep.tagged?.firmwareReferenceEvidence)
        XCTAssertEqual(deep.unknownV22Frames, 1)
    }

    func testNativeTag6ComparisonUsesRawSamplesWithoutReplacingMotionScale() throws {
        var bytes = fixture(6)
        set16(0xFFFC, at: 18, in: &bytes)
        bytes.replaceSubrange(168..<176, with: [4, 5, 6, 7, 8, 9, 10, 11])
        var deep = NativeDeepTelemetry()
        XCTAssertTrue(deep.ingest(bytes))
        let evidence = try XCTUnwrap(deep.tagged?.firmwareReferenceEvidence)
        guard case .tag6(let fields) = evidence else { return XCTFail("Missing native tag 6 evidence") }
        XCTAssertEqual(fields.axesRaw.map(\.count), [25, 25, 25])
        XCTAssertEqual(fields.axesRaw[0][0], -4)
        XCTAssertEqual(fields.axisCounterBytesRaw, [4, 5, 6])
        XCTAssertEqual(fields.opaqueTail, [10, 11])
        XCTAssertEqual(deep.tagged?.accelSamplesPerAxis, 25)
        XCTAssertTrue(evidence.diagnosticSummary.contains("4/5/6"))
        XCTAssertEqual(deep.v22Frames, 1)
    }

    func testReferenceComparisonCompatibilityNamesShareOneValue() throws {
        for tag: UInt8 in [1, 2, 3, 4, 5, 6, 8, 9] {
            let bytes = fixture(tag)
            XCTAssertEqual(Gen5V22FirmwareStaticEvidence.compareRawLayout(bytes),
                           Gen5V22FirmwareStaticEvidence.compareToReference(bytes))
        }
        var deep = NativeDeepTelemetry()
        XCTAssertTrue(deep.ingest(fixture(3)))
        XCTAssertNotNil(deep.tagged?.writerComparison)
        XCTAssertEqual(deep.tagged?.writerComparison, deep.tagged?.firmwareReferenceEvidence)
    }

    func testRejectsUnknownProvenanceAndLayout() {
        for tag: UInt8 in [3, 6] {
            var bytes = fixture(tag)
            XCTAssertNil(Gen5V22FirmwareStaticEvidence.decode(bytes, firmwareSHA256: ""))
            XCTAssertNil(Gen5V22FirmwareStaticEvidence.decode(Array(bytes.dropLast()), firmwareSHA256: sha))
            bytes[14] = 1
            XCTAssertNil(Gen5V22FirmwareStaticEvidence.decode(bytes, firmwareSHA256: sha))
            bytes[14] = 0; bytes[1] = 18
            XCTAssertNil(Gen5V22FirmwareStaticEvidence.decode(bytes, firmwareSHA256: sha))
        }
        XCTAssertNil(Gen5V22FirmwareStaticEvidence.decode(fixture(9), firmwareSHA256: sha))
    }
}

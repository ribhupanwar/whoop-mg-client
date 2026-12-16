import XCTest
@testable import Strap

final class Gen5V26Tests: XCTestCase {
    func testValidWaveformIsNotHeartRateOrRR() {
        var bytes = [UInt8](repeating: 0, count: 76)
        bytes[0] = 0x2F
        bytes[1] = 26
        bytes[3] = 42
        bytes[7] = 100
        bytes[19] = 0xFF
        bytes[20] = 0xFF
        let waveform = Gen5V26Record.decode(bytes)
        XCTAssertEqual(waveform?.header.recordIndex, 42)
        XCTAssertEqual(waveform?.opticalDeltas.count, 24)
        XCTAssertEqual(waveform?.opticalDeltas.first, -1)
        XCTAssertNil(V18Decoder.decode(bytes))
    }

    func testV26WriterBoundsAndQualifiedCoverage() throws {
        var bytes = [UInt8](repeating: 0, count: 76)
        bytes[0] = 0x2F; bytes[1] = 26; bytes[2] = 0x80; bytes[74] = 1
        bytes[15] = 100
        for i in 0..<24 { bytes[19 + 2*i] = 1 }
        let good = try XCTUnwrap(Gen5V26Record.decode(bytes))
        XCTAssertTrue(good.isClean25HzWaveform)
        XCTAssertTrue(good.writerStateFieldCompatible)
        XCTAssertEqual(good.reconstruction.unambiguousPrefixCount, 25)
        var bad = bytes
        bad[74] = 0
        XCTAssertFalse(try XCTUnwrap(Gen5V26Record.decode(bad)).isClean25HzWaveform)
        bad = bytes; bad[2] = 0
        XCTAssertFalse(try XCTUnwrap(Gen5V26Record.decode(bad)).isClean25HzWaveform)
        bad = bytes
        bad.replaceSubrange(19..<67, with: [UInt8](repeating: 0, count: 48))
        XCTAssertFalse(try XCTUnwrap(Gen5V26Record.decode(bad)).isClean25HzWaveform)
        bad = bytes; bad.replaceSubrange(15..<19, with: [255, 255, 7, 0])
        let rail = try XCTUnwrap(Gen5V26Record.decode(bad))
        XCTAssertEqual(rail.reconstruction.railCodeCount, 1)
        XCTAssertEqual(rail.reconstruction.outOfRangeCount, 24)
        XCTAssertFalse(rail.isClean25HzWaveform)
        for value: UInt16 in [0x8000, 0x7FFF] {
            bad = bytes
            bad[29] = UInt8(truncatingIfNeeded: value); bad[30] = UInt8(value >> 8)
            let clipped = try XCTUnwrap(Gen5V26Record.decode(bad))
            XCTAssertEqual(clipped.opticalDeltas.count, 24)
            XCTAssertEqual(clipped.reconstruction.codes.count, 25)
            XCTAssertEqual(clipped.reconstruction.unambiguousPrefixCount, 6)
            XCTAssertFalse(clipped.isClean25HzWaveform)
            let diagnostic = NativeDeepTelemetry.PIP(clipped)
            XCTAssertFalse(diagnostic.clean25HzWaveform)
            XCTAssertEqual(diagnostic.unambiguousPrefixCount, 6)
        }
        bad = bytes; bad[73] = 4; bad[75] = 0xAA
        let retained = try XCTUnwrap(Gen5V26Record.decode(bad))
        XCTAssertFalse(retained.writerStateFieldCompatible)
        XCTAssertEqual(NativeDeepTelemetry.PIP(retained).alignedTailByte, 0xAA)
    }

    func testTruncatedAndWrongVersionRejected() {
        var bytes = [UInt8](repeating: 0, count: 76)
        bytes[0] = 0x2F
        bytes[1] = 26
        XCTAssertNil(Gen5V26Record.decode(Array(bytes.dropLast())))
        bytes[1] = 18
        XCTAssertNil(Gen5V26Record.decode(bytes))
    }

    func testTwentyBitNegativeAnchorSignExtendsToParityWithPython() throws {
        var bytes = [UInt8](repeating: 0, count: 76)
        bytes[0] = 0x2F
        bytes[1] = 26
        // 20-bit signed -16 = 0x000FFFF0 in little-endian at offset 15..18
        bytes[15] = 0xF0
        bytes[16] = 0xFF
        bytes[17] = 0x0F
        bytes[18] = 0x00

        let waveform = try XCTUnwrap(Gen5V26Record.decode(bytes))
        XCTAssertEqual(waveform.firstSampleADC, -16)
        XCTAssertEqual(waveform.reconstruction.codes.first, -16)
        XCTAssertEqual(waveform.reconstruction.outOfRangeCount, 0)
    }

    func testV26AnchorWireEncodingsAndInvalidUpperBits() throws {
        var bytes = [UInt8](repeating: 0, count: 76)
        bytes[0] = 0x2F
        bytes[1] = 26
        let valid: [(UInt32, Int32)] = [
            (0x00059271, 0x59271), (0x0007FFFF, 524287),
            (0x00080000, -524288), (0x000FFFFF, -1),
            (0xFFF80000, -524288), (0xFFFFFFFF, -1),
            (0xFFFF9A7E, -25986), (0xFFFF9AA8, -25944),
            (0xFFFF9C52, -25518)
        ]
        for (raw, expected) in valid {
            for i in 0..<4 { bytes[15 + i] = UInt8(truncatingIfNeeded: raw >> (8 * i)) }
            XCTAssertEqual(try XCTUnwrap(Gen5V26Record.decode(bytes)).firstSampleADC, expected)
        }
        for raw: UInt32 in [0x00100005, 0x00200000, 0x7FF00000, 0xFFF00000, 0xFFF7FFFF] {
            for i in 0..<4 { bytes[15 + i] = UInt8(truncatingIfNeeded: raw >> (8 * i)) }
            XCTAssertNil(Gen5V26Record.decode(bytes))
        }
    }
}

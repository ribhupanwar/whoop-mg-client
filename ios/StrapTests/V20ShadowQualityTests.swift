import XCTest
@testable import Strap

final class V20ShadowQualityTests: XCTestCase {
    /// Byte-identical synthetic fixture generator to tests/test_v20_shadow_quality.py.
    private func fixture(_ route: UInt8, _ variant: String = "duplicate",
                         _ tail: UInt8 = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 2128)
        bytes[0] = route
        bytes[1] = 20
        bytes[13] = 4
        bytes[15] = 25
        func u16(_ offset: Int, _ value: UInt16) {
            bytes[offset] = UInt8(truncatingIfNeeded: value)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        }
        func u32(_ offset: Int, _ value: UInt32) {
            u16(offset, UInt16(truncatingIfNeeded: value))
            u16(offset + 2, UInt16(truncatingIfNeeded: value >> 16))
        }
        for index in [0, 4] {
            let start = 17 + index * 422
            bytes[start + 1] = 25
            bytes[start + 2] = 1
            let drive: UInt16 = variant == "all_dark" ? 0 :
                (variant == "distinct" && index == 4 ? 200 : 100)
            u16(start + 3, drive)
            bytes[start + 5] = 2
            for offset in [start + 8, start + 15] {
                bytes[offset] = 3
                u32(offset + 1, 32)
            }
            var samples = (0..<25).map { UInt32(10000 + ($0 % 20) * 50) }
            if index == 4 {
                if variant == "rail" { samples[3] = 524287 }
                if variant == "bad_container" { samples[3] = 524288 }
                if variant == "flatline" { samples = [UInt32](repeating: 10000, count: 25) }
            }
            for offset in [start + 22, start + 222] {
                for (j, value) in samples.enumerated() { u32(offset + j * 4, value) }
            }
        }
        bytes[2127] = tail
        return bytes
    }

    func testMatchedLiveAndHistoricalDecoderControls() throws {
        // Same sixteen route / fixture pairs, expectations and thresholds as Python.
        let cases: [(String, UInt8, Bool, Bool, Int, Int, Int)] = [
            ("duplicate", 0, true, true, 2, 4, 1),
            ("duplicate", 1, true, false, 2, 4, 1),
            ("duplicate", 255, true, false, 2, 4, 1),
            ("distinct", 0, true, true, 2, 4, 2),
            ("rail", 0, false, false, 1, 2, 1),
            ("bad_container", 0, true, true, 1, 2, 1),
            ("flatline", 0, false, false, 1, 2, 1),
            ("all_dark", 0, false, false, 0, 0, 0)
        ]
        for route in [UInt8(0x2B), 0x2F] {
            for (variant, tail, old, new, blocks, slots, signatures) in cases {
                let bytes = fixture(route, variant, tail)
                let record = try XCTUnwrap(route == 0x2B
                    ? Gen5V20Record.decodeLive(bytes) : Gen5V20Record.decode(bytes))
                XCTAssertNil(route == 0x2B
                    ? Gen5V20Record.decode(bytes) : Gen5V20Record.decodeLive(bytes))
                var before = Gen5V20DrainQuality()
                before.record(record)
                let report = V20ShadowQuality.assess(record)
                XCTAssertEqual(record.padding, tail)
                XCTAssertEqual(record.rawBody, Array(bytes[13...]))
                XCTAssertEqual(report.tailProvenance, tail == 0 ? .observedZeroTail : .unverifiedNonzeroTail)
                XCTAssertEqual(report.structurallyClean25Hz, old)
                XCTAssertEqual(report.observedTailCompatibleClean25Hz, new)
                XCTAssertEqual(report.cleanDrivenBlocks, blocks)
                XCTAssertEqual(report.cleanDrivenSlots, slots)
                XCTAssertEqual(report.uniqueCleanObservationalSignatures, signatures)
                var after = Gen5V20DrainQuality()
                after.record(record)
                XCTAssertEqual(before, after)
            }
        }
    }

    func testSequenceInactiveEmitterAndTailDoNotCreateSignatures() throws {
        var bytes = fixture(0x2F)
        bytes[3] = 255; bytes[4] = 255; bytes[5] = 255; bytes[6] = 255
        bytes[2127] = 255
        bytes[17 + 4 * 422 + 5] = 42 // source B with drive B zero
        let record = try XCTUnwrap(Gen5V20Record.decode(bytes))
        let report = V20ShadowQuality.assess(record)
        XCTAssertEqual(report.uniqueCleanObservationalSignatures, 1)
        XCTAssertFalse(report.observedTailCompatibleClean25Hz)
    }

    func testNon25HzAndMalformedRecordsRemainUnqualified() throws {
        var bytes = fixture(0x2F)
        bytes[15] = 50
        let report = V20ShadowQuality.assess(try XCTUnwrap(Gen5V20Record.decode(bytes)))
        XCTAssertFalse(report.structurallyClean25Hz)
        XCTAssertFalse(report.observedTailCompatibleClean25Hz)
        XCTAssertEqual(report.cleanDrivenSlots, 0)
        XCTAssertEqual(report.uniqueCleanObservationalSignatures, 0)
        bytes[18] = 51
        XCTAssertNil(Gen5V20Record.decode(bytes))
        XCTAssertNil(Gen5V20Record.decode(Array(fixture(0x2F).dropLast())))
    }
}

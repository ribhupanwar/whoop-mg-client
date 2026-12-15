import XCTest
@testable import Strap

final class V22ReferenceOpticalCoverageTests: XCTestCase {
    private func frame(_ tag: UInt8, subversion: UInt8 = 0) -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: 176)
        inner[0] = 0x2F; inner[1] = 22; inner[13] = tag; inner[14] = subversion
        return inner
    }

    private func put16(_ value: UInt16, at offset: Int, in inner: inout [UInt8]) {
        inner[offset] = UInt8(truncatingIfNeeded: value)
        inner[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    private func put32(_ value: UInt32, at offset: Int, in inner: inout [UInt8]) {
        put16(UInt16(truncatingIfNeeded: value), at: offset, in: &inner)
        put16(UInt16(truncatingIfNeeded: value >> 16), at: offset + 2, in: &inner)
    }

    func testAllReferenceStatusOffsetsAndBitSlices() throws {
        for tag: UInt8 in [1, 2, 3, 4] {
            for code: UInt32 in 0...3 {
                var inner = frame(tag)
                let word = (code << 29) | 0x9ABC1234
                put32(word, at: tag == 3 ? 119 : 117, in: &inner)
                let value = try XCTUnwrap(V22ReferenceOpticalCoverage.inspect(inner))
                XCTAssertEqual(value.statusWordRaw, word)
                XCTAssertEqual(value.statusCodeRaw, UInt8(code))
                XCTAssertEqual(value.writtenPositions, tag == 3 ? [24, 24] : [50])
                XCTAssertEqual(value.unambiguousPrefixPositions, value.writtenPositions)
            }
        }
    }

    func testTag3UnwrittenRailsDoNotReduceWriterPrefix() throws {
        var inner = frame(3)
        put16(0x8000, at: 65, in: &inner)
        put16(0x7FFF, at: 117, in: &inner)
        var value = try XCTUnwrap(V22ReferenceOpticalCoverage.inspect(inner))
        XCTAssertEqual(value.unwrittenWordsRaw, [0x8000, 0x7FFF])
        XCTAssertEqual(value.unambiguousPrefixPositions, [24, 24])
        XCTAssertEqual(value.ambiguousWindows, 0)
        put16(0x7FFF, at: 19, in: &inner)
        put16(0x8000, at: 115, in: &inner)
        value = try XCTUnwrap(V22ReferenceOpticalCoverage.inspect(inner))
        XCTAssertEqual(value.unambiguousPrefixPositions, [1, 23])
        XCTAssertEqual(value.ambiguousWindows, 2)
    }

    func testBoundedPerTagCoverageAndUnsupportedShapes() throws {
        var coverage = V22ReferenceOpticalCoverage()
        var first = frame(1)
        put32(0x60000000, at: 117, in: &first)
        put16(0x8000, at: 115, in: &first)
        coverage.record(first)
        coverage.record(frame(3))
        coverage.record(first)
        coverage.record(frame(5))
        coverage.record(frame(9))
        coverage.record(frame(2, subversion: 1))
        coverage.record(Array(first.dropLast()))
        var wrongType = first; wrongType[0] = 0x2B
        coverage.record(wrongType)
        XCTAssertEqual(coverage.observations, 3)
        XCTAssertEqual(coverage.writtenPositions, 148)
        XCTAssertEqual(coverage.unambiguousPrefixPositions, 146)
        XCTAssertEqual(coverage.ambiguousWindows, 2)
        XCTAssertEqual(coverage.byTag[1]?.statusCodeCounts, [3: 2])
        XCTAssertEqual(coverage.byTag[3]?.statusCodeCounts, [0: 1])
        XCTAssertEqual(Set(coverage.byTag.keys), [1, 3])
    }
}

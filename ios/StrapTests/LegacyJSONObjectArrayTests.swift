import Foundation
import XCTest
@testable import Strap

final class LegacyJSONObjectArrayTests: XCTestCase {
    private struct Row: Codable, Equatable {
        let n: Int
        let s: String
        let array: [Int]
    }

    func testChunkBoundariesAndEscapedStrings() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let rows = (0..<2000).map { Row(n: $0, s: "{],\\\"hi\u{1F600}", array: [1, 2, 3]) }
        try JSONEncoder().encode(rows).write(to: url)
        for size in [1, 7, 4096, 65536] {
            var found: [Row] = []
            try LegacyJSONObjectArray.read(url, chunkBytes: size) {
                found.append(try JSONDecoder().decode(Row.self, from: $0))
            }
            XCTAssertEqual(found, rows)
        }
    }

    func testMalformedOuterArraysAndSizeLimitFailClosed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        for invalid in ["[{},]", "[{}", "[{} {}]", "[{}]{}", "", "{\"x\":1}", "[{\"x\":1]]", "[1]"] {
            try Data(invalid.utf8).write(to: url)
            XCTAssertThrowsError(try LegacyJSONObjectArray.read(url, chunkBytes: 1) { _ in })
        }
        let valid = try JSONEncoder().encode([Row(n: 0, s: "too large", array: [])])
        try valid.write(to: url)
        XCTAssertThrowsError(try LegacyJSONObjectArray.read(url, maximumRecordBytes: 8) { _ in
            XCTFail("Oversized record must not be delivered")
        })
        XCTAssertEqual(try Data(contentsOf: url), valid)
    }

    func testEmptyArrayAndUTF8BOM() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try (Data([0xEF, 0xBB, 0xBF]) + Data(" [ ] \n".utf8)).write(to: url)
        try LegacyJSONObjectArray.read(url, chunkBytes: 1) { _ in XCTFail("Unexpected record") }
    }
}

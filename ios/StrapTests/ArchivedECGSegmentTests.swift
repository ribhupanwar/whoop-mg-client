import XCTest
@testable import Strap

final class ArchivedECGSegmentTests: XCTestCase {
    private func filteredFrame() -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 228)
        frame[0] = 0x2F
        frame[1] = 17
        frame[3] = 10
        frame.replaceSubrange(7..<13, with: [0x00, 0xF1, 0x53, 0x65, 0x34, 0x12])
        frame[24] = 2
        frame.replaceSubrange(26..<30, with: [0x01, 0, 0xFF, 0xFF])
        return frame
    }

    func testExportsExactArchivedFrameAndUncalibratedSignedSamples() throws {
        let frame = filteredFrame()
        let segment = try XCTUnwrap(ArchivedECGSegment(inner: frame))
        XCTAssertEqual(segment.id.seconds, 1_700_000_000)
        XCTAssertEqual(segment.id.subseconds, 0x1234)
        XCTAssertEqual(segment.samples, [1, -1])
        let export = try XCTUnwrap(JSONSerialization.jsonObject(with: segment.exportData()) as? [String: Any])
        XCTAssertEqual(export["sampleUnits"] as? String, "uncalibrated native codes")
        XCTAssertEqual(export["archivedInnerBase64"] as? String, Data(frame).base64EncodedString())
    }

    func testRawAndFilteredSamplesRemainDifferentRevisions() throws {
        var raw = [UInt8](repeating: 0, count: 1572)
        raw[0] = 0x2B
        raw[1] = 16
        raw[24] = 1
        raw.replaceSubrange(26..<29, with: [0x03, 0xFF, 0xFE])
        let segment = try XCTUnwrap(ArchivedECGSegment(inner: raw))
        XCTAssertEqual(segment.id.revision, 16)
        XCTAssertEqual(segment.samples, [-2])
        XCTAssertEqual(segment.captureLabel, "Band live capture")
        raw[24] = 0
        XCTAssertNil(ArchivedECGSegment(inner: raw))
    }

    func testArchiveQueryIsReadOnlyAndScopedToDevice() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: url.path + suffix)
            }
        }
        let archive = try HistoryDatabase(url: url)
        try archive.commitRevisionEvidence(source: "band-a", frames: [filteredFrame()])
        XCTAssertEqual(try ArchivedECGSegment.latest(in: url, source: "band-a").map(\.samples), [[1, -1]])
        XCTAssertTrue(try ArchivedECGSegment.latest(in: url, source: "band-b").isEmpty)
    }
}

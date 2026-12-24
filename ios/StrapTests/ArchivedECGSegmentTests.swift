import XCTest
@testable import Strap

final class ArchivedECGSegmentTests: XCTestCase {
    private func filteredFrame(seconds: UInt32 = 1_700_000_000,
                               sequence: UInt32 = 10,
                               samples: [Int16] = [1, -1],
                               stateBits: UInt8 = 0x08,
                               classifierState: UInt8 = 0,
                               progress: UInt8 = 0,
                               flagsRaw: UInt8 = 0) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 228)
        frame[0] = 0x2F
        frame[1] = 17
        frame[3] = UInt8(sequence & 0xFF)
        frame[4] = UInt8((sequence >> 8) & 0xFF)
        frame[7] = UInt8(seconds & 0xFF)
        frame[8] = UInt8((seconds >> 8) & 0xFF)
        frame[9] = UInt8((seconds >> 16) & 0xFF)
        frame[10] = UInt8((seconds >> 24) & 0xFF)
        frame[11] = 0x34
        frame[12] = 0x12
        frame[14] = stateBits
        frame[16] = classifierState
        frame[17] = progress
        frame[18] = flagsRaw
        frame[24] = UInt8(samples.count)
        for (idx, value) in samples.enumerated() {
            let word = UInt16(bitPattern: value)
            frame[26 + 2 * idx] = UInt8(word & 0xFF)
            frame[26 + 2 * idx + 1] = UInt8(word >> 8)
        }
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
        XCTAssertEqual(export["wireSignalShape"] as? String, "varying")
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
        let loaded = try ArchivedECGSegment.latest(in: url, source: "band-a")
        XCTAssertEqual(loaded.map(\.samples), [[1, -1]])
        XCTAssertEqual(loaded.first?.source, "band-a")
        XCTAssertTrue(try ArchivedECGSegment.latest(in: url, source: "band-b").isEmpty)
    }

    func testSessionGroupingPreservesGapsDevicesRevisionsAndLifecycleStates() throws {
        let f1 = try XCTUnwrap(ArchivedECGSegment(inner: filteredFrame(seconds: 1000, sequence: 1, samples: [4, 4]), source: "band-a"))
        let f2 = try XCTUnwrap(ArchivedECGSegment(inner: filteredFrame(seconds: 1001, sequence: 2, samples: [1, 3], classifierState: 2, progress: 100), source: "band-a"))
        let gapAfter = try XCTUnwrap(ArchivedECGSegment(inner: filteredFrame(seconds: 1010, sequence: 3, samples: [2, 2], stateBits: 0x00, flagsRaw: 0x03), source: "band-a"))
        let aborted = try XCTUnwrap(ArchivedECGSegment(inner: filteredFrame(seconds: 2000, sequence: 4, samples: [5, 6], progress: 255), source: "band-a"))
        let otherBand = try XCTUnwrap(ArchivedECGSegment(inner: filteredFrame(seconds: 1002, sequence: 3, samples: [7, 8]), source: "band-b"))

        let sessions = ArchivedECGSession.group([f2, gapAfter, f1, aborted, otherBand])
        // Reverse chronological order: 2000 aborted -> 1010 incomplete -> 1002 incomplete (band-b) -> 1000..1001 complete (band-a)
        XCTAssertEqual(sessions.count, 4)

        XCTAssertEqual(sessions[0].state, .aborted)
        XCTAssertEqual(sessions[0].segments.count, 1)

        XCTAssertEqual(sessions[1].state, .incomplete)
        XCTAssertTrue(sessions[1].allFlatline)
        XCTAssertTrue(sessions[1].lostContactObserved)
        XCTAssertEqual(sessions[1].unreadableReasons, ["low_amplitude", "significant_noise"])

        XCTAssertEqual(sessions[2].source, "band-b")
        XCTAssertEqual(sessions[2].segments.count, 1)

        XCTAssertEqual(sessions[3].source, "band-a")
        XCTAssertEqual(sessions[3].state, .complete)
        XCTAssertEqual(sessions[3].segments.count, 2)
        XCTAssertEqual(sessions[3].durationSeconds, 1)
        XCTAssertFalse(sessions[3].allFlatline)
        let sessionExport = try XCTUnwrap(JSONSerialization.jsonObject(with: sessions[3].exportData()) as? [String: Any])
        XCTAssertEqual(sessionExport["lifecycleState"] as? String, "Complete telemetry")
        XCTAssertEqual(sessionExport["deviceSource"] as? String, "band-a")
    }
}

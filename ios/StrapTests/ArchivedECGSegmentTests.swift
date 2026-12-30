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
    // Synthetic archive-projection regression: two already-validated signal
    // streams from one device may overlap in time. Never combine revisions or
    // let the other revision fragment a contiguous stream into extra groups.
    private func interleavingRawFrame(seconds: UInt32, sequence: UInt32,
                                      includeSamples: Bool = true,
                                      progress: UInt8 = 0) -> [UInt8] {
        let header = filteredFrame(seconds: seconds, sequence: sequence,
                                   samples: [], progress: progress)
        var frame = [UInt8](repeating: 0, count: 1572)
        frame.replaceSubrange(0..<26, with: header.prefix(26))
        frame[1] = 16
        if includeSamples {
            frame[24] = 2
            frame.replaceSubrange(26..<32, with: [0x00, 0x00, 0x01, 0x03, 0xFF, 0xFE])
        }
        return frame
    }

    func testInterleavedRevisionsDoNotFragmentContiguousKnownSourceStreams() throws {
        let rawStart = interleavingRawFrame(seconds: 1000, sequence: 1)
        let filteredStart = filteredFrame(seconds: 1000, sequence: 2, samples: [11, -12])
        let rawEnd = interleavingRawFrame(seconds: 1001, sequence: 3)
        let filteredEnd = filteredFrame(seconds: 1001, sequence: 4, samples: [13, -14])
        let frames = [filteredEnd, rawStart, filteredStart, rawEnd]
        let segments = try frames.map { frame in
            try XCTUnwrap(ArchivedECGSegment(inner: frame, source: "band-a"))
        }
        let sessions = ArchivedECGSession.group(segments)
        XCTAssertEqual(sessions.count, 2)
        let raw = try XCTUnwrap(sessions.first(where: { $0.revision == 16 }))
        let filtered = try XCTUnwrap(sessions.first(where: { $0.revision == 17 }))
        XCTAssertEqual(raw.segments.map(\.inner), [rawStart, rawEnd])
        XCTAssertEqual(filtered.segments.map(\.inner), [filteredStart, filteredEnd])
        XCTAssertEqual(raw.totalSamples, 4)
        XCTAssertEqual(filtered.totalSamples, 4)
        XCTAssertEqual(raw.source, "band-a")
        XCTAssertEqual(filtered.source, "band-a")
        XCTAssertEqual(raw.state, .incomplete)
        XCTAssertEqual(filtered.state, .incomplete)
        XCTAssertEqual(raw.durationSeconds, 1)
        XCTAssertEqual(filtered.durationSeconds, 1)
        XCTAssertEqual(sessions.flatMap(\.segments).count, frames.count)
    }

    func testInterleavedKnownSourcesRemainSeparateAndTemporalGapsStillSplit() throws {
        let input: [([UInt8], String)] = [
            (filteredFrame(seconds: 1000, sequence: 1), "band-a"),
            (filteredFrame(seconds: 1000, sequence: 2), "band-b"),
            (filteredFrame(seconds: 1001, sequence: 3), "band-a"),
            (filteredFrame(seconds: 1002, sequence: 4), "band-b"),
            (filteredFrame(seconds: 1005, sequence: 5), "band-a")
        ]
        let segments = try input.reversed().map { frame, source in
            try XCTUnwrap(ArchivedECGSegment(inner: frame, source: source))
        }
        let sessions = ArchivedECGSession.group(segments)
        XCTAssertEqual(sessions.count, 3)
        XCTAssertEqual(sessions.map(\.source), ["band-a", "band-b", "band-a"])
        XCTAssertEqual(sessions.map { $0.segments.map(\.id.sequence) }, [[5], [2, 4], [1, 3]])
        XCTAssertEqual(sessions.map(\.durationSeconds), [0, 2, 1])
        XCTAssertTrue(sessions.allSatisfy { $0.state == .incomplete })
        XCTAssertEqual(sessions.flatMap(\.segments).count, input.count)
    }

    func testDecodedZeroWaveformStatusesRemainDistinctFromWaveformProjection() throws {
        let raw = interleavingRawFrame(seconds: 1001, sequence: 3,
                                        includeSamples: false, progress: 255)
        let filtered = filteredFrame(seconds: 1002, sequence: 4,
                                     samples: [], classifierState: 2, progress: 100)
        let rawStatus = try XCTUnwrap(MGRawECGPacket.decodeVerifiedInner(raw))
        let filteredStatus = try XCTUnwrap(MGEcgPacket.decodeVerifiedInner(filtered))
        XCTAssertEqual(rawStatus.wireSignalShape, .empty)
        XCTAssertEqual(filteredStatus.wireSignalShape, .empty)
        XCTAssertTrue(rawStatus.samples.isEmpty)
        XCTAssertTrue(filteredStatus.samples.isEmpty)
        XCTAssertTrue(rawStatus.status.isInvalid)
        XCTAssertTrue(filteredStatus.status?.isTerminal == true)
        // Keep the existing waveform-segment contract. A separate advisory
        // status presentation would never become samples or a clinical result.
        XCTAssertNil(ArchivedECGSegment(inner: raw, source: "band-a"))
        XCTAssertNil(ArchivedECGSegment(inner: filtered, source: "band-a"))
    }

    func testUnassignedSourcesKeepImmediateGlobalAdjacencyOnly() throws {
        let input: [([UInt8], String?)] = [
            (filteredFrame(seconds: 1000, sequence: 1), "band-a"),
            (filteredFrame(seconds: 1000, sequence: 2), nil),
            (filteredFrame(seconds: 1000, sequence: 3), "band-a"),
            (filteredFrame(seconds: 1000, sequence: 4), nil),
            (filteredFrame(seconds: 1001, sequence: 5), nil),
            (filteredFrame(seconds: 1001, sequence: 6), ""),
            (filteredFrame(seconds: 1002, sequence: 7), nil)
        ]
        let segments = try input.map { frame, source in
            try XCTUnwrap(ArchivedECGSegment(inner: frame, source: source))
        }
        let expected: [[UInt32]] = [[7], [6], [4, 5], [2], [1, 3]]
        let sessions = ArchivedECGSession.group(segments)
        XCTAssertEqual(sessions.map { $0.segments.map(\.id.sequence) }, expected)
        XCTAssertEqual(sessions.map(\.source), [nil, "", nil, nil, "band-a"])
        XCTAssertEqual(ArchivedECGSession.group(Array(segments.reversed())), sessions)
        XCTAssertEqual(sessions.flatMap(\.segments).count, input.count)
        XCTAssertTrue(sessions.allSatisfy { $0.state == .incomplete })
    }

    func testEqualTimeKnownStreamOrderIsDeterministicAndSourcesStaySeparate() throws {
        let raw = interleavingRawFrame(seconds: 1000, sequence: 1)
        let filtered = filteredFrame(seconds: 1000, sequence: 1)
        let segments = try [
            (filtered, "band-b"), (raw, "band-a"),
            (filtered, "band-a"), (raw, "band-b")
        ].map { frame, source in
            try XCTUnwrap(ArchivedECGSegment(inner: frame, source: source))
        }
        let sessions = ArchivedECGSession.group(segments)
        XCTAssertEqual(sessions.map(\.revision), [17, 17, 16, 16])
        XCTAssertEqual(sessions.map(\.source), ["band-b", "band-a", "band-b", "band-a"])
        XCTAssertEqual(ArchivedECGSession.group(Array(segments.reversed())), sessions)
        XCTAssertEqual(sessions.count, 4)
        XCTAssertTrue(sessions.allSatisfy { $0.segments.count == 1 })
        XCTAssertEqual(Set(sessions.map(\.id)).count, 4)
    }

    func testInterleavedTerminalAndAbortStatusRemainsRevisionScoped() throws {
        let rawStart = interleavingRawFrame(seconds: 1000, sequence: 1)
        let filteredStart = filteredFrame(seconds: 1000, sequence: 2)
        let rawTerminal = interleavingRawFrame(seconds: 1001, sequence: 3, progress: 100)
        let filteredAbort = filteredFrame(seconds: 1001, sequence: 4, progress: 255)
        let frames = [rawTerminal, filteredStart, filteredAbort, rawStart]
        let segments = try frames.map { frame in
            try XCTUnwrap(ArchivedECGSegment(inner: frame, source: "band-a"))
        }
        let sessions = ArchivedECGSession.group(segments)
        XCTAssertEqual(sessions.count, 2)
        let raw = try XCTUnwrap(sessions.first(where: { $0.revision == 16 }))
        let filtered = try XCTUnwrap(sessions.first(where: { $0.revision == 17 }))
        XCTAssertEqual(raw.segments.map(\.inner), [rawStart, rawTerminal])
        XCTAssertEqual(filtered.segments.map(\.inner), [filteredStart, filteredAbort])
        // These are existing raw telemetry state labels only. They do not
        // establish a finished clinical recording or any rhythm classification.
        XCTAssertEqual(raw.state, .complete)
        XCTAssertEqual(filtered.state, .aborted)
        XCTAssertFalse(raw.segments.contains(where: \.hasAbortedStatus))
        XCTAssertFalse(filtered.segments.contains(where: \.hasTerminalStatus))
        XCTAssertEqual(raw.totalSamples + filtered.totalSamples, 8)
    }

    func testNilAndEmptySourceEqualTimeTieHasDeterministicOrder() throws {
        let frame = filteredFrame(seconds: 1000, sequence: 1)
        let unknown = try XCTUnwrap(ArchivedECGSegment(inner: frame, source: nil))
        let empty = try XCTUnwrap(ArchivedECGSegment(inner: frame, source: ""))
        let sessions = ArchivedECGSession.group([empty, unknown])
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions.map(\.source), ["", nil])
        XCTAssertEqual(ArchivedECGSession.group([unknown, empty]), sessions)
    }

    func testPreviouslyTerminalOrAbortedTelemetryIsNotExtendedAcrossOtherStream() throws {
        let rawTerminal = interleavingRawFrame(seconds: 1000, sequence: 1, progress: 100)
        let filteredAbort = filteredFrame(seconds: 1000, sequence: 2, progress: 255)
        let rawLater = interleavingRawFrame(seconds: 1001, sequence: 3)
        let filteredLater = filteredFrame(seconds: 1001, sequence: 4)
        let frames = [filteredLater, rawTerminal, filteredAbort, rawLater]
        let segments = try frames.map { frame in
            try XCTUnwrap(ArchivedECGSegment(inner: frame, source: "band-a"))
        }
        let sessions = ArchivedECGSession.group(segments)
        // The older telemetry status does not prove same-reading ownership of
        // a later non-adjacent frame. Preserve the previous conservative split.
        XCTAssertEqual(sessions.map { $0.segments.map(\.id.sequence) }, [[4], [3], [2], [1]])
        XCTAssertEqual(sessions.map(\.state), [.incomplete, .incomplete, .aborted, .complete])
        XCTAssertEqual(sessions.flatMap(\.segments).count, frames.count)
    }

    func testAdjacentTerminalStatusContractRemainsUnchanged() throws {
        let first = try XCTUnwrap(ArchivedECGSegment(
            inner: filteredFrame(seconds: 1000, sequence: 1, progress: 100), source: "band-a"))
        let next = try XCTUnwrap(ArchivedECGSegment(
            inner: filteredFrame(seconds: 1001, sequence: 2), source: "band-a"))
        let sessions = ArchivedECGSession.group([next, first])
        // Legacy adjacent projection is unchanged. Session ownership and
        // clinical/lifecycle semantics are outside this grouping-only change.
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.segments, [first, next])
        XCTAssertEqual(sessions.first?.state, .complete)
    }

}

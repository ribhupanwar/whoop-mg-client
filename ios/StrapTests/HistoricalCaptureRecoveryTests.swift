import XCTest
@testable import Strap

final class HistoricalCaptureRecoveryTests: XCTestCase {
    private func row(hr: UInt8 = 67, rr: Int = 900, count: UInt8 = 1, unix: UInt32 = 100,
                     recordIndex: UInt32 = 0, spo2: UInt8? = nil) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 112)
        bytes[0] = 0x2F; bytes[1] = 18
        for i in 0..<4 {
            bytes[3+i] = UInt8(truncatingIfNeeded: recordIndex >> (8*i))
            bytes[7+i] = UInt8(truncatingIfNeeded: unix >> (8*i))
        }
        bytes[14] = hr; bytes[15] = count
        if let spo2 { bytes[74] = spo2 }
        if count >= 1 {
            bytes[16] = UInt8(rr & 255); bytes[17] = UInt8(rr >> 8)
        }
        if count >= 2 {
            bytes[18] = bytes[16]; bytes[19] = bytes[17]
        }
        return try JSONSerialization.data(withJSONObject: ["frame": ["inner": bytes.map { String(format: "%02x", $0) }.joined()]])
    }

    func testRecoversSavedFramesAfterInterruptedSync() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var capture = Data("{\"chunk\":\"aa\"}\n".utf8)
        capture.append(try row()); capture.append(Data("\n{\"frame\":".utf8))
        try capture.write(to: directory.appendingPathComponent("capture.jsonl"))
        let recovered = HistoricalCaptureRecovery.read(directory: directory)
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered.first?.heartRate, 67)
        XCTAssertEqual(recovered.first?.rrIntervalsMS, [900])
    }

    func testRawNotificationChunksRecoverRecordsMissingFromOldFrameParser() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sample = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row()))
        var inner = [UInt8](repeating: 0, count: 112)
        inner[0] = 0x2F; inner[1] = 18; inner[7] = 100; inner[14] = 67
        var corrupt = Gen5Frame.build([1, 2, 3, 4])
        corrupt[2] = 0; corrupt[3] = 0xF0
        let frame = corrupt + Gen5Frame.build(inner)
        var content = Data()
        for part in [Array(frame.prefix(25)), Array(frame.dropFirst(25))] {
            let line = try JSONSerialization.data(withJSONObject: [
                "uuid": "history", "chunk": part.map { String(format: "%02x", $0) }.joined()
            ])
            content.append(line); content.append(0x0A)
        }
        try content.write(to: directory.appendingPathComponent("raw.jsonl"))
        let recovered = HistoricalCaptureRecovery.read(directory: directory)
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered.first?.heartRate, sample.heartRate)
        XCTAssertEqual(recovered.first?.unix, sample.unix)
    }

    func testReplayNeverLetsInvalidHRReplaceValidHRWithMoreRR() throws {
        let valid = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row()))
        let invalid = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row(hr: 0, count: 2)))
        XCTAssertEqual(HistoricalCaptureRecovery.merged([valid, invalid])[100]?.heartRate, 67)
        XCTAssertEqual(HistoricalCaptureRecovery.merged([invalid, valid])[100]?.heartRate, 67)
    }

    func testDecodedReplayRetainsNewlyArrivedOxygenCandidateInEitherOrder() throws {
        let absent = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row(recordIndex: 1)))
        let valid = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row(recordIndex: 2, spo2: 96)))
        for rows in [[absent, valid], [valid, absent]] {
            let merged = HistoricalCaptureRecovery.merged(rows)
            XCTAssertEqual(merged[100]?.spo2CandidatePct, 96)
            var window = HistoricalCaptureRecovery.ReplayWindow(windowSeconds: 60, pruneSlack: 8)
            rows.forEach { window.insert($0) }
            XCTAssertEqual(window.result.first?.spo2CandidatePct, 96)
            XCTAssertEqual(Recovery.spo2Summary(window.result).pct, 96)
        }
    }

    func testBoundedReplayMatchesFullMergeWithOutOfOrderDuplicates() throws {
        var window = HistoricalCaptureRecovery.ReplayWindow(windowSeconds: 60, pruneSlack: 8)
        var full: [V18Sample] = []
        for unix in Array(100...1000) + [999, 940, 100, 950, 1000] {
            let sample = try XCTUnwrap(HistoricalCaptureRecovery.decodeLine(row(unix: UInt32(unix))))
            full.append(sample)
            window.insert(sample)
            XCTAssertLessThanOrEqual(window.records.count, 69)
        }
        let expected = HistoricalCaptureRecovery.merged(full).values.filter { $0.unix >= 940 }.sorted { $0.unix < $1.unix }
        XCTAssertEqual(window.result.map(\.unix), expected.map(\.unix))
        XCTAssertEqual(window.result.map(\.heartRate), expected.map(\.heartRate))
    }

    func testStreamingRecoveryResumesAfterCancellationAndCheckpointsStableFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("stream.jsonl")
        var data = Data()
        for unix in 100..<600 {
            data.append(try row(unix: UInt32(unix)))
            data.append(0x0a)
        }
        try data.write(to: file)
        let database = try HistoryDatabase(url: directory.appendingPathComponent("history.sqlite"))
        var checks = 0
        XCTAssertFalse(try HistoricalCaptureRecovery.replayInto(directory: directory, database: database,
            batchSize: 16, shouldContinue: { checks += 1; return checks < 3 }))
        XCTAssertNil(try database.metadata("raw-replay-v1:stream.jsonl"))
        XCTAssertTrue(try HistoricalCaptureRecovery.replayInto(directory: directory, database: database, batchSize: 16))
        XCTAssertEqual(try database.samples(from: 100, through: 599).count, 500)
        XCTAssertNotNil(try database.metadata("raw-replay-v1:stream.jsonl"))
        XCTAssertTrue(try HistoricalCaptureRecovery.replayInto(directory: directory, database: database, batchSize: 16))
        XCTAssertEqual(try database.samples(from: 100, through: 599).count, 500)
    }

    private func legacyCheckpoint(source: String) -> HistoryDatabase.SyncCheckpoint {
        HistoryDatabase.SyncCheckpoint(
            lastToken: nil, deviceIdentifier: source, durableRecords: 0,
            recordEpoch: 0, lastRecordIndex: nil, newestUnix: nil, oldestUnix: nil,
            missingPackets: 0, sequenceGaps: 0, updatedUnix: 1796000000)
    }

    func testOwnerConfirmedLegacyBackfillReplaysWireAndIsIdempotent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let filename = "capture-20261201-010203-\(UUID().uuidString).jsonl"
        let file = captures.appendingPathComponent(filename)
        let source = "BAND-OWNER-LEGACY"
        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        try database.commitSyncCheckpoint(legacyCheckpoint(source: source))
        let checkpoint = try database.latestSyncCheckpoint()

        var inner = [UInt8](repeating: 0, count: 76)
        inner[0] = 0x2F; inner[1] = 26; inner[3] = 1; inner[15] = 100
        let epoch = UInt32(1796000000)
        for i in 0..<4 { inner[7 + i] = UInt8(truncatingIfNeeded: epoch >> (8 * i)) }
        let wire = Gen5Frame.build(inner)
        var content = Data()
        func append(_ object: [String: Any]) throws {
            content.append(try JSONSerialization.data(withJSONObject: object))
            content.append(0x0A)
        }
        for part in [Array(wire.prefix(17)), Array(wire.dropFirst(17))] {
            try append(["uuid": "history", "chunk": part.map { String(format: "%02x", $0) }.joined()])
        }
        try append(["frame": ["inner": inner.map { String(format: "%02x", $0) }.joined()]])
        var asserted = inner
        asserted[3] = 2
        try append(["frame": ["inner": asserted.map { String(format: "%02x", $0) }.joined()]])
        try content.write(to: file)
        let cutoff = Date().addingTimeInterval(60)
        XCTAssertTrue(try HistoricalCaptureRecovery.replayInto(directory: captures, database: database,
                                                                sourceResolver: { _ in nil }))
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source), [:])
        XCTAssertEqual(try database.captureInventoryEntry(filename: filename)?.status, "isolated_unattributed")

        let registered = try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
            directory: captures, database: database, source: source, cutoff: cutoff, registry: [:])
        XCTAssertEqual(registered, 1)
        let entry = try XCTUnwrap(database.captureInventoryEntry(filename: filename))
        XCTAssertEqual(entry.sourceConfidence, "owner_confirmed_same_band")
        XCTAssertEqual(entry.byteOffset, 0)
        XCTAssertFalse(entry.revisionComplete)
        XCTAssertTrue(entry.v18Complete)
        let initialProgress = try database.ownerLegacyBackfillProgress(source: source)
        XCTAssertEqual(initialProgress.registeredFiles, 1)
        XCTAssertEqual(initialProgress.pendingFiles, 1)
        XCTAssertEqual(initialProgress.insertedRecords, 0)

        let audit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, sourceResolver: { _ in nil })
        XCTAssertTrue(audit.completed)
        XCTAssertEqual(audit.newlyInsertedRevisionRecords, 1)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source), [26: 1])
        XCTAssertEqual(try database.captureInventoryEntry(filename: filename)?.revisionComplete, true)
        let finishedProgress = try database.ownerLegacyBackfillProgress(source: source)
        XCTAssertEqual(finishedProgress.scannedFiles, 1)
        XCTAssertEqual(finishedProgress.pendingFiles, 0)
        XCTAssertEqual(finishedProgress.insertedRecords, 1)
        XCTAssertEqual(finishedProgress.conflicts, 0)
        XCTAssertEqual(try database.ownerLegacyBackfillProgress(source: "OTHER-BAND").insertedRecords, 0)
        XCTAssertEqual(try Data(contentsOf: file), content)
        XCTAssertEqual(try database.latestSyncCheckpoint(), checkpoint)
        XCTAssertEqual(try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
            directory: captures, database: database, source: source, cutoff: cutoff, registry: [:]), 0)
        let repeated = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, sourceResolver: { _ in nil })
        XCTAssertEqual(repeated.newlyInsertedRevisionRecords, 0)
        XCTAssertEqual(try database.ownerLegacyBackfillProgress(source: source), finishedProgress)
        XCTAssertEqual(try database.revisionEvidenceCounts(source: source), [26: 1])
    }

    func testOwnerConfirmedBackfillRefusesMixedSourceAndChangedFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let source = "BAND-OWNER-A"
        let name = "capture-20261201-010203-\(UUID().uuidString).jsonl"
        let file = captures.appendingPathComponent(name)
        try Data("{}\n".utf8).write(to: file)
        let cutoff = Date().addingTimeInterval(60)
        XCTAssertThrowsError(try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
            directory: captures, database: database, source: source, cutoff: cutoff, registry: [:]))
        try database.commitSyncCheckpoint(legacyCheckpoint(source: source))
        XCTAssertThrowsError(try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
            directory: captures, database: database, source: source, cutoff: cutoff,
            registry: [name: "BAND-OWNER-B"]))
        XCTAssertNil(try database.attributedSource(forCapture: name))
        XCTAssertEqual(try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
            directory: captures, database: database, source: source, cutoff: cutoff, registry: [:]), 1)
        try Data("{\"changed\":true}\n".utf8).write(to: file)
        let audit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: database, sourceResolver: { _ in nil })
        XCTAssertFalse(audit.errors.isEmpty)
        XCTAssertEqual(audit.newlyInsertedRevisionRecords, 0)
        XCTAssertEqual(try database.captureInventoryEntry(filename: name)?.revisionComplete, false)
        try database.registerCaptureSource(filename: "other.jsonl", source: "BAND-OWNER-B")
        XCTAssertThrowsError(try database.validateOwnerLegacyBackfillSource(source))
    }

    func testMalformedRowsNeverInventSamples() {
        for text in ["{}", "{", "{\"frame\":{\"inner\":\"xyz\"}}", "{\"frame\":{\"inner\":\"2f12\"}}"] {
            XCTAssertNil(HistoricalCaptureRecovery.decodeLine(Data(text.utf8)))
        }
    }
}

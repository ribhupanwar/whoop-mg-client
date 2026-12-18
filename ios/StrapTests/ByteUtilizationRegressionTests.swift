import Foundation
import SQLite3
import XCTest
@testable import Strap

final class ByteUtilizationRegressionTests: XCTestCase {
    private func makeDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ByteUtil-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeLE16(_ value: UInt16, into bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private func writeLE32(_ value: UInt32, into bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private func makeR17Frame(packetType: UInt8 = 0x2B, unix: UInt32, seq: UInt32, sampleCount: Int, fillSample: Int16 = 42) -> [UInt8] {
        var r17 = [UInt8](repeating: 0, count: 228)
        r17[0] = packetType
        r17[1] = 17
        r17[2] = 0x80
        writeLE32(seq, into: &r17, offset: 3)
        writeLE32(unix, into: &r17, offset: 7)
        writeLE16(UInt16(sampleCount), into: &r17, offset: 24)
        for i in 0..<sampleCount {
            writeLE16(UInt16(bitPattern: fillSample), into: &r17, offset: 26 + i * 2)
        }
        return r17
    }

    private func makeV21Frame(packetType: UInt8 = 0x2B, unix: UInt32, seq: UInt32, accelZRaw: Int16 = 4096) -> [UInt8] {
        var v21 = [UInt8](repeating: 0, count: 1232)
        v21[0] = packetType
        v21[1] = 21
        v21[2] = 0x80
        writeLE32(seq, into: &v21, offset: 3)
        writeLE32(unix, into: &v21, offset: 7)
        writeLE16(100, into: &v21, offset: 16)
        writeLE16(100, into: &v21, offset: 622)
        for i in 0..<100 {
            writeLE16(UInt16(bitPattern: accelZRaw), into: &v21, offset: 420 + i * 2)
        }
        return v21
    }

    private func makeV18Frame(unix: UInt32, seq: UInt32, hr: UInt8 = 62, rrMS: Int16 = 950) -> [UInt8] {
        var v18 = [UInt8](repeating: 0, count: 112)
        v18[0] = 0x2F
        v18[1] = 18
        v18[2] = 0x80
        writeLE32(seq, into: &v18, offset: 3)
        writeLE32(unix, into: &v18, offset: 7)
        v18[14] = hr
        v18[15] = 1
        writeLE16(UInt16(bitPattern: rrMS), into: &v18, offset: 16)
        return v18
    }

    private func makeV26Frames(startUnix: Int, count: Int) -> [[UInt8]] {
        (0..<count).map { s in
            var v26 = [UInt8](repeating: 0, count: 76)
            v26[0] = 0x2F
            v26[1] = 26
            v26[2] = 0x80
            writeLE32(UInt32(200 + s), into: &v26, offset: 3)
            writeLE32(UInt32(startUnix + s), into: &v26, offset: 7)
            let mod = sin(2.0 * Double.pi * Double(s) / 4.0)
            let baseline = 5000.0 + 200.0 * mod
            let amplitude = 1000.0 + 300.0 * mod
            let codes = (0..<25).map { i -> Int32 in
                Int32((baseline + amplitude * sin(2.0 * Double.pi * Double(i) / 25.0)).rounded())
            }
            writeLE32(UInt32(bitPattern: codes[0]), into: &v26, offset: 15)
            for j in 1..<25 {
                writeLE16(UInt16(bitPattern: Int16(codes[j] - codes[j - 1])), into: &v26, offset: 19 + 2 * (j - 1))
            }
            writeLE32(Float(0.01).bitPattern, into: &v26, offset: 67)
            v26[74] = 1
            return v26
        }
    }

    private func jsonlFrameLine(_ inner: [UInt8]) throws -> Data {
        let obj: [String: Any] = [
            "frame": [
                "t": 1.0,
                "uuid": BandUUID.data.uuidString.lowercased(),
                "inner": inner.map { String(format: "%02x", $0) }.joined()
            ]
        ]
        var data = try JSONSerialization.data(withJSONObject: obj)
        data.append(0x0A)
        return data
    }

    private func jsonlChunkLine(_ inner: [UInt8]) throws -> Data {
        let framed = Gen5Frame.build(inner)
        let obj: [String: Any] = [
            "t": 1.0,
            "uuid": BandUUID.data.uuidString.lowercased(),
            "chunk": framed.map { String(format: "%02x", $0) }.joined()
        ]
        var data = try JSONSerialization.data(withJSONObject: obj)
        data.append(0x0A)
        return data
    }

    private func waitUntil(timeout: TimeInterval = 5.0, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    // 1. Live-only R17 persistence (both sample-bearing & status-only R17 on WHOOP MG / unset model, plus control rejection)
    func test01LiveOnlyR17PersistenceAndControlRejection() throws {
        let dir = try makeDir("LiveR17")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let archiveURL = dir.appendingPathComponent("history.json")
        let sqliteURL = dir.appendingPathComponent("history.sqlite")

        // Validate packet gate rejects zeroed control packets & unsupported 0x2B packets
        var zeroControlR17 = [UInt8](repeating: 0, count: 228)
        zeroControlR17[0] = 0x2B; zeroControlR17[1] = 17
        XCTAssertFalse(HistoryDatabase.isPersistableRevisionFrame(zeroControlR17))

        var unsupported0x2B = [UInt8](repeating: 0, count: 64)
        unsupported0x2B[0] = 0x2B; unsupported0x2B[1] = 19; writeLE32(1_769_000_000, into: &unsupported0x2B, offset: 7)
        XCTAssertFalse(HistoryDatabase.isPersistableRevisionFrame(unsupported0x2B))

        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("BAND-LIVE-R17")
        // Do NOT set currentBandModel to "MG"; live R17 must persist even before/with "WHOOP MG".
        let liveStatusR17 = makeR17Frame(packetType: 0x2B, unix: 1_769_000_010, seq: 1, sampleCount: 0)
        let liveSampleR17 = makeR17Frame(packetType: 0x2B, unix: 1_769_000_011, seq: 2, sampleCount: 8, fillSample: 55)
        band.feedDataInnerForTesting(liveStatusR17)
        band.feedDataInnerForTesting(liveSampleR17)
        band.flushLivePendingRevisionsForTesting()

        XCTAssertTrue(waitUntil { band.durableRevisionFrameCounts[17] == 2 })
        XCTAssertEqual(band.passiveECG?.samples.count, 8)
        XCTAssertEqual(band.nativeDeepTelemetry.filteredECGFrames, 2)

        let db = try HistoryDatabase(url: sqliteURL)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-LIVE-R17")[17], 2)
    }

    // Live R16 must traverse the real BLE ingress and source-scoped archive.
    func testLiveR16PersistenceAndSignalShape() throws {
        let dir = try makeDir("LiveR16")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let archiveURL = dir.appendingPathComponent("history.json")
        let sqliteURL = dir.appendingPathComponent("history.sqlite")
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("BAND-LIVE-R16")
        var idle = [UInt8](repeating: 0, count: 1572)
        idle[0] = 0x2B; idle[1] = 16; idle[2] = 3
        writeLE32(1, into: &idle, offset: 3)
        writeLE32(1_769_000_010, into: &idle, offset: 7)
        XCTAssertEqual(MGRawECGPacket.decodeVerifiedInner(idle)?.wireSignalShape, .empty)
        var flat = idle
        writeLE32(2, into: &flat, offset: 3)
        writeLE32(1_769_000_011, into: &flat, offset: 7)
        writeLE16(2, into: &flat, offset: 24)
        flat.replaceSubrange(26..<32, with: [0, 0, 7, 0xC0, 0, 7])
        XCTAssertEqual(MGRawECGPacket.decodeVerifiedInner(flat)?.wireSignalShape, .flatline)
        var varying = flat
        writeLE32(3, into: &varying, offset: 3)
        writeLE32(1_769_000_012, into: &varying, offset: 7)
        varying[31] = 8
        XCTAssertEqual(MGRawECGPacket.decodeVerifiedInner(varying)?.wireSignalShape, .varying)
        var malformed = varying
        writeLE16(501, into: &malformed, offset: 24)
        XCTAssertFalse(HistoryDatabase.isPersistableRevisionFrame(malformed))
        for frame in [idle, flat, varying, malformed] {
            band.feedDataInnerForTesting(frame)
        }
        band.flushLivePendingRevisionsForTesting()
        XCTAssertTrue(waitUntil { band.durableRevisionFrameCounts[16] == 3 })
        XCTAssertEqual(band.nativeDeepTelemetry.rawECGFrames, 3)
        XCTAssertNil(band.passiveECG)
        let db = try HistoryDatabase(url: sqliteURL)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-LIVE-R16")[16], 3)
        XCTAssertEqual(MGEcgPacket(samples: []).wireSignalShape, .empty)
        XCTAssertEqual(MGEcgPacket(samples: [0, 0]).wireSignalShape, .flatline)
        XCTAssertEqual(MGEcgPacket(samples: [4, 4]).wireSignalShape, .flatline)
        XCTAssertEqual(MGEcgPacket(samples: [0, 1]).wireSignalShape, .varying)
    }

    // 2. Live and historical V21 duplicates preserve transport provenance without conflict or consumer duplication
    func test02LiveAndHistoricalV21CrossTransportProvenanceAndDeduplication() throws {
        let dir = try makeDir("CrossV21")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))

        let baseUnix: UInt32 = 1_769_100_000
        let liveV21 = makeV21Frame(packetType: 0x2B, unix: baseUnix, seq: 100)
        let histV21 = makeV21Frame(packetType: 0x2F, unix: baseUnix, seq: 100)

        let firstOutcome = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-V21", frames: [liveV21])
        XCTAssertEqual(firstOutcome.newlyInsertedRecords, 1)
        XCTAssertEqual(firstOutcome.conflictingPayloads, 0)

        let secondOutcome = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-V21", frames: [histV21])
        XCTAssertEqual(secondOutcome.crossTransportDuplicates, 1)
        XCTAssertEqual(secondOutcome.conflictingPayloads, 0)
        XCTAssertEqual(secondOutcome.durablyPersistedRecords, 1)

        // Both transports preserved in revision_evidence; zero conflicts recorded
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-V21")[21], 2)
        XCTAssertEqual(try db.revisionEvidenceConflictCount(source: "BAND-V21"), 0)

        // Hydration and physiological consumer deduplicate cross-transport equivalent copies cleanly
        let tail = try db.latestRevisionFrames(source: "BAND-V21", revisions: [21], limitPerRevision: 8)
        XCTAssertEqual(tail.count, 1)
        XCTAssertEqual(tail[0].first, 0x2F)

        let snap = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-V21",
            archiveRevision: 1,
            hydrationGeneration: 1,
            samples: [],
            deepFrames: [liveV21, histV21]
        )
        XCTAssertEqual(snap.imuByUnix[Int(baseUnix)]?.hasConflictingFrames, false)
    }

    // 3. Genuine same-transport conflicts are isolated and accounted, never silently discarded
    func test03GenuineSameTransportConflictIsolatedInSQLite() throws {
        let dir = try makeDir("Conflict")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))

        let original = makeV21Frame(packetType: 0x2F, unix: 1_769_200_000, seq: 50, accelZRaw: 4096)
        let divergent = makeV21Frame(packetType: 0x2F, unix: 1_769_200_000, seq: 50, accelZRaw: 2048)

        let o1 = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-CONF", frames: [original])
        XCTAssertEqual(o1.newlyInsertedRecords, 1)

        let o2 = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-CONF", frames: [divergent])
        XCTAssertEqual(o2.conflictingPayloads, 1)
        XCTAssertEqual(o2.durablyPersistedRecords, 0)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-CONF")[21], 1)
        XCTAssertEqual(try db.revisionEvidenceConflictCount(source: "BAND-CONF"), 1)
        let conflicts = try db.revisionEvidenceConflicts(source: "BAND-CONF")
        XCTAssertEqual(conflicts.count, 1)
        XCTAssertEqual(conflicts[0].packetType, 0x2F)
        XCTAssertEqual(conflicts[0].epoch, 1_769_200_000)
    }

    // 4. Captures older than 7 days are recovered when source-attributed (never permanently excluded by age)
    func test04CapturesOlderThanSevenDaysAreRecovered() throws {
        let dir = try makeDir("OldCaptures")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)

        let oldFile = captures.appendingPathComponent("capture-old-30d.jsonl")
        let oldUnix: UInt32 = 1_765_000_000
        var payload = Data()
        payload.append(try jsonlFrameLine(makeV18Frame(unix: oldUnix, seq: 1)))
        payload.append(try jsonlFrameLine(makeV21Frame(packetType: 0x2F, unix: oldUnix, seq: 2)))
        try payload.write(to: oldFile)

        let thirtyDaysAgo = Date().addingTimeInterval(-30 * 86400)
        try FileManager.default.setAttributes([.modificationDate: thirtyDaysAgo], ofItemAtPath: oldFile.path)

        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))
        try db.registerCaptureSource(filename: oldFile.lastPathComponent, source: "BAND-OLD-SOURCE")

        let audit = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: db)
        XCTAssertTrue(audit.completed)
        XCTAssertEqual(audit.recoveredSamples, 1)
        XCTAssertEqual(audit.newlyInsertedRevisionRecords, 1)
        XCTAssertEqual(try db.samples(from: Int(oldUnix), through: Int(oldUnix)).count, 1)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-OLD-SOURCE")[21], 1)
    }

    // 5. Interrupted and resumed backfill advances atomically without duplicating or skipping frames
    func test05InterruptedAndResumedBackfillViaByteOffset() throws {
        let dir = try makeDir("Resume")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)

        let file = captures.appendingPathComponent("capture-resume.jsonl")
        var data = Data()
        let baseUnix: UInt32 = 1_769_300_000
        // Put 2 complete frames, then a frame split across 2 chunk lines right at the interruption point,
        // followed by 38 more complete frames so cancellation genuinely hits mid-frame (`reassembler.pending > 0`).
        for i in 0..<2 {
            data.append(try jsonlChunkLine(makeV21Frame(packetType: 0x2F, unix: baseUnix + UInt32(i), seq: UInt32(i + 1))))
        }
        let splitInner = makeV21Frame(packetType: 0x2F, unix: baseUnix + 2, seq: 3)
        let splitFramed = Gen5Frame.build(splitInner)
        let cut = splitFramed.count / 2
        let part1Obj: [String: Any] = ["t": 1.0, "uuid": BandUUID.data.uuidString.lowercased(), "chunk": splitFramed.prefix(cut).map { String(format: "%02x", $0) }.joined()]
        let part2Obj: [String: Any] = ["t": 1.0, "uuid": BandUUID.data.uuidString.lowercased(), "chunk": splitFramed.dropFirst(cut).map { String(format: "%02x", $0) }.joined()]
        var part1 = try JSONSerialization.data(withJSONObject: part1Obj); part1.append(0x0A)
        var part2 = try JSONSerialization.data(withJSONObject: part2Obj); part2.append(0x0A)
        data.append(part1)
        data.append(part2)
        for i in 3..<41 {
            data.append(try jsonlChunkLine(makeV21Frame(packetType: 0x2F, unix: baseUnix + UInt32(i), seq: UInt32(i + 1))))
        }
        try data.write(to: file)

        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))
        try db.registerCaptureSource(filename: file.lastPathComponent, source: "BAND-RESUME")

        var checks = 0
        // checks: 1 (outer file loop), 2 (while read), 3 (line 0), 4 (line 1), 5 (line 2 = part1 mid-frame -> stop!)
        let firstAudit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures,
            database: db,
            batchSize: 8,
            shouldContinue: { checks += 1; return checks < 5 }
        )
        XCTAssertFalse(firstAudit.completed)
        let midEntry = try XCTUnwrap(db.captureInventoryEntry(filename: file.lastPathComponent))
        XCTAssertGreaterThan(midEntry.byteOffset, 0)
        XCTAssertLessThan(midEntry.byteOffset, Int64(data.count))
        XCTAssertFalse(midEntry.revisionComplete)

        let secondAudit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures,
            database: db,
            batchSize: 8
        )
        XCTAssertTrue(secondAudit.completed)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-RESUME")[21], 41)
        let finalEntry = try XCTUnwrap(db.captureInventoryEntry(filename: file.lastPathComponent))
        XCTAssertEqual(finalEntry.byteOffset, Int64(data.count))
        XCTAssertTrue(finalEntry.revisionComplete)
    }

    // 6. Failed SQLite transaction keeps rows, byte-offset checkpoint, and completion markers unadvanced
    func test06FailedTransactionWithholdsCheckpointAndRetriesCleanly() throws {
        let dir = try makeDir("FailedTx")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)

        let file = captures.appendingPathComponent("capture-fail.jsonl")
        let data = try jsonlFrameLine(makeV21Frame(packetType: 0x2F, unix: 1_769_400_000, seq: 1))
        try data.write(to: file)

        let dbURL = dir.appendingPathComponent("history.sqlite")
        let setupDB = try HistoryDatabase(url: dbURL)
        try setupDB.registerCaptureSource(filename: file.lastPathComponent, source: "BAND-FAIL-TX")
        let roDB = try HistoryDatabase(url: dbURL, readOnly: true)

        let failAudit = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: roDB)
        XCTAssertFalse(failAudit.completed)
        XCTAssertGreaterThanOrEqual(failAudit.failedTransactions, 1)
        XCTAssertEqual(try setupDB.revisionEvidenceCounts(source: "BAND-FAIL-TX"), [:])
        let entryAfterFail = try XCTUnwrap(setupDB.captureInventoryEntry(filename: file.lastPathComponent))
        XCTAssertEqual(entryAfterFail.byteOffset, 0)
        XCTAssertFalse(entryAfterFail.revisionComplete)

        // Retry with writable DB succeeds cleanly
        let retryAudit = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: setupDB)
        XCTAssertTrue(retryAudit.completed)
        XCTAssertEqual(try setupDB.revisionEvidenceCounts(source: "BAND-FAIL-TX")[21], 1)
    }

    // 7. Atomic checkpoint advancement commits rows + byteOffset together or rolls back both
    func test07AtomicCheckpointAdvancementRollsBackOnFailure() throws {
        let dir = try makeDir("AtomicCheckpoint")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))

        let validFrame = makeV21Frame(packetType: 0x2F, unix: 1_769_500_000, seq: 1)
        var invalidFrame = [UInt8](repeating: 0, count: 64)
        invalidFrame[0] = 0x2F; invalidFrame[1] = 25; writeLE32(1_769_500_001, into: &invalidFrame, offset: 7)

        let cp = HistoryDatabase.CaptureInventoryEntry(
            filename: "atomic.jsonl", source: "BAND-ATOM", sourceConfidence: "test",
            fileSize: 500, modifiedUnix: 1000, byteOffset: 250,
            v18Complete: false, revisionComplete: false, status: "in_progress",
            attemptedRecords: 0, validRecords: 0, newlyInsertedRecords: 0,
            exactDuplicates: 0, crossTransportDuplicates: 0, conflictingPayloads: 0,
            rejectedRecords: 0, failedTransactions: 0, unattributedRecords: 0,
            durablyPersistedRecords: 0, lastError: nil, updatedUnix: 1000
        )

        XCTAssertThrowsError(try db.commitReplayBatchAtomically(
            v18Samples: [],
            revisionSource: "BAND-ATOM",
            revisionFrames: [validFrame, invalidFrame],
            inventoryCheckpoint: cp
        ))
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-ATOM"), [:])
        XCTAssertNil(try db.captureInventoryEntry(filename: "atomic.jsonl"))

        _ = try db.commitReplayBatchAtomically(
            v18Samples: [],
            revisionSource: "BAND-ATOM",
            revisionFrames: [validFrame],
            inventoryCheckpoint: cp
        )
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-ATOM")[21], 1)
        XCTAssertEqual(try db.captureInventoryEntry(filename: "atomic.jsonl")?.byteOffset, 250)
    }

    // 8. Source isolation: unattributed historical captures never leak to active band & stay recoverable
    func test08SourceIsolationKeepsUntaggedRecordsRecoverableWhenLaterAttributed() throws {
        let dir = try makeDir("SourceIso")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)

        let file = captures.appendingPathComponent("untagged-old.jsonl")
        var data = Data()
        data.append(try jsonlFrameLine(makeV18Frame(unix: 1_769_600_000, seq: 1)))
        data.append(try jsonlFrameLine(makeV21Frame(packetType: 0x2F, unix: 1_769_600_000, seq: 2)))
        try data.write(to: file)

        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))
        let pass1 = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: db, sourceResolver: { _ in nil })
        XCTAssertTrue(pass1.completed)
        XCTAssertEqual(pass1.unattributedRevisionRecords, 1)
        XCTAssertEqual(pass1.skippedUntaggedRevisionFiles, [file.lastPathComponent])
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "ACTIVE-BAND"), [:])
        XCTAssertEqual(try db.captureInventoryEntry(filename: file.lastPathComponent)?.status, "isolated_unattributed")

        // Second pass skips unchanged unattributed file in O(1) while preserving isolated count
        let pass2 = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: db, sourceResolver: { _ in nil })
        XCTAssertEqual(pass2.filesProcessed, 0)
        XCTAssertEqual(pass2.unattributedRevisionRecords, 1)

        // When verified attribution later resolves, isolated non-V18 frame recovers cleanly from offset 0
        try db.registerCaptureSource(filename: file.lastPathComponent, source: "VERIFIED-HISTORICAL-BAND")
        let pass3 = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: db, sourceResolver: { _ in nil })
        XCTAssertTrue(pass3.completed)
        XCTAssertEqual(pass3.filesProcessed, 1)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "VERIFIED-HISTORICAL-BAND")[21], 1)
    }

    // 9. Bounded processing & fair scheduling drain multi-file corpus in incremental slices
    func test09BoundedBackfillFairSchedulingAndBudgeting() throws {
        let dir = try makeDir("Bounded")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)

        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))
        for i in 0..<5 {
            let f = captures.appendingPathComponent("cap-\(i).jsonl")
            try jsonlFrameLine(makeV21Frame(packetType: 0x2F, unix: UInt32(1_769_700_000 + i), seq: UInt32(i + 1))).write(to: f)
            try db.registerCaptureSource(filename: f.lastPathComponent, source: "BAND-BUDGET")
        }

        let budget = HistoricalCaptureRecovery.ReplayBudget(maxFilesPerPass: 2, maxBytesPerPass: .max, maxWallTimeSeconds: 30)
        let slice1 = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: db, budget: budget)
        XCTAssertFalse(slice1.completed)
        XCTAssertEqual(slice1.filesProcessed, 2)
        XCTAssertEqual(slice1.remainingPendingFiles, 3)

        let slice2 = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: db, budget: budget)
        XCTAssertFalse(slice2.completed)
        XCTAssertEqual(slice2.filesProcessed, 2)

        let slice3 = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: db, budget: budget)
        XCTAssertTrue(slice3.completed)
        XCTAssertEqual(slice3.filesProcessed, 1)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-BUDGET")[21], 5)
    }

    // 10. Concurrent live ingestion alongside background archive persistence preserves all records
    func test10ConcurrentLiveIngestionSafety() throws {
        let dir = try makeDir("ConcurrentLive")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let archiveURL = dir.appendingPathComponent("history.json")
        let sqliteURL = dir.appendingPathComponent("history.sqlite")

        let writer = HistoricalArchiveWriter(url: archiveURL)
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("BAND-CONC")

        let dbExp = expectation(description: "background archive write")
        DispatchQueue.global(qos: .utility).async {
            writer.persistRevisionEvidence(source: "BAND-CONC", frames: self.makeV26Frames(startUnix: 1_769_800_000, count: 40)) { _ in
                dbExp.fulfill()
            }
        }
        band.feedDataInnerForTesting(makeV21Frame(packetType: 0x2B, unix: 1_769_800_050, seq: 10))
        band.feedDataInnerForTesting(makeR17Frame(packetType: 0x2B, unix: 1_769_800_051, seq: 11, sampleCount: 6))
        band.flushLivePendingRevisionsForTesting()
        wait(for: [dbExp], timeout: 5)

        XCTAssertTrue(waitUntil {
            band.durableRevisionFrameCounts[21] == 1 && band.durableRevisionFrameCounts[17] == 1
        })
        let checkDB = try HistoryDatabase(url: sqliteURL)
        let counts = try checkDB.revisionEvidenceCounts(source: "BAND-CONC")
        XCTAssertEqual(counts[26], 40)
        XCTAssertEqual(counts[21], 1)
        XCTAssertEqual(counts[17], 1)
    }

    // 11. Out-of-order records hydrate sorted ascending & match deterministic consumer outputs
    func test11OutOfOrderRecordsHydrateChronologically() throws {
        let dir = try makeDir("OutOfOrder")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))

        let f3 = makeV21Frame(packetType: 0x2F, unix: 1_769_900_003, seq: 3)
        let f1 = makeV21Frame(packetType: 0x2F, unix: 1_769_900_001, seq: 1)
        let f2 = makeV21Frame(packetType: 0x2B, unix: 1_769_900_002, seq: 2)
        _ = try db.commitRevisionEvidenceBatched(source: "BAND-OOO", frames: [f3, f1, f2])

        let frames = try db.latestRevisionFrames(source: "BAND-OOO", revisions: [21], limitPerRevision: 8)
        XCTAssertEqual(frames.count, 3)
        let unixOrder = frames.map { b in
            UInt32(b[7]) | (UInt32(b[8]) << 8) | (UInt32(b[9]) << 16) | (UInt32(b[10]) << 24)
        }
        XCTAssertEqual(unixOrder, [1_769_900_001, 1_769_900_002, 1_769_900_003])
    }

    // 12. App restart and legacy DB schema upgrade preserve data & add inventory/conflict tables
    func test12AppRestartAndIPAUpgradeSchemaMigration() throws {
        let dir = try makeDir("Upgrade")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sqliteURL = dir.appendingPathComponent("history.sqlite")

        // Create legacy SQLite DB missing revision_evidence_conflict and capture_inventory
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(sqliteURL.path, &rawDB), SQLITE_OK)
        let legacySQL = """
        CREATE TABLE revision_evidence (
            source TEXT NOT NULL, revision INTEGER NOT NULL, epoch INTEGER NOT NULL,
            subsec INTEGER NOT NULL, sequence INTEGER NOT NULL, payload BLOB NOT NULL,
            PRIMARY KEY(source, revision, epoch, subsec, sequence, payload)
        ) WITHOUT ROWID;
        CREATE TABLE history_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        """
        XCTAssertEqual(sqlite3_exec(rawDB, legacySQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDB)

        // Open through HistoryDatabase (IPA upgrade path)
        let upgraded = try HistoryDatabase(url: sqliteURL)
        try upgraded.registerCaptureSource(filename: "post-upgrade.jsonl", source: "BAND-UPGRADE")
        XCTAssertEqual(try upgraded.attributedSource(forCapture: "post-upgrade.jsonl"), "BAND-UPGRADE")
        XCTAssertEqual(try upgraded.revisionEvidenceConflictCount(source: "BAND-UPGRADE"), 0)

        let relaunched = try HistoryDatabase(url: sqliteURL)
        XCTAssertEqual(try relaunched.attributedSource(forCapture: "post-upgrade.jsonl"), "BAND-UPGRADE")
    }

    // 13. Optical dirty-state recovery rebuilds bursts cleanly after replay adds V26 frames
    func test13OpticalDirtyStateRecoveryViaCaptureReplay() throws {
        let dir = try makeDir("OpticalDirtyReplay")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)

        let baseUnix = 1_770_000_000
        let v26Frames = makeV26Frames(startUnix: baseUnix, count: 80)
        var part1 = Data()
        for f in v26Frames[0..<40] { part1.append(try jsonlFrameLine(f)) }
        let cap1 = captures.appendingPathComponent("cap-opt-1.jsonl")
        try part1.write(to: cap1)

        var part2 = Data()
        for f in v26Frames[40..<80] { part2.append(try jsonlFrameLine(f)) }
        let cap2 = captures.appendingPathComponent("cap-opt-2.jsonl")
        try part2.write(to: cap2)

        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))
        try db.registerCaptureSource(filename: cap1.lastPathComponent, source: "BAND-OPT-REPLAY")
        try db.registerCaptureSource(filename: cap2.lastPathComponent, source: "BAND-OPT-REPLAY")

        let audit = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: db)
        XCTAssertTrue(audit.completed)
        XCTAssertNil(try db.opticalRespiratoryBurstDirtyState(source: "BAND-OPT-REPLAY"))
        let bursts = try db.opticalRespiratoryBursts(source: "BAND-OPT-REPLAY").v26
        XCTAssertEqual(bursts.count, 2)
        XCTAssertEqual(bursts.last?.endUnix, UInt32(baseUnix + 79))
    }

    func testOpticalConflictOnlyReplaySchedulesInvalidationWithoutInsertingPrimaryRows() throws {
        let dir = try makeDir("OpticalConflictReplay")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let source = "BAND-OPT-CONFLICT-REPLAY"
        let frames = makeV26Frames(startUnix: 1_770_000_000, count: 40)
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))
        _ = try db.commitRevisionEvidenceBatched(source: source, frames: frames)
        _ = try db.ensureOpticalRespiratoryBurstsCurrent(source: source)
        XCTAssertEqual(try db.opticalRespiratoryBursts(source: source).v26.count, 1)

        var conflict = frames[15]
        conflict[67] ^= 0x01
        let capture = captures.appendingPathComponent("optical-conflict.jsonl")
        try jsonlFrameLine(conflict).write(to: capture)
        try db.registerCaptureSource(filename: capture.lastPathComponent, source: source)
        let audit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures, database: db, rebuildOpticalBeforeReturn: false
        )
        XCTAssertTrue(audit.completed)
        XCTAssertEqual(audit.newlyInsertedRevisionRecords, 0)
        XCTAssertEqual(audit.conflictingRevisionPayloads, 1)
        XCTAssertEqual(audit.opticalDirtySources, Set([source]))
        XCTAssertEqual(try db.revisionEvidenceCounts(source: source)[26], 40)
        XCTAssertEqual(try db.revisionEvidenceConflictCount(source: source), 1)
        XCTAssertThrowsError(try db.opticalRespiratoryBursts(source: source))
        _ = try db.ensureOpticalRespiratoryBurstsCurrent(source: source)
        XCTAssertTrue(try db.opticalRespiratoryBursts(source: source).v26.isEmpty)
    }

    // 14. Existing protected sleep detection & sleep/recovery calculations remain bit-for-bit identical
    func test14NoRegressionInSleepAndRecoveryPublication() throws {
        let baseUnix = 1_770_100_000
        let awakeBeforeSeconds = 7200
        let sleepSeconds = 14400
        let awakeAfterSeconds = 3600
        let totalSeconds = awakeBeforeSeconds + sleepSeconds + awakeAfterSeconds
        var v18Samples: [V18Sample] = []
        v18Samples.reserveCapacity(totalSeconds)
        let oxygen = V18Decoder.spo2Candidate(raw: nil)
        for i in 0..<totalSeconds {
            let u = baseUnix + i
            let asleep = i >= awakeBeforeSeconds && i < awakeBeforeSeconds + sleepSeconds
            let hr = asleep ? 54 : 78
            let rr = [asleep ? (1000 - ((i % 7) * 5)) : (770 - ((i % 5) * 4))]
            let accel = asleep ? 0.002 : 0.14
            let s = V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(i + 1), unix: UInt32(u), subsecQ15: 0),
                heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: accel,
                gravityXG: 0, gravityYG: 0, gravityZG: 1,
                stepCounter: 0, stepCadence: nil, activityClass: 0,
                skinTempC: 33.4, tempAux1C: nil, tempAux2C: nil,
                sleepStateByte: nil, sleepState: asleep ? 2 : 0, cardiacFlags: nil, hrQualityFlags: 5,
                spo2CandidateRaw: nil, spo2CandidatePct: oxygen.pct, spo2CandidateKind: oxygen.kind,
                signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
            )
            v18Samples.append(s)
        }

        let detectedPeriods = SleepDetect.detect(v18Samples)
        XCTAssertEqual(detectedPeriods.count, 1)
        let period = try XCTUnwrap(detectedPeriods.first)
        let session = SleepSession.make(samples: v18Samples, period: period)
        let sleepAnalysis = SleepReport.analyze(
            samples: v18Samples,
            session: session,
            needHours: 8.0,
            nights: [],
            sleepBaseline: nil
        )
        XCTAssertNotNil(sleepAnalysis)

        // Building a multimodal PhysiologicalFeatureProvider with V21/V26/R17 never alters V18 sleep metrics
        let deepFrames = makeV26Frames(startUnix: baseUnix + awakeBeforeSeconds, count: 40) + [
            makeV21Frame(packetType: 0x2B, unix: UInt32(baseUnix + awakeBeforeSeconds), seq: 1),
            makeR17Frame(packetType: 0x2B, unix: UInt32(baseUnix + awakeBeforeSeconds + 1), seq: 2, sampleCount: 8)
        ]
        let snap = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-NO-REG",
            archiveRevision: 1,
            hydrationGeneration: 1,
            samples: v18Samples,
            deepFrames: deepFrames
        )
        XCTAssertEqual(snap.v18ByUnix.count, totalSeconds)
        let shadow = SleepStager.evaluateMultimodalShadow(provider: snap, deviceID: "BAND-NO-REG", session: session)
        XCTAssertNotNil(shadow)
        let detectedAfter = SleepDetect.detect(v18Samples)
        XCTAssertEqual(detectedAfter, detectedPeriods)
    }

    // 15. Recent (<=72h) recovery is strictly isolated from older (>72h) historical backfill and serializes on archiveWriter
    func test15RecentRecoveryAndOlderBackfillScopesAreIsolatedAndSerialized() throws {
        let dir = try makeDir("ScopeIsolation")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let archiveURL = dir.appendingPathComponent("history.json")
        let sqliteURL = dir.appendingPathComponent("history.sqlite")

        let now = Date()
        let recentFile = captures.appendingPathComponent("cap-recent.jsonl")
        try jsonlFrameLine(makeV21Frame(packetType: 0x2F, unix: 1_770_200_000, seq: 1)).write(to: recentFile)

        let oldFile = captures.appendingPathComponent("cap-old-14d.jsonl")
        try jsonlFrameLine(makeV21Frame(packetType: 0x2F, unix: 1_769_000_000, seq: 2)).write(to: oldFile)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-14 * 86400)],
            ofItemAtPath: oldFile.path
        )

        let db = try HistoryDatabase(url: sqliteURL)
        try db.registerCaptureSource(filename: recentFile.lastPathComponent, source: "BAND-SCOPE")
        try db.registerCaptureSource(filename: oldFile.lastPathComponent, source: "BAND-SCOPE")

        // Lane 1: recentOnly recovers only cap-recent and completes immediately without touching 14-day backlog
        let recentAudit = try HistoricalCaptureRecovery.replayIntoAudited(
            directory: captures,
            database: db,
            now: now,
            scope: .recentOnly(maxAgeSeconds: 72 * 3600)
        )
        XCTAssertTrue(recentAudit.completed)
        XCTAssertEqual(recentAudit.filesProcessed, 1)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-SCOPE")[21], 1)

        // Lane 2: serialized slice through HistoricalArchiveWriter processes only the >72h backlog
        let writer = HistoricalArchiveWriter(url: archiveURL, captureDirectory: captures)
        let exp = expectation(description: "serialized older backlog slice")
        var backlogAudit: HistoricalCaptureRecovery.ReplayAudit?
        writer.replayCapturesSlice(
            directory: captures,
            budget: .backgroundBacklogSlice,
            scope: .olderBacklog(minAgeSeconds: 72 * 3600),
            shouldContinue: { true }
        ) { res in
            if case .success(let audit) = res { backlogAudit = audit }
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)
        XCTAssertEqual(backlogAudit?.completed, true)
        XCTAssertEqual(backlogAudit?.filesProcessed, 1)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-SCOPE")[21], 2)
    }

    // 16. Background transition flushes live 0x2B revisions durably without mutating isSavingHistory
    func test16BackgroundTransitionFlushesLiveRevisionsWithoutBlockingSavingFlag() throws {
        let dir = try makeDir("BgFlush")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let archiveURL = dir.appendingPathComponent("history.json")
        let sqliteURL = dir.appendingPathComponent("history.sqlite")

        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("BAND-BG-LIVE")
        band.feedDataInnerForTesting(makeV21Frame(packetType: 0x2B, unix: 1_770_300_000, seq: 1))
        band.feedDataInnerForTesting(makeR17Frame(packetType: 0x2B, unix: 1_770_300_001, seq: 2, sampleCount: 4))
        XCTAssertFalse(band.isSavingHistory, "Live 0x2B buffering must not block isSavingHistory")

        band.handleApplicationDidEnterBackground()
        XCTAssertFalse(band.isSavingHistory, "Background live 0x2B flush must not block drain isSavingHistory")
        XCTAssertTrue(waitUntil { !band.hasPendingRevisionEntriesForTesting })

        let db = try HistoryDatabase(url: sqliteURL)
        let counts = try db.revisionEvidenceCounts(source: "BAND-BG-LIVE")
        XCTAssertEqual(counts[21], 1)
        XCTAssertEqual(counts[17], 1)
    }

    // 17. Completion metadata keys commit and roll back atomically with capture_inventory
    func test17CompletionMetadataCommitsAndRollsBackAtomicallyWithInventory() throws {
        let dir = try makeDir("AtomicMeta")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))

        let valid = makeV21Frame(packetType: 0x2F, unix: 1_770_400_000, seq: 1)
        var bad = [UInt8](repeating: 0, count: 64)
        bad[0] = 0x2F; bad[1] = 19; writeLE32(1_770_400_001, into: &bad, offset: 7)

        let cp = HistoryDatabase.CaptureInventoryEntry(
            filename: "meta-atomic.jsonl", source: "BAND-META", sourceConfidence: "test",
            fileSize: 100, modifiedUnix: 2000, byteOffset: 100,
            v18Complete: true, revisionComplete: true, status: "completed",
            attemptedRecords: 0, validRecords: 0, newlyInsertedRecords: 0,
            exactDuplicates: 0, crossTransportDuplicates: 0, conflictingPayloads: 0,
            rejectedRecords: 0, failedTransactions: 0, unattributedRecords: 0,
            durablyPersistedRecords: 0, lastError: nil, updatedUnix: 2000
        )

        XCTAssertThrowsError(try db.commitReplayBatchAtomically(
            v18Samples: [],
            revisionSource: "BAND-META",
            revisionFrames: [valid, bad],
            inventoryCheckpoint: cp,
            completionMetaKeys: [(key: "raw-rev-replay-v1:meta-atomic.jsonl", fingerprint: "100:2000")]
        ))
        XCTAssertNil(try db.metadata("raw-rev-replay-v1:meta-atomic.jsonl"))
        XCTAssertNil(try db.captureInventoryEntry(filename: "meta-atomic.jsonl"))

        _ = try db.commitReplayBatchAtomically(
            v18Samples: [],
            revisionSource: "BAND-META",
            revisionFrames: [valid],
            inventoryCheckpoint: cp,
            completionMetaKeys: [(key: "raw-rev-replay-v1:meta-atomic.jsonl", fingerprint: "100:2000")]
        )
        XCTAssertEqual(try db.metadata("raw-rev-replay-v1:meta-atomic.jsonl"), "100:2000")
        XCTAssertEqual(try db.captureInventoryEntry(filename: "meta-atomic.jsonl")?.status, "completed")
    }

    // 18. V21 verified RawMetadata accessors match WHOOP 5.83.0 RawDataPacketRev21 and signed Int16 bias
    func test18V21VerifiedMetadataAccessorsFromRealCapturePrefix() throws {
        var v21 = makeV21Frame(packetType: 0x2F, unix: 1_770_500_000, seq: 77)
        // Real WHOOP 5.0 (50.43.1.0) prefix bytes with signed Int16 gyro bias (-4, 2, 0)
        let accelPrefix: [UInt8] = [0x04, 0x64, 0x00, 0x63, 0x00, 0x03, 0x00]
        let gyroPrefix: [UInt8] = [0x64, 0x00, 0x63, 0x00, 0x05, 0x02, 0xFC, 0xFF, 0x02, 0x00, 0x00, 0x00]
        v21.replaceSubrange(13..<20, with: accelPrefix)
        v21.replaceSubrange(620..<632, with: gyroPrefix)

        let decoded = try XCTUnwrap(Gen5IMUBuffer.decode(v21))
        let meta = try XCTUnwrap(decoded.rawMetadata)
        XCTAssertEqual(meta.accelPrefix, accelPrefix)
        XCTAssertEqual(meta.gyroPrefix, gyroPrefix)
        XCTAssertEqual(meta.imuPeripheral, 0x04)
        XCTAssertEqual(meta.accelODRHz, 100)
        XCTAssertEqual(meta.accelRangeRaw, 0x03)
        XCTAssertEqual(meta.accelFlagsRaw, 0x00)
        XCTAssertEqual(meta.gyroODRHz, 100)
        XCTAssertEqual(meta.gyroRangeRaw, 0x05)
        XCTAssertEqual(meta.gyroFlagsRaw, 0x02)
        XCTAssertEqual(meta.gyroBiasRaw?.x, -4)
        XCTAssertEqual(meta.gyroBiasRaw?.y, 2)
        XCTAssertEqual(meta.gyroBiasRaw?.z, 0)
        XCTAssertEqual(decoded.accelerationG[0].count, 99)
        XCTAssertEqual(decoded.angularVelocityDPS[0].count, 99)
    }

    // 19. Bounded exact-window queries return >300 frames chronologically and deduplicate cross-transport copies
    func test19BoundedExactWindowHydrationExceeds300FrameCapAndDeduplicates() throws {
        let dir = try makeDir("WindowHydration")
        defer { try? FileManager.default.removeItem(at: dir) }
        let archiveURL = dir.appendingPathComponent("history.json")
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))

        let baseUnix = 1_770_600_000
        var v21Frames: [[UInt8]] = []
        for i in 0..<420 {
            let u = UInt32(baseUnix + i)
            let seq = UInt32(1000 + i)
            if i % 10 == 0 {
                // Cross-transport pair at identical (unix, seq); 0x2F must win
                v21Frames.append(makeV21Frame(packetType: 0x2B, unix: u, seq: seq))
            }
            v21Frames.append(makeV21Frame(packetType: 0x2F, unix: u, seq: seq))
        }
        let v26Frames = makeV26Frames(startUnix: baseUnix, count: 420)
        _ = try db.commitRevisionEvidenceBatched(source: "BAND-WIN", frames: v21Frames + v26Frames)

        XCTAssertEqual(try db.latestRevisionEpoch(source: "BAND-WIN", revisions: [21, 26]), Int64(baseUnix + 419))

        let windowedV21 = try db.revisionFramesInWindow(
            source: "BAND-WIN",
            revisions: [21],
            startUnix: Int64(baseUnix),
            endUnixExclusive: Int64(baseUnix + 420),
            maxFramesPerRevision: 36_000
        )
        XCTAssertEqual(windowedV21.count, 420)
        XCTAssertEqual(windowedV21.first?.first, 0x2F)
        XCTAssertTrue(windowedV21.allSatisfy { $0.first == 0x2F })

        let subWindow = try db.revisionFramesInWindow(
            source: "BAND-WIN",
            revisions: [21],
            startUnix: Int64(baseUnix + 50),
            endUnixExclusive: Int64(baseUnix + 100),
            maxFramesPerRevision: 36_000
        )
        XCTAssertEqual(subWindow.count, 50)

        let writer = HistoricalArchiveWriter(url: archiveURL)
        let exp = expectation(description: "windowed snapshot")
        var snapshot: HistoricalArchiveWriter.RevisionEvidenceSnapshotResult?
        writer.revisionEvidenceWithOpticalBursts(
            source: "BAND-WIN",
            revisions: [21, 26],
            limitPerRevision: 36_000,
            windowStartUnix: Int64(baseUnix),
            windowEndUnixExclusive: Int64(baseUnix + 420),
            burstLimit: 2048
        ) { res in
            if case .success(let value) = res { snapshot = value }
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)
        XCTAssertEqual(snapshot?.recentFrames.count, 840)
        XCTAssertGreaterThanOrEqual(snapshot?.opticalV26Bursts.count ?? 0, 1)
    }

    // 20. End-to-end >300-frame hydration feeds V21 activity and V26 respiratory consumers
    func test20EndToEndHydrationBeyond300FramesFeedsPhysiologicalConsumers() throws {
        let dir = try makeDir("E2EConsumers")
        defer { try? FileManager.default.removeItem(at: dir) }
        let archiveURL = dir.appendingPathComponent("history.json")
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))

        let baseUnix = 1_770_700_000
        let count = 420
        var v18Samples: [V18Sample] = []
        var v21Frames: [[UInt8]] = []
        let oxygen = V18Decoder.spo2Candidate(raw: nil)
        for i in 0..<count {
            let u = baseUnix + i
            v18Samples.append(V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(i + 1), unix: UInt32(u), subsecQ15: 0),
                heartRate: 62, rrIntervalsMS: [960], dynamicAccelG: 0.01,
                gravityXG: 0, gravityYG: 0, gravityZG: 1,
                stepCounter: 0, stepCadence: nil, activityClass: 0,
                skinTempC: 33.5, tempAux1C: nil, tempAux2C: nil,
                sleepStateByte: nil, sleepState: 2, cardiacFlags: nil, hrQualityFlags: 5,
                spo2CandidateRaw: nil, spo2CandidatePct: oxygen.pct, spo2CandidateKind: oxygen.kind,
                signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
            ))
            v21Frames.append(makeV21Frame(packetType: 0x2F, unix: UInt32(u), seq: UInt32(500 + i)))
        }
        let v26Frames = makeV26Frames(startUnix: baseUnix, count: count)
        _ = try db.commitRevisionEvidenceBatched(source: "BAND-E2E", frames: v21Frames + v26Frames)

        let writer = HistoricalArchiveWriter(url: archiveURL)
        let exp = expectation(description: "e2e windowed hydration")
        var snapshot: HistoricalArchiveWriter.RevisionEvidenceSnapshotResult?
        writer.revisionEvidenceWithOpticalBursts(
            source: "BAND-E2E",
            revisions: [16, 17, 20, 21, 22, 26],
            limitPerRevision: 36_000,
            windowStartUnix: Int64(baseUnix),
            windowEndUnixExclusive: Int64(baseUnix + count),
            burstLimit: 2048
        ) { res in
            if case .success(let value) = res { snapshot = value }
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)
        let hydrated = try XCTUnwrap(snapshot)

        let provider = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-E2E",
            archiveRevision: 1,
            hydrationGeneration: 1,
            samples: v18Samples,
            deepFrames: hydrated.recentFrames,
            clockReliable: true,
            persistedV20Bursts: hydrated.opticalV20Bursts,
            persistedV26Bursts: hydrated.opticalV26Bursts
        )
        XCTAssertEqual(provider.imuByUnix.count, count)
        XCTAssertEqual(provider.v26ByUnix.count, count)

        let activity = ActivitySession(
            startUnix: baseUnix, endUnix: baseUnix + count - 1,
            kind: "walk", steps: 0, meanHR: 62, walkTicks: count, runTicks: 0,
            maxHR: 65, strain: 1.0
        )
        let activityReport = try XCTUnwrap(ActivityMotionIntelligence.evaluate(
            provider: provider,
            deviceID: "BAND-E2E",
            activities: [activity],
            sleepSessions: []
        ))
        XCTAssertEqual(activityReport.assessedActivities.first?.imuPairedSeconds, count)

        let sleep = SleepSession.make(
            samples: v18Samples,
            period: SleepPeriod(startUnix: baseUnix, endUnix: baseUnix + count - 1,
                                quietFraction: 1, meanHR: 62, wakeEvents: 0)
        )
        let resp = try XCTUnwrap(RespiratoryEvidenceSummary.evaluate(
            provider: provider,
            deviceID: "BAND-E2E",
            samples: v18Samples,
            session: sleep
        ))
        XCTAssertGreaterThanOrEqual(resp.v26ValidBursts, 1)
    }
}


extension ByteUtilizationRegressionTests {
    func testCancellableRawHydrationPreservesExactWindowAndTransportAtLimit() throws {
        let dir = try makeDir("CancellableRaw")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))
        let base = 1_770_600_000
        let expected = (0..<320).map {
            makeV21Frame(packetType: 0x2F, unix: UInt32(base + $0), seq: UInt32($0 + 1))
        }
        var input = expected
        // Include transport duplicates at the first and last accepted key of
        // both the ascending window and descending tail.
        for index in [0, 9, 310, 319] {
            input.append(makeV21Frame(packetType: 0x2B, unix: UInt32(base + index), seq: UInt32(index + 1)))
        }
        _ = try db.commitRevisionEvidenceBatched(source: "BAND-CANCEL", frames: input)
        let countBefore = try db.revisionEvidenceCounts(source: "BAND-CANCEL")
        var checks = 0
        XCTAssertThrowsError(try db.revisionFramesInWindow(source: "BAND-CANCEL", revisions: [21],
            startUnix: Int64(base), endUnixExclusive: Int64(base + 320), shouldContinue: {
                checks += 1
                return checks < 3
            })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertGreaterThanOrEqual(checks, 3)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-CANCEL"), countBefore)
        XCTAssertEqual(try db.revisionFramesInWindow(source: "BAND-CANCEL", revisions: [21],
            startUnix: Int64(base), endUnixExclusive: Int64(base + 320)), expected)
        XCTAssertEqual(try db.revisionFramesInWindow(source: "BAND-CANCEL", revisions: [21],
            startUnix: Int64(base), endUnixExclusive: Int64(base + 320),
            maxFramesPerRevision: 10), Array(expected.prefix(10)))
        XCTAssertEqual(try db.latestRevisionFrames(source: "BAND-CANCEL", revisions: [21],
            limitPerRevision: 10), Array(expected.suffix(10)))
        XCTAssertThrowsError(try db.latestRevisionFrames(source: "BAND-CANCEL", revisions: [21],
            shouldContinue: { false })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertThrowsError(try db.imuSecondSummaries(source: "BAND-CANCEL",
            shouldContinue: { false })) { XCTAssertTrue($0 is CancellationError) }

        let baseline = try db.imuSecondSummaries(source: "BAND-CANCEL")
        XCTAssertEqual(baseline.count, expected.count)
        var imuChecks = 0
        XCTAssertThrowsError(try db.imuSecondSummaries(source: "BAND-CANCEL", shouldContinue: {
            imuChecks += 1
            return imuChecks < 4
        })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try db.imuSecondSummaries(source: "BAND-CANCEL"), baseline)
    }

    func testArchiveWriterCancelledHydrationReturnsNoPartialSnapshot() throws {
        let dir = try makeDir("CancelledSnapshot")
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = HistoricalArchiveWriter(url: dir.appendingPathComponent("history.json"))
        let callback = expectation(description: "cancelled hydration")
        writer.revisionEvidenceWithOpticalBursts(source: "BAND-CANCEL",
            shouldContinue: { false }) { result in
            switch result {
            case .success: XCTFail("Cancelled hydration returned a snapshot")
            case .failure(let error): XCTAssertTrue(error is CancellationError)
            }
            callback.fulfill()
        }
        wait(for: [callback], timeout: 5)
    }

    func testHistorical0x2FRev24FrameMatchesDatabasePolicyWithoutQuarantine() throws {
        let dir = try makeDir("Rev24")
        defer { try? FileManager.default.removeItem(at: dir) }
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let band = BandLink(
            restoreIdentifier: nil,
            captureDirectory: captures,
            archiveURL: dir.appendingPathComponent("history.json")
        )
        band.setPreferredBandIDForTesting("BAND-REV24")

        var validRev24 = [UInt8](repeating: 0, count: 24)
        validRev24[0] = 0x2F
        validRev24[1] = 24
        validRev24[2] = 0x80
        writeLE32(1, into: &validRev24, offset: 3)
        writeLE32(1_800_000_000, into: &validRev24, offset: 7)
        XCTAssertTrue(HistoryDatabase.validateRevisionFrame(validRev24).isValid)

        let validChunk = Data(Gen5Frame.build(validRev24))
        // Historical frames on the data route still require an active drain.
        band.feedHistoricalDataChunkForTesting(validChunk)
        XCTAssertFalse(band.hasPendingRevisionEntriesForTesting)
        XCTAssertEqual(band.unknownRecordCountForContract, 0)

        band.beginAuthenticatedHistoricalDrainForTesting()
        band.feedHistoricalDataChunkForTesting(validChunk)
        XCTAssertTrue(waitUntil { band.hasPendingRevisionEntriesForTesting })
        XCTAssertEqual(band.unknownRecordCountForContract, 0)
        XCTAssertFalse(band.ingestQuarantined)

        // Await the real persist-only checkpoint. Optional telemetry hydration
        // can be deferred during a drain and is not the durability contract.
        let committed = expectation(description: "historical revision checkpoint")
        band.retryArchivePersistenceForTesting { committed.fulfill() }
        wait(for: [committed], timeout: 5)
        XCTAssertFalse(band.hasPendingRevisionEntriesForTesting)
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"), readOnly: true)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-REV24")[24], 1)

        // CRC-valid transport does not make a malformed rev-24 payload eligible.
        var badRev24 = validRev24
        writeLE32(0, into: &badRev24, offset: 7)
        XCTAssertFalse(HistoryDatabase.validateRevisionFrame(badRev24).isValid)
        band.feedHistoricalDataChunkForTesting(Data(Gen5Frame.build(badRev24)))
        XCTAssertTrue(waitUntil { band.unknownRecordCountForContract == 1 })
        XCTAssertFalse(band.hasPendingRevisionEntriesForTesting)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-REV24")[24], 1)
    }
}

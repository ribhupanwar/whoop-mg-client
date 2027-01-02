import SQLite3
import XCTest
@testable import Strap

final class HistoryCorruptionEvidenceTests: XCTestCase {
    private struct Injected: Error {}
    private let base = 1_800_000_000
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private var archiveURL: URL { directory.appendingPathComponent("history.json") }
    private var databaseURL: URL { directory.appendingPathComponent("history.sqlite") }
    private var quarantine: URL { HistoryCorruptionEvidence.quarantineDirectory(for: databaseURL) }

    private func sample(_ offset: Int) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(offset),
                                     unix: UInt32(base + offset), subsecQ15: 0),
            heartRate: 62, rrIntervalsMS: [920], dynamicAccelG: 0.02,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: 100, stepCadence: nil, activityClass: 0,
            skinTempC: 33.4, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 2, cardiacFlags: nil, hrQualityFlags: 5,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    private func rows(at url: URL) throws -> Int {
        try HistoryDatabase(url: url).samples(from: base, through: base + 10_000).count
    }

    private func seed(_ count: Int, at url: URL) throws {
        let database = try HistoryDatabase(url: url)
        XCTAssertEqual(try database.commit((0..<count).map { sample($0) }, token: "seed"), count)
    }

    private func seedRawOnly(_ count: Int, at url: URL) throws {
        do {
            let database = try HistoryDatabase(url: url)
            XCTAssertEqual(try database.commit((0..<count).map { sample($0) }, token: nil), count)
        }
        // This synthetic legacy fixture predates the optional durable step
        // receipt schema. Do not make its compatibility depend on the date
        // of CI or accidentally certify new source receipts without a seal.
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, "DROP TABLE IF EXISTS durable_step_observation_v1", nil, nil, nil), SQLITE_OK)
    }

    /// Damages one index page: the integrity check fails, history rows stay readable.
    private func damageIndexPage() throws {
        var page = 0
        var pageSize = 0
        do {
            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
            defer { sqlite3_close(handle) }
            func number(_ sql: String) throws -> Int {
                var statement: OpaquePointer?
                XCTAssertEqual(sqlite3_prepare_v2(handle, sql, -1, &statement, nil), SQLITE_OK)
                defer { sqlite3_finalize(statement) }
                XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
                return Int(sqlite3_column_int64(statement, 0))
            }
            page = try number("SELECT rootpage FROM sqlite_master WHERE name = 'live_rr_unix'")
            pageSize = try number("PRAGMA page_size")
            XCTAssertEqual(sqlite3_wal_checkpoint_v2(handle, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil), SQLITE_OK)
        }
        let file = try FileHandle(forWritingTo: databaseURL)
        defer { try? file.close() }
        try file.seek(toOffset: UInt64((page - 1) * pageSize))
        try file.write(contentsOf: Data(repeating: 0xAA, count: pageSize))
        XCTAssertFalse(HistoryDatabase.quickCheckIntegrity(at: databaseURL).ok)
    }

    private func merge(_ writer: HistoricalArchiveWriter) throws -> [V18Sample] {
        let done = expectation(description: "merge")
        var outcome: Result<[V18Sample], Error>?
        writer.merge([]) { outcome = $0; done.fulfill() }
        wait(for: [done], timeout: 20)
        return try XCTUnwrap(outcome).get()
    }

    private func writeMarker(phase: String) throws {
        let json = "{\"phase\":\"\(phase)\",\"evidence\":[],\"rows\":3,\"salvage\":" +
            "{\"samples\":0,\"liveRR\":0,\"revisionFrames\":0,\"unreadableRows\":0,\"unreadableSources\":0}}"
        try Data(json.utf8).write(to: HistoryCorruptionRecovery.markerURL(for: databaseURL))
    }

    // MARK: - Evidence

    func testRowsThatExistOnlyInTheWALSurviveInAVerifiedPair() throws {
        let writer = try HistoryDatabase(url: databaseURL)
        XCTAssertEqual(try writer.commit((0..<12).map { sample($0) }, token: "seed"), 12)
        try withExtendedLifetime(writer) {
            let mainOnly = directory.appendingPathComponent("main-only.sqlite")
            try FileManager.default.copyItem(at: databaseURL, to: mainOnly)
            XCTAssertEqual(try rows(at: mainOnly), 0, "A main-file copy alone loses committed rows")

            let preserved = try HistoryCorruptionEvidence.preserve(databaseURL: databaseURL)
            XCTAssertEqual(try HistoryCorruptionEvidence.preserve(databaseURL: databaseURL), preserved)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: quarantine.path).count, 2)

            // A truncated copy is detected and replaced, never trusted by name.
            try Data().write(to: preserved)
            XCTAssertEqual(try HistoryCorruptionEvidence.preserve(databaseURL: databaseURL), preserved)
            XCTAssertEqual(try rows(at: preserved), 12)
        }
    }

    // MARK: - Recovery

    func testHealthyDatabaseIsLeftAlone() throws {
        try seed(3, at: databaseURL)
        XCTAssertEqual(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL), .healthy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: quarantine.path))
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(databaseURL))
    }

    func testReadableRowsAreSalvagedFromACorruptDatabase() throws {
        try seed(500, at: databaseURL)
        try damageIndexPage()
        var salvage = HistoryCorruptionRecovery.Salvage()
        let outcome = try HistoryCorruptionRecovery.recover(databaseURL: databaseURL, report: { salvage = $0 })
        guard case .recovered(let evidence, let restored) = outcome else {
            return XCTFail("Expected recovery")
        }
        XCTAssertEqual(restored, 500)
        XCTAssertEqual(salvage.samples, 500)
        XCTAssertTrue(FileManager.default.fileExists(atPath: evidence.path))
        XCTAssertTrue(HistoryDatabase.quickCheckIntegrity(at: databaseURL).ok)
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(databaseURL))
        XCTAssertEqual(try rows(at: databaseURL), 500)
    }

    func testFailedRebuildKeepsTheOriginalAndResumes() throws {
        try seed(40, at: databaseURL)
        try damageIndexPage()
        let original = try Data(contentsOf: databaseURL)
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(
            databaseURL: databaseURL, additionalRecovery: { _ in throw Injected() }))
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
        let stage = directory.appendingPathComponent("recovering-history.sqlite")
        let stageBytes = try Data(contentsOf: stage), stageWAL = try nonemptyWAL(at: stage)

        guard case .recovered(_, let restored) = try HistoryCorruptionRecovery.recover(databaseURL: databaseURL)
        else { return XCTFail("Expected resumed recovery") }
        XCTAssertEqual(restored, 40)
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(databaseURL))
        try assertAbandonedPair(stage: stage, main: stageBytes, wal: stageWAL)
    }

    func testWriterResumesAnInterruptedRebuildWithoutLosingRows() throws {
        try seed(5, at: databaseURL)
        try writeMarker(phase: "building")
        let writer = HistoricalArchiveWriter(url: archiveURL,
                                             captureDirectory: directory.appendingPathComponent("captures"))
        XCTAssertEqual(try merge(writer).count, 5)
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(databaseURL))
    }

    func testWriterFinishesAnInterruptedPromotion() throws {
        let staged = directory.appendingPathComponent("recovering-history.sqlite")
        // The predecessor no-seal compatibility case is truly raw-only.
        // A separate regression rejects an old stage containing token metadata.
        try seedRawOnly(3, at: staged)
        try Data("CORRUPT".utf8).write(to: databaseURL)
        try writeMarker(phase: "promoting")
        let writer = HistoricalArchiveWriter(url: archiveURL,
                                             captureDirectory: directory.appendingPathComponent("captures"))
        XCTAssertEqual(try merge(writer).count, 3)
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(databaseURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
    }

    func testMissingPromotionStageDoesNotAcceptCorruptOriginal() throws {
        let original = Data("CORRUPT".utf8)
        try original.write(to: databaseURL)
        try writeMarker(phase: "promoting")
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL))
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
    }

    func testInvalidMarkerDoesNotGuessQuarantineOwnership() throws {
        try seed(3, at: databaseURL)
        try Data("broken marker".utf8).write(to: HistoryCorruptionRecovery.markerURL(for: databaseURL))
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL))
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
        XCTAssertEqual(try rows(at: databaseURL), 3)
    }

    // MARK: - Corrupted-row handling

    func testValidIncomingRowReplacesAnUndecodableStoredRow() throws {
        try seed(3, at: databaseURL)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let damage = "UPDATE history_sample SET payload = x'00' WHERE unix = \(base + 1)"
        XCTAssertEqual(sqlite3_exec(handle, damage, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)

        let database = try HistoryDatabase(url: databaseURL)
        // The valid row must be stored, not skipped while the commit reports success.
        XCTAssertEqual(try database.commit([sample(1)]), 1)
        XCTAssertEqual(try database.samples(from: base, through: base + 10).count, 3)
        XCTAssertEqual(try database.historySampleCount(), 3)
    }

    func testSalvagePreservesVerifiedCaptureInventoryOwnershipWithoutDefaults() throws {
        do {
            let db = try HistoryDatabase(url: databaseURL)
            try db.commit([sample(0), sample(1)])
            try db.registerCaptureSource(filename: "owned-a.jsonl", source: "BAND-SALVAGE-A", confidence: "explicit_runtime")
            try db.registerCaptureSource(filename: "owned-b.jsonl", source: "BAND-SALVAGE-B", confidence: "verified_payload_anchor")
            try db.registerCaptureSource(filename: "unverified.jsonl", source: "BAND-UNVERIFIED", confidence: "unverified")
        }
        // Corrupt an unrelated index, not the entire file. The verified
        // ownership table must remain readable in the quarantined evidence.
        try damageIndexPage()

        let outcome = try HistoryCorruptionRecovery.recover(databaseURL: databaseURL)
        guard case .recovered(_, let restored) = outcome else {
            return XCTFail("Expected corruption recovery")
        }
        XCTAssertEqual(restored, 2)
        let rebuilt = try HistoryDatabase(url: databaseURL)
        XCTAssertEqual(try rebuilt.attributedSource(forCapture: "owned-a.jsonl"), "BAND-SALVAGE-A")
        XCTAssertEqual(try rebuilt.attributedSource(forCapture: "owned-b.jsonl"), "BAND-SALVAGE-B")
        XCTAssertEqual(try rebuilt.captureInventoryEntry(filename: "owned-b.jsonl")?.sourceConfidence, "verified_payload_anchor")
        XCTAssertNil(try rebuilt.attributedSource(forCapture: "unverified.jsonl"))
        XCTAssertEqual(try rebuilt.historySampleCount(), 2)
    }

    func testCompletelyDestroyedInventoryDoesNotInventCaptureOwnership() throws {
        do {
            let db = try HistoryDatabase(url: databaseURL)
            try db.registerCaptureSource(filename: "lost.jsonl", source: "BAND-LOST")
        }
        // A seven-byte replacement contains no SQLite pages or ownership.
        let destroyed = Data("CORRUPT".utf8)
        try destroyed.write(to: databaseURL)
        guard case .recovered(let evidence, _) = try HistoryCorruptionRecovery.recover(databaseURL: databaseURL) else {
            return XCTFail("Expected corruption recovery")
        }
        XCTAssertEqual(try Data(contentsOf: evidence), destroyed)
        let rebuilt = try HistoryDatabase(url: databaseURL)
        XCTAssertNil(try rebuilt.attributedSource(forCapture: "lost.jsonl"))
    }

    private func r17(_ sequence: UInt32, body: UInt8) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 228)
        frame[0] = 0x2F
        frame[1] = 17
        frame[50] = body
        for i in 0..<4 {
            frame[3 + i] = UInt8(truncatingIfNeeded: sequence >> (8 * i))
            frame[7 + i] = UInt8(truncatingIfNeeded: UInt32(base) >> (8 * i))
        }
        return frame
    }

    private func rawRevisionLine(_ frame: [UInt8]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: [
            "uuid": "history",
            "chunk": Gen5Frame.build(frame).map { String(format: "%02x", $0) }.joined()
        ])
        data.append(0x0A)
        return data
    }

    func testCorruptionSalvagePreservesAnchorProvenanceConflictWitnessAndCapturePrefix() throws {
        let inferred = r17(1, body: 1)
        let primary = r17(2, body: 2)
        let alternate = r17(2, body: 3)
        let runtime = r17(3, body: 4)
        let captureA = try rawRevisionLine(r17(4, body: 5))
        let replacement = try rawRevisionLine(r17(5, body: 6))
        XCTAssertEqual(captureA.count, replacement.count)
        let captures = directory.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let capture = captures.appendingPathComponent("owned.jsonl")
        try captureA.write(to: capture)
        let prior = try HistoryDatabase.verifiedPrefixSnapshot(
            of: capture, expectedPriorBytes: 0, expectedPriorSha256: nil,
            targetPrefixBytes: Int64(captureA.count))
        let oldModified = try XCTUnwrap(try capture.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        do {
            let db = try HistoryDatabase(url: databaseURL)
            _ = try db.commit([sample(0)])
            _ = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [inferred], provenance: "inferred_anchor")
            let conflict = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [primary, alternate])
            XCTAssertEqual(conflict.conflictingPayloads, 1)
            _ = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [runtime])
            XCTAssertEqual(try db.matchRevisionPayloadAnchor(inferred), .none)
            XCTAssertEqual(try db.matchRevisionPayloadAnchor(primary), .conflictedOrAmbiguous)
            XCTAssertEqual(try db.matchRevisionPayloadAnchor(runtime),
                           .matched(source: "BAND-A", key: .init(revision: 17, epoch: UInt32(base), subsec: 0, sequence: 3)))
            try db.checkpointCaptureFileMetadata(
                filename: capture.lastPathComponent, source: "BAND-A", fileSize: prior.fileSize,
                modifiedUnix: oldModified.timeIntervalSince1970, prefixBytes: prior.prefixBytes,
                prefixSha256: prior.prefixSha256, status: "closed")
            XCTAssertThrowsError(try db.registerCaptureSource(filename: capture.lastPathComponent, source: "BAND-B"))
        }
        try replacement.write(to: capture)
        try damageIndexPage()
        var replay: HistoricalCaptureRecovery.ReplayAudit?
        let outcome = try HistoryCorruptionRecovery.recover(databaseURL: databaseURL,
            additionalRecovery: { staged in
                replay = try HistoricalCaptureRecovery.replayIntoAudited(directory: captures, database: staged,
                                                                          sourceResolver: { _ in nil })
            })
        guard case .recovered = outcome else { return XCTFail("Expected verified recovery") }
        let db = try HistoryDatabase(url: databaseURL)
        XCTAssertEqual(try db.matchRevisionPayloadAnchor(inferred), .none)
        XCTAssertEqual(try db.matchRevisionPayloadAnchor(primary), .conflictedOrAmbiguous)
        XCTAssertEqual(try db.matchRevisionPayloadAnchor(runtime),
                       .matched(source: "BAND-A", key: .init(revision: 17, epoch: UInt32(base), subsec: 0, sequence: 3)))
        XCTAssertEqual(try db.matchRevisionPayloadAnchor(r17(5, body: 6)), .none)
        XCTAssertEqual(replay?.skippedChangedOrReplacedFiles, 1)
        XCTAssertEqual(try db.historySampleCount(), 1)
        let restored = try XCTUnwrap(try db.captureInventoryEntry(filename: capture.lastPathComponent))
        XCTAssertEqual(restored.source, "BAND-A")
        XCTAssertEqual(restored.fileSize, prior.fileSize)
        XCTAssertEqual(restored.prefixBytes, prior.prefixBytes)
        XCTAssertEqual(restored.prefixSha256, prior.prefixSha256)
        XCTAssertEqual(restored.lastError, "Conflicting capture source registration rejected")
        XCTAssertFalse(restored.revisionComplete)
        XCTAssertFalse(restored.v18Complete)
        XCTAssertEqual(restored.committedOffset, 0)
        XCTAssertEqual(try Data(contentsOf: capture), replacement)
    }

    func testMalformedConflictAuthorityBlocksPromotionAndKeepsOriginal() throws {
        do {
            let db = try HistoryDatabase(url: databaseURL)
            _ = try db.commit([sample(0)])
            _ = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [r17(1, body: 1), r17(1, body: 2)])
        }
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "UPDATE revision_evidence_conflict SET first_payload_sha256='invalid'", nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        try damageIndexPage()
        let original = try Data(contentsOf: databaseURL)
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL)) {
            XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked)
        }
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: quarantine.path).contains { $0.hasPrefix("evidence-") })
    }


    private func writeEvidenceMarker(phase: String, members: [String], rows: Int) throws {
        let payload: [String: Any] = [
            "phase": phase, "evidence": members, "rows": rows,
            "salvage": ["samples": 0, "liveRR": 0, "revisionFrames": 0,
                        "unreadableRows": 0, "unreadableSources": 0]
        ]
        try JSONSerialization.data(withJSONObject: payload).write(to: HistoryCorruptionRecovery.markerURL(for: databaseURL))
    }

    func testRecoveryCannotForgetAnOlderPreservedWALOrMember() throws {
        let primary = r17(1, body: 1)
        let alternate = r17(1, body: 2)
        // Keep the committed conflicting row in a live WAL while creating the
        // first named evidence pair. A later bare primary is not authoritative
        // if the marker still expects that earlier conflict-bearing pair.
        var preserved: URL!
        do {
            let db = try HistoryDatabase(url: databaseURL)
            _ = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [primary])
            _ = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [alternate])
            XCTAssertEqual(try db.matchRevisionPayloadAnchor(primary), .conflictedOrAmbiguous)
            try withExtendedLifetime(db) {
                preserved = try HistoryCorruptionEvidence.preserve(databaseURL: databaseURL)
            }
        }
        let preservedWAL = URL(fileURLWithPath: preserved.path + "-wal")
        XCTAssertTrue(FileManager.default.fileExists(atPath: preservedWAL.path))
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "DELETE FROM revision_evidence_conflict", nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        try writeEvidenceMarker(phase: "building", members: [preserved.lastPathComponent], rows: 0)
        let original = try Data(contentsOf: databaseURL)
        try FileManager.default.removeItem(at: preservedWAL)
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL)) {
            XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked)
        }
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
        // A missing earlier main file is also not a negative proof.
        try FileManager.default.removeItem(at: preserved)
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL)) {
            XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked)
        }
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
    }

    func testViewBackedRevisionConflictAuthorityIsNotAnAbsentLegacyTable() throws {
        do {
            let db = try HistoryDatabase(url: databaseURL)
            _ = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [r17(1, body: 1), r17(1, body: 2)])
        }
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, """
            ALTER TABLE revision_evidence_conflict RENAME TO old_conflict_records;
            CREATE VIEW revision_evidence_conflict AS SELECT * FROM old_conflict_records;
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        try damageIndexPage()
        let original = try Data(contentsOf: databaseURL)
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL)) {
            XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked)
        }
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
    }


    func testLivePromotionGuardUsesFreshNonFollowingPathAndRetainsEvidence() throws {
        let original = Data(repeating: 0xAB, count: 512)
        try original.write(to: databaseURL)
        let retained = try HistoryCorruptionEvidence.preserve(databaseURL: databaseURL)
        let names = [retained.lastPathComponent]
        let moved = directory.appendingPathComponent("guard-original.sqlite")
        XCTAssertEqual(try databaseURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile, true)
        XCTAssertNoThrow(try HistoryCorruptionEvidence.verifyLiveOriginalForPromotion(at: databaseURL,
            evidenceDirectory: quarantine, evidenceNames: names))
        try FileManager.default.moveItem(at: databaseURL, to: moved)
        try FileManager.default.createDirectory(at: databaseURL, withIntermediateDirectories: false)
        XCTAssertThrowsError(try HistoryCorruptionEvidence.verifyLiveOriginalForPromotion(at: databaseURL,
            evidenceDirectory: quarantine, evidenceNames: names)) {
            XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked, String(describing: $0))
        }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: databaseURL.path)[.type] as? FileAttributeType, .typeDirectory)
        try FileManager.default.removeItem(at: databaseURL)
        let missing = directory.appendingPathComponent("nonexistent.sqlite")
        try FileManager.default.createSymbolicLink(at: databaseURL, withDestinationURL: missing)
        let linkTarget = try FileManager.default.destinationOfSymbolicLink(atPath: databaseURL.path)
        XCTAssertThrowsError(try HistoryCorruptionEvidence.verifyLiveOriginalForPromotion(at: databaseURL,
            evidenceDirectory: quarantine, evidenceNames: names)) {
            XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked, String(describing: $0))
        }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: databaseURL.path), linkTarget)
        XCTAssertEqual(try Data(contentsOf: retained), original)
        XCTAssertEqual(try Data(contentsOf: moved), original)
        try FileManager.default.removeItem(at: databaseURL)
        try FileManager.default.moveItem(at: moved, to: databaseURL)
        XCTAssertNoThrow(try HistoryCorruptionEvidence.verifyLiveOriginalForPromotion(at: databaseURL,
            evidenceDirectory: quarantine, evidenceNames: names))
    }

    /// Exercise the real recovery's interruption after the promoting marker
    /// was sealed, not a manually fabricated current-policy receipt.
    private func makeSealInterruptedBeforeRename() throws -> URL {
        do {
            let db = try HistoryDatabase(url: databaseURL)
            _ = try db.commit([sample(0)])
            _ = try db.commitRevisionEvidenceBatchedAudited(
                source: "BAND-A", frames: [r17(1, body: 1)], provenance: "inferred_anchor")
            _ = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [r17(2, body: 2), r17(2, body: 3)])
            _ = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [r17(3, body: 4)])
        }
        try damageIndexPage()
        let original = try Data(contentsOf: databaseURL)
        // Apple URL metadata may be cached until a later run-loop turn. The
        // live guard must inspect the actual on-disk replacement.
        XCTAssertEqual(try databaseURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile, true)
        let moved = directory.appendingPathComponent("retained-test-original.sqlite")
        // Fault injection on the synthetic fixture only: an empty directory
        // at the destination forces the current-original guard to hold once
        // the marker and stage have been fsynced. Restore the exact original afterward.
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL,
            additionalRecovery: { _ in
                try FileManager.default.moveItem(at: self.databaseURL, to: moved)
                try FileManager.default.createDirectory(at: self.databaseURL, withIntermediateDirectories: false)
            })) {
                XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked, "Unexpected recovery error: \(type(of: $0)): \($0.localizedDescription)")
            }
        try FileManager.default.removeItem(at: databaseURL)
        try FileManager.default.moveItem(at: moved, to: databaseURL)
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
        let staged = directory.appendingPathComponent("recovering-history.sqlite")
        let marker = try JSONSerialization.jsonObject(
            with: Data(contentsOf: HistoryCorruptionRecovery.markerURL(for: databaseURL))) as? [String: Any]
        let seal = try XCTUnwrap(marker?["authoritySeal"] as? [String: Any])
        XCTAssertEqual(marker?["phase"] as? String, "promoting")
        XCTAssertEqual(seal["policyVersion"] as? Int, 1)
        XCTAssertEqual(seal["evidence"] as? [String], marker?["evidence"] as? [String])
        XCTAssertEqual(seal["rows"] as? Int, marker?["rows"] as? Int)
        XCTAssertEqual(seal["databaseSHA256"] as? String, try HistoryCorruptionEvidence.sealedDatabaseSHA256(at: staged))
        return staged
    }

    private func cloneInterruptedSeal(staged: URL, label: String, afterRename: Bool) throws -> (active: URL, stage: URL, marker: URL) {
        let dir = directory.appendingPathComponent(label, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let active = dir.appendingPathComponent("history.sqlite")
        let stage = dir.appendingPathComponent("recovering-history.sqlite")
        try FileManager.default.copyItem(at: quarantine, to: HistoryCorruptionEvidence.quarantineDirectory(for: active))
        if !afterRename { try FileManager.default.copyItem(at: databaseURL, to: active) }
        try FileManager.default.copyItem(at: staged, to: afterRename ? active : stage)
        let marker = HistoryCorruptionRecovery.markerURL(for: active)
        try FileManager.default.copyItem(at: HistoryCorruptionRecovery.markerURL(for: databaseURL), to: marker)
        return (active, stage, marker)
    }

    func testVersionedAuthoritySealResumesIdenticalBytesBeforeAndAfterRename() throws {
        let staged = try makeSealInterruptedBeforeRename()
        let sealedBytes = try Data(contentsOf: staged)
        for afterRename in [false, true] {
            let clone = try cloneInterruptedSeal(staged: staged, label: "resume-\(afterRename)", afterRename: afterRename)
            let outcome = try HistoryCorruptionRecovery.recover(databaseURL: clone.active,
                additionalRecovery: { _ in XCTFail("Already sealed promotion must not rebuild") })
            guard case .recovered(_, let count) = outcome else { return XCTFail("Expected exact sealed recovery") }
            XCTAssertEqual(count, 1)
            XCTAssertEqual(try Data(contentsOf: clone.active), sealedBytes)
            XCTAssertFalse(FileManager.default.fileExists(atPath: clone.stage.path))
            XCTAssertFalse(HistoryCorruptionRecovery.isPending(clone.active))
            let db = try HistoryDatabase(url: clone.active, readOnly: true)
            XCTAssertEqual(try db.matchRevisionPayloadAnchor(r17(1, body: 1)), .none)
            XCTAssertEqual(try db.matchRevisionPayloadAnchor(r17(2, body: 2)), .conflictedOrAmbiguous)
            XCTAssertEqual(try db.matchRevisionPayloadAnchor(r17(3, body: 4)),
                           .matched(source: "BAND-A", key: .init(revision: 17, epoch: UInt32(base), subsec: 0, sequence: 3)))
        }
    }

    func testPromotionWithUnknownSealOldUnsealedAuthorityOrSameCountMutationHoldsBothPlacements() throws {
        let staged = try makeSealInterruptedBeforeRename()
        for afterRename in [false, true] {
            for fault in ["unknown-version", "legacy-marker", "missing-members", "same-count-mutation", "nonempty-wal"] {
                let clone = try cloneInterruptedSeal(staged: staged, label: "\(fault)-\(afterRename)", afterRename: afterRename)
                let candidate = afterRename ? clone.active : clone.stage
                switch fault {
                case "unknown-version", "legacy-marker", "missing-members":
                    var marker = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: clone.marker)) as? [String: Any])
                    if fault == "unknown-version" {
                        var seal = try XCTUnwrap(marker["authoritySeal"] as? [String: Any])
                        seal["policyVersion"] = 99
                        marker["authoritySeal"] = seal
                    } else if fault == "legacy-marker" {
                        marker.removeValue(forKey: "authoritySeal")
                    } else {
                        marker["evidence"] = [String]()
                    }
                    try JSONSerialization.data(withJSONObject: marker).write(to: clone.marker)
                case "same-count-mutation":
                    var handle: OpaquePointer?
                    XCTAssertEqual(sqlite3_open_v2(candidate.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
                    XCTAssertEqual(sqlite3_exec(handle, "UPDATE revision_evidence SET provenance='runtime' WHERE sequence=1", nil, nil, nil), SQLITE_OK)
                    sqlite3_close(handle)
                    XCTAssertEqual(try HistoryDatabase(url: candidate, readOnly: true).historySampleCount(), 1)
                case "nonempty-wal":
                    try Data([1, 2, 3]).write(to: URL(fileURLWithPath: candidate.path + "-wal"))
                default:
                    XCTFail("Unknown synthetic fault")
                }
                let active = try Data(contentsOf: clone.active)
                let candidateBytes = try Data(contentsOf: candidate)
                let markerBytes = try Data(contentsOf: clone.marker)
                XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: clone.active)) {
                    XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked, "\(fault) \($0)")
                }
                XCTAssertEqual(try Data(contentsOf: clone.active), active, fault)
                XCTAssertEqual(try Data(contentsOf: candidate), candidateBytes, fault)
                XCTAssertEqual(try Data(contentsOf: clone.marker), markerBytes, fault)
            }
        }
    }

    func testLegacyEvidenceEmptyV18OnlyAfterRenameStillResumes() throws {
        try seedRawOnly(3, at: databaseURL)
        let bytes = try Data(contentsOf: databaseURL)
        try writeMarker(phase: "promoting")
        guard case .recovered(_, let count) = try HistoryCorruptionRecovery.recover(databaseURL: databaseURL) else {
            return XCTFail("Expected evidence-empty predecessor V18-only recovery")
        }
        XCTAssertEqual(count, 3)
        XCTAssertEqual(try Data(contentsOf: databaseURL), bytes)
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(databaseURL))
    }


    func testCurrentSealCannotOverwriteChangedOriginalOrNewLiveJournal() throws {
        let staged = try makeSealInterruptedBeforeRename()
        for fault in ["changed-original", "new-wal", "rollback-journal", "dangling-symlink"] {
            let clone = try cloneInterruptedSeal(staged: staged, label: "original-\(fault)", afterRename: false)
            let stageBytes = try Data(contentsOf: clone.stage)
            let markerBytes = try Data(contentsOf: clone.marker)
            if fault == "changed-original" {
                // Replace the original with a different valid raw database.
                try FileManager.default.removeItem(at: clone.active)
                try seedRawOnly(5, at: clone.active)
            } else if fault == "dangling-symlink" {
                try FileManager.default.removeItem(at: clone.active)
                try FileManager.default.createSymbolicLink(at: clone.active,
                    withDestinationURL: directory.appendingPathComponent("missing-original.sqlite"))
            } else {
                let suffix = fault == "new-wal" ? "-wal" : "-journal"
                try Data([1, 2, 3]).write(to: URL(fileURLWithPath: clone.active.path + suffix))
            }
            let original = fault == "dangling-symlink" ? nil : try Data(contentsOf: clone.active)
            XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: clone.active)) {
                XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked, "\(fault) \($0)")
            }
            if let original {
                XCTAssertEqual(try Data(contentsOf: clone.active), original)
            } else {
                XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: clone.active.path),
                               directory.appendingPathComponent("missing-original.sqlite").path)
            }
            if fault == "new-wal" || fault == "rollback-journal" {
                let suffix = fault == "new-wal" ? "-wal" : "-journal"
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: clone.active.path + suffix)), Data([1, 2, 3]))
            }
            XCTAssertEqual(try Data(contentsOf: clone.stage), stageBytes)
            XCTAssertEqual(try Data(contentsOf: clone.marker), markerBytes)
        }
    }

    func testLegacyUnsealedTokenOrDerivedAuthorityIsNotRawOnly() throws {
        for fault in ["last_history_chunk", "derived"] {
            let dir = directory.appendingPathComponent("legacy-\(fault)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let active = dir.appendingPathComponent("history.sqlite")
            let stage = dir.appendingPathComponent("recovering-history.sqlite")
            if fault == "last_history_chunk" {
                try seed(3, at: stage)
            } else {
                try seedRawOnly(3, at: stage)
                var handle: OpaquePointer?
                XCTAssertEqual(sqlite3_open_v2(stage.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
                XCTAssertEqual(sqlite3_exec(handle, "INSERT INTO imu_second_summary(source,unix,payload) VALUES ('BAND-A',1800000000,x'01')", nil, nil, nil), SQLITE_OK)
                sqlite3_close(handle)
            }
            let marker = HistoryCorruptionRecovery.markerURL(for: active)
            let payload: [String: Any] = ["phase": "promoting", "evidence": [String](), "rows": 3,
                "salvage": ["samples": 3, "liveRR": 0, "revisionFrames": 0, "unreadableRows": 0, "unreadableSources": 0]]
            try JSONSerialization.data(withJSONObject: payload).write(to: marker)
            let stageBytes = try Data(contentsOf: stage), markerBytes = try Data(contentsOf: marker)
            XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: active)) {
                XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: active.path))
            XCTAssertEqual(try Data(contentsOf: stage), stageBytes)
            XCTAssertEqual(try Data(contentsOf: marker), markerBytes)
        }
    }

    func testLegacyRawOnlyStageCannotReplaceDistinctLiveArchive() throws {
        try seedRawOnly(5, at: databaseURL)
        let staged = directory.appendingPathComponent("recovering-history.sqlite")
        try seedRawOnly(3, at: staged)
        try writeMarker(phase: "promoting")
        let original = try Data(contentsOf: databaseURL)
        let stageBytes = try Data(contentsOf: staged)
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL)) {
            XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked)
        }
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
        XCTAssertEqual(try Data(contentsOf: staged), stageBytes)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
    }


    func testLegacyRawOnlySchemaRejectsNoncanonicalKeyTypeOrAdditionalConstraint() throws {
        for fault in ["missing-pk", "wrong-type", "unique-index", "stored-text"] {
            let dir = directory.appendingPathComponent("legacy-schema-\(fault)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let active = dir.appendingPathComponent("history.sqlite")
            let stage = dir.appendingPathComponent("recovering-history.sqlite")
            try seedRawOnly(3, at: stage)
            let mutation: String
            switch fault {
            case "missing-pk":
                mutation = """
                    ALTER TABLE history_sample RENAME TO old_raw_fixture;
                    CREATE TABLE history_sample (unix INTEGER, payload BLOB NOT NULL);
                    INSERT INTO history_sample SELECT * FROM old_raw_fixture;
                    DROP TABLE old_raw_fixture;
                    """
            case "wrong-type":
                mutation = """
                    ALTER TABLE history_sample RENAME TO old_raw_fixture;
                    CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload TEXT NOT NULL);
                    INSERT INTO history_sample SELECT * FROM old_raw_fixture;
                    DROP TABLE old_raw_fixture;
                    """
            case "unique-index":
                mutation = "CREATE UNIQUE INDEX test_extra_unique ON history_sample(payload)"
            default:
                mutation = "UPDATE history_sample SET payload='not-a-blob' WHERE unix=\(base)"
            }
            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(stage.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
            XCTAssertEqual(sqlite3_exec(handle, mutation, nil, nil, nil), SQLITE_OK)
            sqlite3_close(handle)
            let marker = HistoryCorruptionRecovery.markerURL(for: active)
            let payload: [String: Any] = ["phase": "promoting", "evidence": [String](), "rows": 3,
                "salvage": ["samples": 3, "liveRR": 0, "revisionFrames": 0, "unreadableRows": 0, "unreadableSources": 0]]
            try JSONSerialization.data(withJSONObject: payload).write(to: marker)
            let before = try Data(contentsOf: stage), markerBytes = try Data(contentsOf: marker)
            XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: active)) {
                XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked, fault)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: active.path))
            XCTAssertEqual(try Data(contentsOf: stage), before, fault)
            XCTAssertEqual(try Data(contentsOf: marker), markerBytes, fault)
        }
    }

    // MARK: - Interrupted, unsealed construction stages

    private func writeBuildingMarker(at active: URL, evidence: [String] = []) throws {
        let payload: [String: Any] = ["phase": "building", "evidence": evidence, "rows": 0,
            "salvage": ["samples": 0, "liveRR": 0, "revisionFrames": 0, "unreadableRows": 0, "unreadableSources": 0]]
        try JSONSerialization.data(withJSONObject: payload).write(to: HistoryCorruptionRecovery.markerURL(for: active))
    }

    private func nonemptyWAL(at url: URL) throws -> Data? {
        let journal = URL(fileURLWithPath: url.path + "-wal")
        guard FileManager.default.fileExists(atPath: journal.path) else { return nil }
        let bytes = try Data(contentsOf: journal)
        return bytes.isEmpty ? nil : bytes
    }

    private func assertAbandonedPair(stage: URL, main: Data, wal: Data?) throws {
        let dir = HistoryCorruptionEvidence.quarantineDirectory(for: stage)
        let copies = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let match = try copies.first { url in
            guard url.lastPathComponent.hasSuffix("-" + stage.lastPathComponent),
                  try Data(contentsOf: url) == main else { return false }
            return try nonemptyWAL(at: url) == wal
        }
        let retained = try XCTUnwrap(match, "The abandoned stage must have its own exact retained pair")
        try HistoryCorruptionEvidence.verifyPreservedPair(at: retained, evidenceName: retained.lastPathComponent,
                                                          databaseName: stage.lastPathComponent)
    }

    func testCaughtRebuildFailureCannotDiscardUniqueCommittedStageEvidence() throws {
        try seedRawOnly(3, at: databaseURL)
        try damageIndexPage()
        let original = try Data(contentsOf: databaseURL)
        let originalWAL = try nonemptyWAL(at: databaseURL)
        let unique = r17(55, body: 99)
        let stage = directory.appendingPathComponent("recovering-history.sqlite")
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL,
            additionalRecovery: { rebuilt in
                XCTAssertEqual(try rebuilt.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [unique]).totalInserted, 1)
                throw Injected()
            })) { XCTAssertTrue($0 is Injected) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: stage.path))
        let main = try Data(contentsOf: stage), wal = try nonemptyWAL(at: stage)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL,
            additionalRecovery: { _ in XCTFail("Unverified stage must not restart replay") })) {
                XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked)
            }
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
        XCTAssertEqual(try nonemptyWAL(at: databaseURL), originalWAL)
        XCTAssertEqual(try Data(contentsOf: stage), main)
        XCTAssertEqual(try nonemptyWAL(at: stage), wal)
        try assertAbandonedPair(stage: stage, main: main, wal: wal)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
        let retained = try HistoryDatabase(url: stage, readOnly: true)
        XCTAssertEqual(try retained.matchRevisionPayloadAnchor(unique),
                       .matched(source: "BAND-A", key: .init(revision: 17, epoch: UInt32(base), subsec: 0, sequence: 55)))
        XCTAssertEqual(try retained.historySampleCount(), 3)
    }

    func testInterruptedCommittedWALAllowsOnlyExactRedundantStage() throws {
        let known = r17(3, body: 4), unique = r17(55, body: 99)
        for extra in [false, true] {
            let dir = directory.appendingPathComponent("building-WAL-\(extra)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let active = dir.appendingPathComponent("history.sqlite")
            let stage = dir.appendingPathComponent("recovering-history.sqlite")
            let source = dir.appendingPathComponent("test-writer.sqlite")
            do {
                let db = try HistoryDatabase(url: active)
                _ = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [known])
            }
            let original = try Data(contentsOf: active)
            do {
                let db = try HistoryDatabase(url: source)
                var handle: OpaquePointer?
                XCTAssertEqual(sqlite3_open_v2(source.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
                XCTAssertEqual(sqlite3_exec(handle, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil), SQLITE_OK)
                sqlite3_close(handle)
                _ = try db.commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [extra ? unique : known])
                try FileManager.default.copyItem(at: source, to: stage)
                try FileManager.default.copyItem(atPath: source.path + "-wal", toPath: stage.path + "-wal")
            }
            try writeBuildingMarker(at: active)
            let main = try Data(contentsOf: stage), wal = try XCTUnwrap(nonemptyWAL(at: stage))
            if extra {
                XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: active)) {
                    XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked)
                }
                XCTAssertEqual(try Data(contentsOf: active), original)
                XCTAssertEqual(try Data(contentsOf: stage), main)
                XCTAssertEqual(try nonemptyWAL(at: stage), wal)
                XCTAssertTrue(HistoryCorruptionRecovery.isPending(active))
                let retained = try HistoryDatabase(url: stage, readOnly: true)
                XCTAssertEqual(try retained.matchRevisionPayloadAnchor(unique),
                               .matched(source: "BAND-A", key: .init(revision: 17, epoch: UInt32(base), subsec: 0, sequence: 55)))
            } else {
                guard case .recovered = try HistoryCorruptionRecovery.recover(databaseURL: active)
                else { return XCTFail("Expected exact redundant committed WAL retry") }
                XCTAssertFalse(HistoryCorruptionRecovery.isPending(active))
                XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
                let recovered = try HistoryDatabase(url: active, readOnly: true)
                XCTAssertEqual(try recovered.matchRevisionPayloadAnchor(known),
                               .matched(source: "BAND-A", key: .init(revision: 17, epoch: UInt32(base), subsec: 0, sequence: 3)))
            }
            try assertAbandonedPair(stage: stage, main: main, wal: wal)
        }
    }

    func testInterruptedShadowGymSchemaAdmissionRequiresExactEmptyCurrentShape() throws {
        let fm = FileManager.default
        let originalColumns = "source TEXT NOT NULL, start_unix INTEGER NOT NULL, exercise TEXT NOT NULL, payload BLOB NOT NULL"
        let identityColumns = "session_id TEXT NOT NULL DEFAULT '', set_id TEXT NOT NULL DEFAULT '', revision INTEGER NOT NULL DEFAULT 0, provenance TEXT NOT NULL DEFAULT ''"
        let identityIndex = "CREATE INDEX shadow_gym_set_identity_idx ON shadow_gym_set(source, session_id, set_id)"
        let exactRow = "INSERT INTO shadow_gym_set(source,start_unix,exercise,payload,session_id,set_id,revision,provenance) VALUES ('synthetic',1,'unknown',X'7B7D','session','set',1,'manual')"
        let expectedFields = ["source", "start_unix", "exercise", "payload", "session_id", "set_id", "revision", "provenance"]

        // These SQL mutations are confined to freshly created test-owned
        // fixtures. Never run against an installed archive.
        func sql(_ url: URL, _ statement: String, create: Bool = false) throws {
            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0)
            let opened = sqlite3_open_v2(url.path, &handle, flags, nil)
            guard opened == SQLITE_OK, let handle else {
                if let handle { sqlite3_close(handle) }
                XCTFail("Cannot open synthetic shadow schema fixture")
                throw Injected()
            }
            defer { sqlite3_close(handle) }
            let result = sqlite3_exec(handle, statement, nil, nil, nil)
            XCTAssertEqual(result, SQLITE_OK)
            guard result == SQLITE_OK else { throw Injected() }
        }
        func shadowFields(_ url: URL) throws -> [String] {
            var handle: OpaquePointer?
            let opened = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil)
            guard opened == SQLITE_OK, let handle else {
                if let handle { sqlite3_close(handle) }
                XCTFail("Cannot inspect synthetic shadow fixture")
                throw Injected()
            }
            defer { sqlite3_close(handle) }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "PRAGMA table_xinfo(shadow_gym_set)", -1, &statement, nil) == SQLITE_OK,
                  let statement else { throw Injected() }
            defer { sqlite3_finalize(statement) }
            var fields: [String] = []
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return fields }
                guard status == SQLITE_ROW, let name = sqlite3_column_text(statement, 1) else { throw Injected() }
                fields.append(String(cString: name))
            }
        }
        func createShadow(_ stage: URL, extra: String?,
                          primaryKey: String = "PRIMARY KEY(source, start_unix, exercise)",
                          withIndex: Bool = false) throws {
            let columns = extra.map { originalColumns + ", " + $0 } ?? originalColumns
            try sql(stage, "CREATE TABLE shadow_gym_set (\(columns), \(primaryKey)) WITHOUT ROWID", create: true)
            if withIndex { try sql(stage, identityIndex) }
        }

        for fault in ["current-empty", "legacy-empty", "occupied-duplicate", "unknown-field",
                      "partial", "wrong-default", "wrong-type", "wrong-not-null", "hidden",
                      "wrong-key", "unexpected-index", "missing-index"] {
            let dir = directory.appendingPathComponent("shadow-stage-" + fault, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            let active = dir.appendingPathComponent("history.sqlite")
            let stage = dir.appendingPathComponent("recovering-history.sqlite")
            try seed(3, at: active)

            switch fault {
            case "current-empty", "occupied-duplicate", "unknown-field", "unexpected-index":
                // Exercise the actual app constructor, not a hand-written
                // approximation of the current ALTERed table declaration.
                _ = try HistoryDatabase(url: stage)
                XCTAssertEqual(try shadowFields(stage), expectedFields)
                if fault == "occupied-duplicate" {
                    // Even a duplicate of a current shadow identity row must
                    // stay held until this new authority has a salvage policy.
                    try sql(active, exactRow)
                    try sql(stage, exactRow)
                } else if fault == "unknown-field" {
                    try sql(stage, "ALTER TABLE shadow_gym_set ADD COLUMN unknown_proof TEXT")
                } else if fault == "unexpected-index" {
                    try sql(stage, "CREATE INDEX unexpected_shadow_idx ON shadow_gym_set(revision)")
                }
            case "legacy-empty":
                try createShadow(stage, extra: nil)
                XCTAssertEqual(try shadowFields(stage), Array(expectedFields.prefix(4)))
            case "partial":
                try createShadow(stage, extra: "session_id TEXT NOT NULL DEFAULT ''")
            case "wrong-default":
                try createShadow(stage, extra: identityColumns.replacingOccurrences(
                    of: "revision INTEGER NOT NULL DEFAULT 0", with: "revision INTEGER NOT NULL DEFAULT 1"), withIndex: true)
            case "wrong-type":
                try createShadow(stage, extra: identityColumns.replacingOccurrences(
                    of: "revision INTEGER NOT NULL DEFAULT 0", with: "revision TEXT NOT NULL DEFAULT 0"), withIndex: true)
            case "wrong-not-null":
                try createShadow(stage, extra: identityColumns.replacingOccurrences(
                    of: "provenance TEXT NOT NULL DEFAULT ''", with: "provenance TEXT DEFAULT ''"), withIndex: true)
            case "hidden":
                try createShadow(stage, extra: identityColumns.replacingOccurrences(
                    of: "provenance TEXT NOT NULL DEFAULT ''", with: "provenance TEXT GENERATED ALWAYS AS ('') VIRTUAL"), withIndex: true)
            case "wrong-key":
                try createShadow(stage, extra: identityColumns, primaryKey: "PRIMARY KEY(source, exercise, start_unix)", withIndex: true)
            case "missing-index":
                try createShadow(stage, extra: identityColumns)
            default:
                return XCTFail("Unknown synthetic fixture")
            }

            try writeBuildingMarker(at: active)
            let original = try Data(contentsOf: active), originalWAL = try nonemptyWAL(at: active)
            let main = try Data(contentsOf: stage), wal = try nonemptyWAL(at: stage)
            if fault == "current-empty" || fault == "legacy-empty" {
                guard case .recovered(_, let count) = try HistoryCorruptionRecovery.recover(databaseURL: active) else {
                    return XCTFail("Expected exact empty shadow shape to allow the ordinary retry")
                }
                XCTAssertEqual(count, 3, fault)
                XCTAssertFalse(HistoryCorruptionRecovery.isPending(active), fault)
                XCTAssertEqual(try HistoryDatabase(url: active, readOnly: true).historySampleCount(), 3, fault)
            } else {
                XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: active,
                    additionalRecovery: { _ in XCTFail("Held shadow shape must not restart replay") })) {
                        XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked, fault)
                    }
                XCTAssertEqual(try Data(contentsOf: active), original, fault)
                XCTAssertEqual(try nonemptyWAL(at: active), originalWAL, fault)
                XCTAssertEqual(try Data(contentsOf: stage), main, fault)
                XCTAssertEqual(try nonemptyWAL(at: stage), wal, fault)
                XCTAssertTrue(HistoryCorruptionRecovery.isPending(active), fault)
            }
            try assertAbandonedPair(stage: stage, main: main, wal: wal)
        }
    }

    func testInterruptedStageCannotInventSourceOrIgnoreUnknownSchemaAndWAL() throws {
        let known = r17(3, body: 4)
        for fault in ["source", "provenance", "schema", "unverified-wal", "rollback"] {
            let dir = directory.appendingPathComponent("building-\(fault)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let active = dir.appendingPathComponent("history.sqlite")
            let stage = dir.appendingPathComponent("recovering-history.sqlite")
            do {
                _ = try HistoryDatabase(url: active).commitRevisionEvidenceBatchedAudited(source: "BAND-A", frames: [known])
                _ = try HistoryDatabase(url: stage).commitRevisionEvidenceBatchedAudited(
                    source: fault == "source" ? "BAND-B" : "BAND-A", frames: [known],
                    provenance: fault == "provenance" ? "inferred_anchor" : "runtime")
            }
            if fault == "schema" {
                var handle: OpaquePointer?
                XCTAssertEqual(sqlite3_open_v2(stage.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
                XCTAssertEqual(sqlite3_exec(handle, "ALTER TABLE revision_evidence ADD COLUMN unknown_proof TEXT", nil, nil, nil), SQLITE_OK)
                sqlite3_close(handle)
            } else if fault == "unverified-wal" || fault == "rollback" {
                try Data([1, 2, 3]).write(to: URL(fileURLWithPath: stage.path + (fault == "rollback" ? "-journal" : "-wal")))
            }
            try writeBuildingMarker(at: active)
            let original = try Data(contentsOf: active), main = try Data(contentsOf: stage), wal = try nonemptyWAL(at: stage)
            XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: active,
                additionalRecovery: { _ in XCTFail("Unknown stage must not restart replay") })) {
                    XCTAssertTrue($0 is HistoryCorruptionRecovery.AuthorityBlocked, fault)
                }
            XCTAssertEqual(try Data(contentsOf: active), original)
            XCTAssertEqual(try Data(contentsOf: stage), main)
            XCTAssertEqual(try nonemptyWAL(at: stage), wal)
            if fault == "rollback" {
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: stage.path + "-journal")), Data([1, 2, 3]))
            } else {
                try assertAbandonedPair(stage: stage, main: main, wal: wal)
            }
            XCTAssertTrue(HistoryCorruptionRecovery.isPending(active))
            let marker = try XCTUnwrap(try JSONSerialization.jsonObject(
                with: Data(contentsOf: HistoryCorruptionRecovery.markerURL(for: active))) as? [String: Any])
            XCTAssertEqual(marker["phase"] as? String, "building")
            XCTAssertTrue((marker["evidence"] as? [String])?.allSatisfy { $0.hasSuffix("-history.sqlite") } == true)
        }
    }


}

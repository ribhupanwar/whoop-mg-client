import Foundation
import SQLite3
import XCTest
@testable import Strap

final class BackupCaptureMetadataTests: XCTestCase {
    private struct Fixture {
        let root: URL, support: URL, captures: URL, database: URL, legacy: URL
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let support = root.appendingPathComponent("support")
        let captures = root.appendingPathComponent("captures")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let database = support.appendingPathComponent("strap-history-v18.sqlite")
        _ = try HistoryDatabase(url: database)
        return Fixture(root: root, support: support, captures: captures, database: database,
                       legacy: support.appendingPathComponent("strap-history-v18.json"))
    }

    private func sql(_ fixture: Fixture, _ sql: String) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(fixture.database.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(handle) }
        let status = sqlite3_exec(handle, sql, nil, nil, nil)
        guard status == SQLITE_OK else {
            throw NSError(domain: "BackupCaptureMetadataTests", code: Int(status))
        }
    }

    private func writer(_ fixture: Fixture) -> HistoricalArchiveWriter {
        HistoricalArchiveWriter(url: fixture.legacy, captureDirectory: fixture.captures)
    }

    private func flush(_ writer: HistoricalArchiveWriter, file: StaticString = #filePath,
                       line: UInt = #line) throws -> Result<BackupCaptureVerification, Error> {
        let finished = expectation(description: "Strict backup metadata fence")
        var result: Result<BackupCaptureVerification, Error>?
        writer.flushForBackup { result = $0; finished.fulfill() }
        wait(for: [finished], timeout: 10)
        return try XCTUnwrap(result, file: file, line: line)
    }

    private func enqueueCheckpoint(_ writer: HistoricalArchiveWriter, url: URL, source: String, bytes: Int) {
        writer.checkpointCaptureFileMetadata(url: url, source: source, fileSize: Int64(bytes),
                                            modifiedUnix: 1_800_000_000, status: "closed")
    }

    private func capture(_ fixture: Fixture, filename: String = "runtime.jsonl",
                         data: Data = Data("{}\n".utf8)) throws -> URL {
        let url = fixture.captures.appendingPathComponent(filename)
        try data.write(to: url)
        return url
    }

    func testTransientRegistrationFailurePersistsAcrossReopenThenExactRetryClears() throws {
        let f = try makeFixture()
        let source = "synthetic-peer"
        let file = try capture(f)
        try sql(f, """
            CREATE TRIGGER fail_registration BEFORE INSERT ON capture_inventory
            WHEN NEW.filename = 'runtime.jsonl'
            BEGIN SELECT RAISE(ABORT, 'temporary registration write unavailable'); END
            """)
        let first = writer(f)
        first.registerCaptureSource(filename: file.lastPathComponent, source: source)
        XCTAssertThrowsError(try flush(first).get()) {
            XCTAssertEqual(($0 as? BackupCaptureVerification.Failure)?.reason, .metadataPending)
        }
        let read = try HistoryDatabase(url: f.database, readOnly: true)
        XCTAssertNil(try read.captureInventoryEntry(filename: file.lastPathComponent))
        XCTAssertEqual(try read.unresolvedBackupCaptureMetadataCount(), 1)
        XCTAssertEqual(try read.backupCaptureMetadataIssue(filename: file.lastPathComponent,
            kind: .registration)?.issue.failure, .retryable)

        // The new backup-only marker must never fail the ordinary raw commit.
        let row = V18Sample(header: BandRecordHeader(version: 18, flags: 0, recordIndex: 100,
            unix: 100, subsecQ15: 0), heartRate: 63, rrIntervalsMS: [943, 951], dynamicAccelG: 0.02,
            gravityXG: nil, gravityYG: nil, gravityZG: nil, stepCounter: 12, stepCadence: nil,
            activityClass: nil, skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: nil, cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
        let committed = expectation(description: "Ordinary raw commit with unresolved backup metadata")
        first.persistRecordsReportingProgress([row]) { result in
            XCTAssertEqual(try? result.get().changed, 1)
            committed.fulfill()
        }
        wait(for: [committed], timeout: 10)
        XCTAssertEqual(try read.samples(from: 100, through: 100), [row])
        XCTAssertEqual(try read.unresolvedBackupCaptureMetadataCount(), 1)

        // Lost in-memory pending array is not a completed durable receipt.
        try sql(f, "DROP TRIGGER fail_registration")
        let restarted = writer(f)
        XCTAssertThrowsError(try flush(restarted).get())
        restarted.registerCaptureSource(filename: file.lastPathComponent, source: source)
        enqueueCheckpoint(restarted, url: file, source: source, bytes: 3)
        _ = try flush(restarted).get()
        XCTAssertEqual(try read.unresolvedBackupCaptureMetadataCount(), 0)
        let entry = try XCTUnwrap(read.captureInventoryEntry(filename: file.lastPathComponent))
        XCTAssertEqual(entry.source, source)
        XCTAssertEqual(entry.prefixBytes, 3)
        XCTAssertEqual(try Data(contentsOf: file), Data("{}\n".utf8))
    }

    func testTransientCheckpointFailureAndSourceConflictRemainDurable() throws {
        let f = try makeFixture()
        let file = try capture(f)
        let source = "synthetic-peer"
        let db = try HistoryDatabase(url: f.database)
        try db.registerCaptureSource(filename: file.lastPathComponent, source: source)
        try sql(f, """
            CREATE TRIGGER fail_checkpoint BEFORE UPDATE OF prefix_bytes ON capture_inventory
            WHEN NEW.filename = 'runtime.jsonl'
            BEGIN SELECT RAISE(ABORT, 'temporary checkpoint write unavailable'); END
            """)
        let first = writer(f)
        enqueueCheckpoint(first, url: file, source: source, bytes: 3)
        XCTAssertThrowsError(try flush(first).get())
        XCTAssertEqual(try db.captureInventoryEntry(filename: file.lastPathComponent)?.prefixBytes, 0)
        let retained = try XCTUnwrap(db.backupCaptureMetadataIssue(filename: file.lastPathComponent, kind: .checkpoint))
        XCTAssertEqual(retained.issue.requiredPrefixBytes, 3)
        XCTAssertEqual(retained.issue.anchors.count, 1)
        try sql(f, "DROP TRIGGER fail_checkpoint")

        let restarted = writer(f)
        XCTAssertThrowsError(try flush(restarted).get())
        enqueueCheckpoint(restarted, url: file, source: source, bytes: 3)
        _ = try flush(restarted).get()
        XCTAssertEqual(try db.unresolvedBackupCaptureMetadataCount(), 0)

        // Original raw path rejects this competing source and may drop its queue
        // item; that is NOT a backup proof. The actual source is not overwritten.
        restarted.registerCaptureSource(filename: file.lastPathComponent, source: "competing-peer")
        XCTAssertThrowsError(try flush(restarted).get()) {
            XCTAssertEqual(($0 as? BackupCaptureVerification.Failure)?.reason, .metadataRejected)
        }
        XCTAssertEqual(try db.captureInventoryEntry(filename: file.lastPathComponent)?.source, source)
        XCTAssertEqual(try db.backupCaptureMetadataIssue(filename: file.lastPathComponent,
            kind: .registration)?.issue.failure, .rejectedSource)
        let again = writer(f)
        again.registerCaptureSource(filename: file.lastPathComponent, source: source)
        XCTAssertThrowsError(try flush(again).get(), "Unrelated same-file source success cannot clear another intent")
        XCTAssertEqual(try db.unresolvedBackupCaptureMetadataCount(), 1)
        XCTAssertEqual(try Data(contentsOf: file), Data("{}\n".utf8))
    }

    func testRejectedPrefixNeedsExactOriginalContentAndUnknownTargetRemainsBlocked() throws {
        let f = try makeFixture()
        let bytes = Data("{}\n".utf8)
        let file = try capture(f, data: bytes)
        let source = "synthetic-peer"
        let first = writer(f)
        first.registerCaptureSource(filename: file.lastPathComponent, source: source)
        enqueueCheckpoint(first, url: file, source: source, bytes: bytes.count)
        _ = try flush(first).get()
        let db = try HistoryDatabase(url: f.database)
        let original = try XCTUnwrap(db.captureInventoryEntry(filename: file.lastPathComponent)?.prefixSha256)
        try Data("[]\n".utf8).write(to: file)
        enqueueCheckpoint(first, url: file, source: source, bytes: bytes.count)
        XCTAssertThrowsError(try flush(first).get())
        XCTAssertEqual(try db.captureInventoryEntry(filename: file.lastPathComponent)?.prefixSha256, original)
        let rejected = try XCTUnwrap(db.backupCaptureMetadataIssue(filename: file.lastPathComponent, kind: .checkpoint))
        XCTAssertEqual(rejected.issue.failure, .rejectedPrefix)
        XCTAssertFalse(rejected.issue.requiresReview, "Original target is exactly known from the earlier prefix")
        let restarted = writer(f)
        try bytes.write(to: file)
        enqueueCheckpoint(restarted, url: file, source: source, bytes: bytes.count)
        _ = try flush(restarted).get()
        XCTAssertEqual(try db.unresolvedBackupCaptureMetadataCount(), 0)

        // A rejected requested suffix beyond the available file was never
        // verified. A later file with matching claimed length is insufficient.
        enqueueCheckpoint(restarted, url: file, source: source, bytes: 12)
        XCTAssertThrowsError(try flush(restarted).get())
        let unverified = try XCTUnwrap(db.backupCaptureMetadataIssue(filename: file.lastPathComponent, kind: .checkpoint))
        XCTAssertTrue(unverified.issue.requiresReview)
        try (bytes + Data(repeating: 1, count: 9)).write(to: file)
        enqueueCheckpoint(restarted, url: file, source: source, bytes: 12)
        XCTAssertThrowsError(try flush(restarted).get())
        XCTAssertEqual(try db.unresolvedBackupCaptureMetadataCount(), 1)
        XCTAssertEqual(try Data(contentsOf: file).count, 12)
    }

    func testIssueJournalFailureDoesNotAuthorizeFullBackupAfterTransientRawMetadataRetry() throws {
        let f = try makeFixture()
        let file = try capture(f)
        let source = "synthetic-peer"
        try sql(f, """
            CREATE TRIGGER fail_source BEFORE INSERT ON capture_inventory
            BEGIN SELECT RAISE(ABORT, 'temporary registration unavailable'); END;
            CREATE TRIGGER fail_issue BEFORE INSERT ON history_meta
            WHEN NEW.key LIKE 'backup-capture-metadata-v1:%'
            BEGIN SELECT RAISE(ABORT, 'temporary issue receipt unavailable'); END
            """)
        let first = writer(f)
        first.registerCaptureSource(filename: file.lastPathComponent, source: source)
        XCTAssertThrowsError(try flush(first).get()) {
            XCTAssertEqual(($0 as? BackupCaptureVerification.Failure)?.reason, .metadataJournalUnavailable)
        }
        try sql(f, "DROP TRIGGER fail_source; DROP TRIGGER fail_issue")
        enqueueCheckpoint(first, url: file, source: source, bytes: 3)
        XCTAssertThrowsError(try flush(first).get(), "Runtime receipt uncertainty cannot silently become backup success")
        let db = try HistoryDatabase(url: f.database, readOnly: true)
        XCTAssertEqual(try db.captureInventoryEntry(filename: file.lastPathComponent)?.prefixBytes, 3)
        // Do not claim an issue was durable when the actual issue write failed.
        XCTAssertEqual(try db.unresolvedBackupCaptureMetadataCount(), 0)
    }

    func testSurvivingDurableSourceConflictBlocksAfterIssueJournalFailureAndRestart() throws {
        let f = try makeFixture()
        let file = try capture(f, filename: "known.jsonl")
        let source = "synthetic-peer"
        let first = writer(f)
        first.registerCaptureSource(filename: file.lastPathComponent, source: source)
        enqueueCheckpoint(first, url: file, source: source, bytes: 3)
        _ = try flush(first).get()
        try sql(f, """
            CREATE TRIGGER fail_issue BEFORE INSERT ON history_meta
            WHEN NEW.key LIKE 'backup-capture-metadata-v1:%'
            BEGIN SELECT RAISE(ABORT, 'temporary issue receipt unavailable'); END
            """)
        first.registerCaptureSource(filename: file.lastPathComponent, source: "contradictory-peer")
        XCTAssertThrowsError(try flush(first).get())
        let db = try HistoryDatabase(url: f.database)
        XCTAssertEqual(try db.unresolvedBackupCaptureMetadataCount(), 0, "Issue journal did not persist")
        XCTAssertEqual(try db.captureInventoryEntry(filename: file.lastPathComponent)?.lastError,
                       "Conflicting capture source registration rejected")
        try sql(f, "DROP TRIGGER fail_issue")
        let restarted = writer(f)
        XCTAssertThrowsError(try flush(restarted).get()) {
            XCTAssertEqual(($0 as? BackupCaptureVerification.Failure)?.reason, .metadataRejected)
        }
        XCTAssertThrowsError(try PersistenceDiagnostics.write(support: f.support, documents: f.root,
            preferenceSource: { .dictionary([:]) }, destinationDirectory: f.root, fullBackup: true,
            packager: { _, _ in XCTFail("Unresolved known source must not publish"); return f.root }))
        XCTAssertEqual(try Data(contentsOf: file), Data("{}\n".utf8))
    }

    func testCASAndBoundedCompetingIntentCannotClearUnresolvedProof() throws {
        let f = try makeFixture()
        let db = try HistoryDatabase(url: f.database)
        let name = "known.jsonl"
        try db.registerCaptureSource(filename: name, source: "p")
        try db.recordBackupCaptureMetadataIssue(filename: name, source: "p", kind: .registration,
                                                requiredPrefixBytes: 0, anchors: [], failure: .retryable)
        let old = try XCTUnwrap(db.backupCaptureMetadataIssue(filename: name, kind: .registration))
        try db.recordBackupCaptureMetadataIssue(filename: name, source: "q", kind: .registration,
                                                requiredPrefixBytes: 0, anchors: [], failure: .rejectedSource)
        try db.clearVerifiedBackupCaptureMetadataIssue(filename: name, source: "p", kind: .registration, receipt: old)
        XCTAssertEqual(try db.unresolvedBackupCaptureMetadataCount(), 1)
        XCTAssertTrue(try XCTUnwrap(db.backupCaptureMetadataIssue(filename: name,
            kind: .registration)).issue.requiresReview)

        for count in 1...12 {
            try db.recordBackupCaptureMetadataIssue(filename: name, source: "p", kind: .checkpoint,
                requiredPrefixBytes: Int64(count),
                anchors: [.init(bytes: Int64(count), digest: String(repeating: "a", count: 64))],
                failure: .retryable)
        }
        let bounded = try XCTUnwrap(db.backupCaptureMetadataIssue(filename: name, kind: .checkpoint)).issue
        XCTAssertEqual(bounded.anchors.count, HistoryDatabase.BackupCaptureMetadataIssue.maximumAnchors)
        XCTAssertTrue(bounded.requiresReview)
        XCTAssertEqual(bounded.requiredPrefixBytes, 12)
    }

    func testReceiptKeyAndMalformedEvidenceStayFailClosed() throws {
        let f = try makeFixture()
        let db = try HistoryDatabase(url: f.database)
        for filename in ["a.jsonl", "b.jsonl"] {
            try db.registerCaptureSource(filename: filename, source: "p")
            try db.recordBackupCaptureMetadataIssue(filename: filename, source: "p",
                kind: .registration, requiredPrefixBytes: 0, anchors: [], failure: .retryable)
        }
        let first = try XCTUnwrap(db.backupCaptureMetadataIssue(filename: "a.jsonl", kind: .registration))
        try db.clearVerifiedBackupCaptureMetadataIssue(filename: "b.jsonl", source: "p",
            kind: .registration, receipt: first)
        XCTAssertEqual(try db.unresolvedBackupCaptureMetadataCount(), 2, "Identical receipt bytes cannot clear another file")
        let key = "backup-capture-metadata-v1:registration:" + HistoryDatabase.backupCaptureDigest("c.jsonl")
        try sql(f, "INSERT INTO history_meta VALUES ('\(key)', '" + String(repeating: "x", count: 4097) + "')")
        XCTAssertThrowsError(try db.backupCaptureMetadataIssue(filename: "c.jsonl", kind: .registration))
        let outcome = try db.backupCaptureMetadataIssueSummary()
        XCTAssertEqual(outcome.retryable, 2)
        XCTAssertEqual(outcome.rejected, 1)
    }

    func testGenericSnapshotRetainsLegacyEvidenceWithoutClaimingLiveFence() throws {
        let f = try makeFixture()
        _ = try capture(f, filename: "legacy-unattributed.jsonl")
        var published = false
        _ = try PersistenceDiagnostics.write(support: f.support, documents: f.root,
            preferenceSource: { .dictionary([:]) }, destinationDirectory: f.root,
            fullBackup: true, packager: { _, manifest in
                XCTAssertTrue(manifest.files.contains { $0.path == "captures/legacy-unattributed.jsonl" })
                XCTAssertTrue(manifest.note.contains("do not verify the live runtime capture fence"))
                XCTAssertFalse(manifest.note.contains("Manual backup verification compared"))
                published = true
                return f.root.appendingPathComponent("fixture-published")
            })
        XCTAssertTrue(published)
    }

    func testGenericKnownRuntimeSourceRequiresExactFullCheckpoint() throws {
        let f = try makeFixture()
        let source = "synthetic-peer"
        let file = try capture(f, filename: "runtime-known.jsonl")
        let suite = "BackupCaptureMetadataTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        _ = CaptureSourceRegistry.register(filename: file.lastPathComponent, source: source, defaults: defaults)
        let db = try HistoryDatabase(url: f.database)
        var published = 0
        func export() throws -> URL {
            try PersistenceDiagnostics.write(support: f.support, documents: f.root,
                preferenceSource: { .dictionary([:]) }, destinationDirectory: f.root,
                fullBackup: true, defaults: defaults, packager: { _, manifest in
                    XCTAssertTrue(manifest.note.contains("do not verify the live runtime capture fence"))
                    published += 1
                    return f.root
                })
        }
        XCTAssertThrowsError(try export(), "A known runtime source missing from durable inventory is not legacy")
        try db.registerCaptureSource(filename: file.lastPathComponent, source: source)
        XCTAssertThrowsError(try export(), "A known runtime capture without a verified prefix is unresolved")
        let snap = try HistoryDatabase.verifiedPrefixSnapshot(of: file, expectedPriorBytes: 0,
            expectedPriorSha256: nil, targetPrefixBytes: 3)
        try db.checkpointCaptureFileMetadata(filename: file.lastPathComponent, source: source,
            fileSize: snap.fileSize, modifiedUnix: 1_800_000_000, prefixBytes: snap.prefixBytes,
            prefixSha256: snap.prefixSha256, status: "closed", priorPrefixVerified: true)
        _ = try export()
        try (Data("{}\n".utf8) + Data("tail".utf8)).write(to: file)
        XCTAssertThrowsError(try export(), "Restore cannot attribute an uncheckpointed suffix")
        XCTAssertEqual(published, 1)
        let extended = try HistoryDatabase.verifiedPrefixSnapshot(of: file,
            expectedPriorBytes: snap.prefixBytes, expectedPriorSha256: snap.prefixSha256, targetPrefixBytes: 7)
        try db.checkpointCaptureFileMetadata(filename: file.lastPathComponent, source: source,
            fileSize: extended.fileSize, modifiedUnix: 1_800_000_001, prefixBytes: extended.prefixBytes,
            prefixSha256: extended.prefixSha256, status: "closed", priorPrefixVerified: true)
        _ = try export()
        XCTAssertEqual(published, 2)
        try Data("[]\ntail".utf8).write(to: file)
        XCTAssertThrowsError(try export(), "A changed copied prefix cannot be certified")
        XCTAssertEqual(published, 2)
        XCTAssertEqual(try Data(contentsOf: file), Data("[]\ntail".utf8))
    }

    func testGenericLegacyMissingInventoryIsNotMalformedOrKnownRuntimeProof() throws {
        let f = try makeFixture()
        let file = try capture(f, filename: "old-unattributed.jsonl")
        try sql(f, "DROP TABLE capture_inventory")
        let record = try PersistenceDiagnostics.fileRecord(file, relativePath: "captures/old-unattributed.jsonl")
        let read = try HistoryDatabase(url: f.database, readOnly: true)
        XCTAssertNoThrow(try BackupCaptureVerification.verifyKnownCopiedFiles([record], database: read,
            registry: [:], checkCancellation: {}))
        XCTAssertThrowsError(try BackupCaptureVerification.verifyKnownCopiedFiles([record], database: read,
            registry: [file.lastPathComponent: "known-peer"], checkCancellation: {}))
        try sql(f, "CREATE TABLE capture_inventory(filename TEXT PRIMARY KEY)")
        XCTAssertThrowsError(try BackupCaptureVerification.verifyKnownCopiedFiles([record], database: read,
            registry: [:], checkCancellation: {}), "Unknown malformed schema is not a legacy inventory")
    }

    func testGenericKnownLegacySourceRejectsMalformedPrefixPairsAcrossSchemas() throws {
        let f = try makeFixture()
        let file = try capture(f, filename: "legacy-known.jsonl")
        let db = try HistoryDatabase(url: f.database)
        try db.registerCaptureSource(filename: file.lastPathComponent, source: "synthetic-peer")
        let record = try PersistenceDiagnostics.fileRecord(file, relativePath: "captures/legacy-known.jsonl")
        func verify() throws {
            try BackupCaptureVerification.verifyKnownCopiedFiles([record], database: db,
                registry: [:], checkCancellation: {})
        }
        func assertMalformedPairs() throws {
            for assignment in [
                "prefix_bytes=-1, prefix_sha256=NULL",
                "prefix_bytes=0, prefix_sha256='digest'",
                "prefix_bytes=-1, prefix_sha256='digest'",
                "prefix_bytes=0, prefix_sha256=''",
                "prefix_bytes=3, prefix_sha256=NULL",
                "prefix_bytes='invalid', prefix_sha256=NULL"
            ] {
                try sql(f, "UPDATE capture_inventory SET " + assignment)
                XCTAssertThrowsError(try verify(), assignment)
            }
            try sql(f, "UPDATE capture_inventory SET prefix_bytes=0, prefix_sha256=NULL")
            XCTAssertNoThrow(try verify(), "Genuinely prefixless known legacy evidence remains compatible")
        }
        XCTAssertNoThrow(try verify())
        try assertMalformedPairs()
        let snap = try HistoryDatabase.verifiedPrefixSnapshot(of: file, expectedPriorBytes: 0,
            expectedPriorSha256: nil, targetPrefixBytes: 3)
        try db.checkpointCaptureFileMetadata(filename: file.lastPathComponent, source: "synthetic-peer",
            fileSize: snap.fileSize, modifiedUnix: 1_800_000_000, prefixBytes: snap.prefixBytes,
            prefixSha256: snap.prefixSha256, status: "closed", priorPrefixVerified: true)
        XCTAssertNoThrow(try verify(), "Current complete verified prefix remains supported")
        try sql(f, "ALTER TABLE capture_inventory DROP COLUMN anchor_checked_revision_count")
        XCTAssertThrowsError(try verify(), "Positive prefix evidence requires complete current schema")
        try assertMalformedPairs()
        try sql(f, "ALTER TABLE capture_inventory DROP COLUMN prefix_bytes")
        XCTAssertNoThrow(try verify(), "Missing predecessor length and NULL digest are prefixless")
        for digest in ["''", "'digest'"] {
            try sql(f, "UPDATE capture_inventory SET prefix_sha256=" + digest)
            XCTAssertThrowsError(try verify(), "Digest without predecessor length is not legacy")
        }
        try sql(f, "ALTER TABLE capture_inventory DROP COLUMN prefix_sha256")
        XCTAssertNoThrow(try verify(), "Predecessor without either prefix column remains compatible")
    }

    func testKnownSourceProofRejectsInconsistentReplayOffsets() throws {
        let f = try makeFixture()
        let file = try capture(f)
        let db = try HistoryDatabase(url: f.database)
        let source = "synthetic-peer"
        try db.registerCaptureSource(filename: file.lastPathComponent, source: source)
        let snap = try HistoryDatabase.verifiedPrefixSnapshot(of: file, expectedPriorBytes: 0,
            expectedPriorSha256: nil, targetPrefixBytes: 3)
        try db.checkpointCaptureFileMetadata(filename: file.lastPathComponent, source: source,
            fileSize: snap.fileSize, modifiedUnix: 1_800_000_000, prefixBytes: snap.prefixBytes,
            prefixSha256: snap.prefixSha256, status: "closed", priorPrefixVerified: true)
        let proof = try BackupCaptureVerification.prepare(directory: f.captures, database: db, registry: [:])
        let record = try PersistenceDiagnostics.fileRecord(file, relativePath: "captures/runtime.jsonl")
        try sql(f, "UPDATE capture_inventory SET decoded_offset=99, committed_offset=99, byte_offset=99")
        XCTAssertThrowsError(try proof.verifyCopiedFiles([record], database: db, registry: [:], checkCancellation: {}))
        XCTAssertThrowsError(try BackupCaptureVerification.verifyKnownCopiedFiles([record], database: db,
            registry: [:], checkCancellation: {}))
        XCTAssertThrowsError(try BackupCaptureVerification.prepare(directory: f.captures, database: db, registry: [:]))
    }

    func testStagedProofRejectsChangedBytesMissingFileAndPersistedMarker() throws {
        let f = try makeFixture()
        let file = try capture(f, filename: "runtime.jsonl")
        let bytes = Data("{}\n".utf8)
        let source = "synthetic-peer"
        let db = try HistoryDatabase(url: f.database)
        try db.registerCaptureSource(filename: file.lastPathComponent, source: source)
        let snap = try HistoryDatabase.verifiedPrefixSnapshot(of: file, expectedPriorBytes: 0,
            expectedPriorSha256: nil, targetPrefixBytes: 3)
        try db.checkpointCaptureFileMetadata(filename: file.lastPathComponent, source: source,
            fileSize: snap.fileSize, modifiedUnix: 1_800_000_000, prefixBytes: snap.prefixBytes,
            prefixSha256: snap.prefixSha256, status: "closed", priorPrefixVerified: true)
        // Legitimate old untagged bytes remain evidence, not a manufactured source.
        _ = try capture(f, filename: "legacy.jsonl")
        let proof = try BackupCaptureVerification.prepare(directory: f.captures, database: db,
            registry: [file.lastPathComponent: source])
        XCTAssertEqual(proof.knownRequiredCaptureBytes, UInt64(bytes.count),
            "Known logical estimate includes verified capture only, not legacy/unattributed bytes")
        var published = 0
        func export(_ proof: BackupCaptureVerification?) throws -> URL {
            try PersistenceDiagnostics.write(support: f.support, documents: f.root,
                preferenceSource: { .dictionary([:]) }, destinationDirectory: f.root,
                fullBackup: true, backupCaptureVerification: proof, packager: { folder, manifest in
                    XCTAssertTrue(manifest.files.contains { $0.path == "captures/legacy.jsonl" })
                    XCTAssertTrue(manifest.files.contains { $0.path == "captures/runtime.jsonl" })
                    XCTAssertTrue(manifest.note.contains("Manual backup verification compared"))
                    XCTAssertTrue(manifest.note.contains("Unattributed legacy capture files"))
                    published += 1
                    return f.root.appendingPathComponent("fixture-published")
                })
        }
        _ = try export(proof)
        XCTAssertEqual(published, 1)

        try Data("[]\n".utf8).write(to: file)
        XCTAssertThrowsError(try export(proof))
        XCTAssertEqual(published, 1, "No publication on a changed same-size copied capture")
        try bytes.write(to: file)
        let record = try PersistenceDiagnostics.fileRecord(file, relativePath: "captures/runtime.jsonl")
        XCTAssertThrowsError(try proof.verifyCopiedFiles([], database: db, registry: [:], checkCancellation: {}))
        XCTAssertThrowsError(try proof.verifyCopiedFiles([record], database: db, registry: [:], checkCancellation: {}),
            "Missing preflight legacy evidence is not a successful backup")
        XCTAssertThrowsError(try proof.verifyCopiedFiles([record], database: db,
            registry: [file.lastPathComponent: "different-peer"], checkCancellation: {}))
        XCTAssertThrowsError(try proof.verifyCopiedFiles([record], database: db,
            registry: [:], checkCancellation: { throw CancellationError() }))

        // Both generic/automatic packaging and manual export fail closed on an
        // actually persisted unresolved marker, even if all copied bytes match.
        try db.recordBackupCaptureMetadataIssue(filename: file.lastPathComponent, source: source,
            kind: .registration, requiredPrefixBytes: 0, anchors: [], failure: .rejectedSource)
        XCTAssertThrowsError(try export(nil))
        XCTAssertThrowsError(try export(proof))
        XCTAssertEqual(published, 1)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}

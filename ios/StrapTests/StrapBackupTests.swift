import XCTest
import SQLite3
import ZIPFoundation
@testable import Strap

final class StrapBackupTests: XCTestCase {
    private func opticalFrame(unix: UInt32, value: UInt8 = 0) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 76)
        frame[0] = 0x2F
        frame[1] = 26
        for offset in 0..<4 {
            frame[7 + offset] = UInt8(truncatingIfNeeded: unix >> (offset * 8))
        }
        frame[20] = value
        return frame
    }

    private func sample(_ unix: Int, hr: Int = 63) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: 0, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: [943, 951], dynamicAccelG: 0.02,
            gravityXG: nil, gravityYG: nil, gravityZG: nil, stepCounter: 12, stepCadence: nil,
            activityClass: nil, skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: nil, cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    func testPortableChunkedBackupRestoresAndResumesExactlySavedSnapshot() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("portable-backup-test-" + UUID().uuidString)
        let source = root.appendingPathComponent("source")
        let documents = root.appendingPathComponent("documents")
        let destination = root.appendingPathComponent("fresh")
        let restoredDocuments = root.appendingPathComponent("fresh-documents")
        for folder in [source, documents, destination, restoredDocuments] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }
        let suite = "PortableBackupTest-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("[]".utf8), forKey: BandMetricsStorage.daysKey)
        defaults.set("must-not-export", forKey: "strap.auth.token")
        let db = try HistoryDatabase(url: source.appendingPathComponent("strap-history-v18.sqlite"))
        try db.commit([sample(100)])
        let proof = try BackupCaptureVerification.prepare(directory: nil, database: db, registry: [:])
        XCTAssertEqual(proof.knownRequiredCaptureBytes, 0)
        // Unknown capacity is advisory, not a fabricated free-space pass.
        // Actual later repository/package guards still use real storage.
        var advisory = ""
        let firstExport = try PortableChunkedBackup.start(support: source, documents: documents,
            backupProof: proof, defaults: defaults, destinationDirectory: root,
            storageAvailableBytes: { _ in nil }, reportStorage: { advisory = $0 })
        XCTAssertTrue(advisory.contains("unavailable"))
        let first = firstExport.url
        let firstRecord = try PersistenceDiagnostics.fileRecord(first, relativePath: "backup")
        let firstDigest = firstRecord.sha256
        XCTAssertTrue(firstExport.matchesArchive(firstRecord))
        XCTAssertFalse(firstExport.matchesArchive(.init(path: "archive", bytes: firstRecord.bytes, sha256: String(repeating: "0", count: 64))))
        let preview = try StrapBackup.inspect(first)
        XCTAssertTrue(preview.isDisposable)
        XCTAssertEqual(preview.manifest.database?.rows, 1)
        let restored = try HistoryDatabase(url: preview.folder.appendingPathComponent("history.sqlite"), readOnly: true)
        XCTAssertEqual(try restored.samples(from: 0, through: 1000).map(\.unix), [100])
        StrapBackup.discard(preview)

        // The library iterator alone can silently stop on a corrupt final
        // local record; EOCD still declares that unlisted entry. Neither that
        // case nor a falsified EOCD count may pass full portable validation.
        let malformed = root.appendingPathComponent("malformed-trailing.zip")
        try fm.copyItem(at: first, to: malformed)
        do {
            let archive = try Archive(url: malformed, accessMode: .update)
            let extra = Data([1, 2, 3])
            try archive.addEntry(with: "not-allowed.bin", type: .file,
                uncompressedSize: Int64(extra.count), compressionMethod: .none,
                provider: { position, length in extra.subdata(in: Int(position)..<(Int(position) + length)) })
        }
        XCTAssertThrowsError(try StrapBackup.inspect(malformed))
        var bytes = try Data(contentsOf: malformed)
        func le16(_ data: Data, _ i: Int) -> Int { Int(data[i]) | (Int(data[i + 1]) << 8) }
        func le32(_ data: Data, _ i: Int) -> Int { le16(data, i) | (le16(data, i + 2) << 16) }
        let eocd = bytes.count - 22
        let count = le16(bytes, eocd + 10)
        var cd = le32(bytes, eocd + 16)
        var lastLocal = 0, lastCentral = 0
        for _ in 0..<count {
            XCTAssertEqual(le32(bytes, cd), 0x02014b50)
            lastCentral = cd
            lastLocal = le32(bytes, cd + 42)
            cd += 46 + le16(bytes, cd + 28) + le16(bytes, cd + 30) + le16(bytes, cd + 32)
        }
        XCTAssertEqual(le32(bytes, lastLocal), 0x04034b50)
        bytes[lastLocal] = 0
        try bytes.write(to: malformed)
        XCTAssertThrowsError(try StrapBackup.inspect(malformed))
        // Deceptive count omitting the actual extra central record.
        let fewer = UInt16(count - 1)
        for offset in [eocd + 8, eocd + 10] {
            bytes[offset] = UInt8(truncatingIfNeeded: fewer)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: fewer >> 8)
        }
        try bytes.write(to: malformed)
        XCTAssertThrowsError(try StrapBackup.inspect(malformed))
        let originalCount = UInt16(count)
        for offset in [eocd + 8, eocd + 10] {
            bytes[offset] = UInt8(truncatingIfNeeded: originalCount)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: originalCount >> 8)
        }
        bytes[lastCentral] = 0
        try bytes.write(to: malformed)
        XCTAssertThrowsError(try StrapBackup.inspect(malformed))
        bytes = try Data(contentsOf: first)
        let firstEOCD = bytes.count - 22, central = le32(bytes, firstEOCD + 16)
        let local = le32(bytes, central + 42)
        // Even locally/centrally consistent but wrong CRC must fail actual extraction.
        bytes[central + 16] ^= 1; bytes[local + 14] ^= 1
        try bytes.write(to: malformed)
        XCTAssertThrowsError(try StrapBackup.inspect(malformed))
        bytes = try Data(contentsOf: first)
        for offset in [firstEOCD + 8, firstEOCD + 9, firstEOCD + 10, firstEOCD + 11] { bytes[offset] = 255 }
        try bytes.write(to: malformed)
        XCTAssertThrowsError(try StrapBackup.inspect(malformed), "Unvalidated ZIP64 transport must fail closed")
        XCTAssertTrue(fm.fileExists(atPath: malformed.path))

        try db.commit([sample(200)])
        let selected = PortableChunkedBackup.pendingStatus(support: source)
        let pause = Progress(totalUnitCount: 0)
        pause.cancel()
        XCTAssertThrowsError(try PortableChunkedBackup.resume(support: source, expected: selected,
            cancellation: pause, destinationDirectory: root)) { XCTAssertTrue($0 is CancellationError) }
        guard case .ready = PortableChunkedBackup.pendingStatus(support: source) else {
            return XCTFail("Paused backup must retain its exact prepared snapshot")
        }
        // Fresh request cannot silently present the older snapshot as current.
        var blockedCapacityChecks = 0
        XCTAssertThrowsError(try PortableChunkedBackup.start(support: source, documents: documents,
            backupProof: proof, defaults: defaults, destinationDirectory: root,
            storageAvailableBytes: { _ in blockedCapacityChecks += 1; return 0 }))
        XCTAssertEqual(blockedCapacityChecks, 0, "Pending job gate must precede fresh storage census")
        let resumed = try PortableChunkedBackup.resume(support: source, expected: selected, destinationDirectory: root)
        let old = try StrapBackup.inspect(resumed.url)
        XCTAssertEqual(old.manifest.database?.rows, 1)
        try StrapBackup.stage(old, support: destination)
        try StrapBackup.activatePending(support: destination, documents: restoredDocuments, defaults: defaults)
        let active = try HistoryDatabase(url: destination.appendingPathComponent("strap-history-v18.sqlite"))
        XCTAssertEqual(try active.samples(from: 0, through: 1000).map(\.unix), [100])
        let oldStatus = PortableChunkedBackup.pendingStatus(support: source)
        XCTAssertTrue(try PortableChunkedBackup.discardPending(support: source, expected: oldStatus))
        XCTAssertEqual(PortableChunkedBackup.pendingStatus(support: source), .none)
        let replacement = try PortableChunkedBackup.start(support: source, documents: documents,
            backupProof: proof, defaults: defaults, destinationDirectory: root)
        let newStatus = PortableChunkedBackup.pendingStatus(support: source)
        XCTAssertNotEqual(newStatus, oldStatus)
        XCTAssertThrowsError(try PortableChunkedBackup.resume(support: source, expected: oldStatus,
            destinationDirectory: root), "A stale date/job selection must not export the new snapshot")
        XCTAssertThrowsError(try PortableChunkedBackup.resume(support: source, expected: .none,
            destinationDirectory: root))
        XCTAssertEqual(PortableChunkedBackup.pendingStatus(support: source), newStatus)
        // Old delayed external success, or old discard dialog, cannot remove
        // another view's replacement snapshot.
        XCTAssertFalse(try PortableChunkedBackup.discardPending(support: source, matching: firstExport))
        XCTAssertFalse(try PortableChunkedBackup.discardPending(support: source, matching: resumed))
        XCTAssertFalse(try PortableChunkedBackup.discardPending(support: source, expected: oldStatus))
        XCTAssertEqual(PortableChunkedBackup.pendingStatus(support: source), newStatus)
        XCTAssertTrue(try PortableChunkedBackup.discardPending(support: source, matching: replacement))
        XCTAssertEqual(PortableChunkedBackup.pendingStatus(support: source), .none)
        XCTAssertEqual(try db.samples(from: 0, through: 1000).map(\.unix), [100, 200])
        XCTAssertEqual(try PersistenceDiagnostics.fileRecord(first, relativePath: "backup").sha256, firstDigest)
    }

    func testPrivateSQLiteSnapshotFinalizesPersistentWALBeforeEvidenceReads() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source.sqlite")
        let destination = root.appendingPathComponent("history.sqlite")
        var live: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(source.path, &live, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(live) }
        XCTAssertEqual(sqlite3_exec(live, """
            PRAGMA journal_mode=WAL;
            PRAGMA wal_autocheckpoint=0;
            CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE history_sync_checkpoint(id INTEGER PRIMARY KEY, device_identifier TEXT, firmware_revision TEXT);
            CREATE TABLE history_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            INSERT INTO history_sample VALUES(100, x'01020304');
            INSERT INTO history_sync_checkpoint VALUES(1, 'synthetic-source', 'fixture');
            INSERT INTO history_sample VALUES(200, x'0506');
            """, nil, nil, nil), SQLITE_OK)
        let liveWal = source.path + "-wal"
        let walBytes = try XCTUnwrap(fm.attributesOfItem(atPath: liveWal)[.size] as? NSNumber)
        XCTAssertGreaterThan(walBytes.int64Value, 0)

        func scalar(_ db: OpaquePointer?, _ sql: String) throws -> String {
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &statement, nil), SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
            return try XCTUnwrap(sqlite3_column_text(statement, 0)).withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
        func assertStandalone(_ url: URL) throws {
            let file = try FileHandle(forReadingFrom: url)
            let header = Array(try XCTUnwrap(file.read(upToCount: 20)))
            try file.close()
            XCTAssertEqual(Array(header.dropFirst(18)), [1, 1])
            for suffix in ["-wal", "-shm", "-journal"] {
                XCTAssertFalse(fm.fileExists(atPath: url.path + suffix), "Unexpected standalone sidecar: " + suffix)
            }
        }

        // Exercise the actual online-copy, close, reopen, normalize and
        // metadata path on a source with committed rows still in live WAL.
        let snapshot = try PersistenceDiagnostics.snapshot(source, to: destination)
        XCTAssertEqual(snapshot.rows, 2)
        XCTAssertEqual(snapshot.latestUnix, 200)
        try assertStandalone(destination)
        XCTAssertEqual(DeviceIdentityEvidence.checkpoint(at: destination)?.deviceIdentifier, "synthetic-source")
        do {
            let copied = try HistoryDatabase(url: destination, readOnly: true)
            let issues = try copied.backupCaptureMetadataIssueSummary()
            XCTAssertEqual(issues.retryable, 0); XCTAssertEqual(issues.rejected, 0)
        }
        try assertStandalone(destination)

        // Explicitly recreate a private WAL-mode copy with a later committed
        // record and persistent sidecars. This tests normalization even on
        // SQLite versions whose ordinary backup already finishes cleanly.
        var staged: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(destination.path, &staged, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        var persist: Int32 = 1
        XCTAssertEqual(sqlite3_exec(staged, "PRAGMA journal_mode=WAL; INSERT INTO history_sample VALUES(300, x'070809');", nil, nil, nil), SQLITE_OK)
        let persistResult = sqlite3_file_control(staged, "main", SQLITE_FCNTL_PERSIST_WAL, &persist)
        XCTAssertTrue(persistResult == SQLITE_OK || persistResult == SQLITE_NOTFOUND)
        XCTAssertEqual(sqlite3_close(staged), SQLITE_OK)
        staged = nil

        // A competing reader is not evidence that the copy is standalone.
        // Refuse rather than discard the transaction files or pretend success.
        var reader: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(destination.path, &reader, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { if let reader { sqlite3_close(reader) } }
        XCTAssertEqual(sqlite3_exec(reader, "BEGIN; SELECT COUNT(*) FROM history_sample;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(try scalar(reader, "PRAGMA journal_mode"), "wal")
        XCTAssertEqual(try scalar(reader, "SELECT COUNT(*) FROM history_sample"), "3")
        XCTAssertThrowsError(try PersistenceDiagnostics.finalizePrivateSQLiteSnapshot(destination))
        XCTAssertEqual(try scalar(reader, "SELECT COUNT(*) FROM history_sample"), "3")
        XCTAssertEqual(sqlite3_exec(reader, "ROLLBACK", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(reader), SQLITE_OK)
        reader = nil

        try PersistenceDiagnostics.finalizePrivateSQLiteSnapshot(destination)
        try assertStandalone(destination)
        XCTAssertEqual(try PersistenceDiagnostics.inspectSnapshot(destination).rows, 3)
        XCTAssertEqual(DeviceIdentityEvidence.checkpoint(at: destination)?.firmwareRevision, "fixture")
        try assertStandalone(destination)
        XCTAssertEqual(try scalar(live, "PRAGMA journal_mode"), "wal")
        XCTAssertEqual(try scalar(live, "SELECT group_concat(unix) FROM history_sample ORDER BY unix"), "100,200")
        XCTAssertEqual(try fm.attributesOfItem(atPath: liveWal)[.size] as? NSNumber, walBytes)
    }

    func testPrivateSQLiteConnectionDisablesPersistentWALBeforeModeChange() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let copy = root.appendingPathComponent("history.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }
        XCTAssertEqual(sqlite3_exec(db, """
            PRAGMA journal_mode=WAL;
            PRAGMA wal_autocheckpoint=0;
            CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB NOT NULL);
            INSERT INTO history_sample VALUES(123, x'AABBCC');
            """, nil, nil, nil), SQLITE_OK)
        // Force PERSIST_WAL on this exact normalizing connection, not merely
        // on a separate earlier writer. Without clearing it SQLite can report
        // DELETE yet retain both WAL and SHM after its transaction closes.
        var persist: Int32 = 1
        let control = sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &persist)
        XCTAssertTrue(control == SQLITE_OK || control == SQLITE_NOTFOUND)
        if control == SQLITE_OK {
            var actual: Int32 = -1
            XCTAssertEqual(sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &actual), SQLITE_OK)
            XCTAssertEqual(actual, 1)
        }
        XCTAssertTrue(fm.fileExists(atPath: copy.path + "-wal"))
        XCTAssertTrue(fm.fileExists(atPath: copy.path + "-shm"))
        try PersistenceDiagnostics.normalizeOwnedSQLiteSnapshotConnection(db)
        if control == SQLITE_OK {
            var actual: Int32 = -1
            XCTAssertEqual(sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &actual), SQLITE_OK)
            XCTAssertEqual(actual, 0)
        }
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        db = nil
        for suffix in ["-wal", "-shm", "-journal"] {
            XCTAssertFalse(fm.fileExists(atPath: copy.path + suffix))
        }
        XCTAssertEqual(try PersistenceDiagnostics.inspectSnapshot(copy).rows, 1)
        XCTAssertEqual(try PersistenceDiagnostics.inspectSnapshot(copy).latestUnix, 123)
        for suffix in ["-wal", "-shm", "-journal"] {
            XCTAssertFalse(fm.fileExists(atPath: copy.path + suffix))
        }
    }

    func testPrivateSQLiteSnapshotFinalizationRejectsInvalidOrMissingCopy() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let missing = root.appendingPathComponent("missing.sqlite")
        XCTAssertThrowsError(try PersistenceDiagnostics.finalizePrivateSQLiteSnapshot(missing))
        XCTAssertFalse(fm.fileExists(atPath: missing.path))
        let corrupt = root.appendingPathComponent("corrupt.sqlite")
        let bytes = Data(repeating: 0xA5, count: 4096)
        try bytes.write(to: corrupt)
        XCTAssertThrowsError(try PersistenceDiagnostics.finalizePrivateSQLiteSnapshot(corrupt))
        XCTAssertEqual(try Data(contentsOf: corrupt), bytes)
    }

    func testPortableStoragePreflightUsesKnownDatabaseFloorNotCaptureWorstCase() throws {
        let reserve = UInt64(ChunkedBackupRepository.defaultReserveBytes)
        let database: UInt64 = 2_282_618_880
        let captures: UInt64 = 1_000_000_000
        let floor = database + reserve
        typealias Estimate = PortableChunkedBackup.StorageEstimate
        let positive = Estimate(databaseBytes: database, verifiedCaptureBytes: captures,
            stagingAvailable: floor, preparationAvailable: floor)
        XCTAssertEqual(positive.knownLogicalInputBytes, database + captures)
        // Known capture bytes are advisory, not a physical floor (e.g. cloning).
        XCTAssertNoThrow(try positive.requireKnownDatabaseHeadroom())
        XCTAssertTrue(positive.advisory.contains("external folder") || positive.advisory.contains("External folder"))
        let lowStage = Estimate(databaseBytes: database, verifiedCaptureBytes: captures,
            stagingAvailable: floor - 1, preparationAvailable: floor + 1)
        XCTAssertThrowsError(try lowStage.requireKnownDatabaseHeadroom()) {
            XCTAssertTrue($0.localizedDescription.contains("Temporary backup storage"))
            XCTAssertTrue($0.localizedDescription.contains("Existing data and backups are unchanged"))
        }
        let lowPreparation = Estimate(databaseBytes: database, verifiedCaptureBytes: nil,
            stagingAvailable: nil, preparationAvailable: floor - 1)
        XCTAssertThrowsError(try lowPreparation.requireKnownDatabaseHeadroom()) {
            XCTAssertTrue($0.localizedDescription.contains("Saved backup preparation storage"))
        }
        let unknown = Estimate(databaseBytes: nil, verifiedCaptureBytes: captures,
            stagingAvailable: 0, preparationAvailable: nil)
        XCTAssertNil(unknown.knownLogicalInputBytes)
        XCTAssertNoThrow(try unknown.requireKnownDatabaseHeadroom())
        XCTAssertTrue(unknown.advisory.contains("unavailable"))
        let overflow = Estimate(databaseBytes: UInt64.max, verifiedCaptureBytes: 1,
            stagingAvailable: 0, preparationAvailable: 0)
        XCTAssertNil(overflow.knownLogicalInputBytes)
        XCTAssertNoThrow(try overflow.requireKnownDatabaseHeadroom(), "Overflow is an unavailable observation, not zero or an invented target")
        let captureOverflow = Estimate(databaseBytes: database, verifiedCaptureBytes: UInt64.max,
            stagingAvailable: floor - 1, preparationAvailable: nil)
        XCTAssertNil(captureOverflow.knownLogicalInputBytes)
        XCTAssertThrowsError(try captureOverflow.requireKnownDatabaseHeadroom(), "Independent known SQLite floor remains enforceable")
    }

    func testPortableStoragePreflightCountsCommittedWALGrownPagesWithoutCheckpointing() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("portable-space-wal-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("strap-history-v18.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        for command in [
            "PRAGMA page_size=4096; CREATE TABLE history_sample(unix INTEGER PRIMARY KEY,payload BLOB NOT NULL);",
            "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;",
            "INSERT INTO history_sample VALUES(1,zeroblob(1048576));"
        ] {
            XCTAssertEqual(sqlite3_exec(db, command, nil, nil, nil), SQLITE_OK)
        }
        let wal = URL(fileURLWithPath: source.path + "-wal")
        func size(_ url: URL) throws -> UInt64 {
            try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber).uint64Value
        }
        let mainSize = try size(source), walSize = try size(wal)
        XCTAssertGreaterThan(walSize, 0)
        let estimated = try XCTUnwrap(PersistenceDiagnostics.estimatedSQLiteSnapshotBytes(source))
        XCTAssertGreaterThan(estimated, mainSize, "Current committed page count must include WAL growth")
        XCTAssertEqual(try size(wal), walSize)
        let target = root.appendingPathComponent("history.sqlite")
        _ = try PersistenceDiagnostics.snapshot(source, to: target)
        XCTAssertEqual(estimated, try size(target))
        XCTAssertEqual(try size(wal), walSize)
        XCTAssertEqual(PersistenceDiagnostics.estimatedSQLiteSnapshotBytes(root.appendingPathComponent("absent.sqlite")), 0)
        XCTAssertNil(PersistenceDiagnostics.estimatedSQLiteSnapshotBytes(root))
    }

    func testPortableLowSpaceRefusesBeforeFreshPreparationAndKeepsPriorBackup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("portable-low-storage-" + UUID().uuidString)
        let support = root.appendingPathComponent("support")
        let documents = root.appendingPathComponent("documents")
        for folder in [support, documents] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: root) }
        let suite = "PortableStoragePreflight-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let database = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
        try database.commit([sample(100)])
        let proof = try BackupCaptureVerification.prepare(directory: nil, database: database, registry: [:])
        let old = try PersistenceDiagnostics.write(support: support, documents: documents,
            preferenceSource: { .defaults(defaults) }, destinationDirectory: root, fullBackup: true,
            defaults: defaults, backupCaptureVerification: proof)
        let preview = try StrapBackup.inspect(old); StrapBackup.discard(preview)
        let original = try PersistenceDiagnostics.fileRecord(old, relativePath: "old")
        let before = try fm.contentsOfDirectory(atPath: root.path).sorted()
        XCTAssertThrowsError(try PortableChunkedBackup.start(support: support, documents: documents,
            backupProof: proof, defaults: defaults, destinationDirectory: root, storageAvailableBytes: { _ in 1 })) {
                XCTAssertTrue($0.localizedDescription.contains("Before preparing"))
            }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).sorted(), before,
            "No snapshot/export folder should be created on known insufficient space")
        XCTAssertEqual(PortableChunkedBackup.pendingStatus(support: support), .none)
        XCTAssertEqual(try PersistenceDiagnostics.fileRecord(old, relativePath: "old").sha256, original.sha256)
        XCTAssertEqual(try database.samples(from: 0, through: 200).map(\.unix), [100])
    }

    func testPortableChunkLayoutBoundsAndLegacySizeLimit() throws {
        let hash = String(repeating: "a", count: 64)
        let marker = ChunkedBackupRepository.FileEntry(path: "manifest.json", bytes: 1, sha256: hash, chunks: [hash])
        let prefs = ChunkedBackupRepository.FileEntry(path: "persisted-records.plist", bytes: 1, sha256: hash, chunks: [hash])
        let bytes: Int64 = 2_200_000_000
        let length = Int64(ChunkedBackupRepository.chunkSize)
        let chunks = Array(repeating: hash, count: Int((bytes + length - 1) / length))
        let db = ChunkedBackupRepository.FileEntry(path: "history.sqlite", bytes: bytes, sha256: hash, chunks: chunks)
        func snapshot(_ files: [ChunkedBackupRepository.FileEntry], version: Int = 1) -> ChunkedBackupRepository.Snapshot {
            .init(version: version, id: "test-identity", createdAt: Date(), files: files)
        }
        XCTAssertThrowsError(try StrapBackup.validateManualZIPEntries([UInt64(bytes)]))
        XCTAssertEqual(try PortableChunkedBackup.validateLayout(snapshot([marker, prefs, db])).logicalBytes, UInt64(bytes + 2))
        XCTAssertThrowsError(try PortableChunkedBackup.validateLayout(snapshot([marker, prefs, db, db])))
        XCTAssertThrowsError(try PortableChunkedBackup.validateLayout(snapshot([marker, prefs, db], version: 2)))
        for invalid in [
            ChunkedBackupRepository.FileEntry(path: "../history.sqlite", bytes: 1, sha256: hash, chunks: [hash]),
            .init(path: "history.sqlite", bytes: -1, sha256: hash, chunks: []),
            .init(path: "history.sqlite", bytes: bytes, sha256: hash, chunks: [hash]),
            .init(path: "history.sqlite", bytes: 1, sha256: "invalid", chunks: [hash]),
            .init(path: "history.sqlite", bytes: 1, sha256: hash, chunks: ["../chunk"])
        ] {
            XCTAssertThrowsError(try PortableChunkedBackup.validateLayout(snapshot([marker, prefs, invalid])))
        }
        let tooLarge = ChunkedBackupRepository.FileEntry(path: "history.sqlite",
            bytes: Int64(StrapBackup.manualZIPMaxExpandedBytes) + 1, sha256: hash, chunks: [])
        XCTAssertThrowsError(try PortableChunkedBackup.validateLayout(snapshot([marker, prefs, tooLarge])))

        // Legitimate 29 GB logical backup with deduplicated chunks passes the 64 GiB ceiling,
        // while > 64 GiB fails closed even with a matching chunk count.
        let size29GB: Int64 = 29_000_000_000
        let chunks29GB = Array(repeating: hash, count: Int((size29GB + length - 1) / length))
        let db29GB = ChunkedBackupRepository.FileEntry(path: "history.sqlite", bytes: size29GB, sha256: hash, chunks: chunks29GB)
        XCTAssertEqual(try PortableChunkedBackup.validateLayout(snapshot([marker, prefs, db29GB])).logicalBytes, UInt64(size29GB + 2))
        let overCap = ChunkedBackupRepository.FileEntry(path: "history.sqlite",
            bytes: Int64(PortableChunkedBackup.maximumLogicalBytes) + 1, sha256: hash, chunks: [])
        XCTAssertThrowsError(try PortableChunkedBackup.validateLayout(snapshot([marker, prefs, overCap])))

        // Verify exact classic ZIP vs multipart routing thresholds
        XCTAssertFalse(PortableChunkedBackup.requiresMultipart(entryCount: 100, totalBytes: 1_000_000, overheadBytes: 10_000))
        XCTAssertTrue(PortableChunkedBackup.requiresMultipart(
            entryCount: PortableChunkedBackup.maximumPhysicalEntries + 1, totalBytes: 100, overheadBytes: 100))
        XCTAssertTrue(PortableChunkedBackup.requiresMultipart(
            entryCount: 10, totalBytes: PortableChunkedBackup.maximumPhysicalZIPBytes, overheadBytes: 1_000))
    }

    func testPortableChunkArchiveMissingOrUnexpectedMembersFailsClosed() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("portable-malformed-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let hash = String(repeating: "a", count: 64)
        let snapshot = ChunkedBackupRepository.Snapshot(version: 1, id: "fixture", createdAt: Date(), files: [
            .init(path: "manifest.json", bytes: 1, sha256: hash, chunks: [hash]),
            .init(path: "persisted-records.plist", bytes: 1, sha256: hash, chunks: [hash])
        ])
        let metadata = try JSONEncoder().encode(snapshot)
        for extra in [false, true] {
            let url = root.appendingPathComponent(UUID().uuidString + ".zip")
            do {
                let archive = try Archive(url: url, accessMode: .create)
                try archive.addEntry(with: PortableChunkedBackup.marker, type: .file,
                    uncompressedSize: Int64(metadata.count), compressionMethod: .none,
                    provider: { position, length in metadata.subdata(in: Int(position)..<(Int(position) + length)) })
                if extra {
                    let data = Data([0, 1])
                    try archive.addEntry(with: "unexpected.bin", type: .file, uncompressedSize: Int64(data.count),
                        compressionMethod: .none, provider: { position, length in data.subdata(in: Int(position)..<(Int(position) + length)) })
                }
            }
            XCTAssertThrowsError(try StrapBackup.inspect(url))
            XCTAssertTrue(fm.fileExists(atPath: url.path), "Rejected external evidence must remain untouched")
        }
    }

    func testChunkedPreparationReusesVerifiedChunksAndCancellationPublishesNoRestoreTree() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("portable-chunks-" + UUID().uuidString)
        let source = root.appendingPathComponent("source")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let input = source.appendingPathComponent("history.sqlite")
        var data = Data()
        for value in 1...4 { data.append(Data(repeating: UInt8(value), count: ChunkedBackupRepository.chunkSize)) }
        try data.write(to: input)
        let repository = ChunkedBackupRepository(root: root.appendingPathComponent("repository"))
        let files = [ChunkedBackupRepository.SourceFile(path: "history.sqlite",
            expectedSHA256: PersistenceDiagnostics.digest(data))]
        var attempts = 0
        XCTAssertThrowsError(try repository.commit(folder: source, files: files, cancelled: {
            attempts += 1
            return attempts == 3
        })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertTrue(try repository.snapshots().isEmpty)
        let completed = try repository.commit(folder: source, files: files)
        XCTAssertGreaterThanOrEqual(completed.statistics.reusedChunks, 2)
        let destination = root.appendingPathComponent("materialized")
        XCTAssertThrowsError(try repository.materialize(completed.snapshot.id, to: destination, cancelled: { true }))
        XCTAssertFalse(fm.fileExists(atPath: destination.path))
        try repository.materialize(completed.snapshot.id, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("history.sqlite")), data)
    }

    func testFullExportFreshContainerRestoreAndRepeatedImport() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source")
        let documents = root.appendingPathComponent("documents")
        let destination = root.appendingPathComponent("fresh")
        let restoredDocuments = root.appendingPathComponent("fresh-documents")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: documents.appendingPathComponent("captures"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let rows = [sample(100), sample(200)]
        let database = try HistoryDatabase(url: source.appendingPathComponent("strap-history-v18.sqlite"))
        try database.commit(rows)
        let owner = "recorded-source"
        let other = "other-recorded-source"
        let optical = opticalFrame(unix: 110)
        let conflict = opticalFrame(unix: 110, value: 1)
        let otherFrame = opticalFrame(unix: 120)
        try database.commitRevisionEvidence(source: owner, frames: [optical, conflict])
        try database.commitRevisionEvidence(source: other, frames: [otherFrame])
        try JSONEncoder().encode([sample(50), sample(100, hr: 90)])
            .write(to: source.appendingPathComponent("strap-history-v18.json"))
        let captured = Data("{\"fixture\":true}\n".utf8)
        try captured.write(to: documents.appendingPathComponent("captures/fixture.jsonl"))
        let preferences: [String: Any] = [SleepCorrectionStore.defaultsKey: ["100": [100, 201]], "strap.days.v1": Data("[]".utf8)]
        let backup = try PersistenceDiagnostics.write(support: source, documents: documents,
            preferences: preferences, destinationDirectory: root, fullBackup: true)
        let packaged = try Archive(url: backup, accessMode: .read)
        XCTAssertTrue(packaged.allSatisfy { $0.path == "manifest.json" || StrapBackup.allowedPath($0.path) },
            "A generated full backup must contain only restore-supported manifest entries")
        let preview = try StrapBackup.inspect(backup)
        defer { try? fm.removeItem(at: preview.folder) }
        XCTAssertEqual(preview.manifest.database?.rows, 2)
        let suite = "StrapBackupTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { for key in preferences.keys { defaults.removeObject(forKey: key) } }
        try StrapBackup.stage(preview, support: destination)
        try StrapBackup.activatePending(support: destination, documents: restoredDocuments, defaults: defaults)
        let restored = try HistoryDatabase(url: destination.appendingPathComponent("strap-history-v18.sqlite"))
        XCTAssertEqual(try restored.samples(from: 0, through: 300), [sample(50)] + rows)
        XCTAssertEqual(try restored.revisionFramesInWindow(source: owner, revisions: [26],
            startUnix: 100, endUnixExclusive: 200), [optical])
        XCTAssertEqual(try restored.latestRevisionFrames(source: other, revisions: [26]), [otherFrame])
        XCTAssertEqual(try restored.revisionEvidenceConflictCount(source: owner), 1)
        XCTAssertEqual(try restored.revisionEvidenceConflictCount(source: other), 0)
        XCTAssertNotNil(try restored.opticalRespiratoryBurstDirtyState(source: owner))
        XCTAssertFalse(fm.fileExists(atPath: destination.appendingPathComponent("strap-history-v18.json").path),
            "Older backup packets must not enter the live migration path")
        XCTAssertEqual(defaults.data(forKey: "strap.days.v1"), preferences["strap.days.v1"] as? Data)
        XCTAssertEqual(defaults.dictionary(forKey: SleepCorrectionStore.defaultsKey) as? [String: [Int]], ["100": [100, 201]])
        XCTAssertEqual(try Data(contentsOf: restoredDocuments.appendingPathComponent("captures/fixture.jsonl")), captured)
        // A repeat import must retain later valid raw records and manual edits.
        // Use a separate second in the current container as well.
        try restored.commit([sample(300)])
        defaults.set(["100": [110, 190]], forKey: SleepCorrectionStore.defaultsKey)
        XCTAssertFalse(fm.fileExists(atPath: preview.folder.path))
        let repeatPreview = try StrapBackup.inspect(backup)
        defer { StrapBackup.discard(repeatPreview) }
        try StrapBackup.stage(repeatPreview, support: destination)
        XCTAssertFalse(fm.fileExists(atPath: repeatPreview.folder.path))
        try StrapBackup.activatePending(support: destination, documents: restoredDocuments, defaults: defaults)
        XCTAssertEqual(try restored.samples(from: 0, through: 300).count, 4)
        XCTAssertEqual(try restored.revisionEvidenceCounts(source: owner)[26], 1)
        XCTAssertEqual(try restored.revisionEvidenceConflictCount(source: owner), 1)
        XCTAssertEqual(defaults.dictionary(forKey: SleepCorrectionStore.defaultsKey) as? [String: [Int]], ["100": [110, 190]])
    }

    func testScopedExportRetainsOriginalPreferenceBytesAndCompactManifestEvidence() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let suite = "StrapBackupTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "strap.capture.summary.v1"
        let oversized = Data(repeating: 0x20, count: PersistenceDiagnostics.maximumInventoryJSONBytes + 1)
        let pairedID = "fixture-band"
        let backup = try PersistenceDiagnostics.write(support: root, documents: root,
            preferencesProvider: {
                [key: oversized, DeviceIdentityEvidence.preferredBandIDKey: pairedID,
                 "strap.auth.token": "not-for-export"]
            }, destinationDirectory: root, fullBackup: true, defaults: defaults)
        let preview = try StrapBackup.inspect(backup)
        defer { try? fm.removeItem(at: preview.folder) }
        let plistData = try Data(contentsOf: preview.folder.appendingPathComponent("persisted-records.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(plist[key] as? Data, oversized)
        XCTAssertNil(plist[DeviceIdentityEvidence.preferredBandIDKey])
        XCTAssertNil(plist["strap.auth.token"])
        XCTAssertEqual(preview.manifest.persistedRecords.map(\.key), [key])
        XCTAssertTrue(preview.manifest.persistedRecords.first?.decoding.contains("deferred") == true)
        XCTAssertEqual(preview.manifest.deviceIdentity?.bandIdHash, DeviceIdentityEvidence.hash(pairedID))
    }

    func testExtractionBudgetSupportsLargeHistoryButPreservesDiskReserve() throws {
        let gib: Int64 = 1024 * 1024 * 1024
        XCTAssertThrowsError(try StrapBackup.extractionBudget(availableBytes: nil))
        XCTAssertThrowsError(try StrapBackup.extractionBudget(availableBytes: gib / 2))
        XCTAssertEqual(try StrapBackup.extractionBudget(availableBytes: 5 * gib),
                       UInt64(5 * gib - gib / 2))
        XCTAssertEqual(try StrapBackup.extractionBudget(availableBytes: 64 * gib),
                       UInt64(16 * gib))
    }

    func testBackupDirectoryMetadataRejectsTraversalAndUnsupportedRoots() {
        XCTAssertTrue(StrapBackup.allowedDirectoryPath("captures/"))
        XCTAssertTrue(StrapBackup.allowedDirectoryPath("captures/2026/11/"))
        XCTAssertTrue(StrapBackup.allowedDirectoryPath("sleep-recovery/"))
        XCTAssertTrue(StrapBackup.allowedDirectoryPath("Strap/"))
        XCTAssertFalse(StrapBackup.allowedDirectoryPath("other/"))
        XCTAssertFalse(StrapBackup.allowedDirectoryPath("captures/../"))
        XCTAssertFalse(StrapBackup.allowedDirectoryPath("captures//nested/"))
        XCTAssertFalse(StrapBackup.allowedDirectoryPath("captures/./"))
        XCTAssertFalse(StrapBackup.allowedDirectoryPath("captures/record.json/"))
        XCTAssertFalse(StrapBackup.allowedDirectoryPath("captures\\\\nested/"))
        XCTAssertFalse(StrapBackup.allowedDirectoryPath("captures/record\\u{0000}/"))
        XCTAssertFalse(StrapBackup.allowedDirectoryPath("/captures/"))
    }

    func testExistingPendingRestoreIsPreservedWithoutStaging() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let backup = try PersistenceDiagnostics.write(support: root, documents: root,
            preferences: [:], destinationDirectory: root, fullBackup: true)
        let preview = try StrapBackup.inspect(backup)
        defer { try? fm.removeItem(at: preview.folder) }
        let support = root.appendingPathComponent("target")
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        // An existing pending destination must be rejected before copying.
        // Its contents must remain untouched, with no staging directory.
        try Data("occupied".utf8).write(to: support.appendingPathComponent("restore-pending"))
        XCTAssertThrowsError(try StrapBackup.stage(preview, support: support))
        let names = try fm.contentsOfDirectory(atPath: support.path)
        XCTAssertFalse(names.contains { $0.hasPrefix("restore-staging-") })
        XCTAssertEqual(try Data(contentsOf: support.appendingPathComponent("restore-pending")),
            Data("occupied".utf8))
    }

    func testRestoreTransactionRollsBackBeforeCommitMarkerOnFailure() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        try database.commit([sample(100)])
        let archiveURL = root.appendingPathComponent("backup.sqlite")
        let archive = try HistoryDatabase(url: archiveURL)
        try archive.commitRevisionEvidence(source: "recorded-source", frames: [opticalFrame(unix: 200)])
        enum Injected: Error { case diskFailure }
        XCTAssertThrowsError(try database.restoreMissing(token: "test", stream: { try $0([sample(200)]) },
            revisionArchive: archiveURL) { throw Injected.diskFailure })
        XCTAssertEqual(try database.samples(from: 0, through: 300), [sample(100)])
        XCTAssertTrue(try database.revisionEvidenceCounts(source: "recorded-source").isEmpty)
        XCTAssertNil(try database.opticalRespiratoryBurstDirtyState(source: "recorded-source"))
        XCTAssertNil(try database.metadata("restore:test"))
    }

    func testLegacyRestoreRequiresDistinctEnumeratedManifestPaths() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let sourceCaptures = root.appendingPathComponent("captures", isDirectory: true)
        try fm.createDirectory(at: sourceCaptures, withIntermediateDirectories: true)
        let first = sourceCaptures.appendingPathComponent("PortableAlias.bin")
        let second = sourceCaptures.appendingPathComponent("portablealias.bin")
        let payload = Data([1, 2, 3, 4])
        try payload.write(to: first)

        // Exclusive creation and subsequent lookup can disagree on simulator
        // volumes. Only an actual file-not-found for this alternate spelling
        // is acceptable; permission, read, or unrelated path errors propagate.
        func missingAlternate(_ error: Error, at url: URL) -> Bool {
            let value = error as NSError
            let missing = (value.domain == NSCocoaErrorDomain
                && (value.code == NSFileNoSuchFileError || value.code == NSFileReadNoSuchFileError))
                || (value.domain == NSPOSIXErrorDomain && value.code == Int(ENOENT))
            guard missing else { return false }
            if let underlying = value.userInfo[NSUnderlyingErrorKey] as? NSError {
                guard underlying.domain == NSPOSIXErrorDomain,
                      underlying.code == Int(ENOENT) else { return false }
            }
            if let path = value.userInfo[NSFilePathErrorKey] as? String {
                guard URL(fileURLWithPath: path).lastPathComponent == url.lastPathComponent else { return false }
            }
            return true
        }

        func verifyAlternateIfReadable(_ url: URL) throws {
            do {
                let bytes = try Data(contentsOf: url)
                XCTAssertEqual(bytes, payload)
            } catch where missingAlternate(error, at: url) {
                // A rejected exclusive create need not imply alternate lookup.
            }
        }

        let caseCollision: Bool
        do {
            try payload.write(to: second, options: .withoutOverwriting)
            caseCollision = false
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && error.code == NSFileWriteFileExistsError {
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: sourceCaptures.path), [first.lastPathComponent])
            XCTAssertEqual(try Data(contentsOf: first), payload)
            try verifyAlternateIfReadable(second)
            caseCollision = true
        }
        let backup = try PersistenceDiagnostics.write(support: root, documents: root,
            preferences: [:], destinationDirectory: root, fullBackup: true)
        let preview = try StrapBackup.inspect(backup)
        defer { StrapBackup.discard(preview) }
        let captures = preview.folder.appendingPathComponent("captures", isDirectory: true)
        let stagedFirst = captures.appendingPathComponent(first.lastPathComponent)
        let stagedSecond = captures.appendingPathComponent(second.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: stagedFirst), payload)
        let paths = preview.manifest.files.filter { $0.path.hasPrefix("captures/") }.map(\.path)
        XCTAssertNoThrow(try StrapBackup.validate(preview.folder))
        if !caseCollision {
            // A valid case-sensitive legacy export remains restorable.
            XCTAssertEqual(try Data(contentsOf: stagedSecond), payload)
            XCTAssertEqual(paths.count, 2)
            XCTAssertEqual(Set(paths), Set(["captures/PortableAlias.bin", "captures/portablealias.bin"]))
        } else {
            XCTAssertEqual(paths, ["captures/PortableAlias.bin"])
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: captures.path), [first.lastPathComponent])
            try verifyAlternateIfReadable(stagedSecond)

            // Forge a second declaration with the known-good original digest,
            // whether or not the staging volume resolves the other spelling.
            let secondRecord = try PersistenceDiagnostics.fileRecord(
                stagedFirst, relativePath: "captures/portablealias.bin")
            let alternateReadSupported: Bool
            do {
                let actual = try PersistenceDiagnostics.fileRecord(stagedSecond, relativePath: secondRecord.path)
                XCTAssertEqual(actual.bytes, secondRecord.bytes)
                XCTAssertEqual(actual.sha256, secondRecord.sha256)
                alternateReadSupported = true
            } catch where missingAlternate(error, at: stagedSecond) {
                alternateReadSupported = false
            }

            let manifestURL = preview.folder.appendingPathComponent("manifest.json")
            var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
            var records = try XCTUnwrap(manifest["files"] as? [[String: Any]])
            records.append(["path": secondRecord.path, "bytes": secondRecord.bytes, "sha256": secondRecord.sha256])
            manifest["files"] = records
            try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL, options: .atomic)
            XCTAssertThrowsError(try StrapBackup.validate(preview.folder)) { error in
                if alternateReadSupported {
                    XCTAssertEqual((error as? PersistenceDiagnostics.Failure)?.message,
                                   "Backup checksum inventory is incomplete.")
                } else {
                    XCTAssertTrue(missingAlternate(error, at: stagedSecond),
                                  "Expected missing alternate manifest path, got \(error)")
                }
            }
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: captures.path), [first.lastPathComponent])
            XCTAssertEqual(try Data(contentsOf: stagedFirst), payload)
        }
        XCTAssertEqual(try Data(contentsOf: first), payload)
        if caseCollision {
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: sourceCaptures.path), [first.lastPathComponent])
            try verifyAlternateIfReadable(second)
        } else {
            XCTAssertEqual(try Data(contentsOf: second), payload)
            XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: sourceCaptures.path)),
                           Set([first.lastPathComponent, second.lastPathComponent]))
        }
    }

    func testRestoreRejectsCorruptionAndDiagnosticOnlyExports() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let backup = try PersistenceDiagnostics.write(support: root, documents: root,
            preferences: [:], destinationDirectory: root, fullBackup: true)
        let preview = try StrapBackup.inspect(backup)
        defer { try? fm.removeItem(at: preview.folder) }
        // A directory alias must not change the manifest-relative inventory.
        // It also must not hide extra files or links in that inventory.
        let alias = root.appendingPathComponent("preview-alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: preview.folder)
        XCTAssertNoThrow(try StrapBackup.validate(alias))
        let unexpected = preview.folder.appendingPathComponent("unlisted.bin")
        try Data([1, 2, 3]).write(to: unexpected)
        XCTAssertThrowsError(try StrapBackup.validate(alias)) { error in
            XCTAssertTrue(String(describing: error).contains("unlisted.bin"))
        }
        try fm.removeItem(at: unexpected)
        try fm.createSymbolicLink(at: unexpected, withDestinationURL: preview.folder.appendingPathComponent("manifest.json"))
        XCTAssertThrowsError(try StrapBackup.validate(alias))
        try fm.removeItem(at: unexpected)
        XCTAssertNoThrow(try StrapBackup.validate(alias))
        try Data("corrupt".utf8).write(to: preview.folder.appendingPathComponent("persisted-records.plist"))
        XCTAssertThrowsError(try StrapBackup.validate(preview.folder))
        let diagnostic = try PersistenceDiagnostics.write(support: root, documents: root, preferences: [:], destinationDirectory: root)
        XCTAssertThrowsError(try StrapBackup.inspect(diagnostic))
        XCTAssertFalse(StrapBackup.allowedPath("captures/../../history.sqlite"))
        XCTAssertFalse(StrapBackup.allowedPath("/history.sqlite"))
        XCTAssertFalse(StrapBackup.allowedPath("captures//record.bin"))
        XCTAssertFalse(StrapBackup.allowedPath("captures/./record.bin"))
        XCTAssertFalse(StrapBackup.allowedPath("captures/record.bin/"))
        XCTAssertFalse(StrapBackup.allowedPath("captures/record\u{0000}.bin"))
    }
}

extension StrapBackupTests {
    func testInterruptedRestoreReplaysOnlyMissingPreferencesAfterCommittedMarker() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let support = root.appendingPathComponent("target")
        let expected = Data("[]".utf8)
        let backup = try PersistenceDiagnostics.write(support: root, documents: root,
            preferences: ["strap.days.v1": expected], destinationDirectory: root, fullBackup: true)
        let preview = try StrapBackup.inspect(backup)
        defer { try? fm.removeItem(at: preview.folder) }
        try StrapBackup.stage(preview, support: support)
        let journal = StrapBackup.Journal(token: "interrupted", absentKeys: ["strap.days.v1"], createdFiles: [], manifestSHA256: preview.manifestSHA256)
        try JSONEncoder().encode(journal).write(to: support.appendingPathComponent("restore-pending-v1/restore-journal.json"))
        let database = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
        try database.restoreMissing([], token: journal.token) {}
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "InterruptedRestore-" + UUID().uuidString))
        defer { defaults.removeObject(forKey: "strap.days.v1") }
        try StrapBackup.activatePending(support: support, documents: root.appendingPathComponent("documents"), defaults: defaults)
        XCTAssertEqual(defaults.data(forKey: "strap.days.v1"), expected)
        XCTAssertFalse(fm.fileExists(atPath: support.appendingPathComponent("restore-pending-v1").path))
        XCTAssertEqual(try database.metadata("restore:interrupted"), "committed")
    }

    func testInterruptedCaptureCopyRestartsWithoutPartialOrOverwritingRetainedFile() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source")
        let sourceDocuments = root.appendingPathComponent("source-documents")
        let targetSupport = root.appendingPathComponent("target")
        let targetDocuments = root.appendingPathComponent("target-documents")
        let relative = "captures/fixture.raw"
        let retainedRelative = "captures/retained.raw"
        let restoredBytes = Data(repeating: 0xA5, count: 2 * 1024 * 1024 + 7)
        let retainedBytes = Data("original retained capture".utf8)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: sourceDocuments.appendingPathComponent("captures"), withIntermediateDirectories: true)
        try fm.createDirectory(at: targetDocuments.appendingPathComponent("captures"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try restoredBytes.write(to: sourceDocuments.appendingPathComponent(relative))
        try Data("different archived capture".utf8).write(to: sourceDocuments.appendingPathComponent(retainedRelative))
        try retainedBytes.write(to: targetDocuments.appendingPathComponent(retainedRelative))
        let backup = try PersistenceDiagnostics.write(support: source, documents: sourceDocuments,
            preferences: [:], destinationDirectory: root, fullBackup: true)
        let preview = try StrapBackup.inspect(backup)
        defer { try? fm.removeItem(at: preview.folder) }
        try StrapBackup.stage(preview, support: targetSupport)
        let record = try XCTUnwrap(preview.manifest.files.first { $0.path == relative })
        let journal = StrapBackup.Journal(token: UUID().uuidString, absentKeys: [], createdFiles: [record], manifestSHA256: preview.manifestSHA256)
        try JSONEncoder().encode(journal).write(to: targetSupport.appendingPathComponent("restore-pending-v1/restore-journal.json"))
        let target = targetDocuments.appendingPathComponent(relative)
        let partial = StrapBackup.temporaryRestoreFile(for: target, relativePath: relative, token: journal.token)
        try Data([0xA5]).write(to: partial)
        let suite = "InterruptedCaptureRestore-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try StrapBackup.activatePending(support: targetSupport, documents: targetDocuments, defaults: defaults)
        XCTAssertEqual(try Data(contentsOf: target), restoredBytes)
        XCTAssertEqual(try Data(contentsOf: targetDocuments.appendingPathComponent(retainedRelative)), retainedBytes)
        XCTAssertFalse(fm.fileExists(atPath: partial.path))
        XCTAssertFalse(fm.fileExists(atPath: targetSupport.appendingPathComponent("restore-pending-v1").path))
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: targetDocuments.appendingPathComponent("captures").path)),
            Set(["fixture.raw", "retained.raw"]))
    }

    func testStreamedLegacyRestoreMatchesWholeArraySelectionAcrossBatchBoundaries() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let database = try HistoryDatabase(url: root.appendingPathComponent("streamed.sqlite"))
        let reference = try HistoryDatabase(url: root.appendingPathComponent("reference.sqlite"))
        let retained = sample(90, hr: 70)
        let sqliteRow = sample(95, hr: 65)
        let rows = [sample(100, hr: 0), sample(90, hr: 99), sample(95, hr: 99)]
            + (101..<2105).map { sample($0) } + [sample(100, hr: 61)]
        let legacy = root.appendingPathComponent("legacy.json")
        let bytes = try JSONEncoder().encode(rows)
        try bytes.write(to: legacy)
        try database.commit([retained])
        try reference.commit([retained, sqliteRow])
        try reference.restoreMissing(rows, token: "full-array-reference") {}
        try database.restoreMissing(token: "streamed-legacy", stream: { accept in
            try accept([sqliteRow, retained])
        }, legacyJSON: legacy) {}
        XCTAssertEqual(try database.samples(from: 0, through: 3000),
                       try reference.samples(from: 0, through: 3000))
        XCTAssertEqual(try database.metadata("restore:streamed-legacy"), "committed")
        XCTAssertEqual(try Data(contentsOf: legacy), bytes)
    }

    func testMalformedLegacyTailNeverCommitsPrefixWithOrWithoutSQLiteFallback() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let retained = sample(90)
        let sqliteRow = sample(95)
        try database.commit([retained])
        var malformed = try JSONEncoder().encode((100..<2205).map { sample($0) })
        malformed.removeLast()
        malformed.append(Data(",{".utf8))
        let legacy = root.appendingPathComponent("malformed.json")
        try malformed.write(to: legacy)
        XCTAssertThrowsError(try database.restoreMissing(token: "legacy-only", stream: { _ in },
            legacyJSON: legacy) {})
        XCTAssertEqual(try database.samples(from: 0, through: 3000), [retained])
        XCTAssertNil(try database.metadata("restore:legacy-only"))
        try database.restoreMissing(token: "sqlite-fallback", stream: { accept in
            try accept([sqliteRow])
        }, legacyJSON: legacy, allowMalformedLegacy: true) {}
        XCTAssertEqual(try database.samples(from: 0, through: 3000), [retained, sqliteRow])
        XCTAssertEqual(try database.metadata("restore:sqlite-fallback"), "committed")
        XCTAssertEqual(try Data(contentsOf: legacy), malformed)
    }

    func testExistingRawSecondWinsDuringBackupRestore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let current = sample(100, hr: 70)
        try database.commit([current])
        try database.restoreMissing([sample(100, hr: 63), sample(200)], token: "backup") {}
        XCTAssertEqual(try database.samples(from: 0, through: 300), [current, sample(200)])
    }

    func testCaptureOwnershipSurvivesBackupRestoreWithoutLeakingSourceMapInPlist() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sourceSupport = root.appendingPathComponent("source-support")
        let sourceDocuments = root.appendingPathComponent("source-docs")
        let targetSupport = root.appendingPathComponent("target-support")
        let targetDocuments = root.appendingPathComponent("target-docs")
        try fm.createDirectory(at: sourceSupport, withIntermediateDirectories: true)
        try fm.createDirectory(at: sourceDocuments.appendingPathComponent("captures"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let sourceDB = try HistoryDatabase(url: sourceSupport.appendingPathComponent("strap-history-v18.sqlite"))
        let bandA = "BAND-BACKUP-A"
        let bandB = "BAND-BACKUP-B"
        try sourceDB.commit([sample(100)])
        try sourceDB.registerCaptureSource(filename: "cap-a.jsonl", source: bandA, confidence: "explicit_runtime")
        try sourceDB.registerCaptureSource(filename: "cap-b.jsonl", source: bandB, confidence: "verified_payload_anchor")
        try sourceDB.registerCaptureSource(filename: "cap-conflict.jsonl", source: bandA, confidence: "explicit_runtime")

        try Data("{}\n".utf8).write(to: sourceDocuments.appendingPathComponent("captures/cap-a.jsonl"))
        try Data("{\"anchor\":true}\n".utf8).write(to: sourceDocuments.appendingPathComponent("captures/cap-b.jsonl"))
        try Data("{\"conflict\":true}\n".utf8).write(to: sourceDocuments.appendingPathComponent("captures/cap-conflict.jsonl"))
        // These are controlled positive ownership fixtures, not prefixless
        // legacy labels. Certify their actual complete bytes before backup.
        for (filename, owner) in [("cap-a.jsonl", bandA), ("cap-b.jsonl", bandB), ("cap-conflict.jsonl", bandA)] {
            let file = sourceDocuments.appendingPathComponent("captures").appendingPathComponent(filename)
            let size = Int64(try XCTUnwrap(try fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber).int64Value)
            let prefix = try HistoryDatabase.verifiedPrefixSnapshot(of: file,
                expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: size)
            XCTAssertEqual(prefix.fileSize, size)
            XCTAssertEqual(prefix.prefixBytes, size)
            XCTAssertNotNil(prefix.prefixSha256)
            try sourceDB.checkpointCaptureFileMetadata(filename: filename, source: owner,
                fileSize: prefix.fileSize, modifiedUnix: 1_797_000_000,
                prefixBytes: prefix.prefixBytes, prefixSha256: prefix.prefixSha256,
                status: "closed", priorPrefixVerified: true)
        }
        let sourceSuite = "BackupOwnershipSource-" + UUID().uuidString
        let sourceDefaults = try XCTUnwrap(UserDefaults(suiteName: sourceSuite))
        defer { sourceDefaults.removePersistentDomain(forName: sourceSuite) }
        let prefs: [String: Any] = [
            "strap.days.v1": Data("[]".utf8),
            "strap.capture.sourceMap.v1": ["cap-a.jsonl": bandA],
            "strap.capture.sourceOrder.v1": ["cap-a.jsonl"],
        ]

        XCTAssertFalse(PersistenceDiagnostics.permittedKey("strap.capture.sourceMap.v1"))
        XCTAssertFalse(PersistenceDiagnostics.permittedKey("strap.capture.sourceOrder.v1"))

        let backup = try PersistenceDiagnostics.write(
            support: sourceSupport,
            documents: sourceDocuments,
            preferences: prefs,
            destinationDirectory: root,
            fullBackup: true,
            defaults: sourceDefaults
        )
        let preview = try StrapBackup.inspect(backup)
        defer { try? fm.removeItem(at: preview.folder) }
        XCTAssertTrue(preview.manifest.files.contains { $0.path == "captures/cap-a.jsonl" })
        XCTAssertFalse(preview.manifest.persistedRecords.contains { $0.key == "strap.capture.sourceMap.v1" })

        // Pre-seed target with an existing conflicting source for cap-conflict.jsonl.
        let preTargetDB = try HistoryDatabase(url: targetSupport.appendingPathComponent("strap-history-v18.sqlite"))
        try preTargetDB.registerCaptureSource(filename: "cap-conflict.jsonl", source: bandB, confidence: "explicit_runtime")

        let suite = "BackupOwnership-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        try StrapBackup.stage(preview, support: targetSupport)
        try StrapBackup.activatePending(support: targetSupport, documents: targetDocuments, defaults: defaults)

        XCTAssertNil(defaults.object(forKey: "strap.capture.sourceMap.v1"))
        let restoredDB = try HistoryDatabase(url: targetSupport.appendingPathComponent("strap-history-v18.sqlite"))
        XCTAssertEqual(try restoredDB.attributedSource(forCapture: "cap-a.jsonl"), bandA)
        XCTAssertEqual(try restoredDB.attributedSource(forCapture: "cap-b.jsonl"), bandB)
        XCTAssertEqual(try restoredDB.captureInventoryEntry(filename: "cap-b.jsonl")?.sourceConfidence, "verified_payload_anchor")
        // Existing conflicting target source must never be overwritten by backup restore.
        XCTAssertEqual(try restoredDB.attributedSource(forCapture: "cap-conflict.jsonl"), bandB)
        XCTAssertNotNil(try restoredDB.captureInventoryEntry(filename: "cap-conflict.jsonl")?.lastError)
    }

    func testSameFilenameDifferentContentRestoreRefusesAttributionAndPreservesPrefix() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sourceSupport = root.appendingPathComponent("source-support")
        let sourceDocuments = root.appendingPathComponent("source-docs")
        let targetSupport = root.appendingPathComponent("target-support")
        let targetDocuments = root.appendingPathComponent("target-docs")
        try fm.createDirectory(at: sourceSupport, withIntermediateDirectories: true)
        try fm.createDirectory(at: sourceDocuments.appendingPathComponent("captures"), withIntermediateDirectories: true)
        try fm.createDirectory(at: targetDocuments.appendingPathComponent("captures"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let bandA = "BAND-BACKUP-CHECK"
        let sourceDB = try HistoryDatabase(url: sourceSupport.appendingPathComponent("strap-history-v18.sqlite"))
        try sourceDB.commit([sample(100)])

        let sharedURL = sourceDocuments.appendingPathComponent("captures/shared.jsonl")
        let sharedBytes = Data("{\"backup\":\"content-A\"}\n".utf8)
        try sharedBytes.write(to: sharedURL)
        let sharedSnap = try HistoryDatabase.verifiedPrefixSnapshot(
            of: sharedURL, expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: Int64(sharedBytes.count)
        )
        try sourceDB.checkpointCaptureFileMetadata(
            filename: "shared.jsonl",
            source: bandA,
            fileSize: sharedSnap.fileSize,
            modifiedUnix: 1_797_000_000,
            prefixBytes: sharedSnap.prefixBytes,
            prefixSha256: sharedSnap.prefixSha256,
            status: "closed",
            priorPrefixVerified: true
        )

        let freshURL = sourceDocuments.appendingPathComponent("captures/fresh-restored.jsonl")
        let freshBytes = Data("{\"backup\":\"fresh-content\"}\n".utf8)
        try freshBytes.write(to: freshURL)
        let freshSnap = try HistoryDatabase.verifiedPrefixSnapshot(
            of: freshURL, expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: Int64(freshBytes.count)
        )
        try sourceDB.checkpointCaptureFileMetadata(
            filename: "fresh-restored.jsonl",
            source: bandA,
            fileSize: freshSnap.fileSize,
            modifiedUnix: 1_797_000_100,
            prefixBytes: freshSnap.prefixBytes,
            prefixSha256: freshSnap.prefixSha256,
            status: "closed",
            priorPrefixVerified: true
        )

        let backup = try PersistenceDiagnostics.write(
            support: sourceSupport,
            documents: sourceDocuments,
            preferences: [:],
            destinationDirectory: root,
            fullBackup: true
        )
        let preview = try StrapBackup.inspect(backup)
        defer { try? fm.removeItem(at: preview.folder) }

        // Pre-seed target captures with a different file carrying the same filename `shared.jsonl`.
        let targetSharedBytes = Data("{\"local\":\"different-existing-file\"}\n".utf8)
        let targetSharedURL = targetDocuments.appendingPathComponent("captures/shared.jsonl")
        try targetSharedBytes.write(to: targetSharedURL)

        let preTargetDB = try HistoryDatabase(url: targetSupport.appendingPathComponent("strap-history-v18.sqlite"))
        try preTargetDB.upsertCaptureInventoryCheckpoint(HistoryDatabase.CaptureInventoryEntry(
            filename: "shared.jsonl",
            source: nil,
            sourceConfidence: "unattributed",
            fileSize: Int64(targetSharedBytes.count),
            modifiedUnix: 1_797_000_500,
            byteOffset: 0,
            v18Complete: true,
            revisionComplete: false,
            status: "isolated_unattributed",
            attemptedRecords: 0,
            validRecords: 0,
            newlyInsertedRecords: 0,
            exactDuplicates: 0,
            crossTransportDuplicates: 0,
            conflictingPayloads: 0,
            rejectedRecords: 0,
            failedTransactions: 0,
            unattributedRecords: 1,
            durablyPersistedRecords: 0,
            lastError: nil,
            updatedUnix: 1_797_000_500
        ))

        let suite = "BackupCollision-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        try StrapBackup.stage(preview, support: targetSupport)
        try StrapBackup.activatePending(support: targetSupport, documents: targetDocuments, defaults: defaults)

        let restoredDB = try HistoryDatabase(url: targetSupport.appendingPathComponent("strap-history-v18.sqlite"))
        XCTAssertEqual(try Data(contentsOf: targetSharedURL), targetSharedBytes)
        XCTAssertNil(try restoredDB.attributedSource(forCapture: "shared.jsonl"))
        let sharedEntry = try XCTUnwrap(restoredDB.captureInventoryEntry(filename: "shared.jsonl"))
        XCTAssertNotNil(sharedEntry.lastError)

        XCTAssertEqual(try restoredDB.attributedSource(forCapture: "fresh-restored.jsonl"), bandA)
        let freshEntry = try XCTUnwrap(restoredDB.captureInventoryEntry(filename: "fresh-restored.jsonl"))
        XCTAssertEqual(freshEntry.prefixBytes, freshSnap.prefixBytes)
        XCTAssertEqual(freshEntry.prefixSha256, freshSnap.prefixSha256)
    }

    private func revisionAuthorityFrame(sequence: UInt32 = 7, value: UInt8 = 0) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 228)
        frame[0] = 0x2F; frame[1] = 17
        let timestamp: UInt32 = 1_800_000_000
        for offset in 0..<4 {
            frame[3 + offset] = UInt8(truncatingIfNeeded: sequence >> (offset * 8))
            frame[7 + offset] = UInt8(truncatingIfNeeded: timestamp >> (offset * 8))
        }
        frame[24] = 1; frame[30] = value
        return frame
    }

    /// Deliberately malformed synthetic backup source only. No production
    /// archive, capture or defaults is modified by these fixtures.
    private func mutateRevisionBackup(_ url: URL, sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw HistoryDatabase.Failure(message: "Cannot prepare synthetic backup authority fixture.")
        }
    }

    func testRevisionRestoreRejectsExplicitBadAuthorityBeforeCompanionWrites() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let frame = revisionAuthorityFrame()
        let mismatched = revisionAuthorityFrame(sequence: 8, value: 5)
            .map { String(format: "%02x", $0) }.joined()
        func generatedProvenance(_ storage: String) -> String {
            """
            ALTER TABLE revision_evidence RENAME TO predecessor;
            CREATE TABLE revision_evidence(source TEXT NOT NULL, revision INTEGER NOT NULL,
                epoch INTEGER NOT NULL, subsec INTEGER NOT NULL, sequence INTEGER NOT NULL,
                payload BLOB NOT NULL, provenance TEXT GENERATED ALWAYS AS ('future_unverified') \(storage)
                , PRIMARY KEY(source,revision,epoch,subsec,sequence,payload)) WITHOUT ROWID;
            INSERT INTO revision_evidence(source,revision,epoch,subsec,sequence,payload)
                SELECT source,revision,epoch,subsec,sequence,payload FROM predecessor;
            DROP TABLE predecessor;
            """
        }
        let fixtures: [(String, Bool, String)] = [
            ("generated-virtual", false, generatedProvenance("VIRTUAL")),
            ("generated-stored", false, generatedProvenance("STORED")),
            ("unknown", false, "UPDATE revision_evidence SET provenance='future_unverified'"),
            ("empty", false, "UPDATE revision_evidence SET provenance=''"),
            ("nul", false, "UPDATE revision_evidence SET provenance='runtime'||char(0)||'unknown'"),
            ("blob", false, "UPDATE revision_evidence SET provenance=CAST('runtime' AS BLOB)"),
            ("digest", true, "UPDATE revision_evidence_conflict SET conflicting_payload_sha256='invalid'"),
            ("packet", true, "UPDATE revision_evidence_conflict SET packet_type='unknown'"),
            ("identity", false, "INSERT INTO revision_evidence(source,revision,epoch,subsec,sequence,payload,provenance) VALUES('A',17,1800000000,0,7,X'" + mismatched + "','runtime')"),
            ("view", true, "ALTER TABLE revision_evidence_conflict RENAME TO retained_conflict; CREATE VIEW revision_evidence_conflict AS SELECT * FROM retained_conflict"),
        ]
        for (name, hasConflict, mutation) in fixtures {
            let sourceURL = root.appendingPathComponent(name + "-source.sqlite")
            let source = try HistoryDatabase(url: sourceURL)
            try source.commitRevisionEvidence(source: "A", frames: [frame])
            if hasConflict {
                try source.commitRevisionEvidence(source: "A", frames: [revisionAuthorityFrame(value: 1)])
            }
            try mutateRevisionBackup(sourceURL, sql: mutation)
            let sourceRows = try source.revisionEvidenceCounts(source: "A")
            let sourceConflicts = try source.revisionEvidenceConflictCount(source: "A")
            if name == "unknown" || name == "empty" || name.hasPrefix("generated-") {
                XCTAssertEqual(try source.matchRevisionPayloadAnchor(frame), .none, name)
            } else if hasConflict || name == "identity" {
                XCTAssertEqual(try source.matchRevisionPayloadAnchor(frame), .conflictedOrAmbiguous, name)
            }

            let target = try HistoryDatabase(url: root.appendingPathComponent(name + "-target.sqlite"))
            let original = sample(100)
            try target.commit([original])
            let localRevision = revisionAuthorityFrame(sequence: 71)
            try target.commitRevisionEvidence(source: "local", frames: [localRevision])
            var accompanied = false
            XCTAssertThrowsError(try target.restoreMissing(token: name,
                stream: { accept in try accept([self.sample(200)]) },
                revisionArchive: sourceURL, accompanyingWrites: { accompanied = true })) {
                XCTAssertTrue($0 is HistoryDatabase.RejectedRevisionAuthority, name)
            }
            XCTAssertFalse(accompanied, name)
            XCTAssertEqual(try target.samples(from: 0, through: 300), [original], name)
            XCTAssertEqual(try target.matchRevisionPayloadAnchor(frame), .none, name)
            XCTAssertEqual(try target.latestRevisionFrames(source: "local", revisions: [17]), [localRevision], name)
            XCTAssertEqual(try target.revisionEvidenceCounts(source: "A"), [:], name)
            XCTAssertNil(try target.metadata("restore:" + name), name)
            XCTAssertEqual(try source.revisionEvidenceCounts(source: "A"), sourceRows, name)
            XCTAssertEqual(try source.revisionEvidenceConflictCount(source: "A"), sourceConflicts, name)
        }
    }

    func testRevisionRestorePreservesRecognizedAndLegacyAuthority() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let frame = revisionAuthorityFrame()
        let runtime = HistoryDatabase.PayloadAnchorMatch.matched(source: "A",
            key: HistoryDatabase.RevisionAnchorKey(revision: 17, epoch: 1_800_000_000, subsec: 0, sequence: 7))
        let fixtures: [(String, Bool, String?, HistoryDatabase.PayloadAnchorMatch)] = [
            ("runtime", false, nil, runtime),
            ("inferred", false, "UPDATE revision_evidence SET provenance='inferred_anchor'", .none),
            ("legacy", false, "ALTER TABLE revision_evidence DROP COLUMN provenance", runtime),
            ("valid-conflict", true, nil, .conflictedOrAmbiguous),
            ("unsupported-legacy-evidence", false,
             "INSERT INTO revision_evidence(source,revision,epoch,subsec,sequence,payload,provenance) VALUES('A',99,1800000000,0,72,X'01','runtime'); ALTER TABLE revision_evidence DROP COLUMN provenance", runtime),
        ]
        for (name, conflict, mutation, expected) in fixtures {
            let sourceURL = root.appendingPathComponent(name + "-source.sqlite")
            let source = try HistoryDatabase(url: sourceURL)
            try source.commitRevisionEvidence(source: "A", frames: [frame])
            if conflict { try source.commitRevisionEvidence(source: "A", frames: [revisionAuthorityFrame(value: 1)]) }
            if let mutation { try mutateRevisionBackup(sourceURL, sql: mutation) }
            let sourceRows = try source.revisionEvidenceCounts(source: "A")
            let target = try HistoryDatabase(url: root.appendingPathComponent(name + "-target.sqlite"))
            var accompanied = false
            try target.restoreMissing(token: name, stream: { accept in try accept([self.sample(200)]) },
                                      revisionArchive: sourceURL, accompanyingWrites: { accompanied = true })
            XCTAssertTrue(accompanied, name)
            XCTAssertEqual(try target.samples(from: 0, through: 300), [sample(200)], name)
            XCTAssertEqual(try target.matchRevisionPayloadAnchor(frame), expected, name)
            XCTAssertEqual(try target.revisionEvidenceCounts(source: "A")[17], 1, name)
            XCTAssertEqual(try target.revisionEvidenceConflictCount(source: "A"), conflict ? 1 : 0, name)
            XCTAssertEqual(try target.metadata("restore:" + name), "committed", name)
            XCTAssertEqual(try source.revisionEvidenceCounts(source: "A"), sourceRows, name)
        }
    }

    func testChecksummedBackupWithInvalidRevisionAuthorityIsSetAsideAfterRollback() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source")
        let sourceDocuments = root.appendingPathComponent("source-documents")
        let target = root.appendingPathComponent("target")
        let targetDocuments = root.appendingPathComponent("target-documents")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: sourceDocuments.appendingPathComponent("captures"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let sourceURL = source.appendingPathComponent("strap-history-v18.sqlite")
        let incoming = try HistoryDatabase(url: sourceURL)
        try incoming.commit([sample(200)])
        let frame = revisionAuthorityFrame()
        try incoming.commitRevisionEvidence(source: "A", frames: [frame, revisionAuthorityFrame(value: 1)])
        try mutateRevisionBackup(sourceURL, sql: "UPDATE revision_evidence_conflict SET conflicting_payload_sha256='invalid'")
        XCTAssertEqual(try incoming.matchRevisionPayloadAnchor(frame), .conflictedOrAmbiguous)
        let capture = Data([123, 34, 102, 105, 120, 116, 117, 114, 101, 34, 58, 116, 114, 117, 101, 125, 10])
        try capture.write(to: sourceDocuments.appendingPathComponent("captures/fixture.jsonl"))
        let suite = "RejectedBackupAuthority-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferenceKey = SleepCorrectionStore.defaultsKey
        let backup = try PersistenceDiagnostics.write(support: source, documents: sourceDocuments,
            preferences: [preferenceKey: ["100": [100, 201]]], destinationDirectory: root,
            fullBackup: true, defaults: defaults)
        let preview = try StrapBackup.inspect(backup)
        let dbRecord = try XCTUnwrap(preview.manifest.files.first { $0.path == "history.sqlite" })
        let existing = try HistoryDatabase(url: target.appendingPathComponent("strap-history-v18.sqlite"))
        let original = sample(100)
        try existing.commit([original])
        try StrapBackup.stage(preview, support: target)
        XCTAssertThrowsError(try StrapBackup.activatePending(support: target, documents: targetDocuments, defaults: defaults)) {
            XCTAssertTrue($0.localizedDescription.contains("set aside after rollback"))
        }
        XCTAssertEqual(try existing.samples(from: 0, through: 300), [original])
        XCTAssertEqual(try existing.matchRevisionPayloadAnchor(frame), .none)
        XCTAssertNil(defaults.object(forKey: preferenceKey))
        XCTAssertFalse(fm.fileExists(atPath: targetDocuments.appendingPathComponent("captures/fixture.jsonl").path))
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("restore-pending-v1").path))
        let rejected = try XCTUnwrap(try fm.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("restore-rejected-") })
        let retained = try PersistenceDiagnostics.fileRecord(rejected.appendingPathComponent("history.sqlite"), relativePath: "history.sqlite")
        XCTAssertEqual(retained.bytes, dbRecord.bytes)
        XCTAssertEqual(retained.sha256, dbRecord.sha256)
        XCTAssertEqual(try Data(contentsOf: rejected.appendingPathComponent("captures/fixture.jsonl")), capture)
        XCTAssertTrue(fm.fileExists(atPath: backup.path))
        XCTAssertEqual(try incoming.matchRevisionPayloadAnchor(frame), .conflictedOrAmbiguous)
        XCTAssertNoThrow(try StrapBackup.activatePending(support: target, documents: targetDocuments, defaults: defaults))
        XCTAssertEqual(try existing.samples(from: 0, through: 300), [original])
    }


    // RED characterization: a checksummed legacy archive may retain capture
    // bytes and a historical source label without certifying the complete
    // content as replayable source-owned evidence. This uses only the real
    // restore route and disposable synthetic files/defaults/databases.
    func testRestoreDoesNotPromotePrefixlessOrShorterCaptureEvidenceToFullOwnership() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("capture-restore-authority-" + UUID().uuidString, isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        let backupCaptures = archive.appendingPathComponent("captures", isDirectory: true)
        let targetSupport = root.appendingPathComponent("target-support", isDirectory: true)
        let targetDocuments = root.appendingPathComponent("target-documents", isDirectory: true)
        let targetCaptures = targetDocuments.appendingPathComponent("captures", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        for folder in [backupCaptures, targetSupport, targetCaptures] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let suite = "RestoreCaptureAuthority-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let retainedPreference = Data("{\"fixture\":\"local\"}".utf8)
        defaults.set(retainedPreference, forKey: "strap.settings.v1")

        let prefix = Data("{\"fixture\":\"verified-prefix\"}\n".utf8)
        let suffix = Data("{\"fixture\":\"not-attested-by-old-row\"}\n".utf8)
        let bytes = prefix + suffix
        let short = Int64(prefix.count)
        let full = Int64(bytes.count)
        let source = "synthetic-restore-owner"
        let fixtures: [(name: String, attested: Int64, existing: Bool)] = [
            ("prefixless-new.jsonl", 0, false),
            ("short-prefix-new.jsonl", short, false),
            ("prefixless-existing.jsonl", 0, true),
            ("short-prefix-existing.jsonl", short, true),
            ("complete-prefix-control.jsonl", full, false),
            ("complete-prefix-existing-control.jsonl", full, true)
        ]
        XCTAssertGreaterThan(full, short)
        let sourceURL = root.appendingPathComponent("producer.sqlite")
        let sourceDB = try HistoryDatabase(url: sourceURL)
        let original = sample(100, hr: 72)
        try sourceDB.commit([sample(100), sample(200)])

        var originalRows: [String: HistoryDatabase.CaptureInventoryEntry] = [:]
        for fixture in fixtures {
            let file = backupCaptures.appendingPathComponent(fixture.name)
            try bytes.write(to: file)
            try sourceDB.registerCaptureSource(filename: fixture.name, source: source, confidence: "explicit_runtime")
            if fixture.attested > 0 {
                let observed = try HistoryDatabase.verifiedPrefixSnapshot(
                    of: file, expectedPriorBytes: 0, expectedPriorSha256: nil,
                    targetPrefixBytes: fixture.attested)
                XCTAssertEqual(observed.fileSize, full, fixture.name)
                XCTAssertEqual(observed.prefixBytes, fixture.attested, fixture.name)
                let digest = PersistenceDiagnostics.digest(Data(bytes.prefix(Int(fixture.attested))))
                XCTAssertEqual(observed.prefixSha256, digest, fixture.name)
                try sourceDB.checkpointCaptureFileMetadata(
                    filename: fixture.name, source: source, fileSize: observed.fileSize,
                    modifiedUnix: 1_797_000_000, prefixBytes: observed.prefixBytes,
                    prefixSha256: observed.prefixSha256, status: "closed", priorPrefixVerified: true)
            }
            let row = try XCTUnwrap(sourceDB.captureInventoryEntry(filename: fixture.name))
            XCTAssertEqual(row.source, source, fixture.name)
            XCTAssertEqual(row.sourceConfidence, "explicit_runtime", fixture.name)
            XCTAssertEqual(row.prefixBytes, fixture.attested, fixture.name)
            if fixture.attested == 0 { XCTAssertNil(row.prefixSha256, fixture.name) }
            originalRows[fixture.name] = row
        }
        // Deliberately model a structurally valid older archive, not a fresh
        // writer certifying today's partial capture. The standalone history
        // is made by the existing actual snapshot API, and all file hashes are
        // recomputed only to represent archive integrity, never provenance.
        let snapshotURL = archive.appendingPathComponent("history.sqlite")
        let summary = try PersistenceDiagnostics.snapshot(sourceURL, to: snapshotURL)
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "strap.settings.v1": Data("{\"fixture\":\"archive\"}".utf8)
        ], format: .xml, options: 0)
        try plist.write(to: archive.appendingPathComponent("persisted-records.plist"))
        let paths = ["history.sqlite", "persisted-records.plist"] + fixtures.map { "captures/" + $0.name }
        let records = try paths.sorted().map { path in
            try PersistenceDiagnostics.fileRecord(archive.appendingPathComponent(path), relativePath: path)
        }
        let manifest = PersistenceDiagnostics.Manifest(formatVersion: 1, purpose: "strap-backup",
            createdAt: Date(timeIntervalSince1970: 1_797_000_000),
            bundleIdentifier: "synthetic", build: "fixture", algorithmVersion: 0,
            database: summary, files: records, persistedRecords: [], missing: [],
            note: "Synthetic legacy capture evidence", deviceIdentity: nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: archive.appendingPathComponent("manifest.json"))
        let preview = try StrapBackup.validate(archive)
        XCTAssertEqual(preview.manifest.files.count, records.count)

        // A matching local pathname and bytes must not grant the historical
        // label new authority either. Snapshot exact pre-existing local rows.
        let targetURL = targetSupport.appendingPathComponent("strap-history-v18.sqlite")
        var priorTargetRows: [String: HistoryDatabase.CaptureInventoryEntry] = [:]
        do {
            let target = try HistoryDatabase(url: targetURL)
            try target.commit([original])
            for fixture in fixtures where fixture.existing {
                let localFile = targetCaptures.appendingPathComponent(fixture.name)
                try bytes.write(to: localFile)
                let localBytes = try HistoryDatabase.verifiedPrefixSnapshot(of: localFile,
                    expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: full)
                XCTAssertEqual(localBytes.prefixBytes, full, fixture.name)
                XCTAssertEqual(localBytes.prefixSha256, PersistenceDiagnostics.digest(bytes), fixture.name)
                // A byte-integrity checkpoint without an owner is not source authority.
                try target.upsertCaptureInventoryCheckpoint(.init(
                    filename: fixture.name, source: nil, sourceConfidence: "unattributed",
                    fileSize: full, modifiedUnix: 1_797_000_100, byteOffset: 0,
                    v18Complete: true, revisionComplete: false, status: "isolated_unattributed",
                    attemptedRecords: 1, validRecords: 0, newlyInsertedRecords: 0,
                    exactDuplicates: 0, crossTransportDuplicates: 0, conflictingPayloads: 0,
                    rejectedRecords: 0, failedTransactions: 0, unattributedRecords: 1,
                    durablyPersistedRecords: 0, lastError: nil, updatedUnix: 1_797_000_100,
                    retainedBytes: full, prefixBytes: localBytes.prefixBytes, prefixSha256: localBytes.prefixSha256))
                priorTargetRows[fixture.name] = try XCTUnwrap(target.captureInventoryEntry(filename: fixture.name))
            }
        }
        try StrapBackup.stage(preview, support: targetSupport)
        try StrapBackup.activatePending(support: targetSupport, documents: targetDocuments, defaults: defaults)

        let restored = try HistoryDatabase(url: targetURL)
        XCTAssertEqual(try restored.samples(from: 0, through: 300), [original, sample(200)])
        XCTAssertEqual(defaults.data(forKey: "strap.settings.v1"), retainedPreference)
        let historyRoot = targetSupport.appendingPathComponent("restore-history", isDirectory: true)
        let archived = try fm.contentsOfDirectory(at: historyRoot, includingPropertiesForKeys: nil)
        XCTAssertEqual(archived.count, 1)
        let preserved = try XCTUnwrap(archived.first)
        let oldHistoryRecord = try XCTUnwrap(records.first { $0.path == "history.sqlite" })
        for dir in [archive, preserved] {
            let actual = try PersistenceDiagnostics.fileRecord(dir.appendingPathComponent("history.sqlite"),
                relativePath: "history.sqlite")
            XCTAssertEqual(actual.bytes, oldHistoryRecord.bytes)
            XCTAssertEqual(actual.sha256, oldHistoryRecord.sha256)
        }
        let trusted: Set<String> = ["explicit_runtime", "verified_registry", "owner_confirmed_same_band", "verified_payload_anchor"]
        for fixture in fixtures {
            XCTAssertEqual(try Data(contentsOf: backupCaptures.appendingPathComponent(fixture.name)), bytes, fixture.name)
            XCTAssertEqual(try Data(contentsOf: preserved.appendingPathComponent("captures/" + fixture.name)), bytes, fixture.name)
            // Existing local files and the fully attested controls must survive.
            // The test does not require fresh unattested raw files to be placed
            // in the live capture namespace; full restore quarantine is separate.
            let local = targetCaptures.appendingPathComponent(fixture.name)
            if fixture.existing || fixture.attested == full || fm.fileExists(atPath: local.path) {
                XCTAssertEqual(try Data(contentsOf: local), bytes, fixture.name)
            }
            let old = try XCTUnwrap(originalRows[fixture.name])
            XCTAssertEqual(try sourceDB.captureInventoryEntry(filename: fixture.name), old, fixture.name)
            let actual = try restored.captureInventoryEntry(filename: fixture.name)
            if fixture.attested == full {
                // Positive control: real full-byte checkpoint and controlled
                // synthetic runtime owner still restore exact attribution.
                let complete = try XCTUnwrap(actual)
                XCTAssertEqual(try restored.attributedSource(forCapture: fixture.name), source)
                XCTAssertEqual(complete.sourceConfidence, old.sourceConfidence)
                XCTAssertEqual(complete.prefixBytes, full)
                XCTAssertEqual(complete.prefixSha256, old.prefixSha256)
                XCTAssertEqual(complete.byteOffset, 0)
                XCTAssertEqual(complete.committedOffset, 0)
                XCTAssertFalse(complete.revisionComplete)
            } else {
                XCTAssertNil(try restored.attributedSource(forCapture: fixture.name), fixture.name)
                if fixture.existing {
                    XCTAssertEqual(actual, priorTargetRows[fixture.name], fixture.name)
                } else if let actual {
                    XCTAssertNil(actual.source, fixture.name)
                    XCTAssertFalse(trusted.contains(actual.sourceConfidence), fixture.name)
                    XCTAssertLessThanOrEqual(actual.prefixBytes, fixture.attested, fixture.name)
                    if actual.prefixBytes > 0 {
                        XCTAssertEqual(actual.prefixSha256, old.prefixSha256, fixture.name)
                    } else {
                        XCTAssertNil(actual.prefixSha256, fixture.name)
                    }
                    XCTAssertFalse(actual.revisionComplete, fixture.name)
                }
            }
        }
    }

    func testRestoreCaptureAuthorityRequiresTypedFullReceiptAndOriginalOwnerFile() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("capture-full-proof-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let incoming = root.appendingPathComponent("incoming-captures", isDirectory: true)
        let local = root.appendingPathComponent("local-captures", isDirectory: true)
        let evidence = root.appendingPathComponent("held-elsewhere", isDirectory: true)
        for folder in [incoming, local, evidence] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let source = "synthetic-complete-owner"
        let other = "synthetic-existing-owner"
        let bytes = Data("{\"fixture\":\"complete-byte-checkpoint\"}\n".utf8)
        let size = Int64(bytes.count)
        let sha = PersistenceDiagnostics.digest(bytes)
        let when = Date(timeIntervalSince1970: 1_797_000_000)
        let later = when.addingTimeInterval(10)
        let sourceURL = root.appendingPathComponent("source.sqlite")
        let sourceDB = try HistoryDatabase(url: sourceURL)
        try sourceDB.commitSyncCheckpoint(.init(lastToken: nil, deviceIdentifier: source,
            durableRecords: 0, recordEpoch: 0, lastRecordIndex: nil, newestUnix: nil,
            oldestUnix: nil, missingPackets: 0, sequenceGaps: 0, updatedUnix: Int(when.timeIntervalSince1970)))
        let canonicalIncoming = "canonical-\u{e9}.jsonl"
        let canonicalLocal = "canonical-e\u{301}.jsonl"
        XCTAssertNotEqual(Data(canonicalIncoming.utf8), Data(canonicalLocal.utf8))
        XCTAssertEqual(canonicalIncoming.precomposedStringWithCanonicalMapping,
            canonicalLocal.precomposedStringWithCanonicalMapping)
        let filenames = [
            "recorded-prefixless.jsonl", "digest-blob.jsonl", "rejected-error.jsonl",
            "unknown-error-blob.jsonl", "unknown-status.jsonl", "bad-offset.jsonl",
            "owner-exact.jsonl", "owner-source-mtime.jsonl", "owner-target-mtime.jsonl",
            "verified-but-missing-in-archive.jsonl", "complete-conflict.jsonl",
            "alias-file.jsonl", "ALIAS-FILE.jsonl", "complete-control.jsonl",
            "Local-Alias.jsonl", canonicalIncoming
        ]
        for name in filenames {
            let outside = name == "verified-but-missing-in-archive.jsonl" || name == "ALIAS-FILE.jsonl"
            let file = (outside ? evidence : incoming).appendingPathComponent(name)
            try bytes.write(to: file)
            try fm.setAttributes([.modificationDate: when], ofItemAtPath: file.path)
            let modified = try XCTUnwrap(try fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
            if name.hasPrefix("owner-") {
                // Actual existing owner-attestation API with a real synthetic
                // single-band checkpoint, not a forged owner label.
                XCTAssertEqual(try sourceDB.registerOwnerConfirmedLegacySources(
                    captures: [(filename: name, size: size, modified: modified.timeIntervalSince1970)],
                    source: source), 1)
            } else {
                try sourceDB.registerCaptureSource(filename: name, source: source)
            }
            let attested: Int64 = name == "recorded-prefixless.jsonl" ? 0 : size
            let prefix = try HistoryDatabase.verifiedPrefixSnapshot(of: file,
                expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: attested)
            XCTAssertEqual(prefix.fileSize, size, name)
            XCTAssertEqual(prefix.prefixBytes, attested, name)
            try sourceDB.checkpointCaptureFileMetadata(filename: name, source: source,
                fileSize: prefix.fileSize, modifiedUnix: modified.timeIntervalSince1970,
                prefixBytes: prefix.prefixBytes, prefixSha256: prefix.prefixSha256,
                status: "closed", priorPrefixVerified: true)
            if name == "owner-source-mtime.jsonl" {
                // Identical bytes with a different observed closed-file time.
                try fm.setAttributes([.modificationDate: later], ofItemAtPath: file.path)
            }
        }
        let prefixless = try XCTUnwrap(sourceDB.captureInventoryEntry(filename: "recorded-prefixless.jsonl"))
        XCTAssertEqual(prefixless.fileSize, size)
        XCTAssertEqual(prefixless.prefixBytes, 0)
        XCTAssertNil(prefixless.prefixSha256)

        // Preserve checksum-valid bytes while making the archived SQL proof
        // shape invalid. All mutations apply only to this disposable DB.
        try mutateRevisionBackup(sourceURL, sql: """
            UPDATE capture_inventory SET prefix_sha256=CAST(prefix_sha256 AS BLOB) WHERE filename='digest-blob.jsonl';
            UPDATE capture_inventory SET last_error='Capture prefix changed at same length' WHERE filename='rejected-error.jsonl';
            UPDATE capture_inventory SET last_error=X'616263' WHERE filename='unknown-error-blob.jsonl';
            UPDATE capture_inventory SET status='unknown-fixture-status' WHERE filename='unknown-status.jsonl';
            UPDATE capture_inventory SET decoded_offset=CAST('1' AS BLOB) WHERE filename='bad-offset.jsonl';
            """)
        let snapshot = root.appendingPathComponent("history.sqlite")
        _ = try PersistenceDiagnostics.snapshot(sourceURL, to: snapshot)
        let oldSnapshot = try PersistenceDiagnostics.fileRecord(snapshot, relativePath: "history.sqlite")

        func assertOriginalStorageClass(_ sql: String, _ expected: Int32) throws {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open_v2(snapshot.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
                return XCTFail("Cannot read synthetic archived proof shape")
            }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW else { return XCTFail("Missing synthetic archived proof") }
            XCTAssertEqual(sqlite3_column_type(stmt, 0), expected)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }
        try assertOriginalStorageClass("SELECT prefix_sha256 FROM capture_inventory WHERE filename='digest-blob.jsonl'", SQLITE_BLOB)
        try assertOriginalStorageClass("SELECT last_error FROM capture_inventory WHERE filename='unknown-error-blob.jsonl'", SQLITE_BLOB)
        try assertOriginalStorageClass("SELECT decoded_offset FROM capture_inventory WHERE filename='bad-offset.jsonl'", SQLITE_BLOB)
        XCTAssertEqual(try sourceDB.captureInventoryEntry(filename: "rejected-error.jsonl")?.lastError,
            "Capture prefix changed at same length")
        let ownerRow = try XCTUnwrap(sourceDB.captureInventoryEntry(filename: "owner-exact.jsonl"))
        XCTAssertEqual(ownerRow.sourceConfidence, "owner_confirmed_same_band")
        XCTAssertEqual(ownerRow.prefixSha256, sha)

        for name in ["owner-exact.jsonl", "owner-target-mtime.jsonl",
                     "verified-but-missing-in-archive.jsonl", "complete-conflict.jsonl"] {
            let file = local.appendingPathComponent(name)
            try bytes.write(to: file)
            try fm.setAttributes([.modificationDate: name == "owner-target-mtime.jsonl" ? later : when],
                ofItemAtPath: file.path)
        }
        let target = try HistoryDatabase(url: root.appendingPathComponent("target.sqlite"))
        let conflicting = local.appendingPathComponent("complete-conflict.jsonl")
        let localPrefix = try HistoryDatabase.verifiedPrefixSnapshot(of: conflicting,
            expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: size)
        try target.checkpointCaptureFileMetadata(filename: conflicting.lastPathComponent, source: other,
            fileSize: localPrefix.fileSize, modifiedUnix: when.timeIntervalSince1970,
            prefixBytes: localPrefix.prefixBytes, prefixSha256: localPrefix.prefixSha256,
            status: "closed", priorPrefixVerified: true)
        let originalConflict = try XCTUnwrap(target.captureInventoryEntry(filename: conflicting.lastPathComponent))
        var localAliasRows: [HistoryDatabase.CaptureInventoryEntry] = []
        for alias in ["local-alias.jsonl", canonicalLocal] {
            let file = local.appendingPathComponent(alias)
            try bytes.write(to: file)
            let attested = try HistoryDatabase.verifiedPrefixSnapshot(of: file,
                expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: size)
            try target.checkpointCaptureFileMetadata(filename: alias, source: other,
                fileSize: attested.fileSize, modifiedUnix: when.timeIntervalSince1970,
                prefixBytes: attested.prefixBytes, prefixSha256: attested.prefixSha256,
                status: "closed", priorPrefixVerified: true)
            localAliasRows.append(try XCTUnwrap(target.captureInventoryEntry(filename: alias)))
        }

        // Exercise the real source-enrollment transaction only. No active
        // capture placement or decoder replay is needed for these proof tests.
        try target.restoreMissing(token: "synthetic-complete-capture-proof", stream: { _ in },
            revisionArchive: snapshot, verifiedStandaloneRestore: true,
            documentsCapturesDirectory: local, backupCapturesDirectory: incoming,
            accompanyingWrites: {})
        XCTAssertEqual(try target.metadata("restore:synthetic-complete-capture-proof"), "committed")
        for name in filenames where name != "complete-control.jsonl" && name != "owner-exact.jsonl"
            && name != conflicting.lastPathComponent {
            XCTAssertNil(try target.attributedSource(forCapture: name), name)
        }
        for name in ["complete-control.jsonl", "owner-exact.jsonl"] {
            let actual = try XCTUnwrap(target.captureInventoryEntry(filename: name))
            XCTAssertEqual(actual.source, source, name)
            XCTAssertEqual(actual.prefixBytes, size, name)
            XCTAssertEqual(actual.prefixSha256, sha, name)
            XCTAssertFalse(actual.revisionComplete, name)
        }
        let actualOwner = try XCTUnwrap(target.captureInventoryEntry(filename: "owner-exact.jsonl"))
        XCTAssertEqual(actualOwner.sourceConfidence, "owner_confirmed_same_band")
        XCTAssertEqual(actualOwner.modifiedUnix, ownerRow.modifiedUnix)
        let actualConflict = try XCTUnwrap(target.captureInventoryEntry(filename: conflicting.lastPathComponent))
        XCTAssertEqual(actualConflict.source, originalConflict.source)
        XCTAssertEqual(actualConflict.sourceConfidence, originalConflict.sourceConfidence)
        XCTAssertEqual(actualConflict.prefixBytes, originalConflict.prefixBytes)
        XCTAssertEqual(actualConflict.prefixSha256, originalConflict.prefixSha256)
        XCTAssertNotNil(actualConflict.lastError)
        XCTAssertEqual(try Data(contentsOf: conflicting), bytes)
        for before in localAliasRows {
            XCTAssertEqual(try target.captureInventoryEntry(filename: before.filename), before)
            XCTAssertEqual(try target.attributedSource(forCapture: before.filename), other)
            XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent(before.filename)), bytes)
        }
        let stillSnapshot = try PersistenceDiagnostics.fileRecord(snapshot, relativePath: "history.sqlite")
        XCTAssertEqual(stillSnapshot.bytes, oldSnapshot.bytes)
        XCTAssertEqual(stillSnapshot.sha256, oldSnapshot.sha256)
        for name in filenames {
            let outside = name == "verified-but-missing-in-archive.jsonl" || name == "ALIAS-FILE.jsonl"
            XCTAssertEqual(try Data(contentsOf: (outside ? evidence : incoming).appendingPathComponent(name)), bytes, name)
        }
    }

    func testRestoreCaptureOwnershipRequiresTypedUnambiguousNamesAndPresentCleanLedger() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("capture-restore-ledger-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let name = "whole.jsonl"
        let bytes = Data("{\"fixture\":\"fully-attested\"}\n".utf8)
        let size = Int64(bytes.count)
        let sha = PersistenceDiagnostics.digest(bytes)
        let owner = "synthetic-archived-source"
        let scenarios: [(name: String, archiveSQL: String?, localSQL: String?, checkSQL: String?, local: Bool)] = [
            ("clean", nil, nil, nil, false),
            ("archive-blob-filename", "INSERT INTO capture_inventory(filename,source) VALUES(CAST('whole.jsonl' AS BLOB),'synthetic-conflict')",
                nil, "SELECT COUNT(*) FROM capture_inventory WHERE typeof(filename)='blob'", false),
            ("local-blob-filename", nil, "INSERT INTO capture_inventory(filename,source) VALUES(CAST('whole.jsonl' AS BLOB),'synthetic-conflict')",
                "SELECT COUNT(*) FROM capture_inventory WHERE typeof(filename)='blob'", true),
            ("local-rtrim-filename", nil, nil,
                "SELECT COUNT(*) FROM pragma_index_list('capture_inventory') AS il JOIN pragma_index_xinfo(il.name) AS xi WHERE il.origin='pk' AND xi.key=1 AND xi.coll='RTRIM'", true),
            ("archive-blob-issue-key", "INSERT INTO history_meta(key,value) VALUES(CAST('backup-capture-metadata-v1:fixture' AS BLOB),'{}')",
                nil, "SELECT COUNT(*) FROM history_meta WHERE typeof(key)='blob'", false),
            ("local-blob-issue-key", nil, "INSERT INTO history_meta(key,value) VALUES(CAST('backup-capture-metadata-v1:fixture' AS BLOB),'{}')",
                "SELECT COUNT(*) FROM history_meta WHERE typeof(key)='blob'", true),
            ("archive-missing-ledger", "DROP TABLE history_meta", nil,
                "SELECT COUNT(*) FROM sqlite_master WHERE name='history_meta'", false),
            ("archive-unknown-ledger", "DROP TABLE history_meta; CREATE TABLE history_meta(key TEXT PRIMARY KEY,value BLOB NOT NULL)", nil,
                "SELECT COUNT(*) FROM pragma_table_info('history_meta') WHERE name='value' AND type='BLOB'", false),
            ("archive-present-issue", "INSERT INTO history_meta(key,value) VALUES('backup-capture-metadata-v1:fixture','{}')", nil,
                "SELECT COUNT(*) FROM history_meta WHERE key='backup-capture-metadata-v1:fixture'", false)
        ]
        func count(_ url: URL, _ sql: String) throws -> Int64 {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
                throw HistoryDatabase.Failure(message: "Cannot read synthetic authority fixture.")
            }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) == SQLITE_INTEGER
            else { throw HistoryDatabase.Failure(message: "Cannot read synthetic authority count.") }
            let value = sqlite3_column_int64(stmt, 0)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw HistoryDatabase.Failure(message: "Unexpected synthetic authority rows.")
            }
            return value
        }
        func syntheticRTRIMTable(_ url: URL) throws {
            func definition() throws -> String {
                var db: OpaquePointer?
                defer { sqlite3_close(db) }
                guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
                    throw HistoryDatabase.Failure(message: "Cannot read synthetic table definition.")
                }
                var stmt: OpaquePointer?
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_prepare_v2(db, "SELECT sql FROM sqlite_master WHERE type='table' AND name='capture_inventory'", -1, &stmt, nil) == SQLITE_OK,
                      sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) == SQLITE_TEXT,
                      let raw = sqlite3_column_text(stmt, 0) else {
                    throw HistoryDatabase.Failure(message: "Missing synthetic table definition.")
                }
                let original = String(cString: raw)
                guard sqlite3_step(stmt) == SQLITE_DONE,
                      original.components(separatedBy: "filename TEXT PRIMARY KEY").count == 2
                else { throw HistoryDatabase.Failure(message: "Unexpected synthetic table definition.") }
                return original
            }
            let altered = try definition().replacingOccurrences(of: "filename TEXT PRIMARY KEY",
                with: "filename TEXT COLLATE RTRIM PRIMARY KEY")
            // Only the test-created table is rebuilt, using its actual
            // producer DDL and one changed comparator. No production migration.
            try mutateRevisionBackup(url, sql: "ALTER TABLE capture_inventory RENAME TO fixture_old_capture_inventory; "
                + altered + "; INSERT INTO capture_inventory SELECT * FROM fixture_old_capture_inventory; "
                + "DROP TABLE fixture_old_capture_inventory;")
        }
        for item in scenarios {
            let folder = root.appendingPathComponent(item.name, isDirectory: true)
            let incoming = folder.appendingPathComponent("incoming", isDirectory: true)
            let targetCaptures = folder.appendingPathComponent("local", isDirectory: true)
            for dir in [incoming, targetCaptures] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let input = incoming.appendingPathComponent(name)
            let output = targetCaptures.appendingPathComponent(name)
            try bytes.write(to: input)
            try bytes.write(to: output)
            let sourceURL = folder.appendingPathComponent("source.sqlite")
            let source = try HistoryDatabase(url: sourceURL)
            let verified = try HistoryDatabase.verifiedPrefixSnapshot(of: input,
                expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: size)
            XCTAssertEqual(verified.prefixSha256, sha, item.name)
            try source.checkpointCaptureFileMetadata(filename: name, source: owner,
                fileSize: verified.fileSize, modifiedUnix: 1_797_000_000,
                prefixBytes: verified.prefixBytes, prefixSha256: verified.prefixSha256,
                status: "closed", priorPrefixVerified: true)
            if let sql = item.archiveSQL { try mutateRevisionBackup(sourceURL, sql: sql) }
            let snapshot = folder.appendingPathComponent("history.sqlite")
            _ = try PersistenceDiagnostics.snapshot(sourceURL, to: snapshot)
            let recorded = try PersistenceDiagnostics.fileRecord(snapshot, relativePath: "history.sqlite")

            let targetURL = folder.appendingPathComponent("target.sqlite")
            let target = try HistoryDatabase(url: targetURL)
            let retained = sample(100, hr: 72)
            try target.commit([retained])
            let localProof = try HistoryDatabase.verifiedPrefixSnapshot(of: output,
                expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: size)
            let localName = item.name == "local-rtrim-filename" ? name + " " : name
            try target.upsertCaptureInventoryCheckpoint(.init(filename: localName,
                source: nil, sourceConfidence: "unattributed", fileSize: localProof.fileSize,
                modifiedUnix: 1_797_000_000, byteOffset: 0, v18Complete: true,
                revisionComplete: false, status: "isolated_unattributed",
                attemptedRecords: 1, validRecords: 0, newlyInsertedRecords: 0,
                exactDuplicates: 0, crossTransportDuplicates: 0, conflictingPayloads: 0,
                rejectedRecords: 0, failedTransactions: 0, unattributedRecords: 1,
                durablyPersistedRecords: 0, lastError: nil, updatedUnix: 1_797_000_000,
                retainedBytes: size, prefixBytes: localProof.prefixBytes, prefixSha256: localProof.prefixSha256))
            if let sql = item.localSQL { try mutateRevisionBackup(targetURL, sql: sql) }
            if item.name == "local-rtrim-filename" { try syntheticRTRIMTable(targetURL) }
            let existing = try XCTUnwrap(target.captureInventoryEntry(filename: name))
            XCTAssertEqual(existing.filename, localName, item.name)
            let checkURL = item.local ? targetURL : snapshot
            let oldCount: Int64?
            if let sql = item.checkSQL {
                oldCount = try count(checkURL, sql)
                XCTAssertEqual(oldCount, Int64(item.name == "archive-missing-ledger" ? 0 : 1), item.name)
            } else { oldCount = nil }

            try target.restoreMissing(token: "typed-\(item.name)", stream: { _ in },
                revisionArchive: snapshot, verifiedStandaloneRestore: true,
                documentsCapturesDirectory: targetCaptures, backupCapturesDirectory: incoming,
                accompanyingWrites: {})
            XCTAssertEqual(try target.metadata("restore:typed-\(item.name)"), "committed", item.name)
            if item.name == "clean" {
                XCTAssertEqual(try target.attributedSource(forCapture: name), owner)
                XCTAssertEqual(try target.captureInventoryEntry(filename: name)?.prefixSha256, sha)
            } else {
                XCTAssertNil(try target.attributedSource(forCapture: name), item.name)
                XCTAssertEqual(try target.captureInventoryEntry(filename: name), existing, item.name)
                XCTAssertEqual(try target.captureInventoryEntry(filename: localName), existing, item.name)
            }
            if let sql = item.checkSQL {
                XCTAssertEqual(try count(checkURL, sql), oldCount, item.name)
            }
            XCTAssertEqual(try target.samples(from: 0, through: 300), [retained], item.name)
            XCTAssertEqual(try Data(contentsOf: input), bytes, item.name)
            XCTAssertEqual(try Data(contentsOf: output), bytes, item.name)
            let after = try PersistenceDiagnostics.fileRecord(snapshot, relativePath: "history.sqlite")
            XCTAssertEqual(after.bytes, recorded.bytes, item.name)
            XCTAssertEqual(after.sha256, recorded.sha256, item.name)
        }
    }
}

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
        let captureURL = documents.appendingPathComponent("captures/fixture.jsonl")
        try captured.write(to: captureURL)
        let prior = try HistoryDatabase.verifiedPrefixSnapshot(of: captureURL,
            expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: Int64(captured.count))
        try database.checkpointCaptureFileMetadata(filename: "fixture.jsonl", source: owner,
            fileSize: prior.fileSize, modifiedUnix: 100, prefixBytes: prior.prefixBytes,
            prefixSha256: prior.prefixSha256, status: "closed", priorPrefixVerified: true)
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
        XCTAssertEqual(try restored.attributedSource(forCapture: "fixture.jsonl"), owner)
        XCTAssertEqual(try restored.captureInventoryEntry(filename: "fixture.jsonl")?.prefixSha256, prior.prefixSha256)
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
        // Genuine interrupted writer ordering: the actual restore creates
        // its local history database before publishing the copy journal.
        // A missing main DB would instead be an unproven recovery HOLD.
        let localHistory = try HistoryDatabase(url: targetSupport.appendingPathComponent("strap-history-v18.sqlite"))
        let journal = StrapBackup.Journal(token: UUID().uuidString, absentKeys: [], createdFiles: [record], manifestSHA256: preview.manifestSHA256)
        XCTAssertNil(try localHistory.metadata("restore:" + journal.token))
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

    /// Exact small synthetic private source-stage bytes, never live SQLite.
    private func restoreStageBytes(_ root: URL) throws -> [String: Data] {
        let fm = FileManager.default
        let base = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        var enumerationFailed = false
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        let entries = try XCTUnwrap(fm.enumerator(at: root, includingPropertiesForKeys: keys,
            errorHandler: { _, _ in enumerationFailed = true; return false }))
        var result = [String: Data]()
        for case let url as URL in entries {
            let values = try url.resourceValues(forKeys: Set(keys))
            XCTAssertFalse(values.isSymbolicLink == true)
            guard values.isRegularFile == true else { continue }
            let parts = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            let name = parts.dropFirst(base.count).joined(separator: "/")
            let data = try Data(contentsOf: url)
            XCTAssertLessThan(data.count, 8 * 1024 * 1024, "Synthetic fixture only")
            XCTAssertNil(result.updateValue(data, forKey: name))
        }
        XCTAssertFalse(enumerationFailed)
        return result
    }

    private func heldRestoreArchive(_ support: URL) throws -> URL {
        let pending = support.appendingPathComponent("restore-pending-v1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path))
        let matches = try FileManager.default.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("restore-rejected-") }
        XCTAssertTrue(matches.isEmpty, "Unknown ownership cannot automatically leave the pending restore path")
        return pending
    }

    func testLegacyPrefixlessAndPartialCaptureRestoreHeldBeforeAnyLiveWrite() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source")
        let documents = root.appendingPathComponent("documents")
        let target = root.appendingPathComponent("target")
        let targetDocs = root.appendingPathComponent("target-docs")
        for folder in [source, documents.appendingPathComponent("captures/passive-live"),
                       target, targetDocs.appendingPathComponent("captures")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }
        let suite = "LegacyCaptureAdmission-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let input = try HistoryDatabase(url: source.appendingPathComponent("strap-history-v18.sqlite"))
        try input.commit([sample(100)])
        let legacy = Data("{\"old\":true}\n".utf8)
        let partial = Data("{\"partial\":true}\n".utf8)
        let legacyURL = documents.appendingPathComponent("captures/prefixless.jsonl")
        let partialURL = documents.appendingPathComponent("captures/passive-live/partial.jsonl")
        try legacy.write(to: legacyURL)
        try partial.write(to: partialURL)
        try input.registerCaptureSource(filename: "prefixless.jsonl", source: "historic-owner", confidence: "explicit_runtime")
        let oldPrefix = try HistoryDatabase.verifiedPrefixSnapshot(of: partialURL,
            expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: 5)
        try input.checkpointCaptureFileMetadata(filename: "partial.jsonl", source: "historic-owner",
            fileSize: oldPrefix.fileSize, modifiedUnix: 100, prefixBytes: oldPrefix.prefixBytes,
            prefixSha256: oldPrefix.prefixSha256, status: "closed", priorPrefixVerified: true)
        let legacyRow = try XCTUnwrap(input.captureInventoryEntry(filename: "prefixless.jsonl"))
        let partialRow = try XCTUnwrap(input.captureInventoryEntry(filename: "partial.jsonl"))
        XCTAssertEqual(legacyRow.prefixBytes, 0)
        XCTAssertEqual(partialRow.prefixBytes, 5)
        let backup = try PersistenceDiagnostics.write(support: source, documents: documents,
            preferences: ["strap.preferences.useMetric": true, "strap.days.v1": Data("[]".utf8)],
            destinationDirectory: root, fullBackup: true, defaults: defaults)
        let archiveBefore = try Data(contentsOf: backup)
        let localFile = targetDocs.appendingPathComponent("captures/local.jsonl")
        let localBytes = Data("{\"local\":true}\n".utf8)
        try localBytes.write(to: localFile)
        let localURL = target.appendingPathComponent("strap-history-v18.sqlite")
        var existing: HistoryDatabase? = try HistoryDatabase(url: localURL)
        try existing?.commit([sample(999)])
        let localPrefix = try HistoryDatabase.verifiedPrefixSnapshot(of: localFile, expectedPriorBytes: 0,
            expectedPriorSha256: nil, targetPrefixBytes: Int64(localBytes.count))
        try existing?.checkpointCaptureFileMetadata(filename: "local.jsonl", source: "local-owner",
            fileSize: localPrefix.fileSize, modifiedUnix: 999, prefixBytes: localPrefix.prefixBytes,
            prefixSha256: localPrefix.prefixSha256, status: "closed", priorPrefixVerified: true)
        let localRow = try XCTUnwrap(existing?.captureInventoryEntry(filename: "local.jsonl"))
        existing = nil
        let localBefore = try Data(contentsOf: localURL)
        defaults.set(false, forKey: "strap.preferences.useMetric")
        defaults.set(["local.jsonl": "local-owner"], forKey: "strap.capture.sourceMap.v1")
        defaults.set(["local.jsonl"], forKey: "strap.capture.sourceOrder.v1")
        let preview = try StrapBackup.inspect(backup)
        try StrapBackup.stage(preview, support: target)
        let pending = target.appendingPathComponent("restore-pending-v1")
        let stageBefore = try restoreStageBytes(pending)
        XCTAssertNil(stageBefore[RestoreCaptureActivationAdmission.receiptName])
        let sibling = target.appendingPathComponent("restore-staging-" + UUID().uuidString)
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
        let siblingBytes = Data("unknown synthetic retained stage".utf8)
        try siblingBytes.write(to: sibling.appendingPathComponent("retained.raw"))
        for _ in 0..<2 {
            XCTAssertThrowsError(try StrapBackup.activatePending(support: target, documents: targetDocs, defaults: defaults)) {
                XCTAssertTrue($0 is StrapBackup.RestoreHold)
                XCTAssertTrue($0.localizedDescription.contains("Restore held"))
            }
            XCTAssertEqual(try restoreStageBytes(heldRestoreArchive(target)), stageBefore)
            XCTAssertEqual(try Data(contentsOf: sibling.appendingPathComponent("retained.raw")), siblingBytes)
        }
        XCTAssertEqual(try Data(contentsOf: backup), archiveBefore)
        XCTAssertEqual(try Data(contentsOf: localURL), localBefore)
        XCTAssertEqual(try Data(contentsOf: localFile), localBytes)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: targetDocs.appendingPathComponent("captures").path)), ["local.jsonl"])
        XCTAssertFalse(defaults.bool(forKey: "strap.preferences.useMetric"))
        XCTAssertNil(defaults.object(forKey: "strap.days.v1"))
        XCTAssertEqual(defaults.dictionary(forKey: "strap.capture.sourceMap.v1") as? [String: String], ["local.jsonl": "local-owner"])
        XCTAssertEqual(defaults.stringArray(forKey: "strap.capture.sourceOrder.v1"), ["local.jsonl"])
        let unchanged = try HistoryDatabase(url: localURL, readOnly: true)
        XCTAssertEqual(try unchanged.samples(from: 0, through: 1000), [sample(999)])
        XCTAssertEqual(try unchanged.captureInventoryEntry(filename: "local.jsonl"), localRow)
        XCTAssertNil(try unchanged.attributedSource(forCapture: "prefixless.jsonl"))
        XCTAssertNil(try unchanged.attributedSource(forCapture: "partial.jsonl"))
        XCTAssertEqual(try input.captureInventoryEntry(filename: "prefixless.jsonl"), legacyRow)
        XCTAssertEqual(try input.captureInventoryEntry(filename: "partial.jsonl"), partialRow)
        XCTAssertEqual(try Data(contentsOf: legacyURL), legacy)
        XCTAssertEqual(try Data(contentsOf: partialURL), partial)
    }

    /// Actual native exclusive creator, not a mocked filesystem or a
    /// pathname ownership assumption. The phase controls exist solely in
    /// generated isolated synthetic roots; production runs without callbacks.
    func testActiveCreatorNeverAdoptsOrRemovesUnknownTemporaryOrFinal() throws {
        typealias A = RestoreCaptureOriginReadOnlyAdmission
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source")
        let relative = "captures/qualified.jsonl"
        try fm.createDirectory(at: source.appendingPathComponent("captures"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let raw = Data("{\"synthetic\":true}\n".utf8)
        let file = source.appendingPathComponent(relative)
        try raw.write(to: file)
        let identity = A.Identity(bytes: Int64(raw.count), sha256: PersistenceDiagnostics.digest(raw))
        let rootID = try A.observeRoot(source)
        let (_, stamp) = try A.observeExactLocalCaptureStamp(documents: source, path: relative, expected: identity)
        let temporaryLeaf = ".active-trial.partial"
        for mode in ["occupied-temp", "moved-creator", "occupied-final", "same-byte-final"] {
            let destination = root.appendingPathComponent(mode)
            let parent = destination.appendingPathComponent("captures")
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let temp = parent.appendingPathComponent(temporaryLeaf)
            let final = destination.appendingPathComponent(relative)
            let retained = parent.appendingPathComponent("retained-original")
            let unknown = Data("unrelated unknown bytes".utf8)
            if mode == "occupied-temp" {
                try unknown.write(to: temp)
                XCTAssertThrowsError(try A.ActiveRestoreCopy(source: source, expectedRoot: rootID, path: relative,
                    sourceStamp: stamp, expected: identity, documents: destination, temporaryLeaf: temporaryLeaf))
                XCTAssertEqual(try Data(contentsOf: temp), unknown)
                XCTAssertFalse(fm.fileExists(atPath: final.path))
                continue
            }
            let copy = try A.ActiveRestoreCopy(source: source, expectedRoot: rootID, path: relative,
                sourceStamp: stamp, expected: identity, documents: destination, temporaryLeaf: temporaryLeaf)
            try copy.complete()
            XCTAssertEqual(try Data(contentsOf: temp), raw)
            if mode == "moved-creator" {
                // Exact-byte replacement of the original temporary name.
                try fm.moveItem(at: temp, to: retained)
                try raw.write(to: temp)
                XCTAssertThrowsError(try copy.publish())
                XCTAssertEqual(try Data(contentsOf: retained), raw)
                XCTAssertEqual(try Data(contentsOf: temp), raw)
                XCTAssertFalse(fm.fileExists(atPath: final.path))
            } else if mode == "occupied-final" {
                try unknown.write(to: final)
                XCTAssertThrowsError(try copy.publish())
                XCTAssertEqual(try Data(contentsOf: final), unknown)
                XCTAssertEqual(try Data(contentsOf: temp), raw)
            } else {
                let publication = try copy.publish()
                XCTAssertEqual(publication.birth.node, publication.published.node)
                XCTAssertEqual(publication.published.modifiedSeconds, stamp.modifiedSeconds)
                XCTAssertEqual(publication.published.modifiedNanos, stamp.modifiedNanos)
                XCTAssertEqual(try Data(contentsOf: final), raw)
                XCTAssertFalse(fm.fileExists(atPath: temp.path))
                XCTAssertNoThrow(try A.verifyActivePublication(documents: destination, publication: publication))
                // Original creator remains an independent retained file;
                // an exact byte/digest substitute is not the final creator.
                try fm.moveItem(at: final, to: retained)
                try raw.write(to: final)
                XCTAssertThrowsError(try A.verifyActivePublication(documents: destination, publication: publication))
                XCTAssertEqual(try Data(contentsOf: retained), raw)
                XCTAssertEqual(try Data(contentsOf: final), raw)
            }
            XCTAssertEqual(try A.observeExactLocalCaptureStamp(documents: source, path: relative, expected: identity).1, stamp)
        }
    }

    func testActiveJournalExclusiveCreatorRefusesSameByteSubstitution() throws {
        typealias A = RestoreCaptureOriginReadOnlyAdmission
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let node = try A.observeRoot(root)
        let journal = root.appendingPathComponent("restore-journal.json")
        let retained = root.appendingPathComponent("retained-original-journal")
        let bytes = Data("{\"syntheticJournal\":true}".utf8)
        let observation = try A.writeActiveJournal(root: root, expectedRoot: node, bytes: bytes)
        XCTAssertNoThrow(try A.verifyActiveJournal(root: root, observation: observation))
        XCTAssertThrowsError(try A.writeActiveJournal(root: root, expectedRoot: node, bytes: bytes))
        XCTAssertEqual(try Data(contentsOf: journal), bytes)
        try fm.moveItem(at: journal, to: retained)
        try bytes.write(to: journal)
        XCTAssertThrowsError(try A.verifyActiveJournal(root: root, observation: observation))
        XCTAssertEqual(try Data(contentsOf: retained), bytes)
        XCTAssertEqual(try Data(contentsOf: journal), bytes)
    }

    func testActiveCaptureMissingStageProofOrInterruptedCopyCannotMutateLiveState() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source")
        let documents = root.appendingPathComponent("documents")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: documents.appendingPathComponent("captures"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let database = try HistoryDatabase(url: source.appendingPathComponent("strap-history-v18.sqlite"))
        try database.commit([sample(100)])
        let name = "qualified.jsonl", relative = "captures/qualified.jsonl"
        let raw = Data("{\"qualified\":true}\n".utf8)
        let capture = documents.appendingPathComponent(relative)
        try raw.write(to: capture)
        let prior = try HistoryDatabase.verifiedPrefixSnapshot(of: capture, expectedPriorBytes: 0,
            expectedPriorSha256: nil, targetPrefixBytes: Int64(raw.count))
        try database.checkpointCaptureFileMetadata(filename: name, source: "source-owner", fileSize: prior.fileSize,
            modifiedUnix: 100, prefixBytes: prior.prefixBytes, prefixSha256: prior.prefixSha256,
            status: "closed", priorPrefixVerified: true)
        let backup = try PersistenceDiagnostics.write(support: source, documents: documents,
            preferences: ["strap.days.v1": Data("[]".utf8)], destinationDirectory: root, fullBackup: true)
        let original = try Data(contentsOf: backup)
        for interrupted in [false, true] {
            let support = root.appendingPathComponent(interrupted ? "interrupted-support" : "changed-proof-support")
            let targetDocs = root.appendingPathComponent(interrupted ? "interrupted-docs" : "changed-proof-docs")
            try fm.createDirectory(at: targetDocs.appendingPathComponent("captures"), withIntermediateDirectories: true)
            let suite = "CaptureAdmissionState-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let preview = try StrapBackup.inspect(backup)
            let record = try XCTUnwrap(preview.manifest.files.first { $0.path == relative })
            try StrapBackup.stage(preview, support: support)
            let pending = support.appendingPathComponent("restore-pending-v1")
            let proofURL = pending.appendingPathComponent(RestoreCaptureActivationAdmission.receiptName)
            XCTAssertTrue(fm.fileExists(atPath: proofURL.path))
            let temporary: URL?
            if interrupted {
                let journal = StrapBackup.Journal(token: UUID().uuidString, absentKeys: ["strap.days.v1"],
                    createdFiles: [record], manifestSHA256: preview.manifestSHA256)
                try JSONEncoder().encode(journal).write(to: pending.appendingPathComponent("restore-journal.json"))
                let slot = StrapBackup.temporaryRestoreFile(for: targetDocs.appendingPathComponent(relative),
                    relativePath: relative, token: journal.token)
                try Data([1, 2, 3]).write(to: slot)
                temporary = slot
            } else {
                // Change only the private synthetic proof, never the archive.
                try Data("{}".utf8).write(to: proofURL)
                temporary = nil
            }
            let stageBytes = try restoreStageBytes(pending)
            for _ in 0..<2 {
                XCTAssertThrowsError(try StrapBackup.activatePending(support: support, documents: targetDocs, defaults: defaults)) {
                    XCTAssertTrue($0 is StrapBackup.RestoreHold)
                }
                XCTAssertEqual(try restoreStageBytes(heldRestoreArchive(support)), stageBytes)
                if let temporary { XCTAssertEqual(try Data(contentsOf: temporary), Data([1, 2, 3])) }
            }
            XCTAssertFalse(fm.fileExists(atPath: support.appendingPathComponent("strap-history-v18.sqlite").path))
            XCTAssertFalse(fm.fileExists(atPath: targetDocs.appendingPathComponent(relative).path))
            XCTAssertNil(defaults.object(forKey: "strap.days.v1"))
            XCTAssertEqual(try Data(contentsOf: backup), original)
            XCTAssertEqual(try Data(contentsOf: capture), raw)
        }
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
        // Record full original synthetic bytes at creation, preserving the
        // two distinct source confidence labels from registration.
        for (name, source) in [("cap-a.jsonl", bandA), ("cap-b.jsonl", bandB), ("cap-conflict.jsonl", bandA)] {
            let url = sourceDocuments.appendingPathComponent("captures/" + name)
            let count = Int64(try Data(contentsOf: url).count)
            let prior = try HistoryDatabase.verifiedPrefixSnapshot(of: url,
                expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: count)
            try sourceDB.checkpointCaptureFileMetadata(filename: name, source: source,
                fileSize: prior.fileSize, modifiedUnix: 100, prefixBytes: prior.prefixBytes,
                prefixSha256: prior.prefixSha256, status: "closed", priorPrefixVerified: true)
        }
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
            fullBackup: true
        )
        let preview = try StrapBackup.inspect(backup)
        defer { try? fm.removeItem(at: preview.folder) }
        XCTAssertTrue(preview.manifest.files.contains { $0.path == "captures/cap-a.jsonl" })
        XCTAssertFalse(preview.manifest.persistedRecords.contains { $0.key == "strap.capture.sourceMap.v1" })

        let suite = "BackupOwnership-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fresh = root.appendingPathComponent("fresh-support")
        let freshDocs = root.appendingPathComponent("fresh-docs")
        try StrapBackup.stage(preview, support: fresh)
        try StrapBackup.activatePending(support: fresh, documents: freshDocs, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "strap.capture.sourceMap.v1"))
        let restoredDB = try HistoryDatabase(url: fresh.appendingPathComponent("strap-history-v18.sqlite"))
        XCTAssertEqual(try restoredDB.attributedSource(forCapture: "cap-a.jsonl"), bandA)
        XCTAssertEqual(try restoredDB.attributedSource(forCapture: "cap-b.jsonl"), bandB)
        XCTAssertEqual(try restoredDB.captureInventoryEntry(filename: "cap-b.jsonl")?.sourceConfidence, "verified_payload_anchor")
        XCTAssertEqual(try restoredDB.attributedSource(forCapture: "cap-conflict.jsonl"), bandA)

        // A separate existing target has a conflicting source and no file.
        // Hold the entire request before changing any local row, preference,
        // or raw file; don't transfer the other two captures partially.
        let preTargetDB = try HistoryDatabase(url: targetSupport.appendingPathComponent("strap-history-v18.sqlite"))
        try preTargetDB.commit([sample(999)])
        try preTargetDB.registerCaptureSource(filename: "cap-conflict.jsonl", source: bandB, confidence: "explicit_runtime")
        let before = try XCTUnwrap(preTargetDB.captureInventoryEntry(filename: "cap-conflict.jsonl"))
        let conflictSuite = "BackupOwnershipHold-" + UUID().uuidString
        let heldDefaults = try XCTUnwrap(UserDefaults(suiteName: conflictSuite))
        defer { heldDefaults.removePersistentDomain(forName: conflictSuite) }
        let originalArchive = try Data(contentsOf: backup)
        try StrapBackup.stage(try StrapBackup.inspect(backup), support: targetSupport)
        let stage = targetSupport.appendingPathComponent("restore-pending-v1")
        let stageBytes = try restoreStageBytes(stage)
        XCTAssertTrue(stageBytes.keys.contains(RestoreCaptureActivationAdmission.receiptName))
        XCTAssertThrowsError(try StrapBackup.activatePending(support: targetSupport, documents: targetDocuments, defaults: heldDefaults)) {
            XCTAssertTrue($0.localizedDescription.contains("Restore held"))
        }
        let retainedPending = try heldRestoreArchive(targetSupport)
        XCTAssertEqual(try restoreStageBytes(retainedPending), stageBytes)
        XCTAssertEqual(try Data(contentsOf: backup), originalArchive)
        XCTAssertEqual(try preTargetDB.samples(from: 0, through: 1000), [sample(999)])
        XCTAssertEqual(try preTargetDB.captureInventoryEntry(filename: "cap-conflict.jsonl"), before)
        XCTAssertNil(try preTargetDB.attributedSource(forCapture: "cap-a.jsonl"))
        XCTAssertNil(try preTargetDB.attributedSource(forCapture: "cap-b.jsonl"))
        XCTAssertFalse(fm.fileExists(atPath: targetDocuments.path))
        XCTAssertNil(heldDefaults.object(forKey: "strap.days.v1"))
        XCTAssertNil(heldDefaults.object(forKey: "strap.capture.sourceMap.v1"))
        XCTAssertTrue(fm.fileExists(atPath: stage.path))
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

        let oldEntry = try XCTUnwrap(preTargetDB.captureInventoryEntry(filename: "shared.jsonl"))
        let originalArchive = try Data(contentsOf: backup)
        try StrapBackup.stage(preview, support: targetSupport)
        let stage = targetSupport.appendingPathComponent("restore-pending-v1")
        let stageBytes = try restoreStageBytes(stage)
        XCTAssertTrue(stageBytes.keys.contains(RestoreCaptureActivationAdmission.receiptName))
        XCTAssertThrowsError(try StrapBackup.activatePending(support: targetSupport, documents: targetDocuments, defaults: defaults)) {
            XCTAssertTrue($0.localizedDescription.contains("Restore held"))
        }
        XCTAssertEqual(try restoreStageBytes(heldRestoreArchive(targetSupport)), stageBytes)
        XCTAssertEqual(try Data(contentsOf: backup), originalArchive)
        XCTAssertEqual(try Data(contentsOf: targetSharedURL), targetSharedBytes)
        XCTAssertNil(try preTargetDB.attributedSource(forCapture: "shared.jsonl"))
        XCTAssertEqual(try preTargetDB.captureInventoryEntry(filename: "shared.jsonl"), oldEntry)
        XCTAssertNil(try preTargetDB.attributedSource(forCapture: "fresh-restored.jsonl"))
        XCTAssertEqual(try preTargetDB.samples(from: 0, through: 1000), [])
        XCTAssertFalse(fm.fileExists(atPath: targetDocuments.appendingPathComponent("captures/fresh-restored.jsonl").path))
        XCTAssertEqual(try Data(contentsOf: freshURL), freshBytes)
        XCTAssertEqual(try sourceDB.captureInventoryEntry(filename: "fresh-restored.jsonl")?.prefixBytes, freshSnap.prefixBytes)
        XCTAssertEqual(try sourceDB.captureInventoryEntry(filename: "fresh-restored.jsonl")?.prefixSha256, freshSnap.prefixSha256)
        XCTAssertNil(defaults.object(forKey: "strap.capture.sourceMap.v1"))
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
        try capture.write(to: sourceDocuments.appendingPathComponent("captures/fixture.raw"))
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
        XCTAssertFalse(fm.fileExists(atPath: targetDocuments.appendingPathComponent("captures/fixture.raw").path))
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("restore-pending-v1").path))
        let rejected = try XCTUnwrap(try fm.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("restore-rejected-") })
        let retained = try PersistenceDiagnostics.fileRecord(rejected.appendingPathComponent("history.sqlite"), relativePath: "history.sqlite")
        XCTAssertEqual(retained.bytes, dbRecord.bytes)
        XCTAssertEqual(retained.sha256, dbRecord.sha256)
        XCTAssertEqual(try Data(contentsOf: rejected.appendingPathComponent("captures/fixture.raw")), capture)
        XCTAssertTrue(fm.fileExists(atPath: backup.path))
        XCTAssertEqual(try incoming.matchRevisionPayloadAnchor(frame), .conflictedOrAmbiguous)
        XCTAssertNoThrow(try StrapBackup.activatePending(support: target, documents: targetDocuments, defaults: defaults))
        XCTAssertEqual(try existing.samples(from: 0, through: 300), [original])
    }

}

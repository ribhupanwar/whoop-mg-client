import Foundation
import SQLite3
import XCTest
@testable import Strap

final class BackupSQLiteIntegrityTests: XCTestCase {
    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("backup-integrity-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    // The unrelated index must not be used by the existing history/RR summary.
    // Corrupting it exercises a real SQLite structural fault, rather than
    // depending on a mocked result or a bad manifest digest.
    @discardableResult
    private func makeDatabase(_ url: URL, rows: Int = 1000, wal: Bool = false) throws -> Int {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let db = try XCTUnwrap(handle)
        defer { XCTAssertEqual(sqlite3_close(db), SQLITE_OK) }
        let script = """
            PRAGMA page_size=4096;
            PRAGMA journal_mode=\(wal ? "WAL" : "DELETE");
            CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE live_rr_record(unix INTEGER PRIMARY KEY);
            CREATE TABLE integrity_probe(id INTEGER PRIMARY KEY, label TEXT NOT NULL);
            CREATE INDEX integrity_probe_index ON integrity_probe(label);
            WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<\(rows))
              INSERT INTO history_sample SELECT i,zeroblob(32) FROM n;
            INSERT INTO live_rr_record VALUES(1);
            INSERT INTO integrity_probe SELECT unix,printf('key-%06d',unix) FROM history_sample;
            """
        XCTAssertEqual(sqlite3_exec(db, script, nil, nil, nil), SQLITE_OK)
        let page: Int
        do {
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT rootpage, (SELECT count(*) FROM history_sample) FROM sqlite_master WHERE name='integrity_probe_index'", -1, &statement, nil), SQLITE_OK)
            let row = try XCTUnwrap(statement)
            defer { XCTAssertEqual(sqlite3_finalize(row), SQLITE_OK) }
            XCTAssertEqual(sqlite3_step(row), SQLITE_ROW)
            page = Int(sqlite3_column_int64(row, 0))
            XCTAssertGreaterThan(page, 1)
            XCTAssertEqual(sqlite3_column_int64(row, 1), Int64(rows))
            XCTAssertEqual(sqlite3_step(row), SQLITE_DONE)
        }
        if wal {
            // Build a real closed standalone WAL-header fixture even on a
            // platform that persists WAL/SHM after the last writer closes.
            // Let SQLite checkpoint and remove its own companions; never
            // delete them manually or switch the header to DELETE mode.
            var persist: Int32 = 0
            let status = sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &persist)
            XCTAssertTrue(status == SQLITE_OK || status == SQLITE_NOTFOUND)
            if status == SQLITE_OK {
                var actual: Int32 = -1
                XCTAssertEqual(sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &actual), SQLITE_OK)
                XCTAssertEqual(actual, 0)
            }
            var logFrames: Int32 = -1
            var checkpointedFrames: Int32 = -1
            XCTAssertEqual(sqlite3_wal_checkpoint_v2(db, "main", SQLITE_CHECKPOINT_TRUNCATE,
                &logFrames, &checkpointedFrames), SQLITE_OK)
            XCTAssertEqual(logFrames, 0)
            XCTAssertEqual(checkpointedFrames, 0)
        }
        return page
    }

    private func breakIndex(_ url: URL, page: Int) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(page - 1) * 4096)
        try handle.write(contentsOf: Data([0]))
    }

    private func companionsAbsent(_ url: URL) -> Bool {
        ["-wal", "-shm", "-journal"].allSatisfy {
            !FileManager.default.fileExists(atPath: url.path + $0)
        }
    }

    func testPrivateStandaloneSQLiteChecksHealthyAndDamagedActualPages() throws {
        try withDirectory { root in
            // URI helpers must open the literal filename, not reinterpret it.
            let url = root.appendingPathComponent("private ?#% café.sqlite")
            let page = try makeDatabase(url)
            let original = try Data(contentsOf: url)
            XCTAssertNoThrow(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(url))
            XCTAssertEqual(try Data(contentsOf: url), original)
            XCTAssertTrue(companionsAbsent(url))

            try breakIndex(url, page: page)
            let damaged = try Data(contentsOf: url)
            XCTAssertNotEqual(damaged, original)
            XCTAssertThrowsError(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(url)) {
                XCTAssertEqual($0 as? BackupSQLiteIntegrity.Failure, .damaged)
            }
            XCTAssertEqual(try Data(contentsOf: url), damaged)
            XCTAssertTrue(companionsAbsent(url))
        }
    }

    func testPrivateSQLiteCheckRejectsMissingEmptyOrNonStandaloneWithoutMutation() throws {
        try withDirectory { root in
            let fm = FileManager.default
            let url = root.appendingPathComponent("history.sqlite")
            let zero = root.appendingPathComponent("zero.sqlite")
            try Data().write(to: zero)
            for invalid in [root, zero, root.appendingPathComponent("missing.sqlite")] {
                XCTAssertThrowsError(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(invalid)) {
                    XCTAssertEqual($0 as? BackupSQLiteIntegrity.Failure, .unverifiable)
                }
            }
            _ = try makeDatabase(url)
            let original = try Data(contentsOf: url)
            for suffix in ["-wal", "-shm", "-journal"] {
                let companion = URL(fileURLWithPath: url.path + suffix)
                let contents = Data([1, 2, 3, 4])
                try contents.write(to: companion)
                XCTAssertThrowsError(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(url)) {
                    XCTAssertEqual($0 as? BackupSQLiteIntegrity.Failure, .unverifiable)
                }
                XCTAssertEqual(try Data(contentsOf: companion), contents)
                XCTAssertEqual(try Data(contentsOf: url), original)
                try fm.removeItem(at: companion)
            }
            let symlink = root.appendingPathComponent("alias.sqlite")
            try fm.createSymbolicLink(at: symlink, withDestinationURL: url)
            XCTAssertThrowsError(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(symlink))
            let dangling = URL(fileURLWithPath: url.path + "-wal")
            try fm.createSymbolicLink(at: dangling, withDestinationURL: root.appendingPathComponent("missing-wal"))
            XCTAssertThrowsError(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(url))
            XCTAssertEqual(try fm.attributesOfItem(atPath: dangling.path)[.type] as? FileAttributeType, .typeSymbolicLink)
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
    }

    func testCheckpointedWALHeaderDoesNotCreateCompanionsAndActiveWALIsRefused() throws {
        try withDirectory { root in
            let url = root.appendingPathComponent("checkpointed.sqlite")
            _ = try makeDatabase(url, wal: true)
            XCTAssertTrue(companionsAbsent(url))
            let original = try Data(contentsOf: url)
            XCTAssertGreaterThanOrEqual(original.count, 20)
            XCTAssertEqual(Array(original.prefix(20).suffix(2)), [2, 2], "Must retain WAL-format header")
            XCTAssertNoThrow(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(url))
            XCTAssertEqual(try Data(contentsOf: url), original)
            XCTAssertTrue(companionsAbsent(url))

            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
            let db = try XCTUnwrap(handle)
            defer { sqlite3_close(db) }
            XCTAssertEqual(sqlite3_exec(db, "PRAGMA wal_autocheckpoint=0; INSERT INTO history_sample VALUES(9001,zeroblob(32));", nil, nil, nil), SQLITE_OK)
            let wal = URL(fileURLWithPath: url.path + "-wal")
            XCTAssertTrue(FileManager.default.fileExists(atPath: wal.path))
            let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: wal.path)[.size] as? NSNumber)
            XCTAssertThrowsError(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(url)) {
                XCTAssertEqual($0 as? BackupSQLiteIntegrity.Failure, .unverifiable)
            }
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: wal.path)[.size] as? NSNumber, size)
        }
    }

    func testPrivateSQLiteIntegrityCanCancelBeforeAndDuringRealTraversal() throws {
        try withDirectory { root in
            let url = root.appendingPathComponent("cancel.sqlite")
            _ = try makeDatabase(url, rows: 50_000)
            let original = try Data(contentsOf: url)
            let preCancelled = Progress(totalUnitCount: 0)
            preCancelled.cancel()
            XCTAssertThrowsError(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(url, cancellation: preCancelled)) {
                XCTAssertTrue($0 is CancellationError)
            }
            var calls = 0
            XCTAssertThrowsError(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(url, shouldCancel: {
                calls += 1
                return calls >= 10
            })) {
                XCTAssertTrue($0 is CancellationError)
            }
            XCTAssertGreaterThanOrEqual(calls, 10, "Cancel from SQLite progress, not just initial admission")
            XCTAssertNoThrow(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(url))
            XCTAssertEqual(try Data(contentsOf: url), original)
            XCTAssertTrue(companionsAbsent(url))
        }
    }

    func testFullBackupCreationChecksStructureBeforeAnyPackagerCanPublish() throws {
        try withDirectory { root in
            let fm = FileManager.default
            let support = root.appendingPathComponent("support")
            let documents = root.appendingPathComponent("documents")
            let output = root.appendingPathComponent("output")
            for folder in [support, documents, output] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let suite = "BackupIntegrity-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let source = support.appendingPathComponent("strap-history-v18.sqlite")
            let page = try makeDatabase(source)
            let previous = output.appendingPathComponent("prior-backup.zip")
            let previousBytes = Data([5, 7, 9])
            try previousBytes.write(to: previous)
            var healthyPackagerCalls = 0
            let sentinel = output.appendingPathComponent("admission-only")
            _ = try PersistenceDiagnostics.write(support: support, documents: documents,
                preferenceSource: { .dictionary([:]) }, destinationDirectory: output,
                fullBackup: true, defaults: defaults, packager: { _, _ in
                    healthyPackagerCalls += 1
                    return sentinel // Observe admission, don't claim a ZIP was built.
                })
            XCTAssertEqual(healthyPackagerCalls, 1)

            try breakIndex(source, page: page)
            let damaged = try Data(contentsOf: source)
            // The unchanged old copy/summary can faithfully carry a damaged page
            // that is unrelated to the history count and date bounds.
            let copy = root.appendingPathComponent("metadata-only.sqlite")
            let summary = try PersistenceDiagnostics.snapshot(source, to: copy)
            XCTAssertEqual(summary.rows, 1000)
            XCTAssertEqual(summary.oldestUnix, 1)
            XCTAssertEqual(summary.latestUnix, 1000)
            XCTAssertEqual(summary.liveRRRecords, 1)
            XCTAssertThrowsError(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(copy)) {
                XCTAssertEqual($0 as? BackupSQLiteIntegrity.Failure, .damaged)
            }
            var damagedPackagerCalls = 0
            XCTAssertThrowsError(try PersistenceDiagnostics.write(support: support, documents: documents,
                preferenceSource: { .dictionary([:]) }, destinationDirectory: output,
                fullBackup: true, defaults: defaults, packager: { _, _ in
                    damagedPackagerCalls += 1
                    return sentinel
                })) {
                XCTAssertEqual($0 as? BackupSQLiteIntegrity.Failure, .damaged)
            }
            XCTAssertEqual(damagedPackagerCalls, 0)
            XCTAssertEqual(try Data(contentsOf: previous), previousBytes)
            XCTAssertEqual(try Data(contentsOf: source), damaged)
            // A diagnostic is evidence about even a damaged store, not a
            // promise that it is a verified restorable backup.
            var diagnosticPackagerCalls = 0
            _ = try PersistenceDiagnostics.write(support: support, documents: documents,
                preferenceSource: { .dictionary([:]) }, destinationDirectory: output,
                fullBackup: false, defaults: defaults, packager: { _, _ in
                    diagnosticPackagerCalls += 1
                    return sentinel
                })
            XCTAssertEqual(diagnosticPackagerCalls, 1)
        }
    }
}

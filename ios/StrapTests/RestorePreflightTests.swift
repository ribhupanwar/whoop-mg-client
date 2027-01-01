import Foundation
import SQLite3
import XCTest
@testable import Strap

final class RestorePreflightTests: XCTestCase {
    private let defaultsKey = "strap.days.v1"
    private let preference = Data("[]".utf8)
    private let markerName = "restore-stage.json"
    private let receiptName = "restore-preflight.json"

    private func withRoot(_ body: (URL, UserDefaults) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("restore-preflight-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? fm.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        try body(root, defaults)
    }

    private func sample(_ unix: Int) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: 0, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
            heartRate: 63, rrIntervalsMS: [943, 951], dynamicAccelG: 0.02,
            gravityXG: nil, gravityYG: nil, gravityZG: nil, stepCounter: 12, stepCadence: nil,
            activityClass: nil, skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: nil, cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    private func withSQLite<T>(_ file: URL, _ flags: Int32, _ body: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(file.path, &handle, flags, nil), SQLITE_OK)
        let db = try XCTUnwrap(handle)
        defer { sqlite3_close(db) }
        return try body(db)
    }

    private func scalar(_ db: OpaquePointer, _ sql: String) throws -> Int {
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &statement, nil), SQLITE_OK)
        let row = try XCTUnwrap(statement)
        defer { sqlite3_finalize(row) }
        XCTAssertEqual(sqlite3_step(row), SQLITE_ROW)
        return Int(sqlite3_column_int64(row, 0))
    }

    private func insert(_ unix: Int, into db: OpaquePointer) throws {
        let bytes = try JSONEncoder().encode(sample(unix))
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(sqlite3_exec(db, "INSERT INTO history_sample VALUES(\(unix),x'\(hex)')", nil, nil, nil), SQLITE_OK)
    }

    private func makePreview(_ root: URL, damagedIndex: Bool = false,
                             walHeader: Bool = false, rrPreference: Bool = false) throws -> StrapBackup.Preview {
        let folder = root.appendingPathComponent("preview-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let history = folder.appendingPathComponent("history.sqlite")
        let indexPage = try withSQLite(history, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE) { db in
            XCTAssertEqual(sqlite3_exec(db, """
                PRAGMA page_size=4096; PRAGMA journal_mode=\(walHeader ? "WAL" : "DELETE");
                CREATE TABLE history_sample(unix INTEGER PRIMARY KEY,payload BLOB NOT NULL);
                CREATE TABLE restore_probe(id INTEGER PRIMARY KEY,label TEXT);
                CREATE INDEX restore_probe_index ON restore_probe(label);
                INSERT INTO restore_probe VALUES(1,'unrelated');
                """, nil, nil, nil), SQLITE_OK)
            try insert(200, into: db)
            if rrPreference {
                XCTAssertEqual(sqlite3_exec(db, """
                    CREATE TABLE live_rr_record(source_id TEXT PRIMARY KEY,unix INTEGER NOT NULL,payload BLOB NOT NULL);
                    CREATE TABLE history_meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
                    INSERT INTO history_meta VALUES('legacy_live_rr_preferences_imported','1');
                    """, nil, nil, nil), SQLITE_OK)
            }
            XCTAssertEqual(try scalar(db, "SELECT COUNT(*) FROM history_sample"), 1)
            let page = try scalar(db, "SELECT rootpage FROM sqlite_master WHERE name='restore_probe_index'")
            if walHeader {
                // A fully checkpointed WAL-header legacy main file is a
                // supported standalone backup. Let SQLite clean companions.
                var persist: Int32 = 0
                let status = sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &persist)
                XCTAssertTrue(status == SQLITE_OK || status == SQLITE_NOTFOUND)
                XCTAssertEqual(sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil), SQLITE_OK)
            }
            return page
        }
        if damagedIndex {
            XCTAssertGreaterThan(indexPage, 1)
            let file = try FileHandle(forWritingTo: history)
            try file.seek(toOffset: UInt64(indexPage - 1) * 4096)
            try file.write(contentsOf: Data([0]))
            try file.close()
        }
        // Count/bounds and byte checks still hold after the unrelated
        // index-page damage: a genuine restore-specific structural defect.
        if walHeader {
            let file = try FileHandle(forReadingFrom: history)
            let header = Array(try XCTUnwrap(file.read(upToCount: 20)))
            try file.close()
            XCTAssertEqual(Array(header.suffix(2)), [2, 2])
            for suffix in ["-wal", "-shm", "-journal"] {
                XCTAssertFalse(FileManager.default.fileExists(atPath: history.path + suffix))
            }
        } else {
            let rows = try withSQLite(history, SQLITE_OPEN_READONLY) { db in
                try scalar(db, "SELECT count(*) FROM history_sample")
            }
            XCTAssertEqual(rows, 1)
        }
        let plist = folder.appendingPathComponent("persisted-records.plist")
        var preferences = [defaultsKey: preference]
        if rrPreference { preferences["strap.live.rr.samples.v1"] = Data("[]".utf8) }
        try PropertyListSerialization.data(fromPropertyList: preferences, format: .xml, options: 0).write(to: plist)
        try writeManifest(folder)
        return try StrapBackup.validate(folder)
    }

    private func writeManifest(_ folder: URL, note: String = "synthetic restore fixture") throws {
        let records = try ["history.sqlite", "persisted-records.plist"].map {
            try PersistenceDiagnostics.fileRecord(folder.appendingPathComponent($0), relativePath: $0)
        }
        let manifest = PersistenceDiagnostics.Manifest(formatVersion: 1, purpose: "strap-backup",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), bundleIdentifier: "fixture",
            build: "fixture", algorithmVersion: SleepSession.algorithmVersion,
            database: nil, files: records, persistedRecords: [], missing: [], note: note, deviceIdentity: nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
    }

    private func pending(_ support: URL) -> URL { support.appendingPathComponent("restore-pending-v1") }

    private func assertUnpublished(_ support: URL) throws {
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: pending(support).path))
        XCTAssertFalse(fm.fileExists(atPath: support.appendingPathComponent("restore-pending").path))
        let names = (try? fm.contentsOfDirectory(atPath: support.path)) ?? []
        XCTAssertFalse(names.contains { $0.hasPrefix("restore-staging-") })
        XCTAssertFalse(fm.fileExists(atPath: support.appendingPathComponent("strap-history-v18.sqlite").path))
    }

    private func assertRejectedRetained(_ support: URL) throws {
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: pending(support).path))
        let rejected = try XCTUnwrap(fm.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("restore-rejected-") })
        XCTAssertTrue(fm.fileExists(atPath: rejected.appendingPathComponent("history.sqlite").path))
    }

    func testChecksummedUnrelatedIndexDamageRejectedBeforeStaging() throws {
        try withRoot { root, defaults in
            let preview = try makePreview(root, damagedIndex: true)
            let original = try Data(contentsOf: preview.folder.appendingPathComponent("history.sqlite"))
            let support = root.appendingPathComponent("target")
            // Generic preview remains a byte/checksum verifier. Do not make
            // export read-back repeat structural scans.
            XCTAssertNoThrow(try StrapBackup.validate(preview.folder))
            XCTAssertThrowsError(try StrapBackup.stage(preview, support: support)) {
                XCTAssertTrue($0.localizedDescription.contains("structural integrity"))
            }
            try assertUnpublished(support)
            XCTAssertNil(defaults.object(forKey: defaultsKey))
            XCTAssertEqual(try Data(contentsOf: preview.folder.appendingPathComponent("history.sqlite")), original)
        }
    }

    func testSelectedManifestReplacementAndCanceledPrivateStageNeverPublish() throws {
        try withRoot { root, _ in
            let preview = try makePreview(root)
            try writeManifest(preview.folder, note: "different valid preview")
            let support = root.appendingPathComponent("stale")
            XCTAssertThrowsError(try StrapBackup.stage(preview, support: support))
            try assertUnpublished(support)
            let current = try StrapBackup.validate(preview.folder)
            for phase in [StrapBackup.PreparationStage.checkingHistory, .publishing] {
                let target = root.appendingPathComponent(UUID().uuidString)
                let cancellation = Progress(totalUnitCount: 0)
                XCTAssertThrowsError(try StrapBackup.stage(current, support: target, cancellation: cancellation) {
                    if $0 == phase { cancellation.cancel() }
                }) { XCTAssertTrue($0 is CancellationError) }
                try assertUnpublished(target)
                XCTAssertTrue(FileManager.default.fileExists(atPath: current.folder.path))
            }
        }
    }

    func testStageReceiptRejectsValidReplacementAndMissingOrMalformedRecords() throws {
        try withRoot { root, defaults in
            let fm = FileManager.default
            let preview = try makePreview(root)
            let actions: [(URL) throws -> Void] = [
                { try fm.removeItem(at: $0.appendingPathComponent(self.receiptName)) },
                { try fm.removeItem(at: $0.appendingPathComponent(self.markerName)) },
                {
                    try fm.removeItem(at: $0.appendingPathComponent(self.markerName))
                    try fm.removeItem(at: $0.appendingPathComponent(self.receiptName))
                },
                { try Data("{}".utf8).write(to: $0.appendingPathComponent(self.receiptName), options: .atomic) },
                { target in
                    let receipt = target.appendingPathComponent(self.receiptName)
                    var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [String: Any])
                    fields["stageID"] = UUID().uuidString
                    try JSONSerialization.data(withJSONObject: fields).write(to: receipt, options: .atomic)
                },
                { try Data(repeating: 0x61, count: 4097).write(to: $0.appendingPathComponent(self.markerName), options: .atomic) },
                { try self.writeManifest($0, note: "altered valid manifest") },
                { target in
                    try self.withSQLite(target.appendingPathComponent("history.sqlite"), SQLITE_OPEN_READWRITE) {
                        try self.insert(300, into: $0)
                    }
                    try self.writeManifest(target, note: "replacement valid database with new exact digest")
                },
            ]
            for action in actions {
                let support = root.appendingPathComponent(UUID().uuidString)
                try StrapBackup.stage(preview, support: support)
                let staged = pending(support)
                XCTAssertTrue(fm.fileExists(atPath: staged.appendingPathComponent(markerName).path))
                XCTAssertTrue(fm.fileExists(atPath: staged.appendingPathComponent(receiptName).path))
                try action(staged)
                XCTAssertThrowsError(try StrapBackup.activatePending(support: support, documents: root, defaults: defaults))
                try assertRejectedRetained(support)
                try assertUnpublished(support)
                XCTAssertNil(defaults.object(forKey: defaultsKey))
            }
        }
    }

    func testBothPendingFormatsHoldAndInterruptedStagingDoesNotActivate() throws {
        try withRoot { root, defaults in
            let fm = FileManager.default
            let preview = try makePreview(root)
            let support = root.appendingPathComponent("conflict")
            try StrapBackup.stage(preview, support: support)
            let verified = pending(support)
            let legacy = support.appendingPathComponent("restore-pending")
            try fm.copyItem(at: preview.folder, to: legacy)
            let verifiedManifest = try Data(contentsOf: verified.appendingPathComponent("manifest.json"))
            let legacyManifest = try Data(contentsOf: legacy.appendingPathComponent("manifest.json"))
            XCTAssertThrowsError(try StrapBackup.stage(preview, support: support))
            XCTAssertThrowsError(try StrapBackup.activatePending(support: support, documents: root, defaults: defaults))
            XCTAssertEqual(try Data(contentsOf: verified.appendingPathComponent("manifest.json")), verifiedManifest)
            XCTAssertEqual(try Data(contentsOf: legacy.appendingPathComponent("manifest.json")), legacyManifest)
            XCTAssertFalse(fm.fileExists(atPath: support.appendingPathComponent("strap-history-v18.sqlite").path))
            XCTAssertNil(defaults.object(forKey: defaultsKey))

            let other = root.appendingPathComponent("interrupted")
            try fm.createDirectory(at: other, withIntermediateDirectories: true)
            let partial = other.appendingPathComponent("restore-staging-" + UUID().uuidString)
            try fm.copyItem(at: preview.folder, to: partial)
            // A staging sibling that never reached its atomic publication
            // cannot activate; its source remains available.
            XCTAssertNoThrow(try StrapBackup.activatePending(support: other, documents: root, defaults: defaults))
            XCTAssertFalse(fm.fileExists(atPath: other.appendingPathComponent("strap-history-v18.sqlite").path))
            XCTAssertTrue(fm.fileExists(atPath: preview.folder.path))
        }
    }

    func testBorrowedRootAliasStagesRealOwnedCopyWithoutWritingSource() throws {
        try withRoot { root, _ in
            let fm = FileManager.default
            let source = try makePreview(root)
            let alias = root.appendingPathComponent("borrowed-alias")
            try fm.createSymbolicLink(at: alias, withDestinationURL: source.folder)
            let preview = try StrapBackup.validate(alias)
            let support = root.appendingPathComponent("alias-target")
            try StrapBackup.stage(preview, support: support)
            XCTAssertEqual(try fm.attributesOfItem(atPath: pending(support).path)[.type] as? FileAttributeType, .typeDirectory)
            XCTAssertTrue(fm.fileExists(atPath: pending(support).appendingPathComponent(receiptName).path))
            XCTAssertFalse(fm.fileExists(atPath: source.folder.appendingPathComponent(markerName).path))
            XCTAssertFalse(fm.fileExists(atPath: source.folder.appendingPathComponent(receiptName).path))
            XCTAssertTrue(fm.fileExists(atPath: source.folder.path))
        }
    }

    func testCurrentAndActualLegacyPendingRestoreKeepLateLocalRows() throws {
        try withRoot { root, defaults in
            let fm = FileManager.default
            let preview = try makePreview(root)
            for legacy in [false, true] {
                defaults.removeObject(forKey: defaultsKey)
                let support = root.appendingPathComponent(UUID().uuidString)
                try fm.createDirectory(at: support, withIntermediateDirectories: true)
                let databaseURL = support.appendingPathComponent("strap-history-v18.sqlite")
                let database = try HistoryDatabase(url: databaseURL)
                try database.commit([sample(100)])
                if legacy {
                    // The actual predecessor format, with no new stage records.
                    try fm.copyItem(at: preview.folder, to: support.appendingPathComponent("restore-pending"))
                } else {
                    try StrapBackup.stage(preview, support: support)
                }
                try database.commit([sample(300)])
                try StrapBackup.activatePending(support: support, documents: root, defaults: defaults)
                XCTAssertEqual(try database.samples(from: 0, through: 400).map(\.unix), [100, 200, 300])
                XCTAssertEqual(defaults.data(forKey: defaultsKey), preference)
                XCTAssertFalse(fm.fileExists(atPath: pending(support).path))
                XCTAssertNoThrow(try StrapBackup.activatePending(support: support, documents: root, defaults: defaults))
            }
        }
    }

    func testStandaloneWALHeaderAllRestoreReadersKeepExactSourceAndCommittedReplay() throws {
        try withRoot { root, defaults in
            let fm = FileManager.default
            let rrKey = "strap.live.rr.samples.v1"
            let preview = try makePreview(root, walHeader: true, rrPreference: true)
            let original = try Data(contentsOf: preview.folder.appendingPathComponent("history.sqlite"))
            for legacy in [false, true] {
                defaults.removeObject(forKey: defaultsKey)
                defaults.removeObject(forKey: rrKey)
                let support = root.appendingPathComponent(UUID().uuidString)
                try fm.createDirectory(at: support, withIntermediateDirectories: true)
                let database = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
                try database.commit([sample(100)])
                let pendingURL = legacy ? support.appendingPathComponent("restore-pending") : pending(support)
                if legacy { try fm.copyItem(at: preview.folder, to: pendingURL) }
                else { try StrapBackup.stage(preview, support: support) }
                try StrapBackup.activatePending(support: support, documents: root, defaults: defaults)
                let history = support.appendingPathComponent("restore-history")
                let archived = try XCTUnwrap(fm.contentsOfDirectory(at: history, includingPropertiesForKeys: nil).first)
                let archivedDB = archived.appendingPathComponent("history.sqlite")
                XCTAssertEqual(try Data(contentsOf: archivedDB), original)
                for suffix in ["-wal", "-shm", "-journal"] {
                    XCTAssertFalse(fm.fileExists(atPath: archivedDB.path + suffix), "Unexpected restore source companion")
                }
                XCTAssertEqual(try database.samples(from: 0, through: 400).map(\.unix), [100, 200])
                XCTAssertEqual(defaults.data(forKey: rrKey), Data("[]".utf8))
                XCTAssertEqual(try database.metadata("legacy_live_rr_preferences_imported"), "1")
                // Replay as if SQLite committed but the preference delivery
                // had been interrupted. Exact archive bytes stay unchanged.
                try fm.moveItem(at: archived, to: pendingURL)
                defaults.removeObject(forKey: defaultsKey)
                defaults.removeObject(forKey: rrKey)
                try StrapBackup.activatePending(support: support, documents: root, defaults: defaults)
                XCTAssertEqual(try Data(contentsOf: archivedDB), original)
                XCTAssertEqual(defaults.data(forKey: defaultsKey), preference)
                XCTAssertEqual(defaults.data(forKey: rrKey), Data("[]".utf8))
                XCTAssertEqual(try database.samples(from: 0, through: 400).map(\.unix), [100, 200])
            }
        }
    }

    func testExistingRestoreCompanionsRemainBlockedAndUnchanged() throws {
        try withRoot { root, defaults in
            let fm = FileManager.default
            let preview = try makePreview(root, walHeader: true)
            let support = root.appendingPathComponent("already-contaminated")
            try fm.createDirectory(at: support, withIntermediateDirectories: true)
            let legacy = support.appendingPathComponent("restore-pending")
            try fm.copyItem(at: preview.folder, to: legacy)
            let journal = StrapBackup.Journal(token: "legacy-companions", absentKeys: [], createdFiles: [])
            try JSONEncoder().encode(journal).write(to: legacy.appendingPathComponent("restore-journal.json"))
            let history = legacy.appendingPathComponent("history.sqlite")
            let bytes = try Data(contentsOf: history)
            let companion = URL(fileURLWithPath: history.path + "-shm")
            let sentinel = Data([0xAA, 0x55])
            try sentinel.write(to: companion)
            XCTAssertThrowsError(try HistoryDatabase.withVerifiedStandaloneRestoreSource(history) { _ in
                XCTFail("An unverified companion must prevent the immutable source read.")
            })
            XCTAssertThrowsError(try StrapBackup.activatePending(support: support, documents: root, defaults: defaults))
            XCTAssertEqual(try Data(contentsOf: companion), sentinel)
            XCTAssertEqual(try Data(contentsOf: history), bytes)
            XCTAssertFalse(fm.fileExists(atPath: support.appendingPathComponent("strap-history-v18.sqlite").path))
        }
    }

    func testCommittedJournalReplayDoesNotReadMissingNewReceiptAgain() throws {
        try withRoot { root, defaults in
            let preview = try makePreview(root)
            let support = root.appendingPathComponent("committed")
            try StrapBackup.stage(preview, support: support)
            let journal = StrapBackup.Journal(token: "committed-fixture", absentKeys: [defaultsKey], createdFiles: [],
                                               manifestSHA256: preview.manifestSHA256)
            try JSONEncoder().encode(journal).write(to: pending(support).appendingPathComponent("restore-journal.json"))
            let database = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
            try database.restoreMissing([], token: journal.token) {}
            // Simulate interrupted preference delivery after the SQLite commit.
            try FileManager.default.removeItem(at: pending(support).appendingPathComponent(receiptName))
            try StrapBackup.activatePending(support: support, documents: root, defaults: defaults)
            XCTAssertEqual(try database.metadata("restore:" + journal.token), "committed")
            XCTAssertEqual(defaults.data(forKey: defaultsKey), preference)
            XCTAssertFalse(FileManager.default.fileExists(atPath: pending(support).path))
        }
    }

    func testCommittedReplayRefusesReplacementOrMissingVersionedJournalIdentity() throws {
        try withRoot { root, defaults in
            let preview = try makePreview(root)
            for replacement in [false, true] {
                let support = root.appendingPathComponent(UUID().uuidString)
                try StrapBackup.stage(preview, support: support)
                let journal = StrapBackup.Journal(token: UUID().uuidString, absentKeys: [defaultsKey], createdFiles: [],
                    manifestSHA256: replacement ? preview.manifestSHA256 : nil)
                try JSONEncoder().encode(journal).write(to: pending(support).appendingPathComponent("restore-journal.json"))
                let database = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
                try database.restoreMissing([sample(100)], token: journal.token) {}
                if replacement {
                    let changedPref = Data("[\"synthetic-replacement\"]".utf8)
                    try PropertyListSerialization.data(fromPropertyList: [defaultsKey: changedPref], format: .xml, options: 0)
                        .write(to: pending(support).appendingPathComponent("persisted-records.plist"), options: .atomic)
                    try writeManifest(pending(support), note: "replacement after committed marker")
                }
                let manifest = try Data(contentsOf: pending(support).appendingPathComponent("manifest.json"))
                XCTAssertThrowsError(try StrapBackup.activatePending(support: support, documents: root, defaults: defaults))
                XCTAssertNil(defaults.object(forKey: defaultsKey))
                XCTAssertEqual(try database.metadata("restore:" + journal.token), "committed")
                XCTAssertEqual(try database.samples(from: 0, through: 400).map(\.unix), [100])
                XCTAssertEqual(try Data(contentsOf: pending(support).appendingPathComponent("manifest.json")), manifest)
            }
        }
    }

    func testGenuineLegacyCommittedJournalWithoutDigestStillReplays() throws {
        try withRoot { root, defaults in
            let fm = FileManager.default
            let preview = try makePreview(root)
            let support = root.appendingPathComponent("legacy-committed")
            try fm.createDirectory(at: support, withIntermediateDirectories: true)
            let legacy = support.appendingPathComponent("restore-pending")
            try fm.copyItem(at: preview.folder, to: legacy)
            let journal = StrapBackup.Journal(token: "legacy-fixture", absentKeys: [defaultsKey], createdFiles: [])
            try JSONEncoder().encode(journal).write(to: legacy.appendingPathComponent("restore-journal.json"))
            let database = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
            try database.restoreMissing([sample(100)], token: journal.token) {}
            try StrapBackup.activatePending(support: support, documents: root, defaults: defaults)
            XCTAssertEqual(defaults.data(forKey: defaultsKey), preference)
            XCTAssertEqual(try database.metadata("restore:" + journal.token), "committed")
            XCTAssertEqual(try database.samples(from: 0, through: 400).map(\.unix), [100])
            XCTAssertFalse(fm.fileExists(atPath: legacy.path))
        }
    }

    func testUncommittedJournalRollsBackThenRefusesChangedReceipt() throws {
        try withRoot { root, defaults in
            let preview = try makePreview(root)
            let support = root.appendingPathComponent("uncommitted")
            try StrapBackup.stage(preview, support: support)
            let database = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
            try database.commit([sample(100)])
            let journal = StrapBackup.Journal(token: "uncommitted-fixture", absentKeys: [defaultsKey], createdFiles: [],
                                               manifestSHA256: preview.manifestSHA256)
            try JSONEncoder().encode(journal).write(to: pending(support).appendingPathComponent("restore-journal.json"))
            defaults.set(preference, forKey: defaultsKey)
            try FileManager.default.removeItem(at: pending(support).appendingPathComponent(receiptName))
            XCTAssertThrowsError(try StrapBackup.activatePending(support: support, documents: root, defaults: defaults))
            XCTAssertNil(defaults.object(forKey: defaultsKey))
            XCTAssertNil(try database.metadata("restore:" + journal.token))
            XCTAssertEqual(try database.samples(from: 0, through: 400).map(\.unix), [100])
            try assertRejectedRetained(support)
        }
    }
}

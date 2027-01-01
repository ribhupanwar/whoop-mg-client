import XCTest
import SQLite3
@testable import Strap

final class DailyLocalBackupScheduleTests: XCTestCase {
    func testDefaultAndSupportedIntervals() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        XCTAssertEqual(DailyLocalBackup.interval(defaults), 86_400)
        for seconds in [3_600, 21_600, 43_200, 86_400, 604_800] {
            defaults.set(seconds, forKey: DailyLocalBackup.intervalKey)
            XCTAssertEqual(DailyLocalBackup.interval(defaults), TimeInterval(seconds))
        }
        defaults.set(0, forKey: DailyLocalBackup.intervalKey)
        XCTAssertNil(DailyLocalBackup.interval(defaults))
        defaults.set(-1, forKey: DailyLocalBackup.intervalKey)
        XCTAssertEqual(DailyLocalBackup.interval(defaults), 86_400)
    }

    func testDueEligibilityUsesElapsedTimeNotCalendarDay() {
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        XCTAssertTrue(DailyLocalBackup.isDue(now: now, lastSuccess: nil, interval: 3_600))
        XCTAssertFalse(DailyLocalBackup.isDue(now: now, lastSuccess: now.addingTimeInterval(-3_599), interval: 3_600))
        XCTAssertTrue(DailyLocalBackup.isDue(now: now, lastSuccess: now.addingTimeInterval(-3_600), interval: 3_600))
        XCTAssertFalse(DailyLocalBackup.isDue(now: now, lastSuccess: now.addingTimeInterval(-86_400), interval: nil))
        XCTAssertFalse(DailyLocalBackup.isDue(now: now, lastSuccess: now.addingTimeInterval(100), interval: 3_600))
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func repository(_ root: URL) -> ChunkedBackupRepository {
        var result = ChunkedBackupRepository(root: root.appendingPathComponent("repository"))
        result.reserveBytes = 0
        result.availableBytes = { _ in 100_000_000 }
        return result
    }

    private func stage(_ root: URL, label: String, payload: Data? = nil, createdAt: Date = Date()) throws -> (URL, PersistenceDiagnostics.Manifest) {
        let folder = root.appendingPathComponent(label)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plist = folder.appendingPathComponent("persisted-records.plist")
        try PropertyListSerialization.data(fromPropertyList: ["strap.days.v1": Data("[]".utf8)],
            format: .xml, options: 0).write(to: plist)
        var records = [try PersistenceDiagnostics.fileRecord(plist, relativePath: "persisted-records.plist")]
        if let payload {
            let captures = folder.appendingPathComponent("captures")
            try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
            let capture = captures.appendingPathComponent("unique.bin")
            try payload.write(to: capture)
            records.append(try PersistenceDiagnostics.fileRecord(capture, relativePath: "captures/unique.bin"))
        }
        let manifest = PersistenceDiagnostics.Manifest(formatVersion: 1, purpose: "strap-backup", createdAt: createdAt,
            bundleIdentifier: "synthetic", build: "fixture", algorithmVersion: 18,
            database: nil, files: records, persistedRecords: [], missing: [], note: "fixture", deviceIdentity: nil)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
        return (folder, manifest)
    }

    /// Historical repository input, rather than the current creation path:
    /// its digests are computed AFTER the unrelated SQLite index is damaged.
    /// This models a real earlier backup with internally consistent checksums.
    private func commitHistoricalSQLite(_ root: URL, repository: ChunkedBackupRepository,
                                        label: String, date: Date, damaged: Bool = false,
                                        sidecar: Bool = false, metadataOnly: Bool = false) throws
        -> (URL, ChunkedBackupRepository.SnapshotIdentity) {
        let (folder, original) = try stage(root, label: label, createdAt: date)
        var records = original.files
        let database = folder.appendingPathComponent("history.sqlite")
        if !metadataOnly {
            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(database.path, &handle,
                SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
            let db = try XCTUnwrap(handle)
            let sql = """
                PRAGMA page_size=4096;
                PRAGMA journal_mode=DELETE;
                CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB NOT NULL);
                CREATE TABLE integrity_probe(id INTEGER PRIMARY KEY, label TEXT NOT NULL);
                CREATE INDEX integrity_probe_index ON integrity_probe(label);
                WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<1000)
                  INSERT INTO history_sample SELECT i,zeroblob(32) FROM n;
                INSERT INTO integrity_probe SELECT unix,printf('key-%06d',unix) FROM history_sample;
                """
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db,
                "SELECT rootpage FROM sqlite_master WHERE name='integrity_probe_index'", -1, &statement, nil), SQLITE_OK)
            let row = try XCTUnwrap(statement)
            XCTAssertEqual(sqlite3_step(row), SQLITE_ROW)
            let page = sqlite3_column_int64(row, 0)
            XCTAssertGreaterThan(page, 1)
            XCTAssertEqual(sqlite3_finalize(row), SQLITE_OK)
            XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
            if damaged {
                let file = try FileHandle(forWritingTo: database)
                try file.seek(toOffset: UInt64(page - 1) * 4096)
                try file.write(contentsOf: Data([0]))
                try file.close()
            }
            records.append(try PersistenceDiagnostics.fileRecord(database, relativePath: "history.sqlite"))
        }
        let manifest = PersistenceDiagnostics.Manifest(formatVersion: 1, purpose: "strap-backup",
            createdAt: date, bundleIdentifier: "synthetic", build: "fixture", algorithmVersion: 18,
            database: .init(schema: ["history_sample"], rows: 1000, oldestUnix: 1, latestUnix: 1000,
                liveRRRecords: nil, liveRROldestUnix: nil, liveRRLatestUnix: nil),
            files: records, persistedRecords: [], missing: [], note: "fixture", deviceIdentity: nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
        var files = records.map { ChunkedBackupRepository.SourceFile(path: $0.path, expectedSHA256: $0.sha256) }
        files.append(.init(path: "manifest.json", expectedSHA256: nil))
        if sidecar {
            // Preserve a real repository member omitted from the inner
            // manifest. It cannot be silently dropped to pass integrity.
            let companion = folder.appendingPathComponent("history.sqlite-wal")
            try Data([1, 2, 3]).write(to: companion)
            files.append(.init(path: "history.sqlite-wal", expectedSHA256: nil))
        }
        let id = try repository.commit(folder: folder, files: files, now: date).snapshot.id
        return (folder, try repository.verifyAndIdentify(id))
    }

    func testUnknownReceiptRecoveryRejectsChecksumValidDamagedSQLiteAndRetainsBothBackups() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = repository(root)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let (_, older) = try commitHistoricalSQLite(root, repository: repo, label: "older",
            date: now.addingTimeInterval(-172_800))
        let (source, corrupt) = try commitHistoricalSQLite(root, repository: repo, label: "corrupt",
            date: now.addingTimeInterval(-60), damaged: true)
        let sourceURL = source.appendingPathComponent("history.sqlite")
        let original = try Data(contentsOf: sourceURL)
        // Actual digest/plist checks and outer identity all pass. Only
        // structural validation distinguishes this damaged unrelated index.
        XCTAssertNoThrow(try StrapBackup.validate(source))
        XCTAssertNoThrow(try repo.verify(corrupt.id))
        XCTAssertThrowsError(try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(sourceURL)) {
            XCTAssertEqual($0 as? BackupSQLiteIntegrity.Failure, .damaged)
        }
        let recovery = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root,
            now: now, cadence: 86_400)
        XCTAssertNil(recovery.verified)
        XCTAssertTrue(recovery.hadReadIssue)
        XCTAssertNil(DailyLocalBackup.recordedReceipt(defaults))
        XCTAssertTrue(DailyLocalBackup.isDue(now: now,
            lastSuccess: DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).anchor,
            interval: 86_400))
        XCTAssertEqual(try repo.verifyAndIdentify(older.id), older)
        XCTAssertEqual(try repo.verifyAndIdentify(corrupt.id), corrupt)
        XCTAssertEqual(try Data(contentsOf: sourceURL), original)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path)
            .contains { $0.hasPrefix(".pending-verify-") })
    }

    func testUnknownReceiptRecoveryAcceptsHealthySQLiteAndCancellationNeverMintsReceipt() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = repository(root)
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let (source, identity) = try commitHistoricalSQLite(root, repository: repo, label: "healthy",
            date: now.addingTimeInterval(-60))
        let url = source.appendingPathComponent("history.sqlite")
        let original = try Data(contentsOf: url)
        let immediate = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root,
            now: now, cadence: 86_400, cancelled: { true })
        XCTAssertNil(immediate.verified)
        XCTAssertTrue(immediate.hadReadIssue)
        var materialized = false
        let interrupted = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root,
            now: now, cadence: 86_400, cancelled: {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
                materialized = names.contains { $0.hasPrefix(".pending-verify-") && !$0.hasSuffix(".partial") }
                return materialized
            })
        XCTAssertTrue(materialized)
        XCTAssertNil(interrupted.verified)
        XCTAssertTrue(interrupted.hadReadIssue)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path)
            .contains { $0.hasPrefix(".pending-verify-") })
        let recovered = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root,
            now: now, cadence: 86_400)
        XCTAssertEqual(recovered.verified?.identity, identity)
        XCTAssertFalse(recovered.hadReadIssue)
        XCTAssertEqual(try repo.verifyAndIdentify(identity.id), identity)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path)
            .contains { $0.hasPrefix(".pending-verify-") })
    }

    func testUnknownReceiptRecoveryRefusesCompanionOrMissingDeclaredDatabase() throws {
        for metadataOnly in [false, true] {
            let root = try makeRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let repo = repository(root)
            let now = Date(timeIntervalSince1970: 1_795_600_000)
            let (_, older) = try commitHistoricalSQLite(root, repository: repo, label: "older",
                date: now.addingTimeInterval(-172_800))
            let (source, malformed) = try commitHistoricalSQLite(root, repository: repo, label: "unknown",
                date: now.addingTimeInterval(-60), sidecar: !metadataOnly, metadataOnly: metadataOnly)
            let recovery = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root,
                now: now, cadence: 86_400)
            XCTAssertNil(recovery.verified)
            XCTAssertTrue(recovery.hadReadIssue)
            XCTAssertEqual(try repo.verifyAndIdentify(older.id), older)
            XCTAssertEqual(try repo.verifyAndIdentify(malformed.id), malformed)
            if !metadataOnly {
                XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("history.sqlite-wal")), Data([1, 2, 3]))
            }
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path)
                .contains { $0.hasPrefix(".pending-verify-") })
        }
    }

    func testDeletedOrMovedAllArchivesTriggersReplacementBackup() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repo = repository(root)
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let (folder, manifest) = try stage(root, label: "older", createdAt: now.addingTimeInterval(-172_800))
        let older = try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest,
            repository: repo, now: now.addingTimeInterval(-172_800))
        let (newFolder, newManifest) = try stage(root, label: "latest", createdAt: now.addingTimeInterval(-60))
        let latest = try DailyLocalBackup.publishVerifiedSnapshot(folder: newFolder, manifest: newManifest,
            repository: repo, now: now.addingTimeInterval(-60))
        try DailyLocalBackup.recordVerified(latest, defaults: defaults, verifiedAt: now)
        try repo.remove(latest.identity.id)
        // A newer remembered date and an older existing archive cannot replace
        // missing exact verification evidence.
        let evidence = DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now)
        XCTAssertEqual(evidence.state, .snapshotMissing)
        XCTAssertNil(evidence.anchor)
        XCTAssertTrue(DailyLocalBackup.isDue(now: now, lastSuccess: evidence.anchor, interval: 86_400))
        let recovery = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root, now: now, cadence: 86_400)
        XCTAssertNil(recovery.verified)
        XCTAssertEqual(try repo.identityStatus(older.identity), .matches)
        XCTAssertNoThrow(try repo.verify(older.identity.id))
        try repo.remove(older.identity.id)
        XCTAssertNil(DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).anchor)
    }

    func testExistingArchivesStillRespectScheduleAndRecordedSuccess() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repo = repository(root)
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let (folder, manifest) = try stage(root, label: "source", createdAt: now.addingTimeInterval(-1_000))
        let actual = try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest, repository: repo,
                                                                 now: now.addingTimeInterval(-1_000))
        defaults.set(now, forKey: DailyLocalBackup.lastSuccessKey)
        XCTAssertNil(DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).anchor)
        try DailyLocalBackup.recordVerified(actual, defaults: defaults, verifiedAt: now)
        defaults.set(now, forKey: DailyLocalBackup.lastSuccessKey)
        let evidence = DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now)
        XCTAssertEqual(evidence.state, .manifestMatched)
        XCTAssertEqual(evidence.anchor, actual.capturedAt)
        XCTAssertFalse(DailyLocalBackup.isDue(now: now, lastSuccess: evidence.anchor, interval: 3_600))
        XCTAssertTrue(DailyLocalBackup.isDue(now: now.addingTimeInterval(3_600), lastSuccess: evidence.anchor, interval: 3_600))
        XCTAssertNil(DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now.addingTimeInterval(-2_000)).anchor)
        // An exact receipt matches cheap manifest identity, never a promise
        // that every chunk still exists. Repeated checks don't rewrite it.
        let receipt = defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey)
        for _ in 0..<5 { XCTAssertEqual(DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).anchor, actual.capturedAt) }
        XCTAssertEqual(defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey), receipt)
    }

    func testCommittedManifestWithoutReceiptRecoversExactRecentSnapshotAndCorruptReceiptDoesNotDefer() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repo = repository(root)
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let (folder, manifest) = try stage(root, label: "interrupted", createdAt: now.addingTimeInterval(-60))
        // Commit directly, modeling process loss before post-verification.
        let files = manifest.files.map { ChunkedBackupRepository.SourceFile(path: $0.path, expectedSHA256: $0.sha256) }
            + [.init(path: "manifest.json", expectedSHA256: nil)]
        let committed = try repo.commit(folder: folder, files: files, now: now.addingTimeInterval(-60)).snapshot
        defaults.set(Data("{".utf8), forKey: DailyLocalBackup.verifiedReceiptKey)
        defaults.set(now, forKey: DailyLocalBackup.lastSuccessKey)
        let evidence = DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now)
        XCTAssertEqual(evidence.state, .invalidReceipt); XCTAssertNil(evidence.anchor)
        let recovery = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root, now: now, cadence: 86_400)
        let verified = try XCTUnwrap(recovery.verified)
        XCTAssertEqual(verified.identity.id, committed.id)
        XCTAssertEqual(verified.identity, try repo.scheduleIdentity(committed.id))
        XCTAssertFalse(recovery.hadReadIssue)
        try DailyLocalBackup.recordVerified(verified, defaults: defaults, verifiedAt: now)
        XCTAssertEqual(DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).anchor, verified.capturedAt)
        XCTAssertEqual(try repo.snapshots().count, 1)
        let path = repo.root.appendingPathComponent("snapshots/" + verified.identity.id + ".json")
        let raw = try Data(contentsOf: path)
        var changed = raw; changed[0] ^= 1
        try changed.write(to: path)
        XCTAssertEqual(DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).state, .snapshotChanged)
        XCTAssertNil(DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).anchor)
        XCTAssertEqual(try Data(contentsOf: path), changed)
    }

    func testRecoveryFallsBackToActualRecentOlderManifestWhenNewestWasDeletedOrMalformed() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repo = repository(root)
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let (folder, manifest) = try stage(root, label: "older", createdAt: now.addingTimeInterval(-1_200))
        let older = try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest, repository: repo,
                                                                 now: now.addingTimeInterval(-1_200))
        let (newFolder, newManifest) = try stage(root, label: "newer", createdAt: now.addingTimeInterval(-60))
        let newer = try DailyLocalBackup.publishVerifiedSnapshot(folder: newFolder, manifest: newManifest, repository: repo,
                                                                 now: now.addingTimeInterval(-60))
        try DailyLocalBackup.recordVerified(newer, defaults: defaults, verifiedAt: now)
        try repo.remove(newer.identity.id)
        let bad = repo.root.appendingPathComponent("snapshots/zzzz.json")
        let malformed = Data("{".utf8); try malformed.write(to: bad)
        let result = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root, now: now, cadence: 3_600)
        XCTAssertEqual(result.verified, older)
        XCTAssertTrue(result.hadReadIssue)
        try DailyLocalBackup.recordVerified(try XCTUnwrap(result.verified), defaults: defaults, verifiedAt: now)
        XCTAssertEqual(DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).anchor, older.capturedAt)
        XCTAssertEqual(try Data(contentsOf: bad), malformed)
        XCTAssertNoThrow(try repo.verify(older.identity.id))
        // Incomplete directory evidence cannot authorize cleanup.
        XCTAssertThrowsError(try repo.cleanup())
        XCTAssertNoThrow(try repo.verify(older.identity.id))
    }

    func testOuterTimestampRewriteCannotRefreshOldValidatedInnerSnapshot() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repo = repository(root)
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let older = now.addingTimeInterval(-172_800)
        let recent = now.addingTimeInterval(-60)
        let (folder, manifest) = try stage(root, label: "old-content", createdAt: older)
        let verified = try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest, repository: repo, now: older)
        XCTAssertEqual(verified.capturedAt, older)
        try DailyLocalBackup.recordVerified(verified, defaults: defaults, verifiedAt: older)
        XCTAssertTrue(DailyLocalBackup.isDue(now: now,
            lastSuccess: DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).anchor,
            interval: 86_400))
        let before = try XCTUnwrap(repo.snapshots().first)
        let path = repo.root.appendingPathComponent("snapshots/" + verified.identity.id + ".json")
        let original = try Data(contentsOf: path)
        let innerBytes = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        let raw = try XCTUnwrap(String(data: original, encoding: .utf8))
        let oldText = String(Int(older.timeIntervalSinceReferenceDate))
        let newText = String(Int(recent.timeIntervalSinceReferenceDate))
        XCTAssertEqual(oldText.count, newText.count)
        XCTAssertTrue(raw.contains("\"createdAt\":" + oldText))
        let changed = Data(raw.replacingOccurrences(of: "\"createdAt\":" + oldText,
                                                    with: "\"createdAt\":" + newText).utf8)
        XCTAssertEqual(changed.count, original.count)
        try changed.write(to: path)
        let after = try XCTUnwrap(repo.snapshots().first)
        XCTAssertEqual(after.id, before.id); XCTAssertEqual(after.files, before.files)
        XCTAssertEqual(after.createdAt, recent)
        XCTAssertEqual(DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).state, .snapshotChanged)
        let oldReceipt = defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey)
        let staleReceiptRecovery = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root, now: now, cadence: 86_400)
        XCTAssertNil(staleReceiptRecovery.verified); XCTAssertTrue(staleReceiptRecovery.hadReadIssue)
        XCTAssertEqual(defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey), oldReceipt)
        defaults.removeObject(forKey: DailyLocalBackup.verifiedReceiptKey)
        let noReceiptRecovery = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root, now: now, cadence: 86_400)
        XCTAssertNil(noReceiptRecovery.verified); XCTAssertTrue(noReceiptRecovery.hadReadIssue)
        XCTAssertNil(DailyLocalBackup.recordedReceipt(defaults))
        XCTAssertTrue(DailyLocalBackup.isDue(now: now,
            lastSuccess: DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).anchor,
            interval: 86_400))
        let materialized = root.appendingPathComponent("check-old")
        try repo.materialize(verified.identity.id, to: materialized)
        XCTAssertEqual(try StrapBackup.validate(materialized).manifest.createdAt, older)
        XCTAssertEqual(try Data(contentsOf: materialized.appendingPathComponent("manifest.json")), innerBytes)
        XCTAssertEqual(try Data(contentsOf: path), changed)
        XCTAssertNoThrow(try repo.verify(verified.identity.id))
    }

    func testReceiptUsesEarliestActualCaptureTimeAndRevalidatesLegacyReceipt() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repo = repository(root)
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let inner = now.addingTimeInterval(-120), outer = now.addingTimeInterval(-60)
        let (folder, manifest) = try stage(root, label: "recent", createdAt: inner)
        let verified = try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest, repository: repo, now: outer)
        XCTAssertEqual(verified.capturedAt, inner)
        // Older persisted receipt shape did not bind the actual inner date.
        struct LegacyReceipt: Codable {
            let version: Int
            let identity: ChunkedBackupRepository.SnapshotIdentity
            let verifiedAt: Date
        }
        let legacy = try JSONEncoder().encode(LegacyReceipt(version: 1, identity: verified.identity, verifiedAt: now))
        defaults.set(legacy, forKey: DailyLocalBackup.verifiedReceiptKey)
        XCTAssertEqual(DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).state, .invalidReceipt)
        XCTAssertNil(DailyLocalBackup.recordedReceipt(defaults))
        let recovered = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root, now: now, cadence: 86_400)
        XCTAssertEqual(recovered.verified, verified)
        try DailyLocalBackup.recordVerified(try XCTUnwrap(recovered.verified), defaults: defaults, verifiedAt: now)
        XCTAssertEqual(DailyLocalBackup.recordedReceipt(defaults)?.innerCreatedAt, inner)
        XCTAssertEqual(DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now).anchor, inner)
        // The actual inner can also be later than the snapshot's acquisition
        // start; the conservative outer time is retained then, not equality.
        let (laterFolder, laterManifest) = try stage(root, label: "later-inner", createdAt: now.addingTimeInterval(-10))
        let later = try DailyLocalBackup.publishVerifiedSnapshot(folder: laterFolder, manifest: laterManifest, repository: repo,
                                                                now: now.addingTimeInterval(-20))
        XCTAssertEqual(later.capturedAt, now.addingTimeInterval(-20))
        try DailyLocalBackup.recordVerified(later, defaults: defaults, verifiedAt: now)
        let goodReceipt = defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey)
        // Future inner capture time must not mint a new verification receipt
        // or defer based on the plausible outer date alone.
        let (futureFolder, futureManifest) = try stage(root, label: "future-inner", createdAt: now.addingTimeInterval(60))
        let future = try DailyLocalBackup.publishVerifiedSnapshot(folder: futureFolder, manifest: futureManifest, repository: repo,
                                                                now: now.addingTimeInterval(-1))
        XCTAssertThrowsError(try DailyLocalBackup.recordVerified(future, defaults: defaults, verifiedAt: now))
        XCTAssertEqual(defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey), goodReceipt)
        defaults.removeObject(forKey: DailyLocalBackup.verifiedReceiptKey)
        let futureRecovery = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root, now: now, cadence: 86_400)
        XCTAssertNil(futureRecovery.verified); XCTAssertTrue(futureRecovery.hadReadIssue)
        XCTAssertNoThrow(try repo.verify(future.identity.id))
    }

    func testMissingOrCorruptChunkCannotMintRecoveryReceiptAndOlderSnapshotRemains() throws {
        for delete in [true, false] {
            let root = try makeRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let repo = repository(root)
            let now = Date(timeIntervalSince1970: 1_795_600_000)
            let (olderFolder, olderManifest) = try stage(root, label: "older", payload: Data([1, 2]), createdAt: now.addingTimeInterval(-172_800))
            let older = try DailyLocalBackup.publishVerifiedSnapshot(folder: olderFolder, manifest: olderManifest,
                repository: repo, now: now.addingTimeInterval(-172_800))
            let (folder, manifest) = try stage(root, label: "newer", payload: Data([3, 4]), createdAt: now.addingTimeInterval(-60))
            let newer = try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest,
                repository: repo, now: now.addingTimeInterval(-60))
            try DailyLocalBackup.recordVerified(newer, defaults: defaults, verifiedAt: now)
            let snapshot = try XCTUnwrap(repo.snapshots().first { $0.id == newer.identity.id })
            let chunk = try XCTUnwrap(snapshot.files.first { $0.path == "captures/unique.bin" }?.chunks.first)
            let chunkURL = repo.root.appendingPathComponent("chunks/" + String(chunk.prefix(2)) + "/" + chunk)
            let original = try Data(contentsOf: chunkURL)
            if delete { try FileManager.default.removeItem(at: chunkURL) }
            else { var damaged = original; damaged[damaged.count - 1] ^= 1; try damaged.write(to: chunkURL) }
            XCTAssertEqual(try repo.identityStatus(newer.identity), .matches, "Manifest identity alone is not current restore availability")
            XCTAssertThrowsError(try repo.verify(newer.identity.id))
            XCTAssertTrue(DailyLocalBackup.isDue(now: now.addingTimeInterval(86_400),
                lastSuccess: DailyLocalBackup.scheduleEvidence(repository: repo, defaults: defaults, now: now.addingTimeInterval(86_400)).anchor,
                interval: 86_400))
            defaults.removeObject(forKey: DailyLocalBackup.verifiedReceiptKey)
            let recovery = DailyLocalBackup.recoverRecentSnapshot(repository: repo, directory: root, now: now, cadence: 86_400)
            XCTAssertNil(recovery.verified); XCTAssertTrue(recovery.hadReadIssue)
            XCTAssertEqual(try repo.identityStatus(older.identity), .matches)
            XCTAssertNoThrow(try repo.verify(older.identity.id))
            XCTAssertEqual(try repo.snapshots().count, 2)
        }
    }

    func testAutomaticPublisherRefusesUnlistedFileAndSidecarAndSpaceFailurePreservesPrior() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = repository(root)
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let (folder, manifest) = try stage(root, label: "source", createdAt: now)
        let older = try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest, repository: repo, now: now)
        for name in ["unexpected.bin", "history.sqlite-shm"] {
            let extra = folder.appendingPathComponent(name)
            let bytes = Data([0xA5, 0xF0]); try bytes.write(to: extra)
            XCTAssertThrowsError(try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest, repository: repo, now: now.addingTimeInterval(60)))
            XCTAssertEqual(try Data(contentsOf: extra), bytes, "Unlisted staged evidence must never be silently removed")
            try FileManager.default.removeItem(at: extra)
        }
        var full = repo
        full.availableBytes = { _ in 0 }
        XCTAssertThrowsError(try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest, repository: full, now: now.addingTimeInterval(60)))
        XCTAssertEqual(try repo.identityStatus(older.identity), .matches)
        XCTAssertNoThrow(try repo.verify(older.identity.id))
        XCTAssertEqual(try repo.snapshots().count, 1)
    }

    func testAutomaticPublisherRefusesUnlistedUnreadableSubtreeWithoutDeletingEvidence() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = repository(root)
        let now = Date()
        let (folder, manifest) = try stage(root, label: "source", createdAt: now)
        let older = try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest, repository: repo, now: now)
        let fm = FileManager.default
        let inaccessible = folder.appendingPathComponent("unlisted-directory", isDirectory: true)
        try fm.createDirectory(at: inaccessible, withIntermediateDirectories: true)
        let hidden = inaccessible.appendingPathComponent("hidden.bin")
        let payload = Data([10, 20, 30]); try payload.write(to: hidden)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: inaccessible.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: inaccessible.path) }
        // Non-root environments exercise traversal denial. If a privileged
        // test runner can read the directory, the unlisted file must still
        // fail the same strict inventory instead of being discarded.
        XCTAssertThrowsError(try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest,
            repository: repo, now: now.addingTimeInterval(60)))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: inaccessible.path)
        XCTAssertEqual(try Data(contentsOf: hidden), payload)
        XCTAssertEqual(try repo.identityStatus(older.identity), .matches)
        XCTAssertNoThrow(try repo.verify(older.identity.id))
        XCTAssertEqual(try repo.snapshots().count, 1)
    }

    func testScheduledWALPageHeadroomUsesCommittedCopyNotObsoleteFramesAndUnknownCapacityIsAdvisory() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support"), documents = root.appendingPathComponent("documents")
        for folder in [support, documents] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let source = support.appendingPathComponent("strap-history-v18.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(source.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, """
            PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;
            CREATE TABLE history_sample(unix INTEGER PRIMARY KEY,payload BLOB);
            INSERT INTO history_sample VALUES(1,zeroblob(512000));
            """, nil, nil, nil), SQLITE_OK)
        for _ in 0..<3 {
            XCTAssertEqual(sqlite3_exec(db, "UPDATE history_sample SET payload=randomblob(512000)", nil, nil, nil), SQLITE_OK)
        }
        let main = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber).int64Value
        let walPath = source.path + "-wal"
        let wal = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: walPath)[.size] as? NSNumber).int64Value
        let captures = documents.appendingPathComponent("captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        try Data(count: 100_000).write(to: captures.appendingPathComponent("valid.bin"))
        try Data(count: 200_000).write(to: captures.appendingPathComponent("not-copied.txt"))
        let estimate = DailyLocalBackup.stagingEstimate(support: support, documents: documents)
        XCTAssertEqual(estimate.captureBytes, 100_000)
        let database = try XCTUnwrap(estimate.databaseBytes)
        XCTAssertLessThan(database, UInt64(main + wal))
        let floor = try XCTUnwrap(estimate.knownFloor)
        XCTAssertNoThrow(try DailyLocalBackup.requireStagingSpace(support: support, documents: documents, availableBytes: { _ in Int64(floor) }))
        XCTAssertThrowsError(try DailyLocalBackup.requireStagingSpace(support: support, documents: documents, availableBytes: { _ in Int64(floor) - 1 }))
        XCTAssertNoThrow(try DailyLocalBackup.requireStagingSpace(support: support, documents: documents, availableBytes: { _ in nil }))
        XCTAssertEqual(try XCTUnwrap(FileManager.default.attributesOfItem(atPath: walPath)[.size] as? NSNumber).int64Value, wal)
        XCTAssertNil(DailyLocalBackup.StagingEstimate(databaseBytes: UInt64.max, captureBytes: 1).knownFloor)
        XCTAssertNil(DailyLocalBackup.StagingEstimate(databaseBytes: nil, captureBytes: 1).knownFloor)
        XCTAssertTrue(DailyLocalBackup.canAttemptAfterFailure(lastUptime: nil, nowUptime: 50))
        XCTAssertFalse(DailyLocalBackup.canAttemptAfterFailure(lastUptime: 50, nowUptime: 349))
        XCTAssertTrue(DailyLocalBackup.canAttemptAfterFailure(lastUptime: 50, nowUptime: 350))
    }

    func testAutomaticActorCoalescesRepeatedSceneChecksButReplacesDeletedVerifiedSnapshot() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support"), documents = root.appendingPathComponent("documents")
        for folder in [support, documents] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: DailyLocalBackup.enabledKey)
        defaults.set(3_600, forKey: DailyLocalBackup.intervalKey)
        let scheduler = DailyLocalBackup()
        let now = Date()
        let first = await scheduler.runIfDueDeferred(now: now, defaults: defaults, supportDirectory: support, documentsDirectory: documents)
        XCTAssertTrue(first)
        let receipt = try XCTUnwrap(DailyLocalBackup.recordedReceipt(defaults))
        let repo = DailyLocalBackup.repository(in: support.appendingPathComponent("daily-backups"))
        XCTAssertEqual(try repo.identityStatus(receipt.identity), .matches)
        for _ in 0..<3 {
            let repeated = await scheduler.runIfDueDeferred(now: now, defaults: defaults, supportDirectory: support, documentsDirectory: documents)
            XCTAssertFalse(repeated)
        }
        XCTAssertEqual(try repo.snapshots().count, 1)
        try repo.remove(receipt.identity.id)
        let replacement = await scheduler.runIfDueDeferred(now: now, defaults: defaults, supportDirectory: support, documentsDirectory: documents)
        XCTAssertTrue(replacement)
        let replacementReceipt = try XCTUnwrap(DailyLocalBackup.recordedReceipt(defaults))
        XCTAssertNotEqual(replacementReceipt.identity.id, receipt.identity.id)
        XCTAssertEqual(try repo.identityStatus(replacementReceipt.identity), .matches)
        XCTAssertEqual(try repo.snapshots().count, 1)
    }

    func testAutomaticActorThrottlesFailedBackupWithoutRecordingSuccessOrChangingSource() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support"), documents = root.appendingPathComponent("documents")
        for folder in [support, documents] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let source = support.appendingPathComponent("strap-history-v18.sqlite")
        let bytes = Data(repeating: 0xA5, count: 4096); try bytes.write(to: source)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: DailyLocalBackup.enabledKey)
        let scheduler = DailyLocalBackup()
        let first = await scheduler.runIfDueDeferred(defaults: defaults, supportDirectory: support, documentsDirectory: documents)
        XCTAssertTrue(first)
        XCTAssertNil(DailyLocalBackup.recordedReceipt(defaults))
        XCTAssertEqual(defaults.string(forKey: DailyLocalBackup.verificationStateKey),
                       DailyLocalBackup.VerificationState.verificationFailed.rawValue)
        let repeated = await scheduler.runIfDueDeferred(defaults: defaults, supportDirectory: support, documentsDirectory: documents)
        XCTAssertFalse(repeated)
        XCTAssertNil(DailyLocalBackup.recordedReceipt(defaults))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testScheduledUnsupportedVaultCannotAdoptRecentReceiptOrRemoveOldEvidence() async throws {
        let fm = FileManager.default
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        let documents = root.appendingPathComponent("documents", isDirectory: true)
        let directory = support.appendingPathComponent("daily-backups", isDirectory: true)
        let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
        for folder in [vault, documents, directory] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: DailyLocalBackup.enabledKey)
        defaults.set(3_600, forKey: DailyLocalBackup.intervalKey)
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let repo = repository(directory)
        let olderDate = now.addingTimeInterval(-7_200)
        let (olderFolder, olderManifest) = try stage(root, label: "older", createdAt: olderDate)
        let older = try DailyLocalBackup.publishVerifiedSnapshot(folder: olderFolder, manifest: olderManifest,
            repository: repo, now: olderDate)
        try DailyLocalBackup.recordVerified(older, defaults: defaults, verifiedAt: olderDate)
        let priorReceipt = try XCTUnwrap(DailyLocalBackup.recordedReceipt(defaults))
        let priorReceiptBytes = defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey)
        let recentDate = now.addingTimeInterval(-60)
        let (recentFolder, recentManifest) = try stage(root, label: "recent", createdAt: recentDate)
        let recent = try DailyLocalBackup.publishVerifiedSnapshot(folder: recentFolder, manifest: recentManifest,
            repository: repo, now: recentDate)
        XCTAssertNotEqual(recent.identity.id, older.identity.id)
        let source = vault.appendingPathComponent("synthetic.json.zlib")
        let sourceBytes = Data([0x78, 0x9c, 0x03])
        try sourceBytes.write(to: source)
        let interrupted = directory.appendingPathComponent(".pending-synthetic", isDirectory: true)
        try fm.createDirectory(at: interrupted, withIntermediateDirectories: false)
        let sentinel = interrupted.appendingPathComponent("retained")
        let sentinelBytes = Data("unknown previous staging".utf8)
        try sentinelBytes.write(to: sentinel)

        let scheduler = DailyLocalBackup()
        let attempted = await scheduler.runIfDueDeferred(now: now, defaults: defaults,
            supportDirectory: support, documentsDirectory: documents)
        XCTAssertTrue(attempted)
        XCTAssertEqual(DailyLocalBackup.recordedReceipt(defaults), priorReceipt)
        XCTAssertEqual(defaults.data(forKey: DailyLocalBackup.verifiedReceiptKey), priorReceiptBytes)
        XCTAssertEqual(defaults.object(forKey: DailyLocalBackup.lastSuccessKey) as? Date, priorReceipt.capturedAt)
        XCTAssertEqual(defaults.string(forKey: DailyLocalBackup.verificationStateKey),
            DailyLocalBackup.VerificationState.verificationFailed.rawValue)
        XCTAssertTrue(defaults.string(forKey: DailyLocalBackup.lastErrorKey)?.contains("recovery vault") == true)
        XCTAssertEqual(try repo.identityStatus(older.identity), .matches)
        XCTAssertEqual(try repo.identityStatus(recent.identity), .matches)
        XCTAssertEqual(try repo.snapshots().count, 2)
        XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
        XCTAssertEqual(try Data(contentsOf: sentinel), sentinelBytes)
    }

    func testScheduledRecentReceiptRecoveryDoesNotCompactRawVault() async throws {
        let fm = FileManager.default
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        let documents = root.appendingPathComponent("documents", isDirectory: true)
        let directory = support.appendingPathComponent("daily-backups", isDirectory: true)
        let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
        for folder in [vault, documents, directory] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: DailyLocalBackup.enabledKey)
        defaults.set(3_600, forKey: DailyLocalBackup.intervalKey)
        let now = Date(timeIntervalSince1970: 1_795_600_000)
        let recentDate = now.addingTimeInterval(-60)
        let repo = repository(directory)
        let (folder, manifest) = try stage(root, label: "recent", createdAt: recentDate)
        let recent = try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest,
            repository: repo, now: recentDate)
        let raw = vault.appendingPathComponent("synthetic.json")
        let rawBytes = Data(repeating: 0x20, count: 2_048)
        try rawBytes.write(to: raw)

        let scheduler = DailyLocalBackup()
        let attempted = await scheduler.runIfDueDeferred(now: now, defaults: defaults,
            supportDirectory: support, documentsDirectory: documents)
        XCTAssertTrue(attempted)
        XCTAssertEqual(DailyLocalBackup.recordedReceipt(defaults)?.identity, recent.identity)
        XCTAssertEqual(DailyLocalBackup.recordedReceipt(defaults)?.capturedAt, recent.capturedAt)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: vault.path), ["synthetic.json"])
        XCTAssertEqual(try Data(contentsOf: raw), rawBytes)
        XCTAssertEqual(try repo.snapshots().count, 1)
        XCTAssertEqual(try repo.identityStatus(recent.identity), .matches)
    }

    func testRetentionDefaultsAndNeverRequestsNegativeDays() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        XCTAssertEqual(DailyLocalBackup.retentionDays(defaults), 30)
        defaults.set(7, forKey: DailyLocalBackup.retentionKey)
        XCTAssertEqual(DailyLocalBackup.retentionDays(defaults), 7)
        defaults.set(0, forKey: DailyLocalBackup.retentionKey)
        XCTAssertNil(DailyLocalBackup.retentionDays(defaults))
        defaults.set(-30, forKey: DailyLocalBackup.retentionKey)
        XCTAssertEqual(DailyLocalBackup.retentionDays(defaults), 30)
    }
}

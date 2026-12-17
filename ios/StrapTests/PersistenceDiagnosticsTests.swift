import XCTest
import SQLite3
import ZIPFoundation
@testable import Strap

final class PersistenceDiagnosticsTests: XCTestCase {
    func testOversizedInventoryDefersMetadataWithoutAlteringOriginalBytes() {
        let data = Data(repeating: 0x20, count: PersistenceDiagnostics.maximumInventoryJSONBytes + 1)
        let key = "strap.capture.summary.v1"
        let values: [String: Any] = [key: data]
        let inventory = PersistenceDiagnostics.inventory(values)
        XCTAssertEqual(inventory.count, 1)
        XCTAssertEqual(inventory.first?.key, key)
        XCTAssertTrue(inventory.first?.decoding.contains("deferred") == true)
        XCTAssertEqual(values[key] as? Data, data)
    }

    func testInventoryPreservesTimeBoundsAndUniqueVersions() {
        let values: [String: Any] = [
            "rows": [["startUnix": 100, "endUnix": 300], ["startUnix": 50, "endUnix": 200]],
            "summary": ["sleepSessions": [["version": 18], ["version": 17], ["version": 18]]]
        ]
        let inventory = PersistenceDiagnostics.inventory(values)
        let rows = inventory.first { $0.key == "rows" }
        let summary = inventory.first { $0.key == "summary" }
        XCTAssertEqual(rows?.oldestUnix, 50)
        XCTAssertEqual(rows?.latestUnix, 300)
        XCTAssertEqual(rows?.counts["records"], 2)
        XCTAssertEqual(summary?.sleepAlgorithmVersions, [17, 18])
    }

    func testScopedPreferencesExcludeUnrelatedValuesButRetainIdentityInput() throws {
        let suite = "PersistenceDiagnosticsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("[]".utf8), forKey: "strap.days.v1")
        defaults.set("private", forKey: "strap.auth.token")
        defaults.set("test-band", forKey: DeviceIdentityEvidence.preferredBandIDKey)
        let captured = try PersistenceDiagnostics.capturePreferences(defaults)
        XCTAssertEqual(captured["strap.days.v1"] as? Data, Data("[]".utf8))
        XCTAssertNil(captured["strap.auth.token"])
        XCTAssertEqual(captured[DeviceIdentityEvidence.preferredBandIDKey] as? String, "test-band")
        XCTAssertFalse(PersistenceDiagnostics.permittedKey(DeviceIdentityEvidence.preferredBandIDKey))
    }

    func testMemoryHeadroomRejectsUnsafeExportBudget() throws {
        let reserve = PersistenceDiagnostics.minimumExportHeadroom
        XCTAssertThrowsError(try PersistenceDiagnostics.requireMemoryHeadroom(0))
        XCTAssertThrowsError(try PersistenceDiagnostics.requireMemoryHeadroom(reserve - 1))
        XCTAssertNoThrow(try PersistenceDiagnostics.requireMemoryHeadroom(reserve))
        XCTAssertNoThrow(try PersistenceDiagnostics.requireMemoryHeadroom(nil))
    }

    func testNestedExportFailsWithoutTouchingSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var nestedRejected = false
        var nestedPreferencesLoaded = false
        let output = try PersistenceDiagnostics.write(support: root, documents: root, preferences: [:],
            destinationDirectory: root) { stage in
                if stage == .collectingFiles {
                    do {
                        _ = try PersistenceDiagnostics.write(support: root, documents: root,
                            preferencesProvider: {
                                nestedPreferencesLoaded = true
                                return [:]
                            }, destinationDirectory: root)
                        XCTFail("Nested export unexpectedly succeeded")
                    } catch {
                        nestedRejected = error.localizedDescription.contains("Another diagnostics")
                    }
                }
            }
        XCTAssertTrue(nestedRejected)
        XCTAssertFalse(nestedPreferencesLoaded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
    }

    func testOperationReportRetainsPriorInterruptedMarkerAndCompletesNextExport() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = PersistenceDiagnostics.ExportCheckpoint(operation: "diagnostics", build: "test",
            startedAt: Date(), updatedAt: Date(), stage: "packaging", outcome: "running",
            sampledFootprintBytes: 100, peakSampledFootprintBytes: 200, processedFiles: 8)
        try JSONEncoder().encode(marker).write(to: root.appendingPathComponent("last-export-operation.json"))
        _ = try PersistenceDiagnostics.write(support: root, documents: root, preferences: [:],
                                             destinationDirectory: root)
        let report = try PersistenceDiagnostics.exportOperationReport(support: root, destinationDirectory: root)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let records = try decoder.decode([String: PersistenceDiagnostics.ExportCheckpoint].self,
                                         from: Data(contentsOf: report))
        XCTAssertEqual(records["latest"]?.outcome, "completed")
        XCTAssertEqual(records["previousInterrupted"]?.outcome, "running")
        XCTAssertEqual(records["previousInterrupted"]?.stage, "packaging")
        XCTAssertEqual(records["previousInterrupted"]?.peakSampledFootprintBytes, 200)
        XCTAssertLessThan(try Data(contentsOf: report).count, 4096)
    }

    func testStreamingDigestMatchesExistingManifestDigest() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let data = Data(repeating: 0xA5, count: 600_013)
        try data.write(to: url)
        let record = try PersistenceDiagnostics.fileRecord(url, relativePath: "sample.raw")
        XCTAssertEqual(record.bytes, data.count)
        XCTAssertEqual(record.sha256, PersistenceDiagnostics.digest(data))
    }

    func testCancelledExportLeavesSourceAndNoPartialArchive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("strap-history-v18.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB); INSERT INTO history_sample VALUES(100,x'00');", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let original = try Data(contentsOf: source)
        let cancellation = Progress(totalUnitCount: 0)
        XCTAssertThrowsError(try PersistenceDiagnostics.write(support: root, documents: root, preferences: [:],
            destinationDirectory: root, cancellation: cancellation) { stage in
                if case let .database(copied, _) = stage, copied > 0 { cancellation.cancel() }
            }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)),
                       Set([source.lastPathComponent, "last-export-operation.json"]))
        let checkpoint = try JSONDecoder().decode(PersistenceDiagnostics.ExportCheckpoint.self,
            from: Data(contentsOf: root.appendingPathComponent("last-export-operation.json")))
        XCTAssertEqual(checkpoint.outcome, "cancelled")
        XCTAssertEqual(checkpoint.stage, "database")
    }

    func testReadOnlySnapshotIncludesCommittedWALAndNeverMigratesSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB); INSERT INTO history_sample VALUES(100,x'00'),(200,x'01');", nil, nil, nil), SQLITE_OK)
        let wal = URL(fileURLWithPath: source.path + "-wal")
        let before = try Data(contentsOf: wal)
        let destination = root.appendingPathComponent("snapshot.sqlite")
        let result = try PersistenceDiagnostics.snapshot(source, to: destination)
        XCTAssertEqual(result.rows, 2)
        XCTAssertEqual(result.oldestUnix, 100)
        XCTAssertEqual(result.latestUnix, 200)
        XCTAssertEqual(try Data(contentsOf: wal), before, "Diagnostics must not checkpoint the source WAL")
        let snapshotBytes = try Data(contentsOf: destination)
        XCTAssertEqual(snapshotBytes[18], 1, "Exported database must be standalone rollback-journal mode")
        XCTAssertEqual(result.schema.count, 1, "Do not create app tables during read-only diagnostics")
    }

    func testSensitiveAndUnknownDefaultsNeverEnterDiagnostics() {
        for key in ["strap.auth.token", "strap.password", "strap.whoop.import.token.v1", "AppleLanguages"] {
            XCTAssertFalse(PersistenceDiagnostics.permittedKey(key))
        }
        XCTAssertTrue(PersistenceDiagnostics.permittedKey(SleepCorrectionStore.defaultsKey))
        XCTAssertTrue(PersistenceDiagnostics.permittedKey("strap.capture.summary.v1"))
    }

    func testNewOptInReminderPreferencesSurviveVerifiedBackupAllowlist() {
        let keys = [
            "strap.workout.keepScreenOn", "strap.journal.hiddenQuestions",
            "strap.journalReminderEnabled", "strap.journalReminderMinutes",
            "strap.lowBatteryNoticeEnabled", "strap.recoveryRecapNoticeEnabled",
            "strap.workoutSavedNoticeEnabled"
        ]
        for key in keys {
            XCTAssertTrue(PersistenceDiagnostics.permittedKey(key), "Backup must preserve \(key)")
        }
        XCTAssertFalse(PersistenceDiagnostics.permittedKey("strap.localNotice.last.battery"),
                       "Notification delivery dedup state must not be imported from a different device")
    }

    func testVaultPreservesUndecodableCacheIdempotently() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Data("old schema bytes".utf8)
        try SleepRecoveryVault.preserve(bytes, key: "strap.capture.summary.v1", directory: directory)
        try SleepRecoveryVault.preserve(bytes, key: "strap.capture.summary.v1", directory: directory)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.first)), bytes)
    }
}


extension PersistenceDiagnosticsTests {
    func testCalorieShadowEvidenceOnlyInDiagnosticNotRestoreBackup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date(timeIntervalSince1970: 1000)
        var capture = WorkoutCalorieShadowCapture()
        capture.append(hr: 150, at: start, anchors: nil)
        let session = WorkoutSession(id: UUID(), activityKind: "run", activityLabel: "Run",
            startedAt: start, endedAt: start.addingTimeInterval(2), phase: .saved)
        try WorkoutCalorieShadowCapture.write(XCTUnwrap(capture.evidence(for: session)), support: root)
        let path = "calorie-shadow/" + session.id.uuidString + ".json"
        let diagnostic = try PersistenceDiagnostics.write(support: root, documents: root, preferences: [:], destinationDirectory: root)
        let backup = try PersistenceDiagnostics.write(support: root, documents: root, preferences: [:], destinationDirectory: root, fullBackup: true)
        XCTAssertNotNil(try Archive(url: diagnostic, accessMode: .read)[path])
        XCTAssertNil(try Archive(url: backup, accessMode: .read)[path])
    }
}

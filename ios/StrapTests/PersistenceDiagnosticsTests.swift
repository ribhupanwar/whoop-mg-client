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

    func testVaultSupportsCompressedZlibEntriesWithoutBreakingLegacyReaders() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let json = Data(#"{"sleepSessions":[{"sourceStartUnix":1700000000,"startUnix":1700000000,"endUnix":1700028800,"stages":[]}]}"#.utf8)
        let padded = Data((String(repeating: " ", count: 2048)).utf8) + json
        try SleepRecoveryVault.preserve(padded, key: "strap.capture.summary.v1", directory: directory, compress: true)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files.first?.pathExtension, "zlib")
        XCTAssertLessThan(try Data(contentsOf: XCTUnwrap(files.first)).count, padded.count)
    }

    func testVaultCompactsLegacyJSONAndRemovesOnlyAfterVerifiedRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let json = Data((String(repeating: " ", count: 1024) + #"{"sleepSessions":[{"sourceStartUnix":1700000000,"startUnix":1700000000,"endUnix":1700028800,"stages":[]}]}"#).utf8)
        // Write legacy uncompressed .json entry
        try SleepRecoveryVault.preserve(json, key: "strap.capture.summary.v1", directory: directory, compress: false)
        let before = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(before.first?.pathExtension, "json")

        let report = SleepRecoveryVault.compactLegacyFiles(directory: directory)
        XCTAssertEqual(report.compressedCount, 1)
        XCTAssertEqual(report.failedCount, 0)
        XCTAssertLessThan(report.bytesAfter, report.bytesBefore)

        let after = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after.first?.pathExtension, "zlib")

        // Second run is an idempotent no-op
        let rerun = SleepRecoveryVault.compactLegacyFiles(directory: directory)
        XCTAssertEqual(rerun.compressedCount, 0)
        XCTAssertEqual(rerun.deduplicatedCount, 0)
        XCTAssertEqual(rerun.failedCount, 0)
    }
}


extension PersistenceDiagnosticsTests {
    func testFullBackupRecoveryVaultAdmissionPreservesRawAndRejectsUnsupportedEvidence() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        XCTAssertTrue(try PersistenceDiagnostics.fullBackupVaultEntries(in: root).isEmpty)
        let vault = root.appendingPathComponent("sleep-recovery", isDirectory: true)
        try fm.createDirectory(at: vault, withIntermediateDirectories: false)
        let raw = vault.appendingPathComponent("synthetic.json")
        let rawBytes = Data("opaque original record".utf8)
        try rawBytes.write(to: raw)
        XCTAssertEqual(try PersistenceDiagnostics.fullBackupVaultEntries(in: root).map(\.lastPathComponent), ["synthetic.json"])
        // Presence-only checks: no compression, decoding or interpretation is
        // needed to reject an unsupported record or an unproven duplicate.
        let compressed = vault.appendingPathComponent("synthetic.json.zlib")
        let compressedBytes = Data([0x78, 0x9c, 0x00, 0x01])
        try compressedBytes.write(to: compressed)
        XCTAssertThrowsError(try PersistenceDiagnostics.fullBackupVaultEntries(in: root))
        XCTAssertEqual(try Data(contentsOf: raw), rawBytes)
        XCTAssertEqual(try Data(contentsOf: compressed), compressedBytes)
        // Each additional negative has its own otherwise-empty vault. A
        // compressed entry in one fixture must not mask another regression.
        func isolatedVault(_ label: String) throws -> (support: URL, vault: URL) {
            let support = root.appendingPathComponent(label, isDirectory: true)
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            try fm.createDirectory(at: vault, withIntermediateDirectories: true)
            XCTAssertTrue(try PersistenceDiagnostics.fullBackupVaultEntries(in: support).isEmpty)
            return (support, vault)
        }
        let temporaryCase = try isolatedVault("temporary")
        let interrupted = temporaryCase.vault.appendingPathComponent("interrupted.json.zlib.tmp")
        try compressedBytes.write(to: interrupted)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: temporaryCase.vault.path), ["interrupted.json.zlib.tmp"])
        XCTAssertThrowsError(try PersistenceDiagnostics.fullBackupVaultEntries(in: temporaryCase.support))
        XCTAssertEqual(try Data(contentsOf: interrupted), compressedBytes)

        let unknownCase = try isolatedVault("unknown")
        let unknown = unknownCase.vault.appendingPathComponent("record.unknown")
        try rawBytes.write(to: unknown)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: unknownCase.vault.path), ["record.unknown"])
        XCTAssertThrowsError(try PersistenceDiagnostics.fullBackupVaultEntries(in: unknownCase.support))
        XCTAssertEqual(try Data(contentsOf: unknown), rawBytes)

        let directoryCase = try isolatedVault("directory")
        let impostor = directoryCase.vault.appendingPathComponent("record.json", isDirectory: true)
        try fm.createDirectory(at: impostor, withIntermediateDirectories: false)
        let nested = impostor.appendingPathComponent("retained.json")
        try rawBytes.write(to: nested)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directoryCase.vault.path), ["record.json"])
        XCTAssertThrowsError(try PersistenceDiagnostics.fullBackupVaultEntries(in: directoryCase.support))
        XCTAssertEqual(try Data(contentsOf: nested), rawBytes)

        let symlinkCase = try isolatedVault("symlink")
        let target = symlinkCase.support.appendingPathComponent("local-target")
        try rawBytes.write(to: target)
        let link = symlinkCase.vault.appendingPathComponent("record.json")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: symlinkCase.vault.path), ["record.json"])
        XCTAssertThrowsError(try PersistenceDiagnostics.fullBackupVaultEntries(in: symlinkCase.support))
        XCTAssertEqual(try fm.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType, .typeSymbolicLink)
        XCTAssertEqual(try Data(contentsOf: target), rawBytes)
    }

    func testManualBackupRefusesCompressedOnlyVaultBeforeOpeningPreferencesOrPublishing() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        let documents = root.appendingPathComponent("documents", isDirectory: true)
        let output = root.appendingPathComponent("output", isDirectory: true)
        let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
        for directory in [vault, documents, output] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let source = vault.appendingPathComponent("synthetic.json.zlib")
        let bytes = Data([0x78, 0x9c, 0x01, 0x02])
        try bytes.write(to: source)
        let prior = output.appendingPathComponent("prior.synthetic")
        let oldBytes = Data("prior output sentinel".utf8)
        try oldBytes.write(to: prior)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var readPreferences = false
        XCTAssertThrowsError(try PersistenceDiagnostics.write(support: support, documents: documents,
            preferenceSource: {
                readPreferences = true
                return .dictionary([:])
            }, destinationDirectory: output, fullBackup: true, defaults: defaults)) { error in
            XCTAssertTrue(error.localizedDescription.contains("recovery vault"))
        }
        XCTAssertFalse(readPreferences)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: output.path), ["prior.synthetic"])
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(try Data(contentsOf: prior), oldBytes)
    }

    func testNewUnsupportedVaultEvidenceBeforePackagingNeverInvokesAutomaticPublisher() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        let documents = root.appendingPathComponent("documents", isDirectory: true)
        let output = root.appendingPathComponent("output", isDirectory: true)
        let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
        for directory in [vault, documents, output] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let raw = vault.appendingPathComponent("synthetic.json")
        let rawBytes = Data("original record".utf8)
        try rawBytes.write(to: raw)
        let concurrent = vault.appendingPathComponent("later.json.zlib")
        let opaqueBytes = Data([0x78, 0x9c, 0x05])
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var injected = false
        var publisherCalled = false
        var injectionError: Error?
        XCTAssertThrowsError(try PersistenceDiagnostics.write(support: support, documents: documents,
            preferenceSource: { .dictionary([:]) },
            destinationDirectory: output, fullBackup: true, defaults: defaults,
            report: { stage in
                // After the raw private copy and manifest are prepared, before
                // the selected packager receives publication authority.
                guard stage == .packaging, !injected else { return }
                injected = true
                do { try opaqueBytes.write(to: concurrent) }
                catch { injectionError = error }
            }, packager: { _, _ in
                publisherCalled = true
                throw PersistenceDiagnostics.Failure(message: "Unexpected test publisher")
            })) { error in
            XCTAssertTrue(error.localizedDescription.contains("recovery vault"))
        }
        XCTAssertTrue(injected)
        XCTAssertNil(injectionError)
        XCTAssertFalse(publisherCalled)
        XCTAssertEqual(try Data(contentsOf: raw), rawBytes)
        XCTAssertEqual(try Data(contentsOf: concurrent), opaqueBytes)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: output.path).isEmpty)
    }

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

    func testBandMetricsSQLiteAndSkipCountersIncludedInDiagnosticsWithoutBreakingBackup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DiagMetrics-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. Missing strap-band-metrics-v1.sqlite must be explicitly recorded in manifest.missing.
        let emptySkip = PersistenceDiagnostics.SkipAndAvailabilitySummary(
            generatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            anonymized: true,
            bandMetricsDatabasePresent: false,
            incompleteHistory: true,
            incompleteHistoryReason: "BLE drain interrupted offline",
            missingRawIMUStage: "no_start_requested",
            totalDataNotifications: 42,
            totalDataReassemblyDrops: 3,
            rejectedByReason: ["type40_invalid": 2],
            unavailableReasons: ["respiration": "Too few windows", "bleLink": "offline"]
        )
        let noMetricsZip = try PersistenceDiagnostics.write(
            support: root,
            documents: root,
            preferenceSource: { .defaults(excluding: PersistenceDiagnostics.anonymizedExclusions) },
            fullBackup: false,
            skipSummary: emptySkip
        )
        defer { try? fm.removeItem(at: noMetricsZip) }
        let noMetricsArchive = try Archive(url: noMetricsZip, accessMode: .read)
        let noMetricsManifestData = try extractEntryData(noMetricsArchive["manifest.json"], archive: noMetricsArchive)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let noMetricsManifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: noMetricsManifestData)
        XCTAssertTrue(noMetricsManifest.missing.contains(BandMetricsStorage.filename))
        XCTAssertNil(noMetricsArchive["band-metrics.sqlite"])
        let ctxData = try extractEntryData(noMetricsArchive["diagnostics-context.json"], archive: noMetricsArchive)
        let ctx = try decoder.decode(PersistenceDiagnostics.SkipAndAvailabilitySummary.self, from: ctxData)
        XCTAssertFalse(ctx.bandMetricsDatabasePresent)
        XCTAssertTrue(ctx.incompleteHistory)
        XCTAssertEqual(ctx.rejectedByReason["type40_invalid"], 2)
        XCTAssertEqual(ctx.totalDataReassemblyDrops, 3)

        // 2. Write a valid persisted snapshot through the app's storage API.
        try BandMetricsStorage.save(
            SavedBandMetrics(days: [], summary: nil, sleepAnalysis: nil, estimatedSleepPerformance: nil),
            support: root, removeLegacy: false
        )
        let suite = "DiagPrivacy-" + UUID().uuidString
        let testDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { testDefaults.removePersistentDomain(forName: suite) }
        testDefaults.set("SECRET-BAND-UUID", forKey: DeviceIdentityEvidence.preferredBandIDKey)
        testDefaults.set("Owner Secret Strap", forKey: "strap.band.preferred.name.v1")
        testDefaults.set("SN-999999", forKey: "strap.band.cached_serial_number")
        let withMetricsZip = try PersistenceDiagnostics.write(
            support: root,
            documents: root,
            preferenceSource: { .defaults(testDefaults, excluding: PersistenceDiagnostics.anonymizedExclusions) },
            fullBackup: false,
            defaults: testDefaults,
            skipSummary: emptySkip
        )
        defer { try? fm.removeItem(at: withMetricsZip) }
        let withMetricsArchive = try Archive(url: withMetricsZip, accessMode: .read)
        XCTAssertNil(withMetricsArchive["band-metrics.sqlite"])
        XCTAssertNotNil(withMetricsArchive["diagnostics-context.json"])
        let withMetricsManifest = try decoder.decode(
            PersistenceDiagnostics.Manifest.self,
            from: try extractEntryData(withMetricsArchive["manifest.json"], archive: withMetricsArchive)
        )
        XCTAssertNil(withMetricsManifest.deviceIdentity)

        let plistData = try extractEntryData(withMetricsArchive["persisted-records.plist"], archive: withMetricsArchive)
        let plistText = String(decoding: plistData, as: UTF8.self)
        XCTAssertFalse(plistText.contains("SECRET-BAND-UUID"))
        XCTAssertFalse(plistText.contains("Owner Secret Strap"))
        XCTAssertFalse(plistText.contains("SN-999999"))
        XCTAssertTrue(PersistenceDiagnostics.anonymizedExclusions.contains("strap.band.preferred.name.v1"))
        let anonymizedContext = try decoder.decode(
            PersistenceDiagnostics.SkipAndAvailabilitySummary.self,
            from: try extractEntryData(withMetricsArchive["diagnostics-context.json"], archive: withMetricsArchive)
        )
        XCTAssertTrue(anonymizedContext.anonymized)
        XCTAssertTrue(anonymizedContext.bandMetricsDatabasePresent)

        // The raw SQLite snapshot remains available for a diagnostics export
        // without anonymization, but is never added to the full backup format.
        let rawZip = try PersistenceDiagnostics.write(
            support: root, documents: root, preferences: [:], destinationDirectory: root
        )
        defer { try? fm.removeItem(at: rawZip) }
        XCTAssertNotNil(try Archive(url: rawZip, accessMode: .read)["band-metrics.sqlite"])

        let backupZip = try PersistenceDiagnostics.write(
            support: root,
            documents: root,
            preferences: [BandMetricsStorage.daysKey: Data("[]".utf8)],
            fullBackup: true
        )
        defer { try? fm.removeItem(at: backupZip) }
        let backupArchive = try Archive(url: backupZip, accessMode: .read)
        XCTAssertNil(backupArchive["band-metrics.sqlite"])
        XCTAssertNil(backupArchive["diagnostics-context.json"])
        let preview = try StrapBackup.inspect(backupZip)
        StrapBackup.discard(preview)
    }

    private func extractEntryData(_ entry: Entry?, archive: Archive) throws -> Data {
        let entry = try XCTUnwrap(entry)
        var data = Data()
        _ = try archive.extract(entry) { data.append($0) }
        return data
    }
}

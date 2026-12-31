import XCTest
import ZIPFoundation
@testable import Strap

/// Batch 3: streaming plist restore, automatic-snapshot restore, validation
/// before activation, recovery of interrupted restores, and full
/// backup-to-restore round trips.
final class RestoreRoundTripTests: XCTestCase {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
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

    private func collect(_ url: URL) throws -> (values: [String: Any], maxChunk: Int, chunks: Int) {
        var values: [String: Any] = [:]
        var current: (String, Data)?
        var maxChunk = 0, chunks = 0
        var visitor = PreferencePlistReader.Visitor()
        visitor.begin = { current = ($0, Data()) }
        visitor.chunk = { current?.1.append($0); maxChunk = max(maxChunk, $0.count); chunks += 1 }
        visitor.end = { _ in if let c = current { values[c.0] = c.1 }; current = nil }
        visitor.value = { values[$0] = $1 }
        try PreferencePlistReader.visit(url, isAllowed: { _ in true }, visitor)
        return (values, maxChunk, chunks)
    }

    // MARK: Reader

    func testReaderMatchesPropertyListSerializationForBinaryAndXMLWithoutWholeFileParse() throws {
        let root = try makeRoot()
        let big = Data((0..<(3 * 1024 * 1024 + 5)).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        let object: [String: Any] = [
            "strap.days.v1": big, "strap.settings.v1": Data(),
            "strap.preferences.useMetric": true, "strap.journalReminderMinutes": 480,
            "strap.journal.hiddenQuestions": ["a&b", "é"], "strap.live.sessions.v1": ["x": [1, 2.5, false]],
            "strap.wake.alarm.schedule.v1": Date(timeIntervalSince1970: 1_700_000_000)
        ]
        for format in [PropertyListSerialization.PropertyListFormat.binary, .xml] {
            let url = root.appendingPathComponent("p-\(format.rawValue).plist")
            try PropertyListSerialization.data(fromPropertyList: object, format: format, options: 0).write(to: url)
            let read = try collect(url)
            XCTAssertEqual(read.values["strap.days.v1"] as? Data, big)
            XCTAssertEqual(read.values["strap.settings.v1"] as? Data, Data())
            XCTAssertEqual(read.values["strap.preferences.useMetric"] as? Bool, true)
            XCTAssertEqual(read.values["strap.journalReminderMinutes"] as? Int, 480)
            XCTAssertEqual(read.values["strap.journal.hiddenQuestions"] as? [String], ["a&b", "é"])
            XCTAssertEqual(read.values["strap.wake.alarm.schedule.v1"] as? Date, Date(timeIntervalSince1970: 1_700_000_000))
            XCTAssertGreaterThan(read.chunks, 1, "Large data must arrive in pieces")
            XCTAssertLessThanOrEqual(read.maxChunk, 1024 * 1024)
        }
    }

    func testReaderAcceptsStreamedWriterOutput() throws {
        let root = try makeRoot()
        let url = root.appendingPathComponent("w.plist")
        let data = Data(repeating: 0x5A, count: 1_000_003)
        let writer = try StreamingPreferencePlistWriter(url: url)
        try writer.write(key: "strap.days.v1", value: data)
        try writer.write(key: "strap.preferences.useMetric", value: true)
        try writer.finish()
        XCTAssertEqual(try collect(url).values["strap.days.v1"] as? Data, data)
    }

    func testReaderRejectsUnknownDuplicateMalformedAndTruncatedInput() throws {
        let root = try makeRoot()
        let header = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict>"
        func write(_ body: String, name: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try Data((header + body + "</dict></plist>").utf8).write(to: url)
            return url
        }
        var visitor = PreferencePlistReader.Visitor()
        visitor.value = { _, _ in }
        visitor.begin = { _ in }
        let allowed: (String) -> Bool = PersistenceDiagnostics.permittedKey
        XCTAssertThrowsError(try PreferencePlistReader.visit(
            try write("<key>strap.auth.token</key><string>x</string>", name: "unknown.plist"), isAllowed: allowed, visitor))
        XCTAssertThrowsError(try PreferencePlistReader.visit(
            try write("<key>strap.preferences.useMetric</key><true/><key>strap.preferences.useMetric</key><false/>", name: "dup.plist"),
            isAllowed: allowed, visitor))
        XCTAssertThrowsError(try PreferencePlistReader.visit(
            try write("<key>strap.days.v1</key><data>@@@@</data>", name: "bad.plist"), isAllowed: allowed, visitor))
        let binary = try PropertyListSerialization.data(fromPropertyList: ["strap.preferences.useMetric": true], format: .binary, options: 0)
        let cut = root.appendingPathComponent("cut.plist")
        try binary.prefix(binary.count - 10).write(to: cut)
        XCTAssertThrowsError(try PreferencePlistReader.visit(cut, isAllowed: allowed, visitor))
        let arrayRoot = root.appendingPathComponent("array.plist")
        try PropertyListSerialization.data(fromPropertyList: [1, 2], format: .binary, options: 0).write(to: arrayRoot)
        XCTAssertThrowsError(try PreferencePlistReader.visit(arrayRoot, isAllowed: allowed, visitor))
    }

    // MARK: Round trips

    private struct Fixture {
        let root: URL, source: URL, documents: URL, preferences: [String: Any], rows: [V18Sample], capture: Data
    }

    private func makeFixture() throws -> Fixture {
        let root = try makeRoot()
        let source = root.appendingPathComponent("source")
        let documents = root.appendingPathComponent("documents")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: documents.appendingPathComponent("captures"), withIntermediateDirectories: true)
        let rows = [sample(100), sample(200), sample(300)]
        let database = try HistoryDatabase(url: source.appendingPathComponent("strap-history-v18.sqlite"))
        try database.commit(rows)
        let capture = Data("{\"fixture\":true}\n".utf8)
        let captureURL = documents.appendingPathComponent("captures/fixture.jsonl")
        try capture.write(to: captureURL)
        // Independent full historic attestation at synthetic file creation;
        // the restore no longer creates ownership by hashing a legacy file.
        let verified = try HistoryDatabase.verifiedPrefixSnapshot(of: captureURL,
            expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: Int64(capture.count))
        try database.checkpointCaptureFileMetadata(filename: "fixture.jsonl", source: "fixture-source",
            fileSize: verified.fileSize, modifiedUnix: 100, prefixBytes: verified.prefixBytes,
            prefixSha256: verified.prefixSha256, status: "closed", priorPrefixVerified: true)
        let preferences: [String: Any] = ["strap.settings.v1": Data("{\"a\":1}".utf8), "strap.preferences.useMetric": true]
        return Fixture(root: root, source: source, documents: documents, preferences: preferences, rows: rows, capture: capture)
    }

    private func freshDefaults() throws -> UserDefaults {
        let suite = "RestoreRoundTripTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func assertRestored(_ f: Fixture, support: URL, documents: URL, defaults: UserDefaults,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        let restored = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
        XCTAssertEqual(try restored.samples(from: 0, through: 400), f.rows, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: documents.appendingPathComponent("captures/fixture.jsonl")), f.capture, file: file, line: line)
        let owner = try XCTUnwrap(restored.captureInventoryEntry(filename: "fixture.jsonl"), file: file, line: line)
        XCTAssertEqual(owner.source, "fixture-source", file: file, line: line)
        XCTAssertEqual(owner.prefixBytes, Int64(f.capture.count), file: file, line: line)
        XCTAssertEqual(owner.prefixSha256, PersistenceDiagnostics.digest(f.capture), file: file, line: line)
        XCTAssertEqual(defaults.data(forKey: "strap.settings.v1"), Data("{\"a\":1}".utf8), file: file, line: line)
        XCTAssertEqual(defaults.object(forKey: "strap.preferences.useMetric") as? Bool, true, file: file, line: line)
    }

    private func publish(_ f: Fixture, repository: ChunkedBackupRepository, now: Date) throws {
        _ = try PersistenceDiagnostics.write(support: f.source, documents: f.documents, preferencesProvider: { f.preferences },
            destinationDirectory: f.root, fullBackup: true,
            packager: { folder, manifest in
                try DailyLocalBackup.publishSnapshot(folder: folder, manifest: manifest, repository: repository, now: now)
            })
    }

    func testZIPBackupRoundTripWithStreamedPlist() throws {
        let f = try makeFixture()
        let backup = try PersistenceDiagnostics.write(support: f.source, documents: f.documents, preferences: f.preferences,
                                                      destinationDirectory: f.root, fullBackup: true)
        let preview = try StrapBackup.inspect(backup)
        let target = f.root.appendingPathComponent("fresh"), targetDocs = f.root.appendingPathComponent("fresh-docs")
        let defaults = try freshDefaults()
        try StrapBackup.stage(preview, support: target)
        try StrapBackup.activatePending(support: target, documents: targetDocs, defaults: defaults)
        try assertRestored(f, support: target, documents: targetDocs, defaults: defaults)
    }

    func testLegacyBinaryPlistBackupStillRestores() throws {
        let f = try makeFixture()
        let backup = try PersistenceDiagnostics.write(support: f.source, documents: f.documents, preferences: f.preferences,
                                                      destinationDirectory: f.root, fullBackup: true)
        let preview = try StrapBackup.inspect(backup)
        // Rewrite as the binary plist older app versions produced, fixing the manifest checksum.
        let plistURL = preview.folder.appendingPathComponent("persisted-records.plist")
        let binary = try PropertyListSerialization.data(fromPropertyList: f.preferences, format: .binary, options: 0)
        try binary.write(to: plistURL)
        let record = try PersistenceDiagnostics.fileRecord(plistURL, relativePath: "persisted-records.plist")
        let manifestURL = preview.folder.appendingPathComponent("manifest.json")
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        var files = try XCTUnwrap(manifest["files"] as? [[String: Any]])
        let index = try XCTUnwrap(files.firstIndex { $0["path"] as? String == "persisted-records.plist" })
        files[index]["bytes"] = record.bytes
        files[index]["sha256"] = record.sha256
        manifest["files"] = files
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        let revalidated = try StrapBackup.validate(preview.folder)
        XCTAssertEqual(try Data(contentsOf: plistURL).prefix(8), Data("bplist00".utf8))
        let target = f.root.appendingPathComponent("fresh"), targetDocs = f.root.appendingPathComponent("fresh-docs")
        let defaults = try freshDefaults()
        try StrapBackup.stage(revalidated, support: target)
        try StrapBackup.activatePending(support: target, documents: targetDocs, defaults: defaults)
        try assertRestored(f, support: target, documents: targetDocs, defaults: defaults)
    }

    func testAutomaticSnapshotRestoresThroughExistingStagedWorkflow() throws {
        let f = try makeFixture()
        let support = f.root.appendingPathComponent("app-support")
        let repository = DailyLocalBackup.repository(in: support.appendingPathComponent("daily-backups"))
        try publish(f, repository: repository, now: Date())
        let preview = try StrapBackup.inspectLatestAutomatic(support: support)
        XCTAssertEqual(preview.manifest.database?.rows, 3)
        let target = f.root.appendingPathComponent("fresh"), targetDocs = f.root.appendingPathComponent("fresh-docs")
        let defaults = try freshDefaults()
        try StrapBackup.stage(preview, support: target)
        try StrapBackup.activatePending(support: target, documents: targetDocs, defaults: defaults)
        try assertRestored(f, support: target, documents: targetDocs, defaults: defaults)
        // Source snapshot is untouched and still verifies.
        XCTAssertNoThrow(try repository.verify(try XCTUnwrap(repository.snapshots().first).id))
    }

    func testMissingCorruptAndTamperedSnapshotsAreRejectedBeforeActivation() throws {
        let f = try makeFixture()
        let support = f.root.appendingPathComponent("app-support")
        let repository = DailyLocalBackup.repository(in: support.appendingPathComponent("daily-backups"))
        try publish(f, repository: repository, now: Date())
        let manifest = try XCTUnwrap(repository.manifestFilesNewestFirst().first)
        let chunks = (FileManager.default.enumerator(at: repository.root.appendingPathComponent("chunks"),
                                                      includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.lastPathComponent.count == 64 }
        let victim = try XCTUnwrap(chunks.first)
        let original = try Data(contentsOf: victim)
        // Corrupted chunk.
        var damaged = original; damaged[damaged.count - 1] ^= 0xFF
        try damaged.write(to: victim)
        XCTAssertThrowsError(try StrapBackup.inspectSnapshot(manifest))
        // Missing chunk.
        try FileManager.default.removeItem(at: victim)
        XCTAssertThrowsError(try StrapBackup.inspectSnapshot(manifest))
        try original.write(to: victim)
        XCTAssertNoThrow(try StrapBackup.inspectSnapshot(manifest))
        // Unsafe path in the snapshot manifest.
        let text = try String(contentsOf: manifest, encoding: .utf8)
        try text.replacingOccurrences(of: "\"manifest.json\"", with: "\"../escape.json\"").write(to: manifest, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try StrapBackup.inspectSnapshot(manifest))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("escape.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("app-support/escape.json").path))
    }

    func testLatestAutomaticSkipsDamagedNewestSnapshot() throws {
        let f = try makeFixture()
        let support = f.root.appendingPathComponent("app-support")
        let repository = DailyLocalBackup.repository(in: support.appendingPathComponent("daily-backups"))
        try publish(f, repository: repository, now: Date(timeIntervalSinceNow: -3600))
        try publish(f, repository: repository, now: Date())
        let newest = try XCTUnwrap(repository.manifestFilesNewestFirst().first)
        try Data("not json".utf8).write(to: newest)
        let preview = try StrapBackup.inspectLatestAutomatic(support: support)
        XCTAssertEqual(preview.manifest.database?.rows, 3)
        for url in repository.manifestFilesNewestFirst() { try Data("bad".utf8).write(to: url) }
        XCTAssertThrowsError(try StrapBackup.inspectLatestAutomatic(support: support))
    }

    // MARK: Recovery

    func testUnverifiedLegacyStageAndSiblingAreHeldWithoutRestartMutation() throws {
        let root = try makeRoot()
        let pending = root.appendingPathComponent("restore-pending")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        let invalid = Data("{}".utf8)
        try invalid.write(to: pending.appendingPathComponent("manifest.json"))
        let stale = root.appendingPathComponent("restore-staging-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        let sibling = Data("unverified retained staging bytes".utf8)
        try sibling.write(to: stale.appendingPathComponent("retained.raw"))
        let defaults = try freshDefaults()
        for _ in 0..<2 {
            XCTAssertThrowsError(try StrapBackup.activatePending(support: root, documents: root, defaults: defaults)) {
                XCTAssertTrue($0 is StrapBackup.RestoreHold)
                XCTAssertTrue($0.localizedDescription.contains("Restore held"))
            }
            XCTAssertEqual(try Data(contentsOf: pending.appendingPathComponent("manifest.json")), invalid)
            XCTAssertEqual(try Data(contentsOf: stale.appendingPathComponent("retained.raw")), sibling)
            XCTAssertFalse((try FileManager.default.contentsOfDirectory(atPath: root.path)).contains { $0.hasPrefix("restore-rejected-") })
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("strap-history-v18.sqlite").path))
            XCTAssertNil(defaults.object(forKey: "strap.settings.v1"))
        }
    }

    func testRestoreDoesNotOverwriteExistingPreferencesAndReplayIsIdempotent() throws {
        let f = try makeFixture()
        let backup = try PersistenceDiagnostics.write(support: f.source, documents: f.documents, preferences: f.preferences,
                                                      destinationDirectory: f.root, fullBackup: true)
        let target = f.root.appendingPathComponent("fresh"), targetDocs = f.root.appendingPathComponent("fresh-docs")
        let defaults = try freshDefaults()
        defaults.set(false, forKey: "strap.preferences.useMetric")
        try StrapBackup.stage(try StrapBackup.inspect(backup), support: target)
        try StrapBackup.activatePending(support: target, documents: targetDocs, defaults: defaults)
        XCTAssertEqual(defaults.object(forKey: "strap.preferences.useMetric") as? Bool, false)
        XCTAssertEqual(defaults.data(forKey: "strap.settings.v1"), Data("{\"a\":1}".utf8))
        try StrapBackup.activatePending(support: target, documents: targetDocs, defaults: defaults)
        let restored = try HistoryDatabase(url: target.appendingPathComponent("strap-history-v18.sqlite"))
        XCTAssertEqual(try restored.samples(from: 0, through: 400), f.rows)
    }

    // MARK: Anonymization

    func testAnonymizedExportExcludesRealIdentifierKeysAndIdentityEvidence() throws {
        XCTAssertTrue(PersistenceDiagnostics.anonymizedExclusions.contains(DeviceIdentityEvidence.preferredBandIDKey))
        XCTAssertTrue(PersistenceDiagnostics.anonymizedExclusions.contains("strap.band.cached_serial_number"))
        let defaults = try freshDefaults()
        defaults.set("band-secret", forKey: DeviceIdentityEvidence.preferredBandIDKey)
        let root = try makeRoot()
        let url = root.appendingPathComponent("p.plist")
        let anonymous = try PersistenceDiagnostics.writePreferenceSnapshot(
            source: .defaults(defaults, excluding: PersistenceDiagnostics.anonymizedExclusions),
            support: root, to: url, defaults: defaults, checkCancellation: {})
        XCTAssertNil(anonymous.identifier, "Anonymized diagnostics must not fall back to defaults for identity")
        let normal = try PersistenceDiagnostics.writePreferenceSnapshot(
            source: .defaults(defaults), support: root, to: url, defaults: defaults, checkCancellation: {})
        XCTAssertEqual(normal.identifier, "band-secret")
    }

    // MARK: Batch 4: encrypted restore and staging without a second copy

    func testEncryptedSnapshotRestoresWithRecoveryKeyOnAFreshKeychain() throws {
        let f = try makeFixture()
        let support = f.root.appendingPathComponent("app-support")
        let directory = support.appendingPathComponent("daily-backups")
        let store = InMemoryBackupKeyStore()
        let plain = DailyLocalBackup.repository(in: directory, keyStore: store)
        let recovery = try BackupEncryptionManager(store: store, recoveryWorkflowAvailable: true).enable(repository: plain)
        let repository = DailyLocalBackup.repository(in: directory, keyStore: store)
        XCTAssertNotNil(repository.keys)
        try publish(f, repository: repository, now: Date())
        let manifest = try XCTUnwrap(repository.manifestFilesNewestFirst().first)

        // New phone: no Keychain entry, so the encrypted snapshot asks for the key.
        let fresh = InMemoryBackupKeyStore()
        XCTAssertThrowsError(try StrapBackup.inspectSnapshot(manifest, keyStore: fresh)) { XCTAssertTrue($0 is BackupKeyRequired) }
        XCTAssertThrowsError(try StrapBackup.inspectSnapshot(manifest, recoveryKey: BackupRecoveryKey.generate().displayString, keyStore: fresh))
        XCTAssertNil(fresh.key)
        let preview = try StrapBackup.inspectSnapshot(manifest, recoveryKey: recovery, keyStore: fresh)
        XCTAssertNotNil(fresh.key)
        let target = f.root.appendingPathComponent("fresh"), targetDocs = f.root.appendingPathComponent("fresh-docs")
        let defaults = try freshDefaults()
        try StrapBackup.stage(preview, support: target)
        try StrapBackup.activatePending(support: target, documents: targetDocs, defaults: defaults)
        try assertRestored(f, support: target, documents: targetDocs, defaults: defaults)
        // Later previews work from the re-saved key alone.
        XCTAssertNoThrow(try StrapBackup.inspectSnapshot(manifest, keyStore: fresh))
    }

    func testStagingMovesDisposablePreviewButCopiesUserOwnedFolders() throws {
        let f = try makeFixture()
        let backup = try PersistenceDiagnostics.write(support: f.source, documents: f.documents, preferences: f.preferences,
                                                      destinationDirectory: f.root, fullBackup: true)
        let preview = try StrapBackup.inspect(backup)
        XCTAssertTrue(preview.isDisposable)
        // A preview of a folder this module did not create is never consumed.
        let borrowed = try StrapBackup.validate(preview.folder)
        XCTAssertFalse(borrowed.isDisposable)
        let copyTarget = f.root.appendingPathComponent("copy-target")
        try StrapBackup.stage(borrowed, support: copyTarget)
        XCTAssertTrue(FileManager.default.fileExists(atPath: preview.folder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copyTarget.appendingPathComponent("restore-pending-v1/manifest.json").path))
        // A disposable preview is renamed into place: no second full copy remains.
        let moveTarget = f.root.appendingPathComponent("move-target")
        try StrapBackup.stage(preview, support: moveTarget)
        XCTAssertFalse(FileManager.default.fileExists(atPath: preview.folder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: moveTarget.appendingPathComponent("restore-pending-v1/manifest.json").path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: moveTarget.path)
        XCTAssertEqual(leftovers, ["restore-pending-v1"])
        // The moved tree still activates with full rollback-capable validation.
        let defaults = try freshDefaults()
        try StrapBackup.activatePending(support: moveTarget, documents: f.root.appendingPathComponent("move-docs"), defaults: defaults)
        try assertRestored(f, support: moveTarget, documents: f.root.appendingPathComponent("move-docs"), defaults: defaults)
    }

    func testPendingRestoreIsNeverOverwrittenByAMovedPreview() throws {
        let f = try makeFixture()
        let backup = try PersistenceDiagnostics.write(support: f.source, documents: f.documents, preferences: f.preferences,
                                                      destinationDirectory: f.root, fullBackup: true)
        let target = f.root.appendingPathComponent("busy")
        try StrapBackup.stage(try StrapBackup.inspect(backup), support: target)
        let second = try StrapBackup.inspect(backup)
        XCTAssertThrowsError(try StrapBackup.stage(second, support: target))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.folder.path), "rejected preview is left intact")
    }
}

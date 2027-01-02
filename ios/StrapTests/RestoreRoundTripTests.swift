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
        try capture.write(to: documents.appendingPathComponent("captures/fixture.jsonl"))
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

    func testStagedBackupThatFailsValidationIsSetAsideAndStartupContinues() throws {
        let root = try makeRoot()
        let pending = root.appendingPathComponent("restore-pending")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: pending.appendingPathComponent("manifest.json"))
        let stale = root.appendingPathComponent("restore-staging-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        let defaults = try freshDefaults()
        XCTAssertThrowsError(try StrapBackup.activatePending(support: root, documents: root, defaults: defaults))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path), "Interrupted staging copy must be removed")
        XCTAssertTrue((try FileManager.default.contentsOfDirectory(atPath: root.path)).contains { $0.hasPrefix("restore-rejected-") })
        XCTAssertNoThrow(try StrapBackup.activatePending(support: root, documents: root, defaults: defaults))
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


    func testPortableRestorePreservesBundledWhoopLegacyFallbackAndMeasuredCaptureOwnership() throws {
        let root = try makeRoot()
        let fm = FileManager.default
        let source = root.appendingPathComponent("mixed-source", isDirectory: true)
        let sourceDocs = root.appendingPathComponent("mixed-source-docs", isDirectory: true)
        let captures = sourceDocs.appendingPathComponent("captures", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: captures, withIntermediateDirectories: true)
        let sourceDefaults = try freshDefaults()
        let bundleKey = WhoopCSVImport.bundleKey
        let cycles = "physiological_cycles"
        let sleeps = "sleeps"
        let cycleKey = "strap.whoop.import." + cycles + ".v1"
        let sleepKey = "strap.whoop.import." + sleeps + ".v1"
        let allKeys = [bundleKey, BandMetricsStorage.daysKey]
            + WhoopCSVImport.sourceCategories.map { "strap.whoop.import." + $0 + ".v1" }
        XCTAssertTrue(allKeys.allSatisfy(PersistenceDiagnostics.permittedKey))
        XCTAssertTrue(allKeys.allSatisfy { sourceDefaults.object(forKey: $0) == nil })
        let bundledDay = "2026-10-02", staleOnlyDay = "2026-10-03"
        let fallbackSleepDay = "2026-10-04", measuredDay = "2026-12-10"
        let sentinelDay = "2026-09-01", sentinelSleepDay = "2026-09-02"

        // Genuine supported synthetic partial-cycle CSV import, not a local
        // band measurement or invented baseline. Legacy category values
        // intentionally disagree with the bundle and cover a different day.
        let csv = root.appendingPathComponent("physiological_cycles.csv")
        let header = "Cycle start time,Recovery score %,Day Strain,Resting heart rate (bpm)\n"
        try Data((header + "2026-10-02 12:00:00,52,7.5,57\n").utf8).write(to: csv)
        let plan = try WhoopImportBatch.prepare(csv, defaults: sourceDefaults)
        XCTAssertEqual(plan.added, 1)
        XCTAssertTrue(plan.biometricRows.isEmpty)
        try plan.commit(defaults: sourceDefaults)
        let bundleBytes = try XCTUnwrap(sourceDefaults.data(forKey: bundleKey))
        let bundled = try XCTUnwrap(try WhoopCSVImport.loadSources(defaults: sourceDefaults)[cycles])
        XCTAssertEqual(bundled.count, 1)
        let stale = try WhoopCSVImport.parseSupplemental(
            Data((header + "2026-10-02 12:00:00,12,1,45\n2026-10-03 12:00:00,15,2,49\n").utf8),
            source: cycles)
        XCTAssertEqual(stale.count, 2)
        let sleepHeader = "Wake onset,Asleep duration (min),Nap\n"
        let legacySleep = try WhoopCSVImport.parseSupplemental(
            Data((sleepHeader + "2026-10-04 06:00:00,360,false\n").utf8), source: sleeps)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let staleBytes = try encoder.encode(stale)
        let sleepBytes = try encoder.encode(legacySleep)
        sourceDefaults.set(staleBytes, forKey: cycleKey)
        sourceDefaults.set(sleepBytes, forKey: sleepKey)
        let sourceRecords = try WhoopCSVImport.loadSources(defaults: sourceDefaults)
        XCTAssertEqual(sourceRecords, [cycles: bundled, sleeps: legacySleep])
        XCTAssertEqual(sourceRecords[sleeps]?.count, 1)
        XCTAssertEqual(sourceRecords[cycles]?.count, 1)

        // Separately authored local measured-history stands-in and a real
        // complete capture-byte/source checkpoint. No physical row, decoder
        // replay, BLE traffic or actual personal import is performed.
        let measured = DayMetrics(dateKey: measuredDay, state: "fixture-measured",
            restingHR: 63, lnRMSSD: log(42.0), hrvWindowSeconds: 300, sleepHours: 7.5,
            sleepStartUnix: nil, sleepEndUnix: nil, strain: 9.25, steps: 1200,
            sleepDurationReliable: true)
        let unix = 1_796_904_000
        let raw = sample(unix, hr: 72)
        let captureName = "synthetic-current.jsonl"
        let captureOwner = "synthetic-current-owner"
        let capture = Data("{\"fixture\":\"current-capture-bytes\"}\n".utf8)
        let file = captures.appendingPathComponent(captureName)
        try capture.write(to: file)
        let captureDigest = PersistenceDiagnostics.digest(capture)
        let proof: BackupCaptureVerification
        do {
            let database = try HistoryDatabase(url: source.appendingPathComponent("strap-history-v18.sqlite"))
            try database.commit([raw])
            try database.registerCaptureSource(filename: captureName, source: captureOwner)
            let prefix = try HistoryDatabase.verifiedPrefixSnapshot(of: file, expectedPriorBytes: 0,
                expectedPriorSha256: nil, targetPrefixBytes: Int64(capture.count))
            XCTAssertEqual(prefix.prefixSha256, captureDigest)
            let modified = try XCTUnwrap(try fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
            try database.checkpointCaptureFileMetadata(filename: captureName, source: captureOwner,
                fileSize: prefix.fileSize, modifiedUnix: modified.timeIntervalSince1970,
                prefixBytes: prefix.prefixBytes, prefixSha256: prefix.prefixSha256,
                status: "closed", priorPrefixVerified: true)
            proof = try BackupCaptureVerification.prepare(directory: captures, database: database, registry: [:])
            XCTAssertEqual(proof.knownRequiredCaptureBytes, UInt64(capture.count))
        }
        try BandMetricsStorage.save(SavedBandMetrics(days: [measured], summary: nil,
            sleepAnalysis: nil, estimatedSleepPerformance: nil), support: source, defaults: sourceDefaults)
        let sourceMetrics = try XCTUnwrap(BandMetricsStorage.rawPreferences(support: source))
        let daysBytes = try XCTUnwrap(sourceMetrics[BandMetricsStorage.daysKey])
        XCTAssertEqual(try JSONDecoder().decode([DayMetrics].self, from: daysBytes), [measured])

        // Actual existing portableFresh shared full writer and verified local
        // archive. This fixture is small and uses ordinary P0-supported paths;
        // it makes no compressed-vault or external-provider claim.
        let prepared = try PortableChunkedBackup.start(support: source, documents: sourceDocs,
            backupProof: proof, defaults: sourceDefaults, destinationDirectory: root)
        XCTAssertFalse(prepared.isMultipart)
        let archive = prepared.url
        let archiveRecord = try PersistenceDiagnostics.fileRecord(archive, relativePath: "synthetic.zip")
        XCTAssertTrue(prepared.matchesArchive(archiveRecord))

        func restore(_ support: URL, documents: URL, defaults: UserDefaults) throws {
            let preview = try StrapBackup.inspect(archive)
            defer { StrapBackup.discard(preview) }
            XCTAssertEqual(preview.manifest.database?.rows, 1)
            let plist = try collect(preview.folder.appendingPathComponent("persisted-records.plist")).values
            XCTAssertEqual(plist[bundleKey] as? Data, bundleBytes)
            XCTAssertEqual(plist[cycleKey] as? Data, staleBytes)
            XCTAssertEqual(plist[sleepKey] as? Data, sleepBytes)
            XCTAssertEqual(plist[BandMetricsStorage.daysKey] as? Data, daysBytes)
            let record = try XCTUnwrap(preview.manifest.files.first { $0.path == "captures/" + captureName })
            XCTAssertEqual(record.sha256, captureDigest)
            XCTAssertEqual(record.bytes, capture.count)
            try StrapBackup.stage(preview, support: support)
            try StrapBackup.activatePending(support: support, documents: documents, defaults: defaults)
        }

        func assertMeasuredAndCapture(support: URL, documents: URL, defaults: UserDefaults) throws -> [DayMetrics] {
            let localBytes = try XCTUnwrap(defaults.data(forKey: BandMetricsStorage.daysKey))
            XCTAssertEqual(localBytes, daysBytes)
            let local = try JSONDecoder().decode([DayMetrics].self, from: localBytes)
            XCTAssertEqual(local, [measured])
            let history = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"),
                readOnly: true)
            XCTAssertEqual(try history.samples(from: 0, through: unix + 1), [raw])
            XCTAssertEqual(try Data(contentsOf: documents.appendingPathComponent("captures/" + captureName)), capture)
            let entry = try XCTUnwrap(history.captureInventoryEntry(filename: captureName))
            XCTAssertEqual(entry.source, captureOwner)
            XCTAssertEqual(entry.sourceConfidence, "explicit_runtime")
            XCTAssertEqual(entry.fileSize, Int64(capture.count))
            XCTAssertEqual(entry.prefixBytes, Int64(capture.count))
            XCTAssertEqual(entry.prefixSha256, captureDigest)
            return local
        }

        let clean = root.appendingPathComponent("mixed-clean")
        let cleanDocs = root.appendingPathComponent("mixed-clean-docs")
        let cleanDefaults = try freshDefaults()
        XCTAssertFalse(fm.fileExists(atPath: clean.path))
        XCTAssertFalse(fm.fileExists(atPath: cleanDocs.path))
        XCTAssertTrue(allKeys.allSatisfy { cleanDefaults.object(forKey: $0) == nil })
        for _ in 0..<2 {
            try restore(clean, documents: cleanDocs, defaults: cleanDefaults)
            XCTAssertEqual(cleanDefaults.data(forKey: bundleKey), bundleBytes)
            XCTAssertEqual(cleanDefaults.data(forKey: cycleKey), staleBytes) // retained, not authoritative
            XCTAssertEqual(cleanDefaults.data(forKey: sleepKey), sleepBytes)
            let restoredSources = try WhoopCSVImport.loadSources(defaults: cleanDefaults)
            XCTAssertEqual(restoredSources, sourceRecords)
            let imported = WhoopImportedHistory.make(restoredSources)
            XCTAssertEqual(Set(imported.keys), Set([bundledDay, fallbackSleepDay]))
            XCTAssertEqual(imported[bundledDay]?.recovery, 52)
            XCTAssertEqual(imported[bundledDay]?.restingHR, 57)
            XCTAssertNil(imported[bundledDay]?.hrvMS)
            XCTAssertNil(imported[staleOnlyDay])
            XCTAssertEqual(imported[fallbackSleepDay]?.sleepHours, 6)
            let local = try assertMeasuredAndCapture(support: clean, documents: cleanDocs, defaults: cleanDefaults)
            let display = DashboardHistoryMemoizer().days(revision: .init(local: 1, imported: 1),
                local: local, imported: imported)
            XCTAssertEqual(display.map(\.dateKey), [bundledDay, fallbackSleepDay, measuredDay])
            XCTAssertTrue(display.prefix(2).allSatisfy { $0.state == "whoop-imported" && $0.hrvWindowSeconds == 0 })
            XCTAssertEqual(display.last, measured)
        }

        // A separate populated destination owns its complete bundle and
        // legacy sleeps key. Independently absent legacy cycles may restore,
        // but the destination bundle's present category still takes priority.
        let populated = root.appendingPathComponent("mixed-populated")
        let populatedDocs = root.appendingPathComponent("mixed-populated-docs")
        let populatedDefaults = try freshDefaults()
        XCTAssertTrue(allKeys.allSatisfy { populatedDefaults.object(forKey: $0) == nil })
        let sentinelCycle = try WhoopCSVImport.parseSupplemental(
            Data((header + "2026-09-01 12:00:00,31,4,59\n").utf8), source: cycles)
        let sentinelSleep = try WhoopCSVImport.parseSupplemental(
            Data((sleepHeader + "2026-09-02 06:00:00,330,false\n").utf8), source: sleeps)
        try WhoopCSVImport.saveSources([cycles: sentinelCycle], defaults: populatedDefaults)
        let sentinelBundle = try XCTUnwrap(populatedDefaults.data(forKey: bundleKey))
        let sentinelSleepBytes = try encoder.encode(sentinelSleep)
        populatedDefaults.set(sentinelSleepBytes, forKey: sleepKey)
        XCTAssertNotEqual(sentinelBundle, bundleBytes)
        XCTAssertNotEqual(sentinelSleepBytes, sleepBytes)
        for _ in 0..<2 {
            try restore(populated, documents: populatedDocs, defaults: populatedDefaults)
            XCTAssertEqual(populatedDefaults.data(forKey: bundleKey), sentinelBundle)
            XCTAssertEqual(populatedDefaults.data(forKey: sleepKey), sentinelSleepBytes)
            XCTAssertEqual(populatedDefaults.data(forKey: cycleKey), staleBytes)
            let restoredSources = try WhoopCSVImport.loadSources(defaults: populatedDefaults)
            XCTAssertEqual(restoredSources, [cycles: sentinelCycle, sleeps: sentinelSleep])
            let imported = WhoopImportedHistory.make(restoredSources)
            XCTAssertEqual(Set(imported.keys), Set([sentinelDay, sentinelSleepDay]))
            XCTAssertNil(imported[bundledDay])
            XCTAssertNil(imported[fallbackSleepDay])
            XCTAssertNil(imported[staleOnlyDay])
            let local = try assertMeasuredAndCapture(support: populated, documents: populatedDocs, defaults: populatedDefaults)
            let display = DashboardHistoryMemoizer().days(revision: .init(local: 1, imported: 1),
                local: local, imported: imported)
            XCTAssertEqual(display.map(\.dateKey), [sentinelDay, sentinelSleepDay, measuredDay])
            XCTAssertEqual(display.last, measured)
        }

        XCTAssertEqual(sourceDefaults.data(forKey: bundleKey), bundleBytes)
        XCTAssertEqual(sourceDefaults.data(forKey: cycleKey), staleBytes)
        XCTAssertEqual(sourceDefaults.data(forKey: sleepKey), sleepBytes)
        XCTAssertEqual(try BandMetricsStorage.rawPreferences(support: source), sourceMetrics)
        XCTAssertEqual(try Data(contentsOf: file), capture)
        let sourceHistory = try HistoryDatabase(url: source.appendingPathComponent("strap-history-v18.sqlite"), readOnly: true)
        XCTAssertEqual(try sourceHistory.samples(from: 0, through: unix + 1), [raw])
        XCTAssertEqual(try sourceHistory.attributedSource(forCapture: captureName), captureOwner)
        XCTAssertEqual(try sourceHistory.captureInventoryEntry(filename: captureName)?.prefixSha256, captureDigest)
        let after = try PersistenceDiagnostics.fileRecord(archive, relativePath: "synthetic.zip")
        XCTAssertEqual(after.bytes, archiveRecord.bytes)
        XCTAssertEqual(after.sha256, archiveRecord.sha256)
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

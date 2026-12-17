import XCTest
import SQLite3
import ZIPFoundation
@testable import Strap

/// Batch 2 regressions: bounded-memory preference export, no whole-defaults
/// copies, no direct reads of live SQLite files, and a stable WAL snapshot
/// while another connection keeps writing.
final class BackupMemoryAndSQLiteSafetyTests: XCTestCase {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func exec(_ db: OpaquePointer?, _ sql: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)), file: file, line: line)
    }

    /// Creates the metrics store with raw payloads, as `BandMetricsStorage.save` would.
    private func makeMetrics(_ support: URL, payloads: [String: Data]) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(support.appendingPathComponent(BandMetricsStorage.filename).path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        exec(db, "CREATE TABLE snapshot (key TEXT PRIMARY KEY, payload BLOB NOT NULL)")
        for (key, data) in payloads {
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO snapshot(key,payload) VALUES (?,?)", -1, &statement, nil), SQLITE_OK)
            sqlite3_bind_text(statement, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
            sqlite3_finalize(statement)
        }
    }

    // MARK: Streaming plist

    func testStreamingPlistRoundTripsLargeBlobsAndScalarsForLegacyReaders() throws {
        let root = try makeRoot()
        let url = root.appendingPathComponent("persisted-records.plist")
        let big = Data((0..<(5 * 1024 * 1024 + 7)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let writer = try StreamingPreferencePlistWriter(url: url)
        try writer.write(key: "strap.days.v1", value: big)
        try writer.write(key: "strap.preferences.useMetric", value: true)
        try writer.write(key: "strap.settings.v1", value: Data())
        try writer.write(key: "strap.journalReminderMinutes", value: 480)
        try writer.write(key: "strap.journal.hiddenQuestions", value: ["a&b", "<c>"])
        try writer.finish()
        // The restore path parses with PropertyListSerialization and any format.
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        XCTAssertEqual(plist?["strap.days.v1"] as? Data, big)
        XCTAssertEqual(plist?["strap.settings.v1"] as? Data, Data())
        XCTAssertEqual(plist?["strap.preferences.useMetric"] as? Bool, true)
        XCTAssertEqual(plist?["strap.journalReminderMinutes"] as? Int, 480)
        XCTAssertEqual(plist?["strap.journal.hiddenQuestions"] as? [String], ["a&b", "<c>"])
    }

    func testStreamingPlistHandlesArbitraryPieceBoundaries() throws {
        let root = try makeRoot()
        for size in [0, 1, 2, 3, 4, 5, 191, 192, 193, 1000] {
            let url = root.appendingPathComponent("p\(size).plist")
            let data = Data((0..<size).map { UInt8($0 % 251) })
            let writer = try StreamingPreferencePlistWriter(url: url)
            try writer.beginData(key: "k")
            var offset = 0
            let steps = [1, 2, 5, 7]
            var step = 0
            while offset < data.count {
                let next = min(offset + steps[step % steps.count], data.count)
                try writer.append(data[offset..<next])
                offset = next; step += 1
            }
            try writer.endData()
            try writer.finish()
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
            XCTAssertEqual(plist?["k"] as? Data, data, "size \(size)")
        }
    }

    func testStoredMetricsStreamFromSQLiteAndOverrideLegacyDefaults() throws {
        let support = try makeRoot()
        let days = Data(#"[{"startUnix":100,"endUnix":200}]"#.utf8)
        let summary = Data(#"{"entries":1}"#.utf8)
        try makeMetrics(support, payloads: [BandMetricsStorage.daysKey: days, BandMetricsStorage.summaryKey: summary])
        let url = support.appendingPathComponent("persisted-records.plist")
        let source = PersistenceDiagnostics.PreferenceSource.dictionary([
            BandMetricsStorage.daysKey: Data("[]".utf8),           // stale legacy copy must lose
            BandMetricsStorage.legacySnapshotKey: Data("x".utf8),  // never allowlisted
            "strap.preferences.useMetric": false,
            "strap.auth.token": "secret",
            DeviceIdentityEvidence.preferredBandIDKey: "band-1"
        ])
        let evidence = try PersistenceDiagnostics.writePreferenceSnapshot(
            source: source, support: support, to: url, defaults: .standard, checkCancellation: {})
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        XCTAssertEqual(plist[BandMetricsStorage.daysKey] as? Data, days)
        XCTAssertEqual(plist[BandMetricsStorage.summaryKey] as? Data, summary)
        XCTAssertEqual(plist["strap.preferences.useMetric"] as? Bool, false)
        XCTAssertNil(plist["strap.auth.token"])
        XCTAssertNil(plist[BandMetricsStorage.legacySnapshotKey])
        XCTAssertNil(plist[DeviceIdentityEvidence.preferredBandIDKey])
        XCTAssertEqual(evidence.identifier, "band-1")
        XCTAssertEqual(evidence.records.first { $0.key == BandMetricsStorage.daysKey }?.oldestUnix, 100)
    }

    func testMissingMetricsStoreKeepsLegacyDefaultsAuthoritative() throws {
        let support = try makeRoot()
        let url = support.appendingPathComponent("persisted-records.plist")
        _ = try PersistenceDiagnostics.writePreferenceSnapshot(
            source: .dictionary([BandMetricsStorage.daysKey: Data("[]".utf8)]),
            support: support, to: url, defaults: .standard, checkCancellation: {})
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        XCTAssertEqual(plist[BandMetricsStorage.daysKey] as? Data, Data("[]".utf8))
    }

    // MARK: UserDefaults

    func testDefaultsSourceLoadsOnlyAllowlistedKeysAndNeverTheWholeDomain() throws {
        let suite = "BackupMemoryAndSQLiteSafetyTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data(repeating: 1, count: 4 * 1024 * 1024), forKey: "unrelated.large.blob")
        defaults.set("private", forKey: "strap.auth.token")
        defaults.set(Data("[]".utf8), forKey: BandMetricsStorage.daysKey)
        defaults.set("band", forKey: DeviceIdentityEvidence.preferredBandIDKey)
        let source = PersistenceDiagnostics.PreferenceSource.defaults(defaults)
        XCTAssertFalse(source.keys.contains("unrelated.large.blob"))
        XCTAssertFalse(source.keys.contains("strap.auth.token"))
        XCTAssertTrue(source.keys.contains(BandMetricsStorage.daysKey))
        let excluded = PersistenceDiagnostics.PreferenceSource.defaults(defaults, excluding: [BandMetricsStorage.daysKey])
        XCTAssertFalse(excluded.keys.contains(BandMetricsStorage.daysKey))
        let url = try makeRoot().appendingPathComponent("p.plist")
        _ = try PersistenceDiagnostics.writePreferenceSnapshot(
            source: source, support: url.deletingLastPathComponent(), to: url, defaults: defaults, checkCancellation: {})
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        XCTAssertEqual(Set(plist.keys), [BandMetricsStorage.daysKey])
    }

    // MARK: Memory

    /// Peak sampled footprint while streaming a 96 MB stored payload must stay far
    /// below the payload size (the previous path held it several times over).
    func testLargePreferenceBlobExportStaysWithinBoundedMemory() throws {
        let support = try makeRoot()
        let payloadBytes = 96 * 1024 * 1024
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(support.appendingPathComponent(BandMetricsStorage.filename).path, &db), SQLITE_OK)
        exec(db, "CREATE TABLE snapshot (key TEXT PRIMARY KEY, payload BLOB NOT NULL)")
        exec(db, "INSERT INTO snapshot VALUES ('\(BandMetricsStorage.daysKey)', zeroblob(\(payloadBytes)))")
        sqlite3_close(db)
        let url = support.appendingPathComponent("persisted-records.plist")
        let baseline = HistoryProcessResources.read()?.footprintBytes ?? 0
        var peak = baseline
        let lock = NSLock()
        let stop = DispatchSemaphore(value: 0)
        let sampler = Thread {
            while stop.wait(timeout: .now() + .milliseconds(5)) == .timedOut {
                if let value = HistoryProcessResources.read()?.footprintBytes {
                    lock.lock(); peak = max(peak, value); lock.unlock()
                }
            }
        }
        sampler.start()
        let evidence = try PersistenceDiagnostics.writePreferenceSnapshot(
            source: .dictionary([:]), support: support, to: url, defaults: .standard, checkCancellation: {})
        stop.signal()
        lock.lock(); let growth = peak > baseline ? peak - baseline : 0; lock.unlock()
        XCTAssertTrue(evidence.records.first?.decoding.contains("deferred") == true)
        XCTAssertLessThan(growth, 40 * 1024 * 1024, "Streaming must not scale with payload size")
        XCTAssertGreaterThan(try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize), payloadBytes)
    }

    // MARK: SQLite

    func testLiveSQLiteFilesAreRecordedByStatOnlyAndNeverHashed() throws {
        let root = try makeRoot()
        let source = root.appendingPathComponent("strap-history-v18.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB); INSERT INTO history_sample VALUES(1,x'00');")
        let archive = try PersistenceDiagnostics.write(support: root, documents: root, preferences: [:],
                                                       destinationDirectory: root)
        let zip = try Archive(url: archive, accessMode: .read)
        let entry = try XCTUnwrap(zip["manifest.json"])
        var manifestBytes = Data()
        _ = try zip.extract(entry) { manifestBytes.append($0) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: manifestBytes)
        let live = manifest.files.filter { $0.path.hasPrefix("source-inventory/") }
        XCTAssertFalse(live.isEmpty)
        for record in live { XCTAssertEqual(record.sha256, PersistenceDiagnostics.unreadLiveFileDigest) }
        let size = try XCTUnwrap(source.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertEqual(live.first { $0.path.hasSuffix("sqlite") }?.bytes, size)
    }

    /// Another connection commits continuously during the copy. The copy must be
    /// one consistent commit (integrity ok, rows match), the source stays usable,
    /// and its WAL is neither checkpointed nor truncated by the export.
    func testSnapshotIsConsistentWhileAnotherConnectionKeepsWriting() throws {
        let root = try makeRoot()
        let source = root.appendingPathComponent("strap-history-v18.sqlite")
        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &writer), SQLITE_OK)
        defer { sqlite3_close(writer) }
        sqlite3_busy_timeout(writer, 5000)
        exec(writer, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB);")
        exec(writer, "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<20000) INSERT INTO history_sample SELECT i, zeroblob(512) FROM n;")
        let stop = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let writerQueue = DispatchQueue(label: "concurrent.writer")
        var committed = 20_000
        writerQueue.async {
            var connection: OpaquePointer?
            sqlite3_open(source.path, &connection)
            sqlite3_busy_timeout(connection, 5000)
            sqlite3_exec(connection, "PRAGMA wal_autocheckpoint=0", nil, nil, nil)
            while stop.wait(timeout: .now()) == .timedOut {
                committed += 1
                sqlite3_exec(connection, "INSERT INTO history_sample VALUES(\(committed), zeroblob(512))", nil, nil, nil)
            }
            sqlite3_close(connection)
            finished.signal()
        }
        let destination = root.appendingPathComponent("snapshot.sqlite")
        let record = try PersistenceDiagnostics.snapshot(source, to: destination)
        stop.signal()
        XCTAssertEqual(finished.wait(timeout: .now() + 10), .success)
        XCTAssertGreaterThanOrEqual(record.rows, 20_000)
        var copy: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(destination.path, &copy, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(copy) }
        var statement: OpaquePointer?
        sqlite3_prepare_v2(copy, "PRAGMA integrity_check", -1, &statement, nil)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(String(cString: sqlite3_column_text(statement, 0)), "ok")
        sqlite3_finalize(statement)
        sqlite3_prepare_v2(copy, "SELECT COUNT(*), MAX(unix) FROM history_sample", -1, &statement, nil)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(Int64(sqlite3_column_int64(statement, 0)), record.rows)
        XCTAssertEqual(Int64(sqlite3_column_int64(statement, 1)), record.latestUnix)
        sqlite3_finalize(statement)
        // The original connection can still commit after the export.
        exec(writer, "INSERT INTO history_sample VALUES(999999, x'00')")
    }

    func testConcurrentReadersAndWriterNeverCorruptWAL() throws {
        let root = try makeRoot()
        let url = root.appendingPathComponent("history.sqlite")
        let database = try HistoryDatabase(url: url)
        _ = database
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &connection), SQLITE_OK)
        defer { sqlite3_close(connection) }
        sqlite3_busy_timeout(connection, 5000)
        let group = DispatchGroup()
        let failures = NSLock()
        var failed = 0
        for index in 0..<4 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                for round in 0..<5 {
                    let target = root.appendingPathComponent("copy-\(index)-\(round).sqlite")
                    do { _ = try PersistenceDiagnostics.snapshot(url, to: target) }
                    catch { failures.lock(); failed += 1; failures.unlock() }
                    try? FileManager.default.removeItem(at: target)
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 60), .success)
        XCTAssertEqual(failed, 0)
        let quick = HistoryDatabase.quickCheckIntegrity(at: url)
        XCTAssertTrue(quick.ok)
    }
}

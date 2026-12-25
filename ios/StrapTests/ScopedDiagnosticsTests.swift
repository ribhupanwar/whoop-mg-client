import Foundation
import SQLite3
import XCTest
import ZIPFoundation
@testable import Strap

final class ScopedDiagnosticsTests: XCTestCase {
    private func utc(_ value: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: value))
    }

    func testInclusiveCalendarDatesAndDSTBoundaries() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let spring = try utc("2026-03-08T18:00:00Z")
        let autumn = try utc("2026-11-01T18:00:00Z")
        let a = try XCTUnwrap(DiagnosticDateScope.make(.custom, from: spring, through: spring, timezone: zone))
        let b = try XCTUnwrap(DiagnosticDateScope.make(.custom, from: autumn, through: autumn, timezone: zone))
        XCTAssertEqual(a.endExclusiveUnix - a.startUnix, 23 * 3600)
        XCTAssertEqual(b.endExclusiveUnix - b.startUnix, 25 * 3600)
        XCTAssertTrue(a.contains(Date(timeIntervalSince1970: Double(a.startUnix))))
        XCTAssertFalse(a.contains(Date(timeIntervalSince1970: Double(a.endExclusiveUnix))))
        XCTAssertTrue(a.containsDayKey("2026-03-08"))
        XCTAssertFalse(a.containsDayKey("2026-03-07"))
        XCTAssertFalse(a.containsDayKey("2026-03-09"))
        XCTAssertFalse(a.containsDayKey("2026-02-30"))
        XCTAssertThrowsError(try DiagnosticDateScope.make(.custom, from: autumn, through: spring, timezone: zone))
        let recent = try XCTUnwrap(DiagnosticDateScope.make(.lastSevenDays, from: autumn,
            through: autumn, now: spring, timezone: zone))
        XCTAssertTrue(recent.containsDayKey("2026-03-02"))
        XCTAssertTrue(recent.containsDayKey("2026-03-08"))
        XCTAssertFalse(recent.containsDayKey("2026-03-01"))
        let rolling = try XCTUnwrap(DiagnosticDateScope.make(.last24Hours, from: spring,
            through: spring, now: spring, timezone: zone))
        XCTAssertEqual(rolling.endExclusiveUnix - rolling.startUnix, 86400)
        XCTAssertFalse(rolling.containsDayKey("2026-03-08"))
        XCTAssertNil(try DiagnosticDateScope.make(.fullHistory, from: spring, through: spring))
    }

    func testDayArrayFilterAcrossChunkAndEscapedStringBoundaries() throws {
        let date = try utc("2026-03-08T12:00:00Z")
        let range = try XCTUnwrap(DiagnosticDateScope.make(.custom, from: date, through: date,
                                                          timezone: TimeZone(secondsFromGMT: 0)!))
        let keep: [String: Any] = ["dateKey": "2026-03-08", "note": "escaped \"}]\\[", "nested": ["x": [1, 2]]]
        let inputRows: [[String: Any]] = [
            ["dateKey": "2026-03-07", "note": "outside"], keep, ["dateKey": "2026-03-09"]]
        let payload = try JSONSerialization.data(withJSONObject: inputRows)
        for size in [1, 2, 7, 113] {
            var output = Data()
            let filter = ScopedDiagnostics.DayArrayFilter(range: range) { output.append($0) }
            try filter.start()
            for offset in stride(from: 0, to: payload.count, by: size) {
                try filter.consume(payload.subdata(in: offset..<min(payload.count, offset + size)))
            }
            try filter.finish()
            let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: output) as? [[String: Any]])
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows[0]["dateKey"] as? String, "2026-03-08")
            XCTAssertEqual(rows[0]["note"] as? String, keep["note"] as? String)
            XCTAssertEqual(filter.included, 1)
            XCTAssertEqual(filter.excluded, 2)
        }
        for invalid in ["[", "[{}]", "[{\"dateKey\":\"2026-03-08\"},]", "[{\"dateKey\":\"2026-03-08\"}]junk"] {
            let filter = ScopedDiagnostics.DayArrayFilter(range: range) { _ in }
            try filter.start()
            XCTAssertThrowsError(try { () throws -> Void in try filter.consume(Data(invalid.utf8)); try filter.finish() }())
        }
        var empty = Data()
        let filter = ScopedDiagnostics.DayArrayFilter(range: range) { empty.append($0) }
        try filter.start()
        try filter.consume(Data("[]".utf8))
        try filter.finish()
        XCTAssertEqual(empty, Data("[]".utf8))
    }

    func testLargeDayArrayStreamsWithoutRetainingExcludedObjects() throws {
        let date = try utc("2026-03-08T12:00:00Z")
        let range = try XCTUnwrap(DiagnosticDateScope.make(.custom, from: date, through: date,
                                                          timezone: TimeZone(secondsFromGMT: 0)!))
        var output = Data()
        let filter = ScopedDiagnostics.DayArrayFilter(range: range) { output.append($0) }
        try filter.start()
        try filter.consume(Data("[".utf8))
        let item = try JSONSerialization.data(withJSONObject: ["dateKey": "2026-03-07",
            "padding": String(repeating: "x", count: 65_536)])
        // Several MiB across many excluded rows, never retained as an array.
        for index in 0..<32 {
            if index > 0 { try filter.consume(Data(",".utf8)) }
            try filter.consume(item)
        }
        try filter.consume(Data(",{\"dateKey\":\"2026-03-08\"}]".utf8))
        try filter.finish()
        XCTAssertEqual(filter.excluded, 32)
        XCTAssertEqual(filter.included, 1)
        XCTAssertLessThan(output.count, 100)

        let oversized = ScopedDiagnostics.DayArrayFilter(range: range) { _ in }
        try oversized.start()
        try oversized.consume(Data("[{\"dateKey\":\"2026-03-08\",\"padding\":\"".utf8))
        XCTAssertThrowsError(try oversized.consume(Data(repeating: 0x78, count: 1_048_577)))
    }

    func testScopedZIPIncludesCommittedWALRowsAndNoOpaqueHistory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docs = root.appendingPathComponent("documents")
        let support = root.appendingPathComponent("support")
        try fm.createDirectory(at: docs.appendingPathComponent("captures"), withIntermediateDirectories: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let date = try utc("2026-03-08T12:00:00Z")
        let range = try XCTUnwrap(DiagnosticDateScope.make(.custom, from: date, through: date,
                                                          timezone: TimeZone(secondsFromGMT: 0)!))
        let dbURL = support.appendingPathComponent("strap-history-v18.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;
            CREATE TABLE history_sample(unix INTEGER PRIMARY KEY,payload BLOB);
            CREATE TABLE live_rr_record(source_id TEXT PRIMARY KEY, unix INTEGER, payload BLOB);
            CREATE TABLE revision_evidence(source TEXT, revision INTEGER, epoch INTEGER, payload BLOB);
            CREATE TABLE history_meta(key TEXT PRIMARY KEY,value TEXT);
            INSERT INTO history_sample VALUES(\(range.startUnix-1),CAST('OUTSIDE BEFORE' AS BLOB)),(\(range.startUnix),x'01'),(\(range.endExclusiveUnix-1),x'02'),(\(range.endExclusiveUnix),CAST('OUTSIDE AFTER' AS BLOB));
            INSERT INTO live_rr_record VALUES('before',\(range.startUnix-1),x'01'),('inside',\(range.startUnix),x'02'),('after',\(range.endExclusiveUnix),x'03');
            INSERT INTO revision_evidence VALUES('source',18,\(range.startUnix),x'01');
            INSERT INTO history_meta VALUES('opaque','PRIVATE UNTIMED');
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let capture = docs.appendingPathComponent("captures/example.strapcap")
        let legacy = support.appendingPathComponent("strap-history-v18.json")
        try Data("OPAQUE MIXED DATE".utf8).write(to: capture)
        try Data("OLD LEGACY HISTORY".utf8).write(to: legacy)
        try Data("2026-03-07T23:59:59Z outside\n2026-03-08T00:00:00.000Z kept1\n".utf8)
            .write(to: docs.appendingPathComponent("ble-diagnostics.log.1"))
        try Data("2026-03-08T23:59:59Z kept2\n2026-03-09T00:00:00Z outside\nuntimed\npartial".utf8)
            .write(to: docs.appendingPathComponent("ble-diagnostics.log"))
        let dayData = try JSONSerialization.data(withJSONObject: [
            ["dateKey": "2026-03-07", "value": "OUTSIDE"],
            ["dateKey": "2026-03-08", "value": "INSIDE"],
            ["dateKey": "2026-03-09", "value": "OUTSIDE"]
        ])
        let preferences: [String: Any] = [BandMetricsStorage.daysKey: dayData,
                                         BandMetricsStorage.summaryKey: Data("PRIVATE CACHE".utf8)]
        let zip = try PersistenceDiagnostics.write(support: support, documents: docs, preferences: preferences,
                                                  destinationDirectory: root, diagnosticScope: range)
        let archive = try Archive(url: zip, accessMode: .read)
        let names = Set(archive.map(\.path))
        XCTAssertTrue(names.contains("history.sqlite"))
        XCTAssertTrue(names.contains("ble-diagnostics.log"))
        XCTAssertFalse(names.contains("captures/example.strapcap"))
        XCTAssertFalse(names.contains("strap-history-v18.json"))
        func data(_ path: String) throws -> Data {
            let entry = try XCTUnwrap(archive[path])
            var value = Data()
            _ = try archive.extract(entry) { value.append($0) }
            return value
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifestBytes = try data("manifest.json")
        let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: manifestBytes)
        let receipt = try XCTUnwrap(manifest.scopedDiagnostic)
        XCTAssertEqual(manifest.purpose, "diagnostics")
        XCTAssertEqual(manifest.database?.rows, 2)
        XCTAssertEqual(manifest.database?.liveRRRecords, 1)
        XCTAssertEqual(manifest.database?.oldestUnix, range.startUnix)
        XCTAssertEqual(manifest.database?.latestUnix, range.endExclusiveUnix - 1)
        XCTAssertEqual(receipt.rowsByTable["revision_evidence"], 1)
        XCTAssertTrue(receipt.omittedTables.contains("history_meta"))
        XCTAssertEqual(receipt.includedDayRows, 1)
        XCTAssertEqual(receipt.excludedDayRows, 2)
        XCTAssertEqual(receipt.logLines, 2)
        XCTAssertEqual(receipt.unscopedLogLines, 2)
        XCTAssertEqual(receipt.omittedCaptureFiles, 1)
        let projected = try data("history.sqlite")
        XCTAssertNil(projected.range(of: Data("OUTSIDE BEFORE".utf8)))
        XCTAssertNil(projected.range(of: Data("PRIVATE UNTIMED".utf8)))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data("persisted-records.plist"),
            options: [], format: nil) as? [String: Any])
        XCTAssertNil(plist[BandMetricsStorage.summaryKey])
        let days = try XCTUnwrap(plist[BandMetricsStorage.daysKey] as? Data)
        XCTAssertFalse(String(decoding: days, as: UTF8.self).contains("OUTSIDE"))
        XCTAssertFalse(String(decoding: try data("ble-diagnostics.log"), as: UTF8.self).contains("outside"))
        XCTAssertEqual(try Data(contentsOf: capture), Data("OPAQUE MIXED DATE".utf8))
        XCTAssertEqual(try Data(contentsOf: legacy), Data("OLD LEGACY HISTORY".utf8))
        var count: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM history_sample", -1, &count, nil), SQLITE_OK)
        defer { sqlite3_finalize(count) }
        XCTAssertEqual(sqlite3_step(count), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(count, 0), 4)

        // A date-filtered ZIP is never a restorable full backup.
        XCTAssertThrowsError(try PersistenceDiagnostics.write(support: support, documents: docs,
            preferences: preferences, destinationDirectory: root, fullBackup: true, diagnosticScope: range))
    }

    func testCancelledScopedProjectionNeverPublishesAndEmptyScopeIsNotInvented() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("strap-history-v18.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE history_sample(unix INTEGER PRIMARY KEY,payload BLOB); INSERT INTO history_sample VALUES(5,x'01');", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let before = try Data(contentsOf: source)
        let date = try utc("2026-03-08T12:00:00Z")
        let scope = try XCTUnwrap(DiagnosticDateScope.make(.custom, from: date, through: date,
                                                          timezone: TimeZone(secondsFromGMT: 0)!))
        let progress = Progress(totalUnitCount: 0)
        XCTAssertThrowsError(try PersistenceDiagnostics.write(support: root, documents: root, preferences: [:],
            destinationDirectory: root, diagnosticScope: scope, cancellation: progress) { stage in
                if case .database = stage { progress.cancel() }
            }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try Data(contentsOf: source), before)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".zip") || $0.hasSuffix(".partial") })
        let target = root.appendingPathComponent("empty-projection.sqlite")
        var receipt = ScopedDiagnostics.Receipt(range: scope)
        try ScopedDiagnostics.projectHistory(source: source, destination: target, range: scope,
                                              cancellation: nil, receipt: &receipt)
        let database = try PersistenceDiagnostics.inspectSnapshot(target)
        XCTAssertEqual(database.rows, 0)
        XCTAssertNil(database.oldestUnix)
        XCTAssertNil(database.latestUnix)
        XCTAssertEqual(receipt.rowsByTable["history_sample"], 0)
        XCTAssertEqual(try Data(contentsOf: source), before)
    }

    func testVerifiedArchiveRejectsTruncationAndManualLimitsAreShared() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = try PersistenceDiagnostics.write(support: root, documents: root, preferences: [:],
                                                   destinationDirectory: root, fullBackup: true)
        let archive = try Archive(url: zip, accessMode: .read)
        var manifestBytes = Data()
        _ = try archive.extract(XCTUnwrap(archive["manifest.json"])) { manifestBytes.append($0) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: manifestBytes)
        XCTAssertNil(manifest.scopedDiagnostic)
        let expected = manifest.files.filter { !$0.path.hasPrefix("source-inventory/") } +
            [.init(path: "manifest.json", bytes: manifestBytes.count, sha256: PersistenceDiagnostics.digest(manifestBytes))]
        try PersistenceDiagnostics.verifyPackagedArchive(zip, expected: expected)
        let incorrect = expected.map {
            PersistenceDiagnostics.FileRecord(path: $0.path, bytes: $0.bytes, sha256: "wrong digest")
        }
        XCTAssertThrowsError(try PersistenceDiagnostics.verifyPackagedArchive(zip, expected: incorrect))
        let bytes = try Data(contentsOf: zip)
        let broken = root.appendingPathComponent("truncated.zip")
        try bytes.prefix(bytes.count / 2).write(to: broken)
        XCTAssertThrowsError(try PersistenceDiagnostics.verifyPackagedArchive(broken, expected: expected))
        XCTAssertNoThrow(try StrapBackup.validateManualZIPEntries([1_000_000_000]))
        XCTAssertThrowsError(try StrapBackup.validateManualZIPEntries([1_000_000_001]))
        XCTAssertThrowsError(try StrapBackup.validateManualZIPEntries(Array(repeating: 1, count: 100_001)))
        XCTAssertThrowsError(try StrapBackup.validateManualZIPEntries(Array(repeating: 1_000_000_000, count: 18)))
    }
}

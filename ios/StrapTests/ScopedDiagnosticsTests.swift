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

    func testDefaultRollingDayAndInvalidDateInputsFailClosed() throws {
        XCTAssertEqual(DiagnosticDateScope.defaultSelection, .last24Hours)
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let now = try utc("2026-12-27T12:00:00Z").addingTimeInterval(0.25)
        let rolling = try XCTUnwrap(DiagnosticDateScope.make(DiagnosticDateScope.defaultSelection,
            from: now, through: now, now: now, timezone: zone))
        XCTAssertEqual(rolling.endExclusiveUnix - rolling.startUnix, 86400)
        XCTAssertEqual(rolling.exactEndExclusiveUnix, now.timeIntervalSince1970)
        XCTAssertTrue(rolling.contains(now.addingTimeInterval(-86400)))
        XCTAssertFalse(rolling.contains(now))
        for invalid in [Date(timeIntervalSince1970: .infinity), Date(timeIntervalSince1970: 1e25)] {
            XCTAssertThrowsError(try DiagnosticDateScope.make(.custom, from: invalid, through: now, timezone: zone))
            XCTAssertThrowsError(try DiagnosticDateScope.make(.custom, from: now, through: invalid, timezone: zone))
            XCTAssertThrowsError(try DiagnosticDateScope.make(.lastSevenDays, from: now, through: now, now: invalid, timezone: zone))
            XCTAssertThrowsError(try DiagnosticDateScope.make(.last24Hours, from: now, through: now, now: invalid, timezone: zone))
            // Explicit full remains the existing all-dates diagnostic option.
            XCTAssertNil(try DiagnosticDateScope.make(.fullHistory, from: invalid, through: invalid))
        }
    }

    func testRollingLogMembershipUsesExactFractionalInstantsNotSQLCeilings() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let now = try utc("2026-03-09T12:00:00Z").addingTimeInterval(0.25)
        let start = now.addingTimeInterval(-86400)
        let range = try XCTUnwrap(DiagnosticDateScope.make(.last24Hours,
            from: start, through: now, now: now, timezone: TimeZone(secondsFromGMT: 0)!))
        XCTAssertEqual(range.startUnix, Int64(ceil(start.timeIntervalSince1970)))
        XCTAssertEqual(range.endExclusiveUnix, Int64(ceil(now.timeIntervalSince1970)))
        XCTAssertEqual(range.endExclusiveUnix - range.startUnix, 86400)
        XCTAssertEqual(range.exactStartUnix, start.timeIntervalSince1970)
        XCTAssertEqual(range.exactEndExclusiveUnix, now.timeIntervalSince1970)
        XCTAssertTrue(range.contains(start))
        XCTAssertFalse(range.contains(now))
        let records = Data("""
            2026-03-08T11:59:59.999Z BEFORE_BOUNDARY
            2026-03-08T12:00:00.250Z START_BOUNDARY
            2026-03-08T12:00:01.000Z INTERNAL_MARKER
            2026-03-09T12:00:00.250Z END_BOUNDARY
            2026-03-09T12:00:01.000Z AFTER_BOUNDARY

            """.utf8)
        let source = root.appendingPathComponent("ble-diagnostics.log")
        try records.write(to: source)
        let target = root.appendingPathComponent("projected.log")
        var receipt = ScopedDiagnostics.Receipt(range: range)
        XCTAssertTrue(try ScopedDiagnostics.writeLogs(documents: root, to: target,
            range: range, cancellation: nil, receipt: &receipt))
        let projected = String(decoding: try Data(contentsOf: target), as: UTF8.self)
        // Old integer-ceiling membership returned the same count but
        // selected END instead of START. Check marker identity, not count.
        XCTAssertEqual(receipt.logLines, 2)
        XCTAssertTrue(projected.contains("START_BOUNDARY"))
        XCTAssertTrue(projected.contains("INTERNAL_MARKER"))
        XCTAssertFalse(projected.contains("END_BOUNDARY"))
        XCTAssertFalse(projected.contains("BEFORE_BOUNDARY"))
        XCTAssertFalse(projected.contains("AFTER_BOUNDARY"))
        XCTAssertEqual(try Data(contentsOf: source), records)
        // Older diagnostic receipts lacking exact fields remain decodable.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(range)) as? [String: Any])
        old.removeValue(forKey: "exactStartUnix")
        old.removeValue(forKey: "exactEndExclusiveUnix")
        let legacy = try JSONDecoder().decode(DiagnosticDateScope.self,
            from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(legacy.exactStartUnix)
        XCTAssertNil(legacy.exactEndExclusiveUnix)
        XCTAssertEqual(legacy.startUnix, range.startUnix)
        XCTAssertEqual(legacy.endExclusiveUnix, range.endExclusiveUnix)
    }

    func testSkippedMidnightBoundsDoNotBorrowHourFromNeighbouringDate() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Sao_Paulo"))
        let sunday = try utc("2018-11-04T15:00:00Z")
        let day = try XCTUnwrap(DiagnosticDateScope.make(.custom, from: sunday,
            through: sunday, timezone: zone))
        // On this date midnight did not exist; first local time was 01:00.
        let start = try utc("2018-11-04T03:00:00Z")
        let end = try utc("2018-11-05T02:00:00Z")
        XCTAssertEqual(day.startUnix, Int64(start.timeIntervalSince1970))
        XCTAssertEqual(day.endExclusiveUnix, Int64(end.timeIntervalSince1970))
        XCTAssertEqual(day.endExclusiveUnix - day.startUnix, 23 * 3600)
        XCTAssertTrue(day.contains(start))
        XCTAssertFalse(day.contains(end))
        XCTAssertFalse(day.contains(try utc("2018-11-05T02:30:00Z")))
        XCTAssertTrue(day.containsDayKey("2018-11-04"))
        XCTAssertFalse(day.containsDayKey("2018-11-05"))
        XCTAssertFalse(day.containsDayKey("2018-11-03"))
        XCTAssertFalse(day.containsDayKey("2018-11-31"))
        let week = try XCTUnwrap(DiagnosticDateScope.make(.lastSevenDays,
            from: sunday, through: sunday, now: sunday, timezone: zone))
        XCTAssertEqual(week.startUnix, Int64(try utc("2018-10-29T03:00:00Z").timeIntervalSince1970))
        XCTAssertEqual(week.endExclusiveUnix, day.endExclusiveUnix)
        XCTAssertTrue(week.containsDayKey("2018-10-29"))
        XCTAssertTrue(week.containsDayKey("2018-11-04"))
        XCTAssertFalse(week.containsDayKey("2018-11-05"))
    }

    func testScopedReceiptDisqualifiesContradictoryFullBackupManifest() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let original = try PersistenceDiagnostics.write(
            support: root, documents: root, preferences: [:],
            destinationDirectory: root, fullBackup: true)
        let preview = try StrapBackup.inspect(original)
        defer { StrapBackup.discard(preview) }
        XCTAssertEqual(preview.manifest.purpose, "strap-backup")
        XCTAssertNil(preview.manifest.scopedDiagnostic)
        XCTAssertNil(preview.manifest.diagnosticBuild, "Restorable backup manifest unchanged")
        let path = preview.folder.appendingPathComponent("manifest.json")
        let originalJSON = try Data(contentsOf: path)
        var metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: originalJSON) as? [String: Any])
        // Legacy valid manifest without either optional evidence field.
        metadata.removeValue(forKey: "scopedDiagnostic")
        metadata.removeValue(forKey: "deviceIdentity")
        try JSONSerialization.data(withJSONObject: metadata).write(to: path, options: .atomic)
        XCTAssertNoThrow(try StrapBackup.validate(preview.folder))
        let date = try utc("2026-03-08T12:00:00Z")
        let scope = try XCTUnwrap(DiagnosticDateScope.make(.custom, from: date, through: date,
                                                          timezone: TimeZone(secondsFromGMT: 0)!))
        let receipt = ScopedDiagnostics.Receipt(range: scope)
        metadata["scopedDiagnostic"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt))
        try JSONSerialization.data(withJSONObject: metadata).write(to: path, options: .atomic)
        // The files, their checksums and the full-backup purpose remain intact;
        // only the new contradictory scope receipt disqualifies the restore.
        XCTAssertThrowsError(try StrapBackup.validate(preview.folder))
        let contradictory = root.appendingPathComponent("contradictory.zip")
        do {
            let archive = try Archive(url: contradictory, accessMode: .create)
            for record in preview.manifest.files where !record.path.hasPrefix("source-inventory/") {
                try archive.addEntry(with: record.path, relativeTo: preview.folder, compressionMethod: .deflate)
            }
            try archive.addEntry(with: "manifest.json", relativeTo: preview.folder, compressionMethod: .deflate)
        }
        XCTAssertThrowsError(try StrapBackup.inspect(contradictory))
        // Original legitimate archive remains unchanged and restorable.
        let again = try StrapBackup.inspect(original)
        defer { StrapBackup.discard(again) }
        XCTAssertNil(again.manifest.scopedDiagnostic)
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
        let privateNutrition = Data("PRIVATE NUTRITION DIARY".utf8)
        let nutritionFile = support.appendingPathComponent("nutrition-diary.json")
        try privateNutrition.write(to: nutritionFile)
        let preferences: [String: Any] = [BandMetricsStorage.daysKey: dayData,
                                         BandMetricsStorage.summaryKey: Data("PRIVATE CACHE".utf8),
                                         "strap.food.diary.v1": privateNutrition]
        let zip = try PersistenceDiagnostics.write(support: support, documents: docs, preferences: preferences,
                                                  destinationDirectory: root, diagnosticScope: range)
        let archive = try Archive(url: zip, accessMode: .read)
        let names = Set(archive.map(\.path))
        XCTAssertTrue(names.contains("history.sqlite"))
        XCTAssertTrue(names.contains("ble-diagnostics.log"))
        XCTAssertFalse(names.contains("captures/example.strapcap"))
        XCTAssertFalse(names.contains("strap-history-v18.json"))
        XCTAssertFalse(names.contains("nutrition-diary.json"))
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
        XCTAssertEqual(manifest.diagnosticBuild,
                       QuickDiagnosticReport.BuildEvidence.capture(algorithmVersion: SleepSession.algorithmVersion))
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
        XCTAssertNil(plist["strap.food.diary.v1"])
        XCTAssertEqual(try Data(contentsOf: nutritionFile), privateNutrition)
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

    func testScopedProjectionRetainsExactBoundaryAndOmitsUnlistedPrivateTable() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("history.sqlite")
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let now = try utc("2026-12-27T12:00:00Z").addingTimeInterval(0.25)
        let scope = try XCTUnwrap(DiagnosticDateScope.make(.last24Hours, from: now, through: now, now: now, timezone: zone))
        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &writer), SQLITE_OK)
        defer { sqlite3_close(writer) }
        let sql = """
        PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;
        CREATE TABLE history_sample(unix INTEGER PRIMARY KEY,payload BLOB);
        CREATE TABLE nutrition_diary(unix INTEGER,payload BLOB);
        INSERT INTO history_sample VALUES(\(scope.startUnix-1),CAST('OUTSIDE' AS BLOB)),(\(scope.startUnix),x'01'),(\(scope.endExclusiveUnix-1),x'02'),(\(scope.endExclusiveUnix),CAST('OUTSIDE' AS BLOB));
        INSERT INTO nutrition_diary VALUES(\(scope.startUnix),CAST('PRIVATE DIARY' AS BLOB));
        """
        XCTAssertEqual(sqlite3_exec(writer, sql, nil, nil, nil), SQLITE_OK)
        let target = root.appendingPathComponent("scoped.sqlite")
        var receipt = ScopedDiagnostics.Receipt(range: scope)
        try ScopedDiagnostics.projectHistory(source: source, destination: target, range: scope,
                                              cancellation: nil, receipt: &receipt)
        XCTAssertEqual(receipt.rowsByTable["history_sample"], 2)
        XCTAssertTrue(receipt.omittedTables.contains("nutrition_diary"))
        let projected = try Data(contentsOf: target)
        XCTAssertNil(projected.range(of: Data("OUTSIDE".utf8)))
        XCTAssertNil(projected.range(of: Data("PRIVATE DIARY".utf8)))
        var check: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(writer, "SELECT COUNT(*) FROM history_sample", -1, &check, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(check), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(check, 0), 4)
        sqlite3_finalize(check)
        let progress = Progress(totalUnitCount: 0)
        progress.cancel()
        var canceledReceipt = ScopedDiagnostics.Receipt(range: scope)
        XCTAssertThrowsError(try ScopedDiagnostics.projectHistory(source: source,
            destination: root.appendingPathComponent("cancelled-scratch.sqlite"), range: scope,
            cancellation: progress, receipt: &canceledReceipt)) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertTrue(canceledReceipt.rowsByTable.isEmpty)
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

    func testManualZIPRejectsImporterForbiddenCapturePathsWithoutChangingSources() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docs = root.appendingPathComponent("documents")
        let captures = docs.appendingPathComponent("captures")
        let support = root.appendingPathComponent("support")
        try fm.createDirectory(at: captures, withIntermediateDirectories: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for name in ["synthetic\\name.bin", "synthetic\nname.bin"] {
            let source = captures.appendingPathComponent(name)
            let bytes = Data("retained synthetic capture".utf8)
            try bytes.write(to: source)
            XCTAssertFalse(StrapBackup.allowedPath("captures/" + name))
            XCTAssertThrowsError(try PersistenceDiagnostics.write(support: support,
                documents: docs, preferences: [:], destinationDirectory: root, fullBackup: true)) {
                XCTAssertTrue($0.localizedDescription.contains("strict restorer"))
            }
            XCTAssertEqual(try Data(contentsOf: source), bytes)
            XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains {
                $0.hasSuffix(".zip") || $0.hasSuffix(".partial")
            })
            // Only remove this synthetic fixture before the next case.
            try fm.removeItem(at: source)
        }
        let normal = captures.appendingPathComponent("normal.bin")
        try Data("valid synthetic capture".utf8).write(to: normal)
        let zip = try PersistenceDiagnostics.write(support: support, documents: docs,
            preferences: [:], destinationDirectory: root, fullBackup: true)
        let preview = try StrapBackup.inspect(zip)
        defer { StrapBackup.discard(preview) }
        XCTAssertTrue(preview.manifest.files.contains { $0.path == "captures/normal.bin" })
        XCTAssertEqual(try Data(contentsOf: normal), Data("valid synthetic capture".utf8))
    }

    func testAnonymizedSummaryDoesNotUseAdvertisedOrPreferredDisplayName() throws {
        typealias PD = PersistenceDiagnostics
        let label = "Synthetic owner's private band name"
        XCTAssertNil(PD.diagnosticModelLabel(modelNumber: nil, bandName: label,
            preferredBandName: "Other private name", anonymized: true))
        XCTAssertNil(PD.diagnosticModelLabel(modelNumber: nil, bandName: nil,
            preferredBandName: label, anonymized: true))
        XCTAssertEqual(PD.diagnosticModelLabel(modelNumber: "WG50", bandName: label,
            preferredBandName: nil, anonymized: true), "WG50")
        XCTAssertEqual(PD.diagnosticModelLabel(modelNumber: nil, bandName: nil,
            preferredBandName: label, anonymized: false), label)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaultsName = "scoped-diagnostics-summary-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let date = try utc("2026-03-08T12:00:00Z")
        let range = try XCTUnwrap(DiagnosticDateScope.make(.custom, from: date, through: date,
                                                          timezone: TimeZone(secondsFromGMT: 0)!))
        for (anonymous, hardware, expected) in [(true, nil, nil), (true, "WG50", "WG50"),
                                               (false, nil, label)] as [(Bool, String?, String?)] {
            // Caller supplies an ordinary, potentially identifying label.
            // The export boundary must enforce the actual privacy selection.
            let context = PD.SkipAndAvailabilitySummary(generatedAt: date, anonymized: false,
                bandMetricsDatabasePresent: false, incompleteHistory: false, incompleteHistoryReason: nil,
                missingRawIMUStage: nil, totalDataNotifications: 0, totalDataReassemblyDrops: 0,
                rejectedByReason: [:], unavailableReasons: [:], model: label, hardwareModelNumber: hardware)
            let zip = try PD.write(support: root, documents: root,
                preferenceSource: { .defaults(defaults, excluding: anonymous ? PD.anonymizedExclusions : []) },
                destinationDirectory: root, diagnosticScope: range, defaults: defaults, skipSummary: context)
            let archive = try Archive(url: zip, accessMode: .read)
            var json = Data()
            _ = try archive.extract(XCTUnwrap(archive["diagnostics-context.json"])) { json.append($0) }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let actual = try decoder.decode(PD.SkipAndAvailabilitySummary.self, from: json)
            XCTAssertEqual(actual.anonymized, anonymous)
            XCTAssertEqual(actual.model, expected)
            XCTAssertEqual(actual.hardwareModelNumber, hardware)
            if anonymous { XCTAssertFalse(String(decoding: json, as: UTF8.self).contains(label)) }
        }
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

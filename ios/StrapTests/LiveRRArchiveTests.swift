import XCTest
import SQLite3
@testable import Strap

final class LiveRRArchiveTests: XCTestCase {
    private func record(_ unix: Int, id: String? = nil) -> LiveRRRecord {
        LiveRRRecord(id: id ?? "fixture-\(unix)", source: "synthetic-test", receivedAtUnix: Double(unix) + 0.25,
            sample: LiveSample(unix: unix, heartRate: 60, rrIntervalsMS: [980, 1000]))
    }
    func testLiveRRSourceCoverageDoesNotMergeTransportsOrInventTime() {
        var windows = LiveRRSourceWindows()
        func input(_ unix: Int, _ source: String, _ rr: [Int]) -> LiveRRRecord {
            LiveRRRecord(id: "\(source)-\(unix)", source: source, receivedAtUnix: Double(unix),
                         sample: LiveSample(unix: unix, heartRate: 60, rrIntervalsMS: rr))
        }
        windows.ingest(input(100, "WHOOP Type-40", [1000]))
        windows.ingest(input(100, "WHOOP Type-40", [1000, 0]))
        windows.ingest(input(101, "WHOOP Type-40", [900]))
        windows.ingest(input(103, "WHOOP Type-40", [800]))
        windows.ingest(input(100, "Bluetooth 2A37", [1000]))
        windows.ingest(input(103, "retained-live-RR-preferences", [1000]))
        let result = windows.coverage(at: 103)
        XCTAssertEqual(result.count, 2)
        let native = result.first { $0.source == "WHOOP Type-40" }
        XCTAssertEqual(native?.validBeats, 3)
        XCTAssertEqual(native?.observedSeconds, 3)
        XCTAssertEqual(native?.longestContiguousSeconds, 2)
        XCTAssertEqual(native?.spanSeconds, 4)
        XCTAssertEqual(result.first { $0.source == "Bluetooth 2A37" }?.validBeats, 1)
        XCTAssertTrue(windows.coverage(at: 99).isEmpty)
        XCTAssertTrue(windows.coverage(at: 403).isEmpty)
    }

    func testDurableHistorySurvivesBeyondAnalysisWindowAndReplayDoesNotDuplicate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.sqlite")
        let rows = (0..<4001).map { record(1000 + $0) }
        do {
            let db = try HistoryDatabase(url: url)
            XCTAssertEqual(try db.commitLiveRR(rows), 4001)
            XCTAssertEqual(try db.commitLiveRR(rows), 0)
            XCTAssertEqual(try db.liveRRCount(), 4001)
        }
        let reopened = try HistoryDatabase(url: url)
        XCTAssertEqual(try reopened.liveRR(from: 1000, through: 1000), [rows[0]])
        XCTAssertEqual(try reopened.liveRRCount(), 4001)
    }
    func testTwoNotificationsInOneSecondRetainOriginalSourceAndReceiptPrecision() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let a = record(100, id: "first")
        let b = LiveRRRecord(id: "second", source: "Bluetooth 2A37", receivedAtUnix: 100.75,
            sample: LiveSample(unix: 100, heartRate: 61, rrIntervalsMS: [990]))
        try db.commitLiveRR([a, b])
        XCTAssertEqual(Set(try db.liveRR(from: 100, through: 100).map(\.id)), ["first", "second"])
        XCTAssertEqual(try db.liveRRCount(), 2)
    }
    func testBoundedLiveRRCursorKeepsSameSecondNotificationsAcrossBatchBoundaries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.sqlite")
        let writer = try HistoryDatabase(url: url)
        let rows = (0..<4003).map { record(1000 + $0 / 3, id: "rr-\($0)") }
        _ = try writer.commitLiveRR(Array(rows.reversed()))
        let reader = try HistoryDatabase(url: url, readOnly: true)
        let expected = try reader.liveRR(from: 1000, through: 3000)
        var sizes: [Int] = []
        var actual: [LiveRRRecord] = []
        try reader.forEachLiveRRBatch(from: 1000, through: 3000, batchSize: 9000) { batch in
            sizes.append(batch.count)
            actual.append(contentsOf: batch)
        }
        XCTAssertEqual(sizes, [2000, 2000, 3])
        XCTAssertEqual(actual, expected)
        XCTAssertEqual(Set(actual.map(\.id)).count, rows.count)
        XCTAssertEqual(try reader.liveRRCount(), rows.count)
    }

    func testExistingNotificationNeverGetsOverwrittenByAConflictingRestore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let original = record(100)
        let conflicting = LiveRRRecord(id: original.id, source: "older-backup", receivedAtUnix: nil,
            sample: LiveSample(unix: 100, heartRate: 90, rrIntervalsMS: [700]))
        try db.commitLiveRR([original])
        XCTAssertEqual(try db.commitLiveRR([conflicting]), 0)
        XCTAssertEqual(try db.liveRR(from: 100, through: 100), [original])
    }
    func testOlderBackupWithoutLiveRRTableStillRestores() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var old: OpaquePointer?
        let path = source.appendingPathComponent("strap-history-v18.sqlite").path
        XCTAssertEqual(sqlite3_open(path, &old), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(old, "CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)", nil, nil, nil), SQLITE_OK)
        sqlite3_close(old)
        let zip = try PersistenceDiagnostics.write(support: source, documents: root,
            preferences: [:], destinationDirectory: root, fullBackup: true)
        let preview = try StrapBackup.inspect(zip)
        defer { try? fm.removeItem(at: preview.folder) }
        XCTAssertNil(preview.manifest.database?.liveRRRecords)
        let target = root.appendingPathComponent("target")
        try StrapBackup.stage(preview, support: target)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "OlderRRBackup-" + UUID().uuidString))
        try StrapBackup.activatePending(support: target, documents: root.appendingPathComponent("docs"), defaults: defaults)
        XCTAssertEqual(try HistoryDatabase(url: target.appendingPathComponent("strap-history-v18.sqlite")).liveRRCount(), 0)
    }
    func testLegacyMigrationIsDeterministicWithoutInventedSubseconds() throws {
        let sample = LiveSample(unix: 100, heartRate: 60, rrIntervalsMS: [1000])
        XCTAssertEqual(try LiveRRRecord.legacy(sample), try LiveRRRecord.legacy(sample))
        XCTAssertNil(try LiveRRRecord.legacy(sample).receivedAtUnix)
    }
    func testFullBackupRestorePreservesRawRRAndRepeatedRestoreIsIdempotent() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let target = root.appendingPathComponent("target")
        let db = try HistoryDatabase(url: source.appendingPathComponent("strap-history-v18.sqlite"))
        let rows = [record(100), record(200)]
        try db.commitLiveRR(rows)
        let zip = try PersistenceDiagnostics.write(support: source, documents: root.appendingPathComponent("documents"),
            preferences: [:], destinationDirectory: root, fullBackup: true)
        let preview = try StrapBackup.inspect(zip)
        defer { try? fm.removeItem(at: preview.folder) }
        XCTAssertEqual(preview.manifest.database?.liveRRRecords, 2)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LiveRRRestore-" + UUID().uuidString))
        for iteration in 0..<2 {
            let currentPreview = iteration == 0 ? preview : try StrapBackup.inspect(zip)
            defer { StrapBackup.discard(currentPreview) }
            try StrapBackup.stage(currentPreview, support: target)
            XCTAssertFalse(fm.fileExists(atPath: currentPreview.folder.path))
            try StrapBackup.activatePending(support: target, documents: root.appendingPathComponent("restored-documents"), defaults: defaults)
        }
        let restored = try HistoryDatabase(url: target.appendingPathComponent("strap-history-v18.sqlite"))
        XCTAssertEqual(try restored.liveRR(from: 0, through: 300), rows)
        XCTAssertEqual(try restored.liveRRCount(), 2)
    }
    func testRawRRAndHistoryRestoreRollBackTogether() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        enum Injected: Error { case diskFailure }
        XCTAssertThrowsError(try db.restoreMissing(token: "rr-failure", stream: { _ in },
            liveRRStream: { accept in try accept([self.record(100)]) }, accompanyingWrites: { throw Injected.diskFailure }))
        XCTAssertEqual(try db.liveRRCount(), 0)
        XCTAssertNil(try db.metadata("restore:rr-failure"))
    }
}

extension LiveRRArchiveTests {
    func testEncodedLegacyMigrationPreservesEntireHistoryAndOnlyRetainsRecentSuffix() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let source = (0..<4205).map { LiveSample(unix: 1000 + $0, heartRate: 60, rrIntervalsMS: [900]) }
        let bytes = try JSONEncoder().encode(source)
        var truncated = bytes
        truncated.removeLast()
        truncated.append(Data(",{".utf8))
        XCTAssertThrowsError(try db.migrateLegacyLiveRR(data: truncated))
        XCTAssertEqual(try db.liveRRCount(), 0)
        XCTAssertNil(try db.metadata("legacy_live_rr_preferences_imported"))
        let migrated = try db.migrateLegacyLiveRR(data: bytes)
        XCTAssertEqual(migrated.count, source.count)
        XCTAssertEqual(migrated.recent, Array(source.suffix(3600)))
        XCTAssertEqual(try db.liveRR(from: 0, through: 10000).map(\.sample), source)
        let again = try db.migrateLegacyLiveRR(data: bytes)
        XCTAssertEqual(again.count, source.count)
        XCTAssertEqual(again.recent, migrated.recent)
    }

    func testMigrationRunsOnlyOnceAndDoesNotDuplicateLaterNotificationPreferences() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.sqlite")
        let old = LiveSample(unix: 100, heartRate: 60, rrIntervalsMS: [1000])
        let later = LiveSample(unix: 200, heartRate: 61, rrIntervalsMS: [980])
        do {
            let db = try HistoryDatabase(url: url)
            XCTAssertEqual(try db.migrateLegacyLiveRR([old]), 1)
            try db.commitLiveRR([LiveRRRecord.received(later, source: "synthetic")])
        }
        let reopened = try HistoryDatabase(url: url)
        XCTAssertEqual(try reopened.migrateLegacyLiveRR([old, later]), 2,
            "The recent preferences must not be imported again over already durable notifications")
        XCTAssertEqual(try reopened.liveRRCount(), 2)
    }
}


extension LiveRRArchiveTests {
    func testBatchedLegacyMigrationPreservesEveryDistinctRecordAndReplayMarker() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.sqlite")
        let samples = (0..<1500).map {
            LiveSample(unix: 1000 + $0, heartRate: 60, rrIntervalsMS: [900, 950])
        }
        let expected = try samples.map { try LiveRRRecord.legacy($0) }
        let database = try HistoryDatabase(url: url)
        XCTAssertEqual(try database.migrateLegacyLiveRR(samples + [samples[0], samples[700]]), 1500)
        XCTAssertEqual(try database.liveRR(from: 1000, through: 2499), expected)
        XCTAssertEqual(try database.metadata("legacy_live_rr_preferences_imported"), "1")
        let reopened = try HistoryDatabase(url: url)
        XCTAssertEqual(try reopened.migrateLegacyLiveRR(samples), 1500)
        XCTAssertEqual(try reopened.liveRRCount(), 1500)
    }
}


extension LiveRRArchiveTests {
    func testCollectionCommitDoesNotRequireMaterializedArrayAndRetainsEveryIdentity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        let records = (0..<2048).map { record(1000 + $0) }
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        XCTAssertEqual(try database.commitLiveRR(byID.values), records.count)
        XCTAssertEqual(try database.commitLiveRR(byID.values), 0)
        XCTAssertEqual(try database.liveRR(from: 1000, through: 3047), records)
    }
}


extension LiveRRArchiveTests {
    func testOversizedPreferencesRetainOnlyDiagnosticTailButMigrateAllRecords() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let samples = (0..<5000).map {
            LiveSample(unix: 1000 + $0, heartRate: 60,
                       rrIntervalsMS: Array(repeating: 900, count: 80))
        }
        let data = try JSONEncoder().encode(samples)
        XCTAssertGreaterThan(data.count, LegacyLiveRRInput.eagerDecodeByteLimit)
        let input = LegacyLiveRRInput(preferences: data)
        guard case .encoded = input else { return XCTFail("Expected streaming input") }
        let tail = try input.diagnosticTail()
        XCTAssertEqual(tail, Array(samples.suffix(3600)))
        let db = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        XCTAssertEqual(try db.migrateLegacyLiveRR(input), samples.count)
        XCTAssertEqual(try db.liveRR(from: 1000, through: 5999), try samples.map { try LiveRRRecord.legacy($0) })
        XCTAssertEqual(try db.migrateLegacyLiveRR(input), samples.count)
    }

    func testMalformedStreamingLegacyPreferencesRollBackAllRowsAndReceipt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let samples = (0..<600).map {
            LiveSample(unix: 1000 + $0, heartRate: 60, rrIntervalsMS: [900])
        }
        var data = try JSONEncoder().encode(samples)
        data.removeLast()
        data.append(contentsOf: ",invalid]".utf8)
        let input = LegacyLiveRRInput.encoded(data)
        let db = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        XCTAssertThrowsError(try input.diagnosticTail())
        XCTAssertThrowsError(try db.migrateLegacyLiveRR(input))
        XCTAssertEqual(try db.liveRRCount(), 0)
        XCTAssertNil(try db.metadata("legacy_live_rr_preferences_imported"))
        XCTAssertEqual(try db.migrateLegacyLiveRR(samples), samples.count)
    }
}


extension LiveRRArchiveTests {
    func testRRBarrierWaitsForPreviouslySubmittedRows() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = HistoricalArchiveWriter(url: root.appendingPathComponent("history.json"))
        let records = (0..<20).map { record(1000 + $0) }
        let write = expectation(description: "RR write callback")
        let barrier = expectation(description: "RR background barrier")
        writer.persistLiveRR(records) { result in
            do { XCTAssertEqual(try result.get(), records.count) }
            catch { XCTFail("RR write failed: \(error)") }
            write.fulfill()
        }
        writer.waitForLiveRRWrites {
            do {
                let reader = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"), readOnly: true)
                XCTAssertEqual(try reader.liveRR(from: 1000, through: 1019), records)
            } catch { XCTFail("RR barrier read failed: \(error)") }
            barrier.fulfill()
        }
        wait(for: [write, barrier], timeout: 20, enforceOrder: true)
    }
}

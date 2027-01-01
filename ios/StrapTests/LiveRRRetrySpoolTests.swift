import Foundation
import SQLite3
import XCTest
@testable import Strap

final class LiveRRRetrySpoolTests: XCTestCase {
    private func rows(_ count: Int, start: Int = 1000) -> [LiveRRRecord] {
        (0..<count).map { offset in
            let unix = start + offset
            return LiveRRRecord(id: "rr-fixture-\(unix)", source: "test",
                receivedAtUnix: Double(unix) + 0.25,
                sample: LiveSample(unix: unix, heartRate: 60, rrIntervalsMS: [900, 950]))
        }
    }

    private func root() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    func testSpillAndRestartReplayPreserveAllIdentitiesAcrossSegments() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("captures/live-rr-retry")
        let original = rows(1500)
        var pending = Dictionary(uniqueKeysWithValues: original.map { ($0.id, $0) })
        let spool = LiveRRRetrySpool(directory: directory)
        XCTAssertEqual(try spool.spill(&pending), original.count)
        XCTAssertTrue(pending.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 6)
        let dbURL = root.appendingPathComponent("history.sqlite")
        do {
            let db = try HistoryDatabase(url: dbURL)
            let restarted = LiveRRRetrySpool(directory: directory)
            XCTAssertEqual(try restarted.replay(into: db), original.count)
            XCTAssertEqual(try db.liveRR(from: 1000, through: 2499), original)
        }
        let reopened = try HistoryDatabase(url: dbURL)
        XCTAssertEqual(try spool.replay(into: reopened), 0)
        XCTAssertEqual(try reopened.liveRRCount(), original.count)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).count, 6)
    }

    func testFailedSpillDoesNotDiscardMemoryRecords() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([1]).write(to: root)
        let spool = LiveRRRetrySpool(directory: root)
        let original = rows(30)
        var pending = Dictionary(uniqueKeysWithValues: original.map { ($0.id, $0) })
        XCTAssertThrowsError(try spool.spill(&pending))
        XCTAssertEqual(Set(pending.keys), Set(original.map(\.id)))
    }

    func testDamagedSegmentRetainedAndOtherSegmentsStillReplayed() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let spool = LiveRRRetrySpool(directory: root.appendingPathComponent("retry"))
        let damagedURL = try spool.retain(rows(10))
        let healthy = rows(20, start: 2000)
        _ = try spool.retain(healthy)
        let damaged = Data("damaged".utf8)
        try damaged.write(to: damagedURL)
        let db = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        XCTAssertThrowsError(try spool.replay(into: db))
        XCTAssertEqual(try db.liveRR(from: 0, through: 4000), healthy)
        XCTAssertEqual(try Data(contentsOf: damagedURL), damaged)
    }

    func testWriterFailureSpillsAndNewWriterRecoversWithoutOriginalRAM() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("history.json")
        let capture = root.appendingPathComponent("captures")
        let url = root.appendingPathComponent("history.sqlite")
        let db = try HistoryDatabase(url: url)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, """
            CREATE TRIGGER reject_rr_retry BEFORE INSERT ON live_rr_record
            BEGIN SELECT RAISE(ABORT, 'injected write failure'); END;
            """, nil, nil, nil), SQLITE_OK)
        let original = rows(600)
        do {
            let writer = HistoricalArchiveWriter(url: legacy, captureDirectory: capture)
            let failed = expectation(description: "failed write spilled")
            writer.persistLiveRR(original) { result in
                if case .success = result { XCTFail("Expected injected failure") }
                failed.fulfill()
            }
            wait(for: [failed], timeout: 20)
            XCTAssertEqual(try db.liveRRCount(), 0)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(
                at: capture.appendingPathComponent("live-rr-retry"),
                includingPropertiesForKeys: nil).count, 3)
        }
        XCTAssertEqual(sqlite3_exec(handle, "DROP TRIGGER reject_rr_retry", nil, nil, nil), SQLITE_OK)
        let restarted = HistoricalArchiveWriter(url: legacy, captureDirectory: capture)
        let recovered = expectation(description: "restart replays spill")
        restarted.importLegacyLiveRR([]) { result in
            do { XCTAssertEqual(try result.get(), original.count) }
            catch { XCTFail("Replay failed: \(error)") }
            recovered.fulfill()
        }
        wait(for: [recovered], timeout: 20)
        XCTAssertEqual(try db.liveRR(from: 1000, through: 1599), original)
    }

    func testExistingBackupNamespaceRetainsSpillAndRestoreCanReplayIt() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let documents = root.appendingPathComponent("documents")
        let original = rows(300)
        let spool = LiveRRRetrySpool(directory: documents.appendingPathComponent("captures/live-rr-retry"))
        var pending = Dictionary(uniqueKeysWithValues: original.map { ($0.id, $0) })
        try spool.spill(&pending)
        // Spilled rows need not be in the database yet.
        _ = try HistoryDatabase(url: source.appendingPathComponent("strap-history-v18.sqlite"))
        let zip = try PersistenceDiagnostics.write(support: source, documents: documents,
            preferences: [:], destinationDirectory: root, fullBackup: true)
        let preview = try StrapBackup.inspect(zip)
        defer { try? FileManager.default.removeItem(at: preview.folder) }
        XCTAssertEqual(preview.manifest.files.filter { $0.path.hasPrefix("captures/live-rr-retry/") }.count, 2)
        let target = root.appendingPathComponent("target")
        let restoredDocuments = root.appendingPathComponent("restored-documents")
        try StrapBackup.stage(preview, support: target)
        let suite = "RRRetryRestore-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try StrapBackup.activatePending(support: target, documents: restoredDocuments, defaults: defaults)
        let db = try HistoryDatabase(url: target.appendingPathComponent("strap-history-v18.sqlite"))
        let restored = LiveRRRetrySpool(directory: restoredDocuments.appendingPathComponent("captures/live-rr-retry"))
        XCTAssertEqual(try restored.replay(into: db), original.count)
        XCTAssertEqual(try db.liveRR(from: 1000, through: 1299), original)
    }
}

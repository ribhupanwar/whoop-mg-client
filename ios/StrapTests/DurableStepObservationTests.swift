import XCTest
import SQLite3
@testable import Strap

/// These tests use disposable real SQLite databases and the actual serial
/// archive writer; no live band, user archive, or ACK is involved.
final class DurableStepObservationTests: XCTestCase {
    private let a = "11111111-1111-1111-1111-111111111111"
    private let b = "22222222-2222-2222-2222-222222222222"
    private var folder: URL!
    private var now: Date!
    private var calendar: Calendar!
    private var base: Int!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        now = Date()
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        base = Int(calendar.startOfDay(for: now).timeIntervalSince1970) + 10
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func url(_ name: String) -> URL { folder.appendingPathComponent(name + ".sqlite") }

    private func wire(_ unix: Int, _ counter: Int, hr: UInt8 = 70,
                      selector: UInt8 = 0, index: Int? = nil) throws -> V18Sample {
        var bytes = [UInt8](repeating: 0, count: 112)
        bytes[0] = 0x2F; bytes[1] = 18; bytes[2] = 0x80
        for offset in 0..<4 {
            bytes[3 + offset] = UInt8(truncatingIfNeeded: (index ?? unix) >> (8 * offset))
            bytes[7 + offset] = UInt8(truncatingIfNeeded: unix >> (8 * offset))
        }
        bytes[14] = hr
        bytes[49] = UInt8(truncatingIfNeeded: counter)
        bytes[50] = UInt8(truncatingIfNeeded: counter >> 8)
        bytes[56] = selector
        return try XCTUnwrap(V18Decoder.decode(bytes))
    }

    @discardableResult
    private func commit(_ database: HistoryDatabase, _ rows: [V18Sample],
                        source: String?) throws -> HistoryDatabase.CommitProgress {
        try database.commitReportingProgress(rows, token: nil,
            stepEvidence: DurableStepObservation.batch(rows, source: source))
    }

    private func steps(_ database: HistoryDatabase, source: String) throws -> Int? {
        try database.durableStepSnapshot(source: source, now: now, calendar: calendar).steps
    }

    private func execute(_ path: URL, _ sql: String) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
    }

    private func persist(_ writer: HistoricalArchiveWriter, _ rows: [V18Sample],
                         source: String?) throws -> Result<HistoryDatabase.CommitProgress, Error> {
        let done = expectation(description: "serial archive callback")
        var result: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistRecordsReportingProgress(rows, stepEvidenceSource: source) {
            result = $0; done.fulfill()
        }
        wait(for: [done], timeout: 20)
        return try XCTUnwrap(result)
    }

    func testFailedReceiptTransactionAndEmptyFlushKeepOriginalTombstone() throws {
        for (index, middle) in try [wire(base + 1, 101, hr: 0),
                                    wire(base + 1, 101, selector: 0x40)].enumerated() {
            let writer = HistoricalArchiveWriter(url: folder.appendingPathComponent("writer\(index).json"))
            let first = try wire(base, 100)
            let last = try wire(base + 2, 104)
            _ = try persist(writer, [first], source: a).get()
            try execute(writer.databaseURL, """
                CREATE TRIGGER synthetic_receipt_failure BEFORE INSERT ON durable_step_observation_v1
                WHEN NEW.unix=\(middle.unix) BEGIN SELECT RAISE(ABORT,'synthetic receipt failure'); END
                """)
            XCTAssertThrowsError(try persist(writer, [middle], source: a).get())
            var reader = try HistoryDatabase(url: writer.databaseURL, readOnly: true)
            XCTAssertTrue(try reader.samples(from: middle.unix, through: middle.unix).isEmpty)
            try execute(writer.databaseURL, "DROP TRIGGER synthetic_receipt_failure")
            let flushed = expectation(description: "persist-only original pending flush")
            var flushResult: Result<Int, Error>?
            writer.flush { flushResult = $0; flushed.fulfill() }
            wait(for: [flushed], timeout: 20)
            _ = try XCTUnwrap(flushResult).get()
            _ = try persist(writer, [last], source: a).get()
            reader = try HistoryDatabase(url: writer.databaseURL, readOnly: true)
            XCTAssertEqual(try reader.samples(from: base, through: base + 2), [first, middle, last])
            XCTAssertEqual(try steps(reader, source: a), 0)
            XCTAssertNil(try steps(reader, source: b))
        }
    }

    func testExactDuplicateMixedSourceAndSelectedRowOwnership() throws {
        let database = try HistoryDatabase(url: url("conflicts"))
        let first = try wire(base, 100)
        let mid = try wire(base + 1, 103)
        let last = try wire(base + 2, 104)
        _ = try commit(database, [first, mid, last], source: a)
        XCTAssertEqual(try steps(database, source: a), 4)
        XCTAssertFalse(try commit(database, [mid], source: a).stepEvidenceChanged)
        _ = try database.commitReportingProgress([mid], token: nil)
        XCTAssertEqual(try steps(database, source: a), 4, "A generic byte-identical replay is not a new observation")
        _ = try commit(database, [mid], source: b)
        XCTAssertEqual(try steps(database, source: a), 0)
        XCTAssertNil(try steps(database, source: b))
        _ = try commit(database, [mid], source: a)
        XCTAssertEqual(try steps(database, source: a), 0, "A mixed-source barrier cannot be rehabilitated")
        XCTAssertEqual(try database.samples(from: base, through: base + 2), [first, mid, last])

        let other = try HistoryDatabase(url: url("rejected"))
        _ = try commit(other, [first, mid, last], source: a)
        let rejected = try wire(base + 1, 101, index: base + 999)
        _ = try commit(other, [rejected], source: a)
        XCTAssertEqual(try other.samples(from: mid.unix, through: mid.unix), [mid])
        XCTAssertEqual(try steps(other, source: a), 0)
    }

    func testMergeMissingRestoreExactProofAndRetainedConflict() throws {
        let archiveURL = url("source")
        let source = try HistoryDatabase(url: archiveURL)
        let rows = try [wire(base, 100), wire(base + 1, 102), wire(base + 2, 104)]
        _ = try commit(source, rows, source: a)
        let target = try HistoryDatabase(url: url("target"))
        try target.restoreMissing(token: "synthetic-step-exact", stream: { try $0(rows) },
            revisionArchive: archiveURL, accompanyingWrites: {})
        XCTAssertEqual(try steps(target, source: a), 4)
        XCTAssertNil(try steps(target, source: b))

        let conflict = try HistoryDatabase(url: url("retained"))
        let retained = try wire(base + 1, 101, index: base + 100)
        _ = try commit(conflict, [retained], source: b)
        try conflict.restoreMissing(token: "synthetic-step-conflict", stream: { try $0(rows) },
            revisionArchive: archiveURL, accompanyingWrites: {})
        XCTAssertEqual(try conflict.samples(from: retained.unix, through: retained.unix), [retained])
        XCTAssertEqual(try steps(conflict, source: a), 0)
        XCTAssertNil(try steps(conflict, source: b))
    }

    func testOlderAndMalformedProofRestoreDoNotInventSourceOrChangeRaw() throws {
        let archiveURL = url("legacy")
        let archive = try HistoryDatabase(url: archiveURL)
        let rows = try [wire(base, 100), wire(base + 1, 104)]
        _ = try commit(archive, rows, source: a)
        try execute(archiveURL, "DROP TABLE durable_step_observation_v1")
        let legacy = try HistoryDatabase(url: url("legacyTarget"))
        try legacy.restoreMissing(token: "synthetic-legacy", stream: { try $0(rows) },
            revisionArchive: archiveURL, accompanyingWrites: {})
        XCTAssertEqual(try legacy.samples(from: base, through: base + 1), rows)
        XCTAssertNil(try steps(legacy, source: a))

        try execute(archiveURL, """
            CREATE TABLE durable_step_observation_v1(unix,device_identifier,state,counter,selector);
            INSERT INTO durable_step_observation_v1 VALUES(\(base!), '\(a)', '1', 100, 0)
            """)
        let rejected = try HistoryDatabase(url: url("malformedTarget"))
        XCTAssertThrowsError(try rejected.restoreMissing(token: "synthetic-malformed", stream: { try $0(rows) },
            revisionArchive: archiveURL, accompanyingWrites: {}))
        XCTAssertTrue(try rejected.samples(from: base, through: base + 1).isEmpty)
    }

    func testLegacyUnownedMiddleAndLocalDayBoundary() throws {
        let database = try HistoryDatabase(url: url("day"))
        let rows = try [wire(base, 100), wire(base + 1, 101), wire(base + 2, 104)]
        _ = try database.commitReportingProgress(rows, token: nil)
        XCTAssertNil(try steps(database, source: a))
        // A raw legacy row receives no new identity merely because the
        // preferred device is A. Only an exact admitted row can be proof.
        let fresh = try HistoryDatabase(url: url("scope"))
        _ = try commit(fresh, [rows[0]], source: a)
        _ = try fresh.commitReportingProgress([rows[1]], token: nil)
        _ = try commit(fresh, [rows[2]], source: a)
        XCTAssertEqual(try steps(fresh, source: a), 0)
        XCTAssertNil(try steps(fresh, source: b))

        var shifted = calendar!
        shifted.timeZone = TimeZone(secondsFromGMT: 19_800)!
        let start = Int(shifted.startOfDay(for: now).timeIntervalSince1970)
        let zone = try HistoryDatabase(url: url("zone"))
        let zoneRows = try [wire(start - 1, 90), wire(start, 100), wire(start + 1, 103)]
        _ = try commit(zone, zoneRows, source: a)
        XCTAssertEqual(try zone.durableStepSnapshot(source: a, now: now, calendar: shifted).steps, 3)
    }
    func testBandPublicationCurrentSourceAndUnpairFence() throws {
        // Explicitly isolate the raw archive and use only existing test hooks.
        let captures = folder.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures,
                            archiveURL: url("band-publication"))
        let database = try HistoryDatabase(url: band.databaseURLForTesting)
        // Use the actual system-local calendar for the UI projection.
        let local = Calendar.current
        let t = Int(local.startOfDay(for: Date()).timeIntervalSince1970) + 10
        _ = try commit(database, [wire(t, 100), wire(t + 1, 103)], source: a)
        _ = try commit(database, [wire(t + 20, 200), wire(t + 21, 205)], source: b)
        band.setPreferredBandIDForTesting(a)
        band.setPreferredBandIDForTesting(b)
        let deadline = Date().addingTimeInterval(5)
        while band.recordedTodayFromLedger != 5 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(band.recordedTodayFromLedger, 5)
        band.setPreferredBandIDForTesting(a)
        band.setPreferredBandIDForTesting(nil)
        XCTAssertNil(band.recordedTodayFromLedger)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNil(band.recordedTodayFromLedger, "A delayed read cannot publish after unpair")
        band.setPreferredBandIDForTesting(a)
        let returnDeadline = Date().addingTimeInterval(5)
        while band.recordedTodayFromLedger != 3 && Date() < returnDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(band.recordedTodayFromLedger, 3, "Original verified source remains durable")
    }

    func testOlderExplicitMixedReplayAndNoNewBackfillReceipt() throws {
        let writer = HistoricalArchiveWriter(url: folder.appendingPathComponent("older.json"))
        _ = try persist(writer, [], source: nil).get()
        let older = base - 6 * 86_400
        let rows = try [wire(older, 100), wire(older + 1, 104)]
        _ = try persist(writer, rows, source: a).get()
        let reader = try HistoryDatabase(url: writer.databaseURL, readOnly: true)
        let past = Date(timeIntervalSince1970: Double(older + 60))
        XCTAssertNil(try reader.durableStepSnapshot(source: a, now: past, calendar: calendar).steps,
                     "A full backfill outside the admission horizon does not mint receipts")
        // Model a receipt legitimately written when those seconds were recent.
        try execute(writer.databaseURL, """
            INSERT INTO durable_step_observation_v1 VALUES(\(older),'\(a)',1,100,0);
            INSERT INTO durable_step_observation_v1 VALUES(\(older + 1),'\(a)',1,104,0)
            """)
        XCTAssertEqual(try reader.durableStepSnapshot(source: a, now: past, calendar: calendar).steps, 4)
        _ = try persist(writer, rows, source: b).get()
        XCTAssertNil(try reader.durableStepSnapshot(source: a, now: past, calendar: calendar).steps)
        XCTAssertNil(try reader.durableStepSnapshot(source: b, now: past, calendar: calendar).steps)
        XCTAssertEqual(try reader.samples(from: older, through: older + 1), rows)
    }

    func testLegacyRestoreCannotAttachRawToAnOrphanReceipt() throws {
        let archiveURL = url("orphanSource")
        let archive = try HistoryDatabase(url: archiveURL)
        let rows = try [wire(base, 700), wire(base + 1, 705)]
        _ = try archive.commitReportingProgress(rows, token: nil)
        try execute(archiveURL, "DROP TABLE durable_step_observation_v1")
        let targetURL = url("orphanTarget")
        let target = try HistoryDatabase(url: targetURL)
        // Malformed target only; a supported atomic commit never creates it.
        try execute(targetURL, """
            INSERT INTO durable_step_observation_v1 VALUES(\(base!),'\(a)',1,100,0);
            INSERT INTO durable_step_observation_v1 VALUES(\(base + 1),'\(a)',1,104,0)
            """)
        XCTAssertThrowsError(try target.restoreMissing(token: "synthetic-orphan", stream: { try $0(rows) },
            revisionArchive: archiveURL, accompanyingWrites: {}))
        XCTAssertTrue(try target.samples(from: base, through: base + 1).isEmpty)
        XCTAssertNil(try steps(target, source: a))
    }

}

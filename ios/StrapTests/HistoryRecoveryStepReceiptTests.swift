import Foundation
import SQLite3
import XCTest
@testable import Strap

/// Disposable SQLite snapshots only. No band traffic, saved user history or ACK.
final class HistoryRecoveryStepReceiptTests: XCTestCase {
    private struct Injected: Error {}
    private let a = "11111111-1111-1111-1111-111111111111"
    private let b = "22222222-2222-2222-2222-222222222222"
    private var folder: URL!
    private var now: Date!
    private var calendar: Calendar!
    private var base: Int!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        now = Date()
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        base = Int(calendar.startOfDay(for: now).timeIntervalSince1970) + 10
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func fixture(_ name: String) throws -> URL {
        let dir = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.sqlite")
    }

    private func rows(_ unix: Int, middle: Int = 102) throws -> [V18Sample] {
        try [100, middle, 104].enumerated().map { offset, steps in
            var bytes = [UInt8](repeating: 0, count: 112)
            bytes[0] = 0x2F; bytes[1] = 18; bytes[2] = 0x80; bytes[14] = 70
            for i in 0..<4 {
                bytes[3 + i] = UInt8(truncatingIfNeeded: (unix + offset) >> (8 * i))
                bytes[7 + i] = UInt8(truncatingIfNeeded: (unix + offset) >> (8 * i))
            }
            bytes[49] = UInt8(truncatingIfNeeded: steps)
            bytes[50] = UInt8(truncatingIfNeeded: steps >> 8)
            return try XCTUnwrap(V18Decoder.decode(bytes))
        }
    }

    private func sql(_ url: URL, _ text: String) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, text, nil, nil, nil), SQLITE_OK)
    }

    private func seed(_ url: URL, _ rows: [V18Sample], source: String?, legacy: Bool = false) throws {
        do {
            let db = try HistoryDatabase(url: url)
            _ = try db.commitReportingProgress(rows, token: nil,
                stepEvidence: DurableStepObservation.batch(rows, source: source))
        }
        if legacy { try sql(url, "DROP TABLE durable_step_observation_v1") }
    }

    private func begin(_ url: URL, originals: [String] = []) throws {
        let marker: [String: Any] = ["phase": "building", "evidence": originals, "rows": 0,
            "salvage": ["samples": 0, "liveRR": 0, "revisionFrames": 0, "unreadableRows": 0, "unreadableSources": 0]]
        try JSONSerialization.data(withJSONObject: marker).write(to: HistoryCorruptionRecovery.markerURL(for: url))
    }

    private func replaceSyntheticActive(_ url: URL, rows: [V18Sample], source: String?, legacy: Bool = false) throws -> String {
        let saved = try HistoryCorruptionEvidence.preserve(databaseURL: url)
        for suffix in ["", "-wal", "-shm"] {
            let path = url.path + suffix
            if FileManager.default.fileExists(atPath: path) { try FileManager.default.removeItem(atPath: path) }
        }
        try seed(url, rows, source: source, legacy: legacy)
        return saved.lastPathComponent
    }

    private func projection(_ url: URL, source: String, at date: Date? = nil) throws -> Int? {
        try HistoryDatabase(url: url, readOnly: true).durableStepSnapshot(source: source,
            now: date ?? now, calendar: calendar).steps
    }

    private func assertHeld(_ url: URL) throws {
        let original = try Data(contentsOf: url)
        let wal = URL(fileURLWithPath: url.path + "-wal")
        let originalWAL = try? Data(contentsOf: wal)
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: url)) { error in
            XCTAssertTrue(error is HistoryCorruptionRecovery.AuthorityBlocked, "Unexpected recovery error: \(error)")
        }
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try? Data(contentsOf: wal), originalWAL)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(url))
    }

    func testTypedReceiptSurvivesRecoveryAndBackupRestore() throws {
        let active = try fixture("qualified")
        let original = try rows(base)
        try seed(active, original, source: a)
        XCTAssertEqual(try projection(active, source: a), 4)
        try begin(active)
        _ = try HistoryCorruptionRecovery.recover(databaseURL: active)
        XCTAssertEqual(try projection(active, source: a), 4)
        XCTAssertNil(try projection(active, source: b))
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(active))
        let readOnly = try HistoryDatabase(url: active, readOnly: true)
        XCTAssertEqual(try readOnly.samples(from: base, through: base + 2), original)

        let backup = folder.appendingPathComponent("snapshot.sqlite")
        do {
            var source: OpaquePointer?, destination: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(active.path, &source, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
            defer { sqlite3_close(source) }
            XCTAssertEqual(sqlite3_open_v2(backup.path, &destination, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
            defer { sqlite3_close(destination) }
            let transfer = try XCTUnwrap(sqlite3_backup_init(destination, "main", source, "main"))
            XCTAssertEqual(sqlite3_backup_step(transfer, -1), SQLITE_DONE)
            XCTAssertEqual(sqlite3_backup_finish(transfer), SQLITE_OK)
        }
        let restoredURL = folder.appendingPathComponent("restored.sqlite")
        let restored = try HistoryDatabase(url: restoredURL)
        try restored.restoreMissing(token: "recovered-step-backup", stream: { try $0(original) },
            revisionArchive: backup, accompanyingWrites: {})
        XCTAssertEqual(try restored.durableStepSnapshot(source: a, now: now, calendar: calendar).steps, 4)
        XCTAssertNil(try restored.durableStepSnapshot(source: b, now: now, calendar: calendar).steps)
    }

    func testOldReceiptsAndLegacyRawHaveDistinctAuthority() throws {
        let oldUnix = base - 6 * 86_400
        let old = try fixture("old")
        let original = try rows(oldUnix)
        try seed(old, original, source: nil)
        // Simulate actual archived receipts admitted six days ago. Ordinary
        // live admissions at that age intentionally do not mint new receipts.
        for row in original {
            try sql(old, "INSERT INTO durable_step_observation_v1 VALUES(\(row.unix),'\(a)',1,\(try XCTUnwrap(row.stepCounter)),0)")
        }
        try begin(old)
        _ = try HistoryCorruptionRecovery.recover(databaseURL: old)
        XCTAssertEqual(try projection(old, source: a, at: Date(timeIntervalSince1970: Double(oldUnix + 30))), 4)
        let legacy = try fixture("legacy")
        try seed(legacy, try rows(base), source: nil, legacy: true)
        try begin(legacy)
        _ = try HistoryCorruptionRecovery.recover(databaseURL: legacy)
        XCTAssertNil(try projection(legacy, source: a))
        XCTAssertNil(try projection(legacy, source: b))
    }

    func testExactLegacyDuplicateAndKnownReceiptAcrossBothOrders() throws {
        let original = try rows(base)
        for legacyFirst in [true, false] {
            let active = try fixture("duplicate-\(legacyFirst)")
            try seed(active, original, source: legacyFirst ? nil : a, legacy: legacyFirst)
            let prior = try replaceSyntheticActive(active, rows: original,
                source: legacyFirst ? a : nil, legacy: !legacyFirst)
            try begin(active, originals: [prior])
            _ = try HistoryCorruptionRecovery.recover(databaseURL: active)
            XCTAssertEqual(try projection(active, source: a), 4)
            XCTAssertNil(try projection(active, source: b))
        }
    }

    func testContradictoryOriginalReceiptsAndCompetingRawHoldBothOrders() throws {
        let original = try rows(base)
        let otherRaw = try rows(base, middle: 101)
        for reverse in [false, true] {
            let mixed = try fixture("mixed-\(reverse)")
            try seed(mixed, original, source: reverse ? b : a)
            let mixedPrior = try replaceSyntheticActive(mixed, rows: original, source: reverse ? a : b)
            try begin(mixed, originals: [mixedPrior]); try assertHeld(mixed)

            let explicitUnknown = try fixture("unknown-\(reverse)")
            try seed(explicitUnknown, original, source: reverse ? nil : a)
            let unknownPrior = try replaceSyntheticActive(explicitUnknown, rows: original, source: reverse ? a : nil)
            try begin(explicitUnknown, originals: [unknownPrior]); try assertHeld(explicitUnknown)

            let conflicting = try fixture("raw-\(reverse)")
            try seed(conflicting, reverse ? otherRaw : original, source: reverse ? nil : a, legacy: reverse)
            let rawPrior = try replaceSyntheticActive(conflicting, rows: reverse ? original : otherRaw,
                source: reverse ? a : nil, legacy: !reverse)
            try begin(conflicting, originals: [rawPrior]); try assertHeld(conflicting)
        }
    }

    func testMalformedOrOrphanAndUnreadableCompetingEvidenceHold() throws {
        let original = try rows(base)
        for (index, statement) in [
            "UPDATE durable_step_observation_v1 SET counter=777 WHERE unix=\(base!)",
            "DELETE FROM history_sample WHERE unix=\(base!)",
            "ALTER TABLE durable_step_observation_v1 ADD COLUMN unknown_qualifier TEXT"
        ].enumerated() {
            let active = try fixture("bad-\(index)")
            try seed(active, original, source: a); try sql(active, statement)
            try begin(active); try assertHeld(active)
        }
        let incomplete = try fixture("incomplete-other")
        try seed(incomplete, original, source: nil, legacy: true)
        try sql(incomplete, "INSERT INTO history_sample(unix,payload) VALUES(\(base! + 30),x'01')")
        let prior = try replaceSyntheticActive(incomplete, rows: original, source: a)
        try begin(incomplete, originals: [prior]); try assertHeld(incomplete)
    }

    func testViewBackedOrWrongStorageRawCannotCertifyStepAuthority() throws {
        let original = try rows(base)
        let viewSQL = """
            ALTER TABLE history_sample RENAME TO synthetic_raw_shadow;
            CREATE VIEW history_sample AS SELECT unix,payload FROM synthetic_raw_shadow;
            """
        let own = try fixture("view-own")
        try seed(own, original, source: a); try sql(own, viewSQL)
        try begin(own); try assertHeld(own)

        for reverse in [false, true] {
            let competing = try fixture("view-other-\(reverse)")
            try seed(competing, original, source: reverse ? a : nil, legacy: !reverse)
            if !reverse { try sql(competing, viewSQL) }
            let prior = try replaceSyntheticActive(competing, rows: original,
                source: reverse ? nil : a, legacy: reverse)
            if reverse { try sql(competing, viewSQL) }
            try begin(competing, originals: [prior]); try assertHeld(competing)
        }
        let wrongStorage = try fixture("text-payload")
        try seed(wrongStorage, original, source: nil, legacy: true)
        // SQLite may coerce TEXT to BLOB bytes in a read API. This is not
        // proof that the unsupported storage class supplied canonical raw.
        try sql(wrongStorage, "UPDATE history_sample SET payload=CAST(payload AS TEXT)")
        let prior = try replaceSyntheticActive(wrongStorage, rows: original, source: a)
        try begin(wrongStorage, originals: [prior]); try assertHeld(wrongStorage)
    }

    func testUnsupportedReceiptlessRawReportsIncompleteWithoutInventingAuthority() throws {
        let original = try rows(base)
        let view = try fixture("view-no-proof")
        try seed(view, original, source: nil, legacy: true)
        try sql(view, """
            ALTER TABLE history_sample RENAME TO synthetic_raw_shadow;
            CREATE VIEW history_sample AS SELECT unix,payload FROM synthetic_raw_shadow;
            """)
        try begin(view)
        var report: HistoryCorruptionRecovery.Salvage?
        _ = try HistoryCorruptionRecovery.recover(databaseURL: view, report: { report = $0 })
        XCTAssertFalse(try XCTUnwrap(report).complete)
        XCTAssertEqual(try XCTUnwrap(report).unreadableSources, 1)
        XCTAssertNil(try projection(view, source: a))

        let wrongStorage = try fixture("text-no-proof")
        try seed(wrongStorage, original, source: nil, legacy: true)
        try sql(wrongStorage, "UPDATE history_sample SET payload=CAST(payload AS TEXT)")
        try begin(wrongStorage)
        _ = try HistoryCorruptionRecovery.recover(databaseURL: wrongStorage, report: { report = $0 })
        XCTAssertFalse(try XCTUnwrap(report).complete)
        XCTAssertEqual(try XCTUnwrap(report).unreadableSources, 1)
        XCTAssertNil(try projection(wrongStorage, source: a))

        let absent = try fixture("absent-legacy-raw")
        try seed(absent, [], source: nil, legacy: true)
        try sql(absent, "DROP TABLE history_sample")
        try begin(absent)
        _ = try HistoryCorruptionRecovery.recover(databaseURL: absent, report: { report = $0 })
        XCTAssertTrue(try XCTUnwrap(report).complete, "A genuinely absent legacy table is not unreadable metadata")
        XCTAssertNil(try projection(absent, source: a))
    }

    func testInterruptedExactReceiptStageRetriesAndUniqueStageHolds() throws {
        let original = try rows(base)
        let active = try fixture("retry")
        try seed(active, original, source: a); try begin(active)
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: active,
            additionalRecovery: { rebuilt in
                XCTAssertEqual(try rebuilt.durableStepSnapshot(source: self.a, now: self.now, calendar: self.calendar).steps, 4)
                throw Injected()
            })) { XCTAssertTrue($0 is Injected) }
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(active))
        _ = try HistoryCorruptionRecovery.recover(databaseURL: active)
        XCTAssertEqual(try projection(active, source: a), 4)
        let unique = try fixture("unique")
        try seed(unique, original, source: nil, legacy: true)
        let staged = unique.deletingLastPathComponent().appendingPathComponent("recovering-history.sqlite")
        try seed(staged, original, source: a)
        let exact = try Data(contentsOf: staged)
        try begin(unique); try assertHeld(unique)
        XCTAssertEqual(try Data(contentsOf: staged), exact)
        XCTAssertEqual(try projection(staged, source: a), 4)
    }
}

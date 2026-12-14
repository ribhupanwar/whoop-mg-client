import SQLite3
import XCTest
@testable import Strap

final class HistoryCorruptionEvidenceTests: XCTestCase {
    private struct Injected: Error {}
    private let base = 1_800_000_000
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private var archiveURL: URL { directory.appendingPathComponent("history.json") }
    private var databaseURL: URL { directory.appendingPathComponent("history.sqlite") }
    private var quarantine: URL { HistoryCorruptionEvidence.quarantineDirectory(for: databaseURL) }

    private func sample(_ offset: Int) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(offset),
                                     unix: UInt32(base + offset), subsecQ15: 0),
            heartRate: 62, rrIntervalsMS: [920], dynamicAccelG: 0.02,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: 100, stepCadence: nil, activityClass: 0,
            skinTempC: 33.4, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 2, cardiacFlags: nil, hrQualityFlags: 5,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    private func rows(at url: URL) throws -> Int {
        try HistoryDatabase(url: url).samples(from: base, through: base + 10_000).count
    }

    private func seed(_ count: Int, at url: URL) throws {
        let database = try HistoryDatabase(url: url)
        XCTAssertEqual(try database.commit((0..<count).map { sample($0) }, token: "seed"), count)
    }

    /// Damages one index page: the integrity check fails, history rows stay readable.
    private func damageIndexPage() throws {
        var page = 0
        var pageSize = 0
        do {
            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
            defer { sqlite3_close(handle) }
            func number(_ sql: String) throws -> Int {
                var statement: OpaquePointer?
                XCTAssertEqual(sqlite3_prepare_v2(handle, sql, -1, &statement, nil), SQLITE_OK)
                defer { sqlite3_finalize(statement) }
                XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
                return Int(sqlite3_column_int64(statement, 0))
            }
            page = try number("SELECT rootpage FROM sqlite_master WHERE name = 'live_rr_unix'")
            pageSize = try number("PRAGMA page_size")
            XCTAssertEqual(sqlite3_wal_checkpoint_v2(handle, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil), SQLITE_OK)
        }
        let file = try FileHandle(forWritingTo: databaseURL)
        defer { try? file.close() }
        try file.seek(toOffset: UInt64((page - 1) * pageSize))
        try file.write(contentsOf: Data(repeating: 0xAA, count: pageSize))
        XCTAssertFalse(HistoryDatabase.quickCheckIntegrity(at: databaseURL).ok)
    }

    private func merge(_ writer: HistoricalArchiveWriter) throws -> [V18Sample] {
        let done = expectation(description: "merge")
        var outcome: Result<[V18Sample], Error>?
        writer.merge([]) { outcome = $0; done.fulfill() }
        wait(for: [done], timeout: 20)
        return try XCTUnwrap(outcome).get()
    }

    private func writeMarker(phase: String) throws {
        let json = "{\"phase\":\"\(phase)\",\"evidence\":[],\"rows\":3,\"salvage\":" +
            "{\"samples\":0,\"liveRR\":0,\"revisionFrames\":0,\"unreadableRows\":0,\"unreadableSources\":0}}"
        try Data(json.utf8).write(to: HistoryCorruptionRecovery.markerURL(for: databaseURL))
    }

    // MARK: - Evidence

    func testRowsThatExistOnlyInTheWALSurviveInAVerifiedPair() throws {
        let writer = try HistoryDatabase(url: databaseURL)
        XCTAssertEqual(try writer.commit((0..<12).map { sample($0) }, token: "seed"), 12)
        try withExtendedLifetime(writer) {
            let mainOnly = directory.appendingPathComponent("main-only.sqlite")
            try FileManager.default.copyItem(at: databaseURL, to: mainOnly)
            XCTAssertEqual(try rows(at: mainOnly), 0, "A main-file copy alone loses committed rows")

            let preserved = try HistoryCorruptionEvidence.preserve(databaseURL: databaseURL)
            XCTAssertEqual(try HistoryCorruptionEvidence.preserve(databaseURL: databaseURL), preserved)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: quarantine.path).count, 2)

            // A truncated copy is detected and replaced, never trusted by name.
            try Data().write(to: preserved)
            XCTAssertEqual(try HistoryCorruptionEvidence.preserve(databaseURL: databaseURL), preserved)
            XCTAssertEqual(try rows(at: preserved), 12)
        }
    }

    // MARK: - Recovery

    func testHealthyDatabaseIsLeftAlone() throws {
        try seed(3, at: databaseURL)
        XCTAssertEqual(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL), .healthy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: quarantine.path))
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(databaseURL))
    }

    func testReadableRowsAreSalvagedFromACorruptDatabase() throws {
        try seed(500, at: databaseURL)
        try damageIndexPage()
        var salvage = HistoryCorruptionRecovery.Salvage()
        let outcome = try HistoryCorruptionRecovery.recover(databaseURL: databaseURL, report: { salvage = $0 })
        guard case .recovered(let evidence, let restored) = outcome else {
            return XCTFail("Expected recovery")
        }
        XCTAssertEqual(restored, 500)
        XCTAssertEqual(salvage.samples, 500)
        XCTAssertTrue(FileManager.default.fileExists(atPath: evidence.path))
        XCTAssertTrue(HistoryDatabase.quickCheckIntegrity(at: databaseURL).ok)
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(databaseURL))
        XCTAssertEqual(try rows(at: databaseURL), 500)
    }

    func testFailedRebuildKeepsTheOriginalAndResumes() throws {
        try seed(40, at: databaseURL)
        try damageIndexPage()
        let original = try Data(contentsOf: databaseURL)
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(
            databaseURL: databaseURL, additionalRecovery: { _ in throw Injected() }))
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))

        guard case .recovered(_, let restored) = try HistoryCorruptionRecovery.recover(databaseURL: databaseURL)
        else { return XCTFail("Expected resumed recovery") }
        XCTAssertEqual(restored, 40)
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(databaseURL))
    }

    func testWriterResumesAnInterruptedRebuildWithoutLosingRows() throws {
        try seed(5, at: databaseURL)
        try writeMarker(phase: "building")
        let writer = HistoricalArchiveWriter(url: archiveURL,
                                             captureDirectory: directory.appendingPathComponent("captures"))
        XCTAssertEqual(try merge(writer).count, 5)
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(databaseURL))
    }

    func testWriterFinishesAnInterruptedPromotion() throws {
        let staged = directory.appendingPathComponent("recovering-history.sqlite")
        try seed(3, at: staged)
        try Data("CORRUPT".utf8).write(to: databaseURL)
        try writeMarker(phase: "promoting")
        let writer = HistoricalArchiveWriter(url: archiveURL,
                                             captureDirectory: directory.appendingPathComponent("captures"))
        XCTAssertEqual(try merge(writer).count, 3)
        XCTAssertFalse(HistoryCorruptionRecovery.isPending(databaseURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
    }

    func testMissingPromotionStageDoesNotAcceptCorruptOriginal() throws {
        let original = Data("CORRUPT".utf8)
        try original.write(to: databaseURL)
        try writeMarker(phase: "promoting")
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL))
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
    }

    func testInvalidMarkerDoesNotGuessQuarantineOwnership() throws {
        try seed(3, at: databaseURL)
        try Data("broken marker".utf8).write(to: HistoryCorruptionRecovery.markerURL(for: databaseURL))
        XCTAssertThrowsError(try HistoryCorruptionRecovery.recover(databaseURL: databaseURL))
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(databaseURL))
        XCTAssertEqual(try rows(at: databaseURL), 3)
    }

    // MARK: - Corrupted-row handling

    func testValidIncomingRowReplacesAnUndecodableStoredRow() throws {
        try seed(3, at: databaseURL)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let damage = "UPDATE history_sample SET payload = x'00' WHERE unix = \(base + 1)"
        XCTAssertEqual(sqlite3_exec(handle, damage, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)

        let database = try HistoryDatabase(url: databaseURL)
        // The valid row must be stored, not skipped while the commit reports success.
        XCTAssertEqual(try database.commit([sample(1)]), 1)
        XCTAssertEqual(try database.samples(from: base, through: base + 10).count, 3)
        XCTAssertEqual(try database.historySampleCount(), 3)
    }

    func testSalvagePreservesVerifiedCaptureInventoryOwnershipWithoutDefaults() throws {
        do {
            let db = try HistoryDatabase(url: databaseURL)
            try db.commit([sample(0), sample(1)])
            try db.registerCaptureSource(filename: "owned-a.jsonl", source: "BAND-SALVAGE-A", confidence: "explicit_runtime")
            try db.registerCaptureSource(filename: "owned-b.jsonl", source: "BAND-SALVAGE-B", confidence: "verified_payload_anchor")
            try db.registerCaptureSource(filename: "unverified.jsonl", source: "BAND-UNVERIFIED", confidence: "unverified")
        }
        // Corrupt an unrelated index, not the entire file. The verified
        // ownership table must remain readable in the quarantined evidence.
        try damageIndexPage()

        let outcome = try HistoryCorruptionRecovery.recover(databaseURL: databaseURL)
        guard case .recovered(_, let restored) = outcome else {
            return XCTFail("Expected corruption recovery")
        }
        XCTAssertEqual(restored, 2)
        let rebuilt = try HistoryDatabase(url: databaseURL)
        XCTAssertEqual(try rebuilt.attributedSource(forCapture: "owned-a.jsonl"), "BAND-SALVAGE-A")
        XCTAssertEqual(try rebuilt.attributedSource(forCapture: "owned-b.jsonl"), "BAND-SALVAGE-B")
        XCTAssertEqual(try rebuilt.captureInventoryEntry(filename: "owned-b.jsonl")?.sourceConfidence, "verified_payload_anchor")
        XCTAssertNil(try rebuilt.attributedSource(forCapture: "unverified.jsonl"))
        XCTAssertEqual(try rebuilt.historySampleCount(), 2)
    }

    func testCompletelyDestroyedInventoryDoesNotInventCaptureOwnership() throws {
        do {
            let db = try HistoryDatabase(url: databaseURL)
            try db.registerCaptureSource(filename: "lost.jsonl", source: "BAND-LOST")
        }
        // A seven-byte replacement contains no SQLite pages or ownership.
        let destroyed = Data("CORRUPT".utf8)
        try destroyed.write(to: databaseURL)
        guard case .recovered(let evidence, _) = try HistoryCorruptionRecovery.recover(databaseURL: databaseURL) else {
            return XCTFail("Expected corruption recovery")
        }
        XCTAssertEqual(try Data(contentsOf: evidence), destroyed)
        let rebuilt = try HistoryDatabase(url: databaseURL)
        XCTAssertNil(try rebuilt.attributedSource(forCapture: "lost.jsonl"))
    }
}

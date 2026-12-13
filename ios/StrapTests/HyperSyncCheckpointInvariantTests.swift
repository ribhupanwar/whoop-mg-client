import XCTest
@testable import Strap

/// HyperSync V5 P0 invariants at the archive-writer boundary: persist-only
/// checkpoints, durable chunks, process restart, reconnect replay and the
/// final hydration. These run in CI on a simulator with synthetic rows. They do
/// not execute BandLink or a real strap.
final class HyperSyncCheckpointInvariantTests: XCTestCase {
    private let base = 1_800_000_000
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private var archiveURL: URL { directory.appendingPathComponent("old.json") }

    private func fixture(_ unix: Int, hr: Int = 60, rr: [Int] = [900]) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: 0.01,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: 10, stepCadence: nil, activityClass: 0,
            skinTempC: 33, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 2, cardiacFlags: nil, hrQualityFlags: 5,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
        )
    }

    private func rows(_ range: Range<Int>) -> [V18Sample] { range.map { fixture(base + $0) } }

    private func chunk(_ rows: [V18Sample], token: String, _ writer: HistoricalArchiveWriter) throws -> HistoryDatabase.CommitProgress {
        let done = expectation(description: "chunk \(token)")
        var outcome: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistChunkReportingProgress(rows, token: token) { outcome = $0; done.fulfill() }
        wait(for: [done], timeout: 30)
        return try XCTUnwrap(outcome).get()
    }

    private func checkpoint(_ rows: [V18Sample], _ writer: HistoricalArchiveWriter) throws -> HistoryDatabase.CommitProgress {
        let done = expectation(description: "checkpoint")
        var outcome: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistRecordsReportingProgress(rows) { outcome = $0; done.fulfill() }
        wait(for: [done], timeout: 30)
        return try XCTUnwrap(outcome).get()
    }

    private func hydrate(_ rows: [V18Sample], _ writer: HistoricalArchiveWriter) throws -> [V18Sample] {
        let done = expectation(description: "hydrate")
        var outcome: Result<(samples: [V18Sample], progress: HistoryDatabase.CommitProgress), Error>?
        writer.mergeReportingProgress(rows) { outcome = $0; done.fulfill() }
        wait(for: [done], timeout: 30)
        return try XCTUnwrap(outcome).get().samples
    }

    func testCheckpointNeitherAdvancesNorClearsTheAckCursor() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        XCTAssertEqual(try chunk(rows(0..<10), token: "ack-1", writer).changed, 10)
        XCTAssertEqual(try checkpoint(rows(10..<15), writer).changed, 5)
        let reader = try HistoryDatabase(url: writer.databaseURL)
        XCTAssertEqual(try reader.metadata("last_history_chunk"), "ack-1",
                       "A checkpoint is not a strap ACK frontier")
        XCTAssertEqual(try chunk(rows(15..<20), token: "ack-2", writer).changed, 5)
        XCTAssertEqual(try reader.metadata("last_history_chunk"), "ack-2")
        XCTAssertEqual(writer.hydrationCount, 0)
    }

    func testInterruptedDrainRecoversEverythingCommittedAfterProcessRestart() throws {
        var first: HistoricalArchiveWriter? = HistoricalArchiveWriter(url: archiveURL)
        XCTAssertEqual(try chunk(rows(0..<100), token: "sealed", first!).changed, 100)
        XCTAssertEqual(try checkpoint(rows(100..<130), first!).changed, 30, "Unsealed tail checkpoint")
        XCTAssertEqual(first!.hydrationCount, 0)
        first = nil // process death: no further callbacks, no hydration

        let restarted = HistoricalArchiveWriter(url: archiveURL)
        let window = try hydrate([], restarted)
        XCTAssertEqual(window, rows(0..<130))
        XCTAssertEqual(restarted.hydrationCount, 1)
        let reader = try HistoryDatabase(url: restarted.databaseURL)
        XCTAssertEqual(try reader.metadata("last_history_chunk"), "sealed")
    }

    func testReconnectReplayAddsOnlyMissingSeconds() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        XCTAssertEqual(try chunk(rows(0..<50), token: "before-disconnect", writer).changed, 50)
        // The strap re-sends an overlapping range after reconnect.
        let replay = try chunk(rows(25..<80), token: "after-reconnect", writer)
        XCTAssertEqual(replay.changed, 30)
        XCTAssertEqual(replay.newestInserted, base + 79)
        XCTAssertEqual(try hydrate([], writer), rows(0..<80))
    }

    func testDuplicateCheckpointsAreIdempotent() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        let batch = rows(0..<20)
        XCTAssertEqual(try checkpoint(batch, writer).changed, 20)
        let replay = try checkpoint(batch, writer)
        XCTAssertEqual(replay.changed, 0)
        XCTAssertNil(replay.newestInserted)
        XCTAssertEqual(try checkpoint(batch, writer).changed, 0)
        XCTAssertEqual(try hydrate([], writer), batch)
    }

    func testCheckpointKeepsRecordSelectionRules() throws {
        let original = fixture(base)
        let invalid = fixture(base, hr: 0, rr: [800, 900, 1000])
        let richer = fixture(base, rr: [900, 910])

        let keep = HistoricalArchiveWriter(url: archiveURL)
        XCTAssertEqual(try chunk([richer], token: "a", keep).changed, 1)
        XCTAssertEqual(try checkpoint([original, invalid], keep).changed, 0)
        XCTAssertEqual(try hydrate([], keep), [richer], "A checkpoint must not demote a better stored packet")

        let upgrade = HistoricalArchiveWriter(url: directory.appendingPathComponent("second.json"))
        XCTAssertEqual(try chunk([original], token: "a", upgrade).changed, 1)
        XCTAssertEqual(try checkpoint([richer], upgrade).changed, 1)
        XCTAssertEqual(try hydrate([], upgrade), [richer])
    }

    func testFinalHydrationContainsEverySecondFromInterleavedChunksAndCheckpoints() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        var expected: [V18Sample] = []
        for round in 0..<10 {
            let sealed = rows(round * 100 ..< round * 100 + 60)
            let tail = rows(round * 100 + 60 ..< round * 100 + 100)
            expected += sealed + tail
            // Out-of-order delivery inside a batch must not matter.
            XCTAssertEqual(try chunk(sealed.reversed(), token: "t\(round)", writer).changed, 60)
            XCTAssertEqual(try checkpoint(tail.reversed(), writer).changed, 40)
            // A repeated checkpoint between chunks changes nothing.
            XCTAssertEqual(try checkpoint(tail, writer).changed, 0)
        }
        XCTAssertEqual(writer.hydrationCount, 0, "No hydration across the whole drain")
        let window = try hydrate([], writer)
        XCTAssertEqual(writer.hydrationCount, 1)
        XCTAssertEqual(window, expected.sorted { $0.unix < $1.unix })
        XCTAssertEqual(window.count, 1_000)
    }

    func testFailedCheckpointKeepsRowsForRetryWithoutLoss() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        // A directory at the database path makes the open fail deterministically.
        try FileManager.default.createDirectory(at: writer.databaseURL, withIntermediateDirectories: true)
        let failed = expectation(description: "checkpoint fails")
        var outcome: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistRecordsReportingProgress(rows(0..<5)) { outcome = $0; failed.fulfill() }
        guard XCTWaiter.wait(for: [failed], timeout: 30) == .completed else {
            return XCTFail("Checkpoint did not complete")
        }
        if case .success = try XCTUnwrap(outcome) { return XCTFail("Fixture must fail the checkpoint") }

        try FileManager.default.removeItem(at: writer.databaseURL)
        XCTAssertEqual(try hydrate(rows(5..<8), writer), rows(0..<8),
                       "Rows from the failed checkpoint are retried with the next commit")
    }
}

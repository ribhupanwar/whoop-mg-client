import XCTest
@testable import Strap

/// HyperSync V5 P0. These tests run in CI on a simulator. They verify routing
/// decisions and the writer's hydration counter. They are not on-device
/// memory or CPU measurements.
final class HistoryArchiveMergePolicyTests: XCTestCase {
    private var directory: URL!
    private var writer: HistoricalArchiveWriter!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        writer = HistoricalArchiveWriter(url: directory.appendingPathComponent("old.json"))
    }
    override func tearDownWithError() throws {
        writer = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func fixture(_ unix: Int) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
            heartRate: 60, rrIntervalsMS: [900], dynamicAccelG: 0.01,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: 10, stepCadence: nil, activityClass: 0,
            skinTempC: 33, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 2, cardiacFlags: nil, hrQualityFlags: 5,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
        )
    }

    private func persistOnly(_ rows: [V18Sample]) throws -> Int {
        let done = expectation(description: "persist-only commit")
        var outcome: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistRecordsReportingProgress(rows) { outcome = $0; done.fulfill() }
        wait(for: [done], timeout: 20)
        return try XCTUnwrap(outcome).get().changed
    }

    private func hydrate(_ rows: [V18Sample], incremental: Bool = false) throws -> [V18Sample] {
        let done = expectation(description: "hydrating merge")
        var outcome: Result<(samples: [V18Sample], progress: HistoryDatabase.CommitProgress), Error>?
        writer.mergeReportingProgress(rows, incremental: incremental) { outcome = $0; done.fulfill() }
        wait(for: [done], timeout: 20)
        return try XCTUnwrap(outcome).get().samples
    }

    func testRouteMatrix() {
        XCTAssertEqual(HistoryArchiveMergePolicy.route(foregroundActive: true, drainActive: false), .persistAndHydrate)
        XCTAssertEqual(HistoryArchiveMergePolicy.route(foregroundActive: true, drainActive: true), .persistOnly)
        XCTAssertEqual(HistoryArchiveMergePolicy.route(foregroundActive: false, drainActive: false), .persistOnly)
        XCTAssertEqual(HistoryArchiveMergePolicy.route(foregroundActive: false, drainActive: true), .persistOnly)
    }

    func testPersistOnlyCommitsRowsWithoutHydrating() throws {
        let rows = (0..<10).map { fixture(1_800_000_000 + $0) }
        XCTAssertEqual(try persistOnly(rows), 10)
        XCTAssertEqual(writer.hydrationCount, 0)
        let stored = try HistoryDatabase(url: writer.databaseURL)
        XCTAssertEqual(try stored.recentSamples(), rows)
    }

    func testHydratingMergeReusesUnchangedWindowAndInvalidatesOnWrite() throws {
        let rows = (0..<5).map { fixture(1_800_000_000 + $0) }
        XCTAssertEqual(try hydrate(rows), rows)
        XCTAssertEqual(writer.hydrationCount, 1)
        XCTAssertEqual(try hydrate([]), rows)
        XCTAssertEqual(writer.hydrationCount, 1, "Unchanged window must reuse the cached hydration")
        let additional = fixture(1_800_000_005)
        XCTAssertEqual(try hydrate([additional]), rows + [additional])
        XCTAssertEqual(writer.hydrationCount, 2, "New durable sample must invalidate the cache")
    }

    func testIncrementalHydrationReusesWindowAndIncludesOutOfOrderCommit() throws {
        let start = 1_800_000_000
        let first = fixture(start)
        let second = fixture(start + 2)
        let missing = fixture(start + 1)
        XCTAssertEqual(try hydrate([first, second], incremental: true), [first, second])
        XCTAssertEqual(writer.hydrationCount, 1)
        XCTAssertEqual(try hydrate([], incremental: true), [first, second])
        XCTAssertEqual(writer.hydrationCount, 1)
        XCTAssertEqual(try persistOnly([missing]), 1)
        XCTAssertEqual(try hydrate([], incremental: true), [first, missing, second])
        XCTAssertEqual(writer.hydrationCount, 2)
        XCTAssertEqual(try hydrate([], incremental: true), [first, missing, second])
        XCTAssertEqual(writer.hydrationCount, 2)
    }

    /// Replays the call pattern of a foreground drain: many periodic checkpoints,
    /// then one final merge once the drain has ended. Routing comes from the
    /// policy under test, so this models BandLink but does not execute it.
    func testForegroundDrainCheckpointsHydrateOnlyAtDrainEnd() throws {
        let base = 1_800_000_000
        var committed: [V18Sample] = []
        for checkpoint in 0..<30 {
            let rows = (0..<60).map { fixture(base + checkpoint * 60 + $0) }
            committed += rows
            switch HistoryArchiveMergePolicy.route(foregroundActive: true, drainActive: true) {
            case .persistOnly:
                XCTAssertEqual(try persistOnly(rows), 60)
            case .persistAndHydrate:
                _ = try hydrate(rows)
            }
        }
        XCTAssertEqual(writer.hydrationCount, 0, "No hydration while the drain is active")

        // Drain ended: the same foreground state now permits one hydration.
        XCTAssertEqual(HistoryArchiveMergePolicy.route(foregroundActive: true, drainActive: false), .persistAndHydrate)
        let window = try hydrate([])
        XCTAssertEqual(writer.hydrationCount, 1)
        XCTAssertEqual(window, committed, "Persist-only checkpoints lose no rows")
    }

    func testReplayedCheckpointIsIdempotentOnPersistOnlyPath() throws {
        let rows = (0..<20).map { fixture(1_800_000_000 + $0) }
        XCTAssertEqual(try persistOnly(rows), 20)
        XCTAssertEqual(try persistOnly(rows), 0)
        XCTAssertEqual(try hydrate([]), rows)
    }
}

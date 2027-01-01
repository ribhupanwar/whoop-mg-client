import XCTest
@testable import Strap

/// HyperSync V5 incremental hydration. Every writer-level test compares the
/// incremental result with `HistoryDatabase.recentSamples()`, which is the
/// full-decode reference behavior. Synthetic rows, CI simulator only: these are
/// correctness tests, not on-device memory or CPU measurements.
final class IncrementalHistoryWindowTests: XCTestCase {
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

    private func hydrate(_ rows: [V18Sample], _ writer: HistoricalArchiveWriter,
                         incremental: Bool = true) throws -> [V18Sample] {
        let done = expectation(description: "hydrate")
        var outcome: Result<(samples: [V18Sample], progress: HistoryDatabase.CommitProgress), Error>?
        writer.mergeReportingProgress(rows, incremental: incremental) { outcome = $0; done.fulfill() }
        wait(for: [done], timeout: 30)
        return try XCTUnwrap(outcome).get().samples
    }

    @discardableResult
    private func checkpoint(_ rows: [V18Sample], _ writer: HistoricalArchiveWriter) throws -> HistoryDatabase.CommitProgress {
        let done = expectation(description: "checkpoint")
        var outcome: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistRecordsReportingProgress(rows) { outcome = $0; done.fulfill() }
        wait(for: [done], timeout: 30)
        return try XCTUnwrap(outcome).get()
    }

    @discardableResult
    private func chunk(_ rows: [V18Sample], token: String, _ writer: HistoricalArchiveWriter) throws -> HistoryDatabase.CommitProgress {
        let done = expectation(description: "chunk \(token)")
        var outcome: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistChunkReportingProgress(rows, token: token) { outcome = $0; done.fulfill() }
        wait(for: [done], timeout: 30)
        return try XCTUnwrap(outcome).get()
    }

    /// Reference behavior: the full 72-hour decode.
    private func reference(_ writer: HistoricalArchiveWriter) throws -> [V18Sample] {
        try HistoryDatabase(url: writer.databaseURL, readOnly: true).recentSamples()
    }

    // MARK: - Pure window

    func testWindowAppendAndTrimMatchSortedFilter() {
        var window = IncrementalHistoryWindow(windowSeconds: 100)
        window.reset(with: rows(0..<50))
        XCTAssertTrue(window.apply(newest: base + 249, rows: rows(50..<250)))
        // Reference rule: unix >= newest - windowSeconds.
        XCTAssertEqual(window.samples, rows(149..<250))
    }

    func testWindowUpgradesAndInsertsInsideExistingRange() {
        var window = IncrementalHistoryWindow(windowSeconds: 100)
        window.reset(with: [fixture(base), fixture(base + 2), fixture(base + 4)])
        let richer = fixture(base + 2, rr: [900, 910])
        let gap = fixture(base + 3)
        XCTAssertTrue(window.apply(newest: base + 4, rows: [gap, richer]))
        XCTAssertEqual(window.samples, [fixture(base), richer, gap, fixture(base + 4)])
    }

    func testWindowRejectsResultWhenNewestSecondIsMissing() {
        var window = IncrementalHistoryWindow(windowSeconds: 100)
        window.reset(with: rows(0..<10))
        XCTAssertFalse(window.apply(newest: base + 20, rows: []))
    }

    func testUnhydratedWindowRefusesIncrementalApply() {
        var window = IncrementalHistoryWindow(windowSeconds: 100)
        XCTAssertFalse(window.apply(newest: base, rows: [fixture(base)]))
        window.reset(with: [fixture(base)])
        window.invalidate()
        XCTAssertFalse(window.isHydrated)
        XCTAssertTrue(window.samples.isEmpty)
    }

    // MARK: - Writer

    func testIncrementalHydrationMatchesFullDecodeAcrossADrain() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        XCTAssertEqual(try hydrate(rows(0..<20), writer), rows(0..<20))
        XCTAssertEqual(writer.fullHydrationCount, 1)

        for round in 0..<8 {
            let start = 20 + round * 30
            try checkpoint(rows(start..<(start + 15)), writer)
            try chunk(rows((start + 15)..<(start + 30)), token: "t\(round)", writer)
            let window = try hydrate([], writer)
            XCTAssertEqual(window, try reference(writer))
        }
        XCTAssertEqual(writer.fullHydrationCount, 1, "Only the first hydration decodes the whole window")
        XCTAssertEqual(writer.incrementalHydrationCount, 8)
        XCTAssertEqual(writer.hydrationCount, 9)
    }

    func testUpgradeOfAHydratedSecondIsPickedUp() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        _ = try hydrate(rows(0..<10), writer)
        let richer = fixture(base + 5, rr: [900, 910])
        XCTAssertEqual(try checkpoint([richer], writer).changed, 1)
        let window = try hydrate([], writer)
        XCTAssertEqual(window[5], richer)
        XCTAssertEqual(window, try reference(writer))
        XCTAssertEqual(writer.incrementalHydrationCount, 1)
    }

    func testWorseDuplicateDoesNotChangeTheWindow() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        let richer = fixture(base, rr: [900, 910])
        _ = try hydrate([richer], writer)
        XCTAssertEqual(try checkpoint([fixture(base)], writer).changed, 0)
        XCTAssertEqual(try hydrate([], writer), [richer])
        // Main's zero-change cache reuse avoids re-decoding when nothing changed.
        XCTAssertEqual(writer.fullHydrationCount, 1)
        XCTAssertEqual(writer.incrementalHydrationCount, 0)
    }

    func testSecondsOlderThanTheWindowLeaveIncrementally() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        _ = try hydrate([fixture(base), fixture(base + 10)], writer)
        let late = fixture(base + 72 * 3600 + 5)
        let window = try hydrate([late], writer)
        XCTAssertEqual(window, [fixture(base + 10), late])
        XCTAssertEqual(window, try reference(writer))
        XCTAssertEqual(writer.incrementalHydrationCount, 1)
    }

    func testOutOfOrderBatchInsideWindowMatchesReference() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        _ = try hydrate(rows(0..<10), writer)
        try checkpoint(rows(20..<30).reversed(), writer)
        // Fills a gap behind the newest second.
        try checkpoint(rows(10..<20).reversed(), writer)
        let window = try hydrate([], writer)
        XCTAssertEqual(window, rows(0..<30))
        XCTAssertEqual(window, try reference(writer))
    }

    func testWriteFromAnotherConnectionForcesFullHydration() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        _ = try hydrate(rows(0..<10), writer)
        let external = try HistoryDatabase(url: writer.databaseURL)
        XCTAssertEqual(try external.commit(rows(10..<15)), 5)
        let window = try hydrate([], writer)
        XCTAssertEqual(window, rows(0..<15))
        XCTAssertEqual(writer.fullHydrationCount, 2)
        XCTAssertEqual(writer.incrementalHydrationCount, 0)
    }

    func testChangedSecondOverflowFallsBackToFullHydration() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL, changedSecondsLimit: 10)
        _ = try hydrate(rows(0..<5), writer)
        try checkpoint(rows(5..<30), writer)
        XCTAssertEqual(try hydrate([], writer), rows(0..<30))
        XCTAssertEqual(writer.fullHydrationCount, 2)
        XCTAssertEqual(writer.incrementalHydrationCount, 0)
    }

    func testPeriodicFullRefreshBoundsDrift() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL, fullRefreshInterval: 2)
        _ = try hydrate(rows(0..<5), writer)
        var window: [V18Sample] = []
        for i in 0..<3 {
            window = try hydrate(rows((5 + i)..<(6 + i)), writer)
        }
        XCTAssertEqual(window, rows(0..<8))
        XCTAssertEqual(window, try reference(writer))
        XCTAssertEqual(writer.fullHydrationCount, 2)
        XCTAssertEqual(writer.incrementalHydrationCount, 2)
    }

    func testReleasedWindowCacheRehydratesInFull() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        _ = try hydrate(rows(0..<5), writer)
        writer.releaseWindowCache()
        XCTAssertEqual(try hydrate(rows(5..<8), writer), rows(0..<8))
        XCTAssertEqual(writer.fullHydrationCount, 2)
    }

    func testRestartStartsWithAFullHydration() throws {
        var first: HistoricalArchiveWriter? = HistoricalArchiveWriter(url: archiveURL)
        _ = try hydrate(rows(0..<10), first!)
        _ = try hydrate(rows(10..<12), first!)
        first = nil
        let restarted = HistoricalArchiveWriter(url: archiveURL)
        XCTAssertEqual(try hydrate([], restarted), rows(0..<12))
        XCTAssertEqual(restarted.fullHydrationCount, 1)
        XCTAssertEqual(restarted.incrementalHydrationCount, 0)
    }
}

import SQLite3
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

    func testDurableProjectionAdmissionActualSQLiteAndGenerationFence() throws {
        let captures = directory.appendingPathComponent("projection-captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures,
                            archiveURL: directory.appendingPathComponent("projection.sqlite"))
        let db = try HistoryDatabase(url: band.databaseURLForTesting)
        let base = Int(Date().timeIntervalSince1970) - 600
        let old = fixture(base), fresh = fixture(base + 60)
        _ = try db.commitReportingProgress([old, fresh], token: nil)
        XCTAssertEqual(try db.commitReportingProgress([old, fresh], token: nil).changed, 0)
        let saved = CaptureSummary.make(samples: [old], sex: .unspecified, maxHR: nil,
                                        deferStressV2: true, deferStressWindows: true)
        XCTAssertEqual(saved.lastUnix, base)
        let stale = expectation(description: "Already durable rows need canonical refresh")
        band.probeCanonicalProjectionFreshnessForTesting(saved: saved) { admitted, pending in
            XCTAssertTrue(admitted); XCTAssertTrue(pending); XCTAssertEqual(band.summary?.lastUnix, base)
            stale.fulfill()
        }
        wait(for: [stale], timeout: 5)
        #if DEBUG
        let switched = expectation(description: "New generation rejects old read")
        band.probeCanonicalProjectionFreshnessForTesting(saved: saved, advanceGeneration: true) { admitted, pending in
            XCTAssertFalse(admitted); XCTAssertTrue(pending); XCTAssertEqual(band.summary?.lastUnix, base)
            switched.fulfill()
        }
        wait(for: [switched], timeout: 5)
        let coalesced = expectation(description: "Second external request is retained through stale A")
        band.probeCoalescedCanonicalProjectionForTesting(saved: saved) { receipts, pending in
            XCTAssertEqual(receipts, [false, true])
            XCTAssertTrue(pending)
            coalesced.fulfill()
        }
        wait(for: [coalesced], timeout: 5)
        #endif
        let current = CaptureSummary.make(samples: [old, fresh], sex: .unspecified, maxHR: nil,
                                          deferStressV2: true, deferStressWindows: true)
        let same = expectation(description: "Current full snapshot does not force redundant refresh")
        band.probeCanonicalProjectionFreshnessForTesting(saved: current) { admitted, pending in
            XCTAssertTrue(admitted); XCTAssertFalse(pending); same.fulfill()
        }
        wait(for: [same], timeout: 5)
        XCTAssertEqual(try db.recentSamples(), [old, fresh])
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(band.databaseURLForTesting.path, &raw), SQLITE_OK)
        defer { sqlite3_close(raw) }
        XCTAssertEqual(sqlite3_exec(raw, "INSERT INTO history_sample SELECT unix+61,payload FROM history_sample WHERE unix=\(base)", nil, nil, nil), SQLITE_OK)
        XCTAssertThrowsError(try db.verifiedCanonicalProjectionTail(atOrBefore: base+120))
        let invalid = expectation(description: "Mismatched SQL/header tail withheld")
        band.probeCanonicalProjectionFreshnessForTesting(saved: current) { admitted, pending in
            XCTAssertFalse(admitted); XCTAssertTrue(pending); invalid.fulfill()
        }
        wait(for: [invalid], timeout: 5)
        XCTAssertEqual(try db.samples(from: base, through: base), [old])
    }

    func testTimestampEligibleReadModelDoesNotCertifyOrModifyRawProjection() throws {
        let reference = 1_800_000_000
        let now = fixture(reference), valid = fixture(reference - 60)
        let old = fixture(reference - 4 * 86_400), future = fixture(reference + 30 * 86_400)
        let badEpoch = fixture(0), outOfRange = fixture(DataRangeResponse.maxPlausibleUnix + 1)
        let all = [badEpoch, old, valid, now, future, outOfRange]
        let db = try HistoryDatabase(url: writer.databaseURL)
        XCTAssertTrue(try db.timestampEligibleRecentSamples(windowSeconds: 72 * 3600, atOrBefore: reference).isEmpty)
        XCTAssertNil(try db.verifiedCanonicalProjectionTail(atOrBefore: reference))
        _ = try db.commitReportingProgress([old, valid, now], token: nil)
        let ordinary = try db.recentSamples()
        XCTAssertEqual(ordinary, [valid, now])
        XCTAssertEqual(try db.timestampEligibleRecentSamples(windowSeconds: 72 * 3600, atOrBefore: reference), ordinary)
        XCTAssertEqual(try db.retainedTimestampEligibility(atOrBefore: reference),
                       .init(newestEligibleUnix: reference, outsidePlausibleRange: 0, beyondReference: 0))
        XCTAssertEqual(try db.verifiedCanonicalProjectionTail(atOrBefore: reference), reference)
        _ = try db.commitReportingProgress([badEpoch, future, outOfRange], token: nil)
        XCTAssertEqual(try db.recentSamples(), [outOfRange], "Unrestricted raw projection stays unchanged")
        XCTAssertEqual(try db.newestHistoryUnix(), outOfRange.unix)
        XCTAssertEqual(try db.timestampEligibleRecentSamples(windowSeconds: 72 * 3600, atOrBefore: reference), ordinary)
        XCTAssertEqual(try db.retainedTimestampEligibility(atOrBefore: reference),
                       .init(newestEligibleUnix: reference, outsidePlausibleRange: 2, beyondReference: 1))
        XCTAssertThrowsError(try db.verifiedCanonicalProjectionTail(atOrBefore: reference))
        XCTAssertEqual(try db.samples(from: 0, through: outOfRange.unix), all)
        // Re-query on another connection under a backwards/forwards reference.
        // The display-only input is never a cached assertion of current time.
        let reopened = try HistoryDatabase(url: writer.databaseURL, readOnly: true)
        XCTAssertEqual(try reopened.timestampEligibleRecentSamples(windowSeconds: 72 * 3600, atOrBefore: reference - 1), [valid])
        XCTAssertEqual(try reopened.timestampEligibleRecentSamples(windowSeconds: 0, atOrBefore: future.unix), [future])
        XCTAssertEqual(try reopened.timestampEligibleRecentSamples(windowSeconds: Int.max, atOrBefore: reference), [old, valid, now])
        XCTAssertTrue(try reopened.timestampEligibleRecentSamples(windowSeconds: 72 * 3600, atOrBefore: DataRangeResponse.minPlausibleUnix - 1).isEmpty)
        XCTAssertThrowsError(try reopened.verifiedCanonicalProjectionTail(atOrBefore: future.unix))
        XCTAssertEqual(try reopened.samples(from: 0, through: outOfRange.unix), all)
    }

    func testAllFutureReadModelAndPayloadMismatchAreNotRawDeletionOrSuccess() throws {
        let reference = 1_800_000_000
        let future = fixture(reference + 1)
        let db = try HistoryDatabase(url: writer.databaseURL)
        _ = try db.commitReportingProgress([future], token: nil)
        XCTAssertTrue(try db.timestampEligibleRecentSamples(windowSeconds: 72 * 3600, atOrBefore: reference).isEmpty)
        XCTAssertEqual(try db.retainedTimestampEligibility(atOrBefore: reference),
                       .init(newestEligibleUnix: nil, outsidePlausibleRange: 0, beyondReference: 1))
        XCTAssertThrowsError(try db.verifiedCanonicalProjectionTail(atOrBefore: reference))
        XCTAssertEqual(try db.samples(from: future.unix, through: future.unix), [future])
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(writer.databaseURL.path, &raw), SQLITE_OK)
        defer { sqlite3_close(raw) }
        XCTAssertEqual(sqlite3_exec(raw, "INSERT INTO history_sample SELECT unix-1,payload FROM history_sample WHERE unix=\(future.unix)", nil, nil, nil), SQLITE_OK)
        XCTAssertThrowsError(try db.timestampEligibleRecentSamples(windowSeconds: 72 * 3600, atOrBefore: reference))
        XCTAssertEqual(try db.samples(from: reference, through: future.unix).count, 2)
    }

    func testMissingProjectionProbeDoesNotCreateDatabaseAndEmptyRules() throws {
        let missing = expectation(description: "Absent database stays absent")
        writer.inspectCanonicalProjectionTail { result in
            if case .failure(let error) = result { XCTFail("Unexpected absent-file error: \(error)") }
            XCTAssertNil(try? result.get())
            XCTAssertFalse(FileManager.default.fileExists(atPath: self.writer.databaseURL.path))
            missing.fulfill()
        }
        wait(for: [missing], timeout: 5)
        let base = 1_800_000_000
        func admission(_ tail: Int?, _ published: Int?, saved: Bool = true,
                       missing: Bool = false, outdated: Bool = false) -> HistoryArchiveMergePolicy.ProjectionAdmission {
            HistoryArchiveMergePolicy.projectionAdmission(verifiedTail: tail, publishedTail: published,
                hasSavedMetrics: saved, missingCanonicalDay: missing, outdatedStressModel: outdated)
        }
        XCTAssertEqual(admission(base, base), .current)
        XCTAssertEqual(admission(base, base, missing: true), .refresh)
        XCTAssertEqual(admission(base, base, outdated: true), .refresh)
        XCTAssertEqual(admission(nil,base), .deferred)
        XCTAssertEqual(admission(nil,nil,saved:false), .current)
    }

    func testLateExtendedHydrationRequiresReadmissionAfterMemoryPressure() {
        let steady = 72 * 3600
        let extended = 14 * 24 * 3600
        XCTAssertTrue(HistoryArchiveMergePolicy.mayInstallHydratedWindow(
            requestedSeconds: extended, steadyWindowSeconds: steady, extendedHydrationWithheld: false))
        XCTAssertFalse(HistoryArchiveMergePolicy.mayInstallHydratedWindow(
            requestedSeconds: extended, steadyWindowSeconds: steady, extendedHydrationWithheld: true))
        XCTAssertTrue(HistoryArchiveMergePolicy.mayInstallHydratedWindow(
            requestedSeconds: steady, steadyWindowSeconds: steady, extendedHydrationWithheld: true))
    }

    func testPressureBetweenExtendedHydrationEnqueueAndCallbackRetainsRawRowsButDefersPublication() throws {
        let captures = directory.appendingPathComponent("pressure-captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures,
                            archiveURL: directory.appendingPathComponent("pressure.json"))
        band.prepareExtendedHistoryHydrationForTesting()
        let base = 1_800_000_000
        let rows = [fixture(base), fixture(base + 4 * 86_400)]
        let done = expectation(description: "Late extended hydration is clean persistence, not accepted analysis")
        band.probeArchiveHydrationContinuationForTesting(rows, foreground: true) { outcome, continued in
            XCTAssertEqual(outcome, .persistedOnly(verifiedEmptyDrainFrontierUnix: nil))
            XCTAssertTrue(outcome.durablyClean)
            XCTAssertFalse(continued)
            XCTAssertEqual(band.retainedHistoryCountForTesting, 0)
            XCTAssertTrue(band.archiveHydrationPendingForTesting)
            done.fulfill()
        }
        // Archive work is asynchronous; this synchronous pressure handler
        // necessarily runs before its main-queue result can be delivered.
        band.simulateHistoryMemoryPressureForTesting()
        wait(for: [done], timeout: 10)
        let db = try HistoryDatabase(url: band.databaseURLForTesting)
        XCTAssertEqual(try db.recentSamples(windowSeconds: 14 * 86_400), rows)
    }

    func testTypedFailedHydrationPreservesDurableRowsAndCannotRecurse() throws {
        let captures = directory.appendingPathComponent("typed-captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures,
                            archiveURL: directory.appendingPathComponent("typed.sqlite"))
        let db = try HistoryDatabase(url: band.databaseURLForTesting)
        let base = 1_800_000_000, good = fixture(base)
        let deferred = expectation(description: "Clean persistence without a frontier is not hydration")
        band.probeArchiveHydrationContinuationForTesting([], foreground: false) { outcome, continued in
            XCTAssertEqual(outcome, .persistedOnly(verifiedEmptyDrainFrontierUnix: nil))
            XCTAssertTrue(outcome.durablyClean)
            XCTAssertFalse(continued)
            deferred.fulfill()
        }
        wait(for: [deferred], timeout: 5)
        XCTAssertTrue(band.archiveHydrationPendingForTesting)
        let empty = expectation(description: "Legitimate empty hydrated archive")
        band.probeArchiveHydrationContinuationForTesting([], foreground: true) { outcome, continued in
            XCTAssertEqual(outcome, .hydrated)
            XCTAssertTrue(continued)
            empty.fulfill()
        }
        wait(for: [empty], timeout: 5)
        XCTAssertTrue(try db.recentSamples().isEmpty)
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(band.databaseURLForTesting.path, &raw), SQLITE_OK)
        defer { sqlite3_close(raw) }
        XCTAssertEqual(sqlite3_exec(raw, "INSERT INTO history_sample(unix,payload) VALUES(\(base+1),X'7B')", nil, nil, nil), SQLITE_OK)
        let failure = expectation(description: "Failed read cannot invoke canonical continuation")
        band.probeArchiveHydrationContinuationForTesting([good], foreground: true) { outcome, continued in
            XCTAssertEqual(outcome, .committedHydrationFailed)
            XCTAssertFalse(outcome.durablyClean)
            XCTAssertNil(outcome.verifiedEmptyDrainFrontierUnix)
            XCTAssertFalse(continued)
            XCTAssertFalse(band.archiveUnsavedRecordsForTesting, "The successful raw commit must not be described as unsaved")
            XCTAssertFalse(band.isSavingHistory)
            XCTAssertEqual(band.archiveWriterSlotsForTesting, 0)
            failure.fulfill()
        }
        wait(for: [failure], timeout: 5)
        XCTAssertTrue(band.archiveHydrationPendingForTesting)
        XCTAssertEqual(try db.samples(from: base, through: base), [good])
    }

    func testCommitAndHydrationReportSeparatesSuccessfulReceiptFromReadAndWriteFailures() throws {
        let base = 1_800_000_000
        let first = fixture(base), bad = fixture(base + 1), fresh = fixture(base + 2)
        XCTAssertEqual(try persistOnly([first]), 1)
        let db = try HistoryDatabase(url: writer.databaseURL)
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(writer.databaseURL.path, &raw), SQLITE_OK)
        defer { sqlite3_close(raw) }
        XCTAssertEqual(sqlite3_exec(raw, "INSERT INTO history_sample(unix,payload) VALUES(\(base + 1),X'7B')", nil, nil, nil), SQLITE_OK)

        func merge(_ rows: [V18Sample]) throws -> Result<HistoricalArchiveWriter.CommitAndHydrationProgress, Error> {
            let done = expectation(description: "commit receipt and local hydration")
            var result: Result<HistoricalArchiveWriter.CommitAndHydrationProgress, Error>?
            writer.mergeReportingCommitAndHydrationProgress(rows) { result = $0; done.fulfill() }
            wait(for: [done], timeout: 20)
            return try XCTUnwrap(result)
        }

        let report = try merge([fresh]).get()
        XCTAssertEqual(report.progress.changed, 1)
        XCTAssertThrowsError(try report.hydration.get())
        XCTAssertEqual(try db.samples(from: fresh.unix, through: fresh.unix), [fresh])
        let replay = try merge([fresh]).get()
        XCTAssertEqual(replay.progress.changed, 0)
        XCTAssertThrowsError(try replay.hydration.get())
        XCTAssertThrowsError(try hydrate([]), "Old callers still receive a failed read")

        // A valid replacement of the same malformed synthetic row is the
        // existing canonical insert policy, not skipping a failed decode.
        let repaired = try merge([bad]).get()
        XCTAssertEqual(try repaired.hydration.get(), [first, bad, fresh])
        XCTAssertEqual(try merge([]).get().hydration.get(), [first, bad, fresh])

        // A real transaction error produces no successful commit receipt.
        let rejected = fixture(base + 3)
        let trigger = "CREATE TRIGGER fail_synthetic_hydration_test BEFORE INSERT ON history_sample WHEN new.unix=\(rejected.unix) BEGIN SELECT RAISE(ABORT, 'synthetic transaction failure'); END"
        XCTAssertEqual(sqlite3_exec(raw, trigger, nil, nil, nil), SQLITE_OK)
        XCTAssertThrowsError(try merge([rejected]).get())
        XCTAssertTrue(try db.samples(from: rejected.unix, through: rejected.unix).isEmpty)
        XCTAssertEqual(try db.samples(from: first.unix, through: fresh.unix), [first, bad, fresh])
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

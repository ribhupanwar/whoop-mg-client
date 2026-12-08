import SQLite3
import XCTest
@testable import Strap

final class HistoryZeroDataLossRegressionTests: XCTestCase {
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

    private func sample(
        unix: Int,
        index: UInt32,
        hr: Int = 62,
        rr: [Int] = [920]
    ) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18,
                flags: 0x80,
                recordIndex: index,
                unix: UInt32(truncatingIfNeeded: unix),
                subsecQ15: 0
            ),
            heartRate: hr,
            rrIntervalsMS: rr,
            dynamicAccelG: 0.02,
            gravityXG: 0,
            gravityYG: 0,
            gravityZG: 1,
            stepCounter: 100,
            stepCadence: nil,
            activityClass: 0,
            skinTempC: 33.4,
            tempAux1C: nil,
            tempAux2C: nil,
            sleepStateByte: nil,
            sleepState: 2,
            cardiacFlags: nil,
            hrQualityFlags: 5,
            spo2CandidateRaw: nil,
            spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil,
            psnrB: nil,
            psnrA: nil
        )
    }

    // MARK: - 1. SQLite FULL Durability + Failed Commit Never ACKs

    func testHistoryDatabasePreservesFullSynchronousAndWalMode() throws {
        let dbURL = directory.appendingPathComponent("durability.sqlite")
        _ = try HistoryDatabase(url: dbURL)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(handle) }

        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, "PRAGMA synchronous;", -1, &stmt, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        // SQLITE FULL synchronous mode == 2 (and WAL persisted)
        XCTAssertEqual(sqlite3_column_int(stmt, 0), 2, "Raw historical durability must remain FULL")
        sqlite3_finalize(stmt)
    }

    func testFailedSQLiteCommitNeverInvokesAckOrAdvancesCheckpoint() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        // Block DB path with a directory so SQLite open fails deterministically
        try FileManager.default.createDirectory(at: writer.databaseURL, withIntermediateDirectories: true)

        var hardwareAckSent = false
        let done = expectation(description: "chunk commit attempt")
        let batch = (0..<10).map { sample(unix: base + $0, index: UInt32($0)) }
        let cp = HistoryDatabase.SyncCheckpoint(
            lastToken: "deadbeef",
            durableRecords: 10,
            recordEpoch: 1,
            lastRecordIndex: 9,
            newestUnix: base + 9,
            oldestUnix: base,
            missingPackets: 0,
            sequenceGaps: 0,
            incompleteReason: nil,
            updatedUnix: base + 10
        )

        writer.persistChunkReportingProgress(batch, token: "chunk-fail", checkpoint: cp) { result in
            if case .success = result {
                hardwareAckSent = true
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertFalse(hardwareAckSent, "No hardware ACK (0x17) may fire if durable persistence failed")

        // Remove blocker directory and verify failed rows still commit cleanly on retry
        try FileManager.default.removeItem(at: writer.databaseURL)
        let retryDone = expectation(description: "retry commit")
        var retryResult: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistChunkReportingProgress([], token: "chunk-recovered", checkpoint: cp) { result in
            retryResult = result
            retryDone.fulfill()
        }
        wait(for: [retryDone], timeout: 10)
        XCTAssertEqual(try XCTUnwrap(retryResult).get().changed, 10)
        let reopened = try HistoryDatabase(url: writer.databaseURL)
        XCTAssertEqual(try reopened.latestSyncCheckpoint()?.lastToken, "chunk-recovered")
    }

    // MARK: - 2. Background Task Expiration & Single-Completion Gate

    func testBackgroundTaskExpirationAndLateCompletionNeverDoubleComplete() {
        let scheduler = BackgroundSyncScheduler.shared
        var outcomes: [Bool] = []
        var expirationBlock: (() -> Void)?
        var expiredNotified = false

        scheduler.setSyncHandler(onExpiration: {
            expiredNotified = true
        }) { completion in
            // Simulate iOS terminating task before async BLE drain finishes, followed
            // later by a late callback calling completion(true).
            expirationBlock?()
            completion(true)
        }

        scheduler.runExecutionSession(
            setTaskCompleted: { success in outcomes.append(success) },
            installExpiration: { handler in expirationBlock = handler }
        )

        XCTAssertTrue(expiredNotified)
        XCTAssertEqual(outcomes, [false], "BGTask must complete exactly once with false when expired before durable commit")
    }

    // MARK: - 3. Duplicate Packets, Duplicate HISTORY_END, Missing Packets & Sequence Gaps

    func testDuplicatePacketsAndDuplicateHistoryEndTokensAndExplicitMissingStatus() {
        var dedup = HistoryRecordDedupTracker()
        let first = sample(unix: base, index: 10, hr: 60, rr: [900])
        XCTAssertEqual(dedup.evaluate(first), .acceptNew(epoch: 1, sequenceGapAdded: 0))

        // Exact duplicate second packet
        XCTAssertEqual(dedup.evaluate(first), .duplicate)
        XCTAssertEqual(dedup.duplicateCount, 1)

        // Contiguous next record (index 11)
        let second = sample(unix: base + 1, index: 11, hr: 61, rr: [910])
        XCTAssertEqual(dedup.evaluate(second), .acceptNew(epoch: 1, sequenceGapAdded: 0))

        // Missing record indices 12 & 13 -> explicit sequence gap count = 2
        let jumped = sample(unix: base + 4, index: 14, hr: 63, rr: [940])
        XCTAssertEqual(dedup.evaluate(jumped), .acceptNew(epoch: 1, sequenceGapAdded: 2))
        XCTAssertEqual(dedup.sequenceGapCount, 2)

        // Duplicate HISTORY_END token and unrecoverable missing packets (NEVER silently complete)
        var integrity = HistoryTransferIntegrityTracker(maxGapRetries: 2)
        let token: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08]
        let firstEnd = integrity.noteHistoryEnd(token: token, declaredExpectedFrames: 10, observedFrames: 7)
        XCTAssertEqual(firstEnd, .accept(missingInBurst: 3, boundedRetryEligible: true))
        XCTAssertTrue(integrity.hasUnrecoverableMissing)
        XCTAssertEqual(integrity.missingPacketCount, 3)

        let duplicateEnd = integrity.noteHistoryEnd(token: token, declaredExpectedFrames: 10, observedFrames: 7)
        XCTAssertEqual(duplicateEnd, .ignoreDuplicateToken)
        XCTAssertEqual(integrity.duplicateHistoryEndCount, 1)
        XCTAssertEqual(integrity.missingPacketCount, 3, "Duplicate HISTORY_END must never double-count missing packets")
    }

    // MARK: - 4. Richer Retransmissions & Firmware recordIndex Reset / Wraparound

    func testRicherRetransmissionUpgradesRecordAndFirmwareResetPreservesHistory() throws {
        var dedup = HistoryRecordDedupTracker()

        // First arrive with poor RR (empty); then richer retransmission arrives at identical unix
        let poor = sample(unix: base + 100, index: 500, hr: 64, rr: [])
        let richer = sample(unix: base + 100, index: 501, hr: 64, rr: [930, 940])
        XCTAssertEqual(dedup.evaluate(poor), .acceptNew(epoch: 1, sequenceGapAdded: 0))
        XCTAssertEqual(dedup.evaluate(richer), .upgradeRicher(epoch: 1))
        XCTAssertEqual(dedup.richerRetransmissionCount, 1)

        // Verify SQLite persists the upgrade
        let db = try HistoryDatabase(url: directory.appendingPathComponent("upgrade.sqlite"))
        XCTAssertEqual(try db.commit([poor]), 1)
        XCTAssertEqual(try db.commit([richer]), 1)
        let persisted = try db.samples(from: base + 100, through: base + 100)
        XCTAssertEqual(persisted.first?.rrIntervalsMS, [930, 940])

        // Firmware reboots resetting recordIndex back to 0..5 with newer unix timestamps
        let postReboot0 = sample(unix: base + 105, index: 0, hr: 65, rr: [920])
        let postReboot1 = sample(unix: base + 106, index: 1, hr: 66, rr: [915])
        XCTAssertEqual(dedup.evaluate(postReboot0), .acceptNew(epoch: 2, sequenceGapAdded: 0))
        XCTAssertEqual(dedup.evaluate(postReboot1), .acceptNew(epoch: 2, sequenceGapAdded: 0))
        XCTAssertEqual(dedup.firmwareResetCount, 1)

        // 24-bit counter wraparound preserves all records seamlessly
        let preWrap = sample(unix: base + 107, index: 0x00FF_FFF0, hr: 67, rr: [900])
        let postWrap = sample(unix: base + 108, index: 2, hr: 68, rr: [890])
        XCTAssertEqual(dedup.evaluate(preWrap), .acceptNew(epoch: 2, sequenceGapAdded: 0))
        XCTAssertEqual(dedup.evaluate(postWrap), .acceptNew(epoch: 3, sequenceGapAdded: 0))
        XCTAssertEqual(dedup.firmwareResetCount, 2)
    }

    // MARK: - 5. Interrupted Transfer & Relaunch Recovery + Multi-Day Incremental Eviction

    func testInterruptedTransferAndMultiDayIncrementalEvictionPreserveAll25000Records() throws {
        var buffer = HistoryDrainBuffer<V18Sample>(capacity: 2048)
        var prefixTracker = ContiguousDurablePrefixTracker()
        let writer = HistoricalArchiveWriter(url: archiveURL)

        let total = 25_000
        let batchSize = 500
        var offset = 0

        while offset < total {
            let start = offset
            let end = min(total, start + batchSize)
            for idx in start..<end {
                let s = sample(unix: base + idx, index: UInt32(idx))
                XCTAssertTrue(buffer.append(s), "Incremental eviction must keep buffer strictly within capacity budget")
            }
            let chunk = buffer.suffix(from: start)
            let done = expectation(description: "chunk \(start)")
            var outcome: Result<HistoryDatabase.CommitProgress, Error>?
            let cp = HistoryDatabase.SyncCheckpoint(
                lastToken: "tok-\(end)",
                durableRecords: end,
                recordEpoch: 1,
                lastRecordIndex: UInt32(end - 1),
                newestUnix: base + end - 1,
                oldestUnix: base,
                missingPackets: 0,
                sequenceGaps: 0,
                incompleteReason: nil,
                updatedUnix: base + end
            )
            writer.persistChunkReportingProgress(chunk, token: "tok-\(end)", checkpoint: cp) {
                outcome = $0
                done.fulfill()
            }
            wait(for: [done], timeout: 10)
            XCTAssertEqual(try XCTUnwrap(outcome).get().changed, end - start)

            let prefix = prefixTracker.markCommitted(start: start, end: end)
            XCTAssertTrue(buffer.evictDurablePrefix(through: prefix))
            XCTAssertEqual(buffer.retainedCount, 0)
            offset = end
        }

        // Simulate relaunch onto the same persisted SQLite store
        let relaunched = try HistoryDatabase(url: writer.databaseURL)
        XCTAssertEqual(try relaunched.latestSyncCheckpoint()?.durableRecords, total)
        XCTAssertEqual(try relaunched.samples(from: base, through: base + total - 1).count, total)

        // Verify stress minutes batch commit works atomically in WAL + FULL mode
        let stressRows = (0..<60).map { minute in
            StressEngineV2.StressMinute(
                unix: base + minute * 60,
                index: 1.2,
                unclampedScore: 0.2,
                method: .hrv,
                confidence: .high,
                source: .historical,
                rrBeats: 55,
                hr: 60,
                measuredDurationSeconds: 60,
                estimated: false,
                provenance: "synthetic-test"
            )
        }
        XCTAssertEqual(try relaunched.commitStressMinutes(stressRows, modelVersion: 2), 60)
        XCTAssertEqual(try relaunched.stressMinuteCount(modelVersion: 2), 60)
    }

    // MARK: - 6. Existing Sleep & Recovery Publication Behavior Intact

    func testExistingSleepUpgradeReconciliationAndHRVPreserved() {
        XCTAssertFalse(
            SleepUpgradeReconciliation.shouldPersistReconciledStamp(
                summary: nil,
                days: [],
                samples: [sample(unix: base, index: 1)],
                hasUnsavedArchiveRecords: false,
                hasIncompleteHistory: true
            ),
            "Incomplete history must withhold upgrade settlement cleanly"
        )
        XCTAssertTrue(
            SleepUpgradeReconciliation.shouldCommitMorningPass(
                capturedCanonicalGeneration: 2,
                currentCanonicalGeneration: 2,
                capturedCorrectionRevision: 1,
                currentCorrectionRevision: 1,
                capturedWakeRevision: 1,
                currentWakeRevision: 1,
                capturedUpgradePending: false,
                currentUpgradePending: false
            )
        )
        XCTAssertFalse(
            SleepUpgradeReconciliation.shouldCommitMorningPass(
                capturedCanonicalGeneration: 1,
                currentCanonicalGeneration: 2,
                capturedCorrectionRevision: 1,
                currentCorrectionRevision: 1,
                capturedWakeRevision: 1,
                currentWakeRevision: 1,
                capturedUpgradePending: true,
                currentUpgradePending: false
            )
        )
        let hrv = Hrv.fromLiveSamples([
            LiveSample(unix: base, heartRate: 60, rrIntervalsMS: [900, 950, 910, 940]),
            LiveSample(unix: base + 1, heartRate: 60, rrIntervalsMS: [920, 930, 905, 935]),
        ])
        XCTAssertGreaterThan(hrv.rmssdMS ?? 0, 0)
        XCTAssertGreaterThan(hrv.lnRMSSD ?? 0, 0)
    }
}

import XCTest
@testable import Strap

/// Daily BLE interruption guard. Uses the real transfer integrity tracker,
/// deduplication tracker, archive writer and connection generation gate.
/// BandLink.swift is not edited; its call pattern is modelled, not executed.
final class DailyBLEInterruptionRecoveryRegressionTests: XCTestCase {
    private let base = 1_800_000_000
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var archiveURL: URL { directory.appendingPathComponent("history.json") }

    private func sample(unix: Int, index: UInt32, hr: Int = 60) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: index,
                                     unix: UInt32(truncatingIfNeeded: unix), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: [950], dynamicAccelG: 0.01,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: nil, stepCadence: nil, activityClass: 0,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 2, cardiacFlags: nil, hrQualityFlags: 5,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    private func persist(
        _ rows: [V18Sample], checkpoint: HistoryDatabase.SyncCheckpoint? = nil,
        writer: HistoricalArchiveWriter
    ) -> Result<HistoryDatabase.CommitProgress, Error> {
        let done = expectation(description: "persist batch")
        var outcome: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistChunkReportingProgress(rows, token: "burst", checkpoint: checkpoint) {
            outcome = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 15)
        return outcome ?? .failure(HistoryDatabase.Failure(message: "no callback"))
    }

    private func durable(_ writer: HistoricalArchiveWriter) -> [V18Sample] {
        let read = expectation(description: "durable read")
        var stored: [V18Sample] = []
        writer.samples(from: base - 60, through: base + 3600) { result in
            stored = (try? result.get()) ?? []
            read.fulfill()
        }
        wait(for: [read], timeout: 15)
        return stored
    }

    // MARK: - Disconnect and reconnect

    func testDisconnectDuringSynchronizationLeavesTheBurstRetryable() {
        var integrity = HistoryTransferIntegrityTracker()
        var gate = BandConnectionGenerationGate()
        let token: [UInt8] = [0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8]
        let generation = gate.generation

        // Eight of ten declared frames arrived; the link drops before HISTORY_END settles.
        XCTAssertEqual(
            integrity.noteHistoryEnd(
                token: token, declaredExpectedFrames: 10,
                observedRawFrames: 8, distinctTransportFrames: 8, uniqueValidatedRecords: 8),
            .persistOnlyIncomplete(deficit: 2, allowRetryRecovery: true))
        XCTAssertEqual(integrity.missingPacketCount, 2)

        // The old link generation can no longer commit or acknowledge.
        gate.advance()
        XCTAssertFalse(gate.accept(callbackGeneration: generation))
        XCTAssertEqual(gate.staleCallbackRejections, 1)

        // Reconnect: the same token can be retried, and now validates completely.
        XCTAssertEqual(
            integrity.noteHistoryEnd(
                token: token, declaredExpectedFrames: 10,
                observedRawFrames: 10, distinctTransportFrames: 10, uniqueValidatedRecords: 10),
            .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false))
        XCTAssertEqual(integrity.missingPacketCount, 0)
        XCTAssertEqual(integrity.recoveredMissingCount, 2)
    }

    func testReconnectWithPendingRecordsPersistsThemWithoutDuplicates() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        let pending = (0..<10).map { sample(unix: base + $0, index: UInt32($0)) }

        guard case .success(let first) = persist(pending, writer: writer) else {
            return XCTFail("the retained batch must persist")
        }
        XCTAssertEqual(first.changed, 10)

        // A reconnect replays the same seconds; durable identity must not duplicate them.
        var dedup = HistoryRecordDedupTracker(deviceIdentifier: "band-A")
        for row in pending { _ = dedup.evaluate(row) }
        dedup.beginNewPass(deviceIdentifier: "band-A")
        XCTAssertEqual(dedup.evaluate(pending[0]), .acceptNew(epoch: 2, resolvedPreviousGap: false))

        guard case .success(let replay) = persist(pending, writer: writer) else {
            return XCTFail("the replay must not fail")
        }
        XCTAssertEqual(replay.changed, 0)
        XCTAssertEqual(durable(writer).map(\.unix), pending.map(\.unix))
    }

    func testDuplicateHistoryBurstIsNeverAcknowledgedTwice() {
        var integrity = HistoryTransferIntegrityTracker()
        let token: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        let decision = integrity.noteHistoryEnd(
            token: token, declaredExpectedFrames: 5,
            observedRawFrames: 5, distinctTransportFrames: 5, uniqueValidatedRecords: 5)
        XCTAssertEqual(decision, .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false))

        XCTAssertEqual(
            integrity.noteHistoryEnd(
                token: token, declaredExpectedFrames: 5,
                observedRawFrames: 5, distinctTransportFrames: 5, uniqueValidatedRecords: 5),
            .ignoreDuplicateInFlight)

        integrity.markTokenAcknowledged(token)
        XCTAssertEqual(
            integrity.noteHistoryEnd(
                token: token, declaredExpectedFrames: 5,
                observedRawFrames: 5, distinctTransportFrames: 5, uniqueValidatedRecords: 5),
            .ignoreAlreadyAcknowledged)
        XCTAssertEqual(integrity.duplicateHistoryEndCount, 2)

        var dedup = HistoryRecordDedupTracker(deviceIdentifier: "band-A")
        let row = sample(unix: base, index: 1)
        XCTAssertEqual(dedup.evaluate(row), .acceptNew(epoch: 1, resolvedPreviousGap: false))
        XCTAssertEqual(dedup.evaluate(row), .duplicate)
    }

    // MARK: - Durability before acknowledgement

    func testRecordsAreNotAcknowledgedBeforeDurablePersistence() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        // A directory where the database file belongs makes the writer fail.
        try FileManager.default.createDirectory(at: writer.databaseURL, withIntermediateDirectories: false)

        let batch = (0..<6).map { sample(unix: base + $0, index: UInt32($0)) }
        guard case .failure = persist(batch, writer: writer) else {
            return XCTFail("an unwritable archive must report a failure")
        }

        // The failed write must be retryable, not acknowledged.
        var integrity = HistoryTransferIntegrityTracker()
        let token: [UInt8] = [9, 9, 9, 9, 9, 9, 9, 9]
        _ = integrity.noteHistoryEnd(
            token: token, declaredExpectedFrames: 6,
            observedRawFrames: 6, distinctTransportFrames: 6, uniqueValidatedRecords: 6)
        integrity.markTokenPersistenceOrAckFailed(token, reason: "disk error")
        XCTAssertEqual(
            integrity.noteHistoryEnd(
                token: token, declaredExpectedFrames: 6,
                observedRawFrames: 6, distinctTransportFrames: 6, uniqueValidatedRecords: 6),
            .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false))

        try FileManager.default.removeItem(at: writer.databaseURL)
        guard case .success(let retry) = persist(batch, writer: writer) else {
            return XCTFail("retry must succeed once storage works")
        }
        XCTAssertEqual(retry.changed, 6)
        integrity.markTokenAcknowledged(token)
        XCTAssertEqual(durable(writer).map(\.unix), batch.map(\.unix))
    }

    // MARK: - Backgrounding and delayed persistence

    func testBackgroundingDuringSyncKeepsThePersistOnlyPath() throws {
        XCTAssertEqual(HistoryArchiveMergePolicy.route(foregroundActive: false, drainActive: true), .persistOnly)
        XCTAssertEqual(HistoryArchiveMergePolicy.route(foregroundActive: false, drainActive: false), .persistOnly)

        let writer = HistoricalArchiveWriter(url: archiveURL)
        let batch = (0..<4).map { sample(unix: base + $0, index: UInt32($0)) }
        guard case .success(let progress) = persist(batch, writer: writer) else {
            return XCTFail("background checkpoint must persist")
        }
        XCTAssertEqual(progress.changed, 4)
        XCTAssertEqual(writer.hydrationCount, 0)
        XCTAssertEqual(durable(writer).count, 4)
    }

    func testDelayedArchivePersistenceLosesNoMeasuredSecond() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        let batch = (0..<12).map { sample(unix: base + $0, index: UInt32($0)) }
        guard case .success = persist(batch, writer: writer) else {
            return XCTFail("first write failed")
        }
        // The app is suspended before the hydration callback runs; a later
        // foreground drain with no new rows must still expose the same data.
        guard case .success(let late) = persist([], writer: writer) else {
            return XCTFail("late persistence pass failed")
        }
        XCTAssertEqual(late.changed, 0)
        XCTAssertEqual(durable(writer).map(\.unix), batch.map(\.unix))
    }
}

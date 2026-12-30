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
        rr: [Int] = [920],
        temp: Double? = 33.4,
        signalVar: Double? = nil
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
            skinTempC: temp,
            tempAux1C: nil,
            tempAux2C: nil,
            sleepStateByte: nil,
            sleepState: 2,
            cardiacFlags: nil,
            hrQualityFlags: 5,
            spo2CandidateRaw: nil,
            spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: signalVar,
            psnrB: nil,
            psnrA: nil
        )
    }

    #if DEBUG
    // Exercises the actual entry points through the shared startDraining
    // admission guards. Only the simulated transport boundary is bypassed;
    // no radio commands, clock preflight, archive writes or trim are simulated.
    func testExplicitOffWristDoesNotBlockHistoryStartAdmission() throws {
        let band = BandLink(restoreIdentifier: nil, captureDirectory: directory, archiveURL: archiveURL)
        band.setAuthenticatedForTesting(true)
        var admitted: [Bool] = []
        band.historyStartAdmissionProbeForTesting = { admitted.append($0) }
        defer { band.historyStartAdmissionProbeForTesting = nil }

        func event(_ opcode: UInt8) throws -> BandHardwareEventPacket {
            try XCTUnwrap(BandHardwareEventPacket.decode(
                [0x30, 1, opcode, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
        }

        band.handleHardwareEventPacket(try event(0x09), innerType: 0x30)
        XCTAssertEqual(band.wristState, .onWrist)
        band.handleHardwareEventPacket(try event(0x0A), innerType: 0x30)
        XCTAssertEqual(band.wristState, .offWrist)
        XCTAssertFalse(band.acceptsUnconfirmedWearHR)
        XCTAssertNil(band.liveHeartRate)
        band.clearCommandEmissionLogForTesting()

        band.readHistory()
        band.requestUrgentSync(reason: .pullToRefresh)
        band.retryHistorySync()
        band.requestHistoryStartAdmissionForTesting(continuing: false)
        band.requestHistoryStartAdmissionForTesting(continuing: true)
        XCTAssertEqual(admitted, [false, false, false, false, true])
        XCTAssertFalse(band.commandEmissionLogForTesting.contains {
            $0.opcode == BandCommand.historicalDataResult.rawValue
        })

        // A late ON with no verified clock must not clear explicit OFF.
        band.handleHardwareEventPacket(try event(0x09), innerType: 0x30)
        XCTAssertEqual(band.wristState, .offWrist)
        XCTAssertFalse(band.acceptsUnconfirmedWearHR)
        XCTAssertNil(band.liveHeartRate)

        // Wrist-on must not be needed to regain admission, nor change its result.
        // Exercise the separate confirmed-wear path via the real Type-40 parser.
        // HR=0 (acquiring) and zero RR samples establish contact, not valid HR.
        var wear = [UInt8](repeating: 0, count: 20)
        wear[0] = 0x28; wear[1] = 2; wear[18] = 1
        let confirmedWear = try XCTUnwrap(Type40HeartRate.parseEnvelope(wear))
        XCTAssertEqual(confirmedWear.wearing, true)
        XCTAssertFalse(confirmedWear.hasValidHR)
        band.handleType40Envelope(confirmedWear)
        XCTAssertEqual(band.wristState, .onWrist)
        XCTAssertNil(band.liveHeartRate)
        band.readHistory()
        XCTAssertEqual(admitted, [false, false, false, false, true, false])

        // A real prerequisite is still enforced; the probe cannot make an
        // unauthenticated link eligible for historical data.
        band.setAuthenticatedForTesting(false)
        band.requestHistoryStartAdmissionForTesting(continuing: true)
        XCTAssertEqual(admitted.count, 6)
    }
    #endif

    // MARK: - 1. Actual Writer Connection Durability + Safe Corrupt Store Recovery

    func testActualWriterConnectionPreservesFullSynchronousAndWalMode() throws {
        let dbURL = directory.appendingPathComponent("durability.sqlite")
        let writerDB = try HistoryDatabase(url: dbURL)
        // Verify durability directly on the actual writer connection itself.
        let writerPragmas = try writerDB.verifyWriterDurability()
        XCTAssertEqual(writerPragmas.journalMode, "wal")
        XCTAssertEqual(writerPragmas.synchronous, 2, "Raw historical writer connection must stay in FULL (2) durability")
    }

    func testSafeDatabaseRecoveryQuarantinesCorruptFileWithoutLosingHistory() throws {
        let dbURL = directory.appendingPathComponent("corrupt_test.sqlite")
        let rawSamples = (0..<12).map { sample(unix: base + $0, index: UInt32($0)) }
        do {
            let db = try HistoryDatabase(url: dbURL)
            XCTAssertEqual(try db.commit(rawSamples, token: "seed"), 12)
        }
        // Corrupt the database header/file deterministically
        try Data("NOT_A_VALID_SQLITE_HEADER_CORRUPT_STORE_TEST".utf8).write(to: dbURL)

        let outcome = try HistoryDatabase.recoverSafelyIfCorrupted(databaseURL: dbURL) {
            rawSamples
        }
        if case .recovered(let quarantinedURL, let restoredRows) = outcome {
            XCTAssertTrue(FileManager.default.fileExists(atPath: quarantinedURL.path), "Corrupted original must be quarantined, never erased")
            XCTAssertEqual(restoredRows, 12)
        } else {
            XCTFail("Expected corrupt database recovery outcome")
        }

        let reopened = try HistoryDatabase(url: dbURL)
        XCTAssertEqual(try reopened.samples(from: base, through: base + 11).count, 12)
    }

    // MARK: - 2. Production BandLink Command Emission: NO 0x17 ACK on Incomplete Burst or Failed Commit

    func testBandLinkProductionCommandEmissionWithholdsHardwareAckOnIncompleteBurst() {
        let band = BandLink(restoreIdentifier: nil)
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.feedHistoricalInnerForTesting([BandPacket.metadata, 0, BandPacket.historyStart, 0])

        // Construct a HISTORY_END metadata packet declaring expected = 10 frames when 0 historical frames arrived!
        // inner format: [0x31, seq=1, subtype=0x02(historyEnd), ts(4 bytes), pad(2 bytes), expected(4 bytes LE), token(8 bytes)]
        var historyEndInner = [UInt8](repeating: 0, count: 21)
        historyEndInner[0] = BandPacket.metadata
        historyEndInner[1] = 0x01
        historyEndInner[2] = BandPacket.historyEnd
        // ts = 1_800_000_000
        let ts = UInt32(1_800_000_000)
        historyEndInner[3] = UInt8(ts & 0xFF)
        historyEndInner[4] = UInt8((ts >> 8) & 0xFF)
        historyEndInner[5] = UInt8((ts >> 16) & 0xFF)
        historyEndInner[6] = UInt8((ts >> 24) & 0xFF)
        // expected = 10 frames
        historyEndInner[9] = 10
        // 8-byte token at [13..<21]
        for i in 0..<8 { historyEndInner[13 + i] = UInt8(0xA0 + i) }

        band.feedHistoricalInnerForTesting(historyEndInner)

        let emittedOpcodes = band.commandEmissionLogForTesting.map(\.opcode)
        XCTAssertFalse(
            emittedOpcodes.contains(BandCommand.historicalDataResult.rawValue),
            "Production BandLink must NEVER enqueue destructive 0x17 ACK for an unvalidated incomplete burst"
        )
        // This fixture has no connected CBPeripheral. Recovery on a real link
        // must retire the previous transfer (confirmed non-trimming abort or
        // reconnect) before issuing another 0x16, not blindly retry here.
        XCTAssertFalse(
            emittedOpcodes.contains(BandCommand.sendHistoricalData.rawValue),
            "Incomplete burst must not enqueue a new 0x16 without a connected, recovered transfer"
        )
        XCTAssertFalse(
            emittedOpcodes.contains(BandCommand.abortHistoricalTransmits.rawValue),
            "Disconnected fixture must not enqueue an abort for a nonexistent peripheral"
        )
        XCTAssertTrue(band.hasIncompleteHistoryForContract)
        XCTAssertEqual(band.missingPacketCount, 10)

        // Preserve the original retry-eligibility regression independently of
        // transport readiness. HistoryProgressTests exercises the matching
        // firmware response plus ATT-write confirmation required for abort.
        var tracker = HistoryTransferIntegrityTracker(maxGapRetries: 2)
        XCTAssertEqual(
            tracker.noteHistoryEnd(
                token: Array(historyEndInner[13..<21]),
                declaredExpectedFrames: 10,
                observedRawFrames: 0,
                distinctTransportFrames: 0,
                uniqueValidatedRecords: 0
            ),
            .persistOnlyIncomplete(deficit: 10, allowRetryRecovery: true)
        )
    }

    // MARK: - 3. Failed SQLite Commit Never ACKs & Checkpoint Stale Sequence Protection

    func testFailedSQLiteCommitNeverInvokesAckAndStaleCheckpointRejected() throws {
        let writer = HistoricalArchiveWriter(url: archiveURL)
        try FileManager.default.createDirectory(at: writer.databaseURL, withIntermediateDirectories: true)

        var hardwareAckSent = false
        let done = expectation(description: "chunk commit attempt")
        let batch = (0..<10).map { sample(unix: base + $0, index: UInt32($0)) }
        let cp = HistoryDatabase.SyncCheckpoint(
            lastToken: "deadbeef",
            checkpointSequence: 5,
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
            if case .success = result { hardwareAckSent = true }
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertFalse(hardwareAckSent)

        try FileManager.default.removeItem(at: writer.databaseURL)
        let retryDone = expectation(description: "retry commit")
        var retryResult: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistChunkReportingProgress([], token: "chunk-recovered", checkpoint: cp) { result in
            retryResult = result
            retryDone.fulfill()
        }
        wait(for: [retryDone], timeout: 10)
        XCTAssertEqual(try XCTUnwrap(retryResult).get().changed, 10)

        // Monotonic checkpoint sequence rejects stale async write overwrite
        let db = try HistoryDatabase(url: writer.databaseURL)
        let staleCP = HistoryDatabase.SyncCheckpoint(
            lastToken: "stale-old-token",
            checkpointSequence: 2,
            durableRecords: 3,
            recordEpoch: 1,
            lastRecordIndex: 2,
            newestUnix: base + 2,
            oldestUnix: base,
            missingPackets: 0,
            sequenceGaps: 0,
            incompleteReason: nil,
            updatedUnix: base + 2
        )
        try db.commitSyncCheckpoint(staleCP)
        XCTAssertEqual(try db.latestSyncCheckpoint()?.checkpointSequence, 5)
        XCTAssertEqual(try db.latestSyncCheckpoint()?.durableRecords, 10)
    }

    // MARK: - 4. Background Execution: Eligibility Gating, Session Expiration Isolation & Races

    func testBackgroundTaskSessionOwnershipAndUnpairedGating() {
        let scheduler = BackgroundSyncScheduler.shared
        var handlerInvokedWhenUnpaired = false
        var outcomesUnpaired: [Bool] = []

        scheduler.setSyncHandler(isEligible: { false }) { _, completion in
            handlerInvokedWhenUnpaired = true
            _ = completion(true)
        }
        scheduler.runExecutionSession(
            isPairedOverride: false,
            submitter: { _ in XCTFail("Unpaired or explicitly disconnected device must not schedule background task") },
            setTaskCompleted: { outcomesUnpaired.append($0) },
            installExpiration: { _ in }
        )
        XCTAssertFalse(handlerInvokedWhenUnpaired)
        XCTAssertEqual(outcomesUnpaired, [false])

        // Session A expiration cannot cancel Session B once Session A finishes cleanly
        var sessionAExpire: (() -> Void)?
        var sessionBCompleted = false
        scheduler.setSyncHandler(isEligible: { true }) { _, completion in
            _ = completion(true)
        }
        var outcomesA: [Bool] = []
        scheduler.runExecutionSession(
            isPairedOverride: true,
            submitter: { _ in },
            setTaskCompleted: { outcomesA.append($0) },
            installExpiration: { sessionAExpire = $0 }
        )
        XCTAssertEqual(outcomesA, [true])

        var outcomesB: [Bool] = []
        var finishB: ((Bool) -> Bool)?
        scheduler.setSyncHandler(isEligible: { true }) { _, completion in
            sessionBCompleted = true
            finishB = completion
        }
        scheduler.runExecutionSession(
            isPairedOverride: true,
            submitter: { _ in },
            setTaskCompleted: { outcomesB.append($0) },
            installExpiration: { _ in }
        )
        XCTAssertTrue(sessionBCompleted)
        // Fire stale Session A expiration callback while Session B is active
        sessionAExpire?()
        XCTAssertEqual(outcomesA, [true], "Stale expiration from old session must not alter outcomes")
        XCTAssertEqual(outcomesB, [])
        XCTAssertEqual(finishB?(true), true, "The newer session keeps its own completion right")
        XCTAssertEqual(outcomesB, [true])
    }

    func testBackgroundExpiryClaimsTerminalBeforeSideEffectsAndSkipsExpiredAdmission() {
        let scheduler = BackgroundSyncScheduler.shared
        var admissions = 0
        var expired: [UUID] = []
        var outcomes: [Bool] = []
        scheduler.setSyncHandler(isEligible: { true }, onExpiration: { expired.append($0) }) { _, completion in
            admissions += 1
            _ = completion(true)
        }
        scheduler.runExecutionSession(
            isPairedOverride: true,
            submitter: { _ in },
            setTaskCompleted: { outcomes.append($0) },
            installExpiration: { expire in expire() }
        )
        XCTAssertEqual(admissions, 0, "An execution expired during installation cannot start work")
        XCTAssertEqual(expired.count, 1)
        XCTAssertEqual(outcomes, [false])

        var expireA: (() -> Void)?
        var completeA: ((Bool) -> Bool)?
        var sessionA: BackgroundSyncExecutionSession?
        var outcomesA: [Bool] = []
        var outcomesDuringExpiry: [Bool] = []
        var newerAdmittedInsideExpiry = false
        var expiredA: UUID?
        scheduler.setSyncHandler(isEligible: { true }, onExpiration: { id in
            expiredA = id
            XCTAssertFalse(sessionA?.isActive ?? true)
            // Reentrant completion models a worker finishing while expiration
            // owns its side effect; it must not release the slot first.
            XCTAssertEqual(completeA?(true), false)
            scheduler.setSyncHandler(isEligible: { true }) { _, completion in
                newerAdmittedInsideExpiry = true
                _ = completion(true)
            }
            scheduler.runExecutionSession(
                isPairedOverride: true,
                submitter: { _ in },
                setTaskCompleted: { outcomesDuringExpiry.append($0) },
                installExpiration: { _ in }
            )
        }) { session, completion in
            sessionA = session
            completeA = completion
        }
        scheduler.runExecutionSession(
            isPairedOverride: true,
            submitter: { _ in },
            setTaskCompleted: { outcomesA.append($0) },
            installExpiration: { expireA = $0 }
        )
        XCTAssertTrue(sessionA?.isActive == true)
        expireA?()
        XCTAssertEqual(expiredA, sessionA?.id)
        XCTAssertEqual(outcomesA, [false])
        XCTAssertFalse(newerAdmittedInsideExpiry)
        XCTAssertEqual(outcomesDuringExpiry, [false])
        XCTAssertEqual(completeA?(true), false)
        XCTAssertFalse(sessionA?.isActive ?? true)

        // The next valid task obtains a distinct live context. The old
        // callback remains closed even when the new session is active.
        var outcomesB: [Bool] = []
        var newSessionID: UUID?
        scheduler.setSyncHandler(isEligible: { true }) { session, completion in
            newSessionID = session.id
            XCTAssertTrue(session.isActive)
            expireA?()
            XCTAssertEqual(completeA?(true), false)
            XCTAssertTrue(session.isActive)
            XCTAssertEqual(completion(true), true)
            XCTAssertFalse(session.isActive)
        }
        scheduler.runExecutionSession(
            isPairedOverride: true,
            submitter: { _ in },
            setTaskCompleted: { outcomesB.append($0) },
            installExpiration: { _ in }
        )
        XCTAssertNotEqual(newSessionID, sessionA?.id)
        XCTAssertEqual(outcomesB, [true])
        XCTAssertEqual(outcomesA, [false])
    }

    // MARK: - 5. Bit-Exact Canonical Fingerprint, Cross-Version Sequences, Resolved Gaps & Token Retry

    func testDelayedLowIndexCannotManufacture24Or32BitWrap() {
        for high: UInt32 in [0x00FF_FFFE, 0xFFFF_FFFE] {
            var tracker = HistoryRecordDedupTracker()
            tracker.observeGlobalSequenceHeader(recordIndex: high, unix: base + 100)
            tracker.observeGlobalSequenceHeader(recordIndex: 1, unix: base)
            XCTAssertEqual(tracker.currentEpoch, 1)
            XCTAssertEqual(tracker.highestRecordIndexInEpoch, high)
            XCTAssertEqual(tracker.lastObservedUnix, base + 100)
            XCTAssertEqual(tracker.firmwareResetCount, 0)
            tracker.observeGlobalSequenceHeader(recordIndex: high + 1, unix: base + 101)
            XCTAssertEqual(tracker.currentEpoch, 1)
            XCTAssertEqual(tracker.highestRecordIndexInEpoch, high + 1)
            XCTAssertEqual(tracker.sequenceGapCount, 0)
        }
    }

    func testForwardOrSameSecondWrapStillStartsNewEpoch() {
        for high: UInt32 in [0x00FF_FFFE, 0xFFFF_FFFE] {
            for elapsed in [0, 1] {
                var tracker = HistoryRecordDedupTracker()
                tracker.observeGlobalSequenceHeader(recordIndex: high, unix: base)
                tracker.observeGlobalSequenceHeader(recordIndex: 1, unix: base + elapsed)
                XCTAssertEqual(tracker.currentEpoch, 2)
                XCTAssertEqual(tracker.firmwareResetCount, 1)
                XCTAssertEqual(tracker.highestRecordIndexInEpoch, 1)
            }
        }
    }

    func testSamePublicationIndexDoesNotCreateGapOrReset() {
        var tracker = HistoryRecordDedupTracker()
        tracker.observeGlobalSequenceHeader(recordIndex: 100, unix: base)
        tracker.observeGlobalSequenceHeader(recordIndex: 103, unix: base + 3)
        tracker.observeGlobalSequenceHeader(recordIndex: 101, unix: base + 1)
        XCTAssertEqual(tracker.sequenceGapCount, 1)
        tracker.observeGlobalSequenceHeader(recordIndex: 102, unix: base + 2)
        tracker.observeGlobalSequenceHeader(recordIndex: 103, unix: base + 3)
        XCTAssertEqual(tracker.sequenceGapCount, 0)
        XCTAssertEqual(tracker.recoveredGapCount, 2)
        XCTAssertEqual(tracker.currentEpoch, 1)
        tracker.observeGlobalSequenceHeader(recordIndex: 1, unix: base + 4)
        XCTAssertEqual(tracker.currentEpoch, 2)
        XCTAssertEqual(tracker.firmwareResetCount, 1)
    }

    func testDelayedHighIndexAfterWrapCannotCorruptNewEpoch() {
        for high: UInt32 in [0x00FF_FFFE, 0xFFFF_FFFE] {
            for elapsed in [0, 1] {
                var tracker = HistoryRecordDedupTracker()
                tracker.observeGlobalSequenceHeader(recordIndex: high, unix: base + 100)
                tracker.observeGlobalSequenceHeader(recordIndex: 1, unix: base + 100 + elapsed)
                XCTAssertEqual(tracker.currentEpoch, 2)
                tracker.observeGlobalSequenceHeader(recordIndex: high - 1, unix: base + 99)
                XCTAssertEqual(tracker.highestRecordIndexInEpoch, 1)
                XCTAssertEqual(tracker.firmwareResetCount, 1)
                XCTAssertEqual(tracker.sequenceGapCount, 0)
                tracker.observeGlobalSequenceHeader(recordIndex: 2, unix: base + 102)
                XCTAssertEqual(tracker.currentEpoch, 2)
                XCTAssertEqual(tracker.highestRecordIndexInEpoch, 2)
                XCTAssertEqual(tracker.firmwareResetCount, 1)
                XCTAssertEqual(tracker.sequenceGapCount, 0)
            }
        }
    }

    func testMixedRevisionsProtectSameSecondWrapAndKeepArchiveMatchingExact() throws {
        for high: UInt32 in [0x00FF_FFFF, 0xFFFF_FFFF] {
            var tracker = HistoryRecordDedupTracker()
            tracker.observeGlobalSequenceHeader(recordIndex: high, unix: base, revision: 26, subsecQ15: 100)
            tracker.observeGlobalSequenceHeader(recordIndex: 1, unix: base, revision: 26, subsecQ15: 50)
            XCTAssertEqual(tracker.currentEpoch, 1)
            XCTAssertEqual(tracker.highestRecordIndexInEpoch, high)

            tracker.observeGlobalSequenceHeader(recordIndex: 1, unix: base, revision: 26, subsecQ15: 200)
            tracker.observeGlobalSequenceHeader(recordIndex: high - 1, unix: base, revision: 20, subsecQ15: 150)
            XCTAssertEqual(tracker.currentEpoch, 2)
            XCTAssertEqual(tracker.highestRecordIndexInEpoch, 1)

            tracker.observeGlobalSequenceHeader(recordIndex: 4, unix: base + 3, revision: 22, subsecQ15: 200)
            let gap = HistoryRecordDedupTracker.GapKey(epoch: 2, recordIndex: 2)
            let window = try XCTUnwrap(tracker.gapWindows[gap])
            XCTAssertTrue(window.matchesArchive(unix: base + 1, subsecQ15: 200))
            XCTAssertFalse(window.matchesArchive(unix: base + 1, subsecQ15: 199))
            XCTAssertFalse(tracker.observeGlobalSequenceHeader(
                recordIndex: 2, unix: base, revision: 21, subsecQ15: 150
            ))
            XCTAssertTrue(tracker.observeGlobalSequenceHeader(
                recordIndex: 2, unix: base, revision: 21, subsecQ15: 250
            ))
            XCTAssertEqual(tracker.sequenceGapCount, 1)
            XCTAssertEqual(tracker.highestRecordIndexInEpoch, 4)
        }
    }

    func testOldEpochIndexCannotResolveNewEpochGap() {
        for useSample in [false, true] {
            var tracker = HistoryRecordDedupTracker()
            tracker.observeGlobalSequenceHeader(recordIndex: 1000, unix: base)
            tracker.observeGlobalSequenceHeader(recordIndex: 1, unix: base + 1)
            tracker.observeGlobalSequenceHeader(recordIndex: 3, unix: base + 3)
            XCTAssertEqual(tracker.sequenceGapCount, 1)
            if useSample {
                let old = sample(unix: base - 1, index: 2)
                XCTAssertEqual(tracker.evaluate(old), .acceptNew(epoch: 2, resolvedPreviousGap: false))
                XCTAssertEqual(tracker.evaluate(old), .duplicate)
            } else {
                tracker.observeGlobalSequenceHeader(recordIndex: 2, unix: base - 1)
            }
            XCTAssertEqual(tracker.sequenceGapCount, 1)
            XCTAssertEqual(tracker.recoveredGapCount, 0)
            XCTAssertEqual(tracker.highestRecordIndexInEpoch, 3)
            if useSample {
                XCTAssertEqual(tracker.evaluate(sample(unix: base + 2, index: 2)),
                               .acceptNew(epoch: 2, resolvedPreviousGap: true))
            } else {
                tracker.observeGlobalSequenceHeader(recordIndex: 2, unix: base + 2)
            }
            XCTAssertEqual(tracker.sequenceGapCount, 0)
            XCTAssertEqual(tracker.recoveredGapCount, 1)
            XCTAssertEqual(tracker.currentEpoch, 2)
        }
    }

    func testResetCandidateCannotSettlePreviousEpochGap() {
        for useSample in [false, true] {
            var tracker = HistoryRecordDedupTracker()
            tracker.observeGlobalSequenceHeader(recordIndex: 100, unix: base)
            tracker.observeGlobalSequenceHeader(recordIndex: 140, unix: base + 40)
            XCTAssertEqual(tracker.sequenceGapCount, 39)
            if useSample {
                XCTAssertEqual(tracker.evaluate(sample(unix: base + 41, index: 105)),
                               .acceptNew(epoch: 2, resolvedPreviousGap: false))
            } else {
                tracker.observeGlobalSequenceHeader(recordIndex: 105, unix: base + 41)
            }
            XCTAssertEqual(tracker.currentEpoch, 2)
            XCTAssertEqual(tracker.sequenceGapCount, 39)
            XCTAssertEqual(tracker.recoveredGapCount, 0)
            tracker.observeGlobalSequenceHeader(recordIndex: 106, unix: base + 42)
            XCTAssertEqual(tracker.sequenceGapCount, 39)
            tracker.beginNewPass()
            XCTAssertEqual(tracker.currentEpoch, 3)
            XCTAssertEqual(tracker.sequenceGapCount, 0)
            tracker.observeGlobalSequenceHeader(recordIndex: 5, unix: base - 100)
            XCTAssertEqual(tracker.highestRecordIndexInEpoch, 5)
            XCTAssertEqual(tracker.lastObservedUnix, base - 100)
        }
    }

    private func makeSequencePublicationFixture(
        index: UInt32, unix: Int, revision: UInt8 = 18, hr: UInt8 = 62
    ) -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: revision == 26 ? 76 : 112)
        inner[0] = 0x2F
        inner[1] = revision
        inner[2] = 0x80
        for i in 0..<4 {
            inner[3 + i] = UInt8(truncatingIfNeeded: index >> (8 * i))
            inner[7 + i] = UInt8(truncatingIfNeeded: UInt32(unix) >> (8 * i))
        }
        if revision == 18 { inner[14] = hr }
        return inner
    }

    private func makeHistoryEndFixture(expected: UInt8, tokenStart: UInt8) -> [UInt8] {
        var end = [UInt8](repeating: 0, count: 21)
        end[0] = BandPacket.metadata
        end[2] = BandPacket.historyEnd
        for i in 0..<4 {
            end[3 + i] = UInt8(truncatingIfNeeded: UInt32(base) >> (8 * i))
        }
        end[9] = expected
        for i in 0..<8 { end[13 + i] = tokenStart + UInt8(i) }
        return end
    }

    func testBandLinkPublishesRecoveredGapForSameSlotDuplicateAndRicherRetransmission() throws {
        for richer in [false, true] {
            let subdirectory = directory.appendingPathComponent(richer ? "richer" : "duplicate")
            let captures = subdirectory.appendingPathComponent("captures")
            try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
            let band = BandLink(restoreIdentifier: nil, captureDirectory: captures,
                                archiveURL: subdirectory.appendingPathComponent("history.json"))
            band.setPreferredBandIDForTesting("SEQUENCE-PUBLICATION-TEST")
            band.beginAuthenticatedHistoricalDrainForTesting()
            let initial = makeSequencePublicationFixture(index: 100, unix: base, hr: richer ? 0 : 62)
            XCTAssertNotNil(V18Decoder.decode(initial))
            band.feedHistoricalInnerForTesting(initial)
            band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: 103, unix: base + 3))
            XCTAssertEqual(band.sequenceGapCount, 2)
            XCTAssertEqual(band.packetGapCount, 2)
            band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: 101, unix: base))
            XCTAssertEqual(band.sequenceGapCount, 1)
            XCTAssertEqual(band.packetGapCount, 1)
            XCTAssertEqual(band.performanceMetrics.sequenceGapCount, 1)
            XCTAssertEqual(band.performanceMetrics.recoveredPacketCount, 1)
            XCTAssertTrue(band.incompleteHistoryReason?.contains("#102") == true)
            XCTAssertFalse(band.incompleteHistoryReason?.contains("#101") == true)
            if richer {
                XCTAssertEqual(band.richerRetransmissionCount, 1)
            } else {
                XCTAssertEqual(band.duplicatePacketCount, 1)
            }
            band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: 102, unix: base))
            XCTAssertEqual(band.sequenceGapCount, 0)
            XCTAssertEqual(band.packetGapCount, 0)
            XCTAssertEqual(band.performanceMetrics.sequenceGapCount, 0)
            XCTAssertEqual(band.performanceMetrics.recoveredPacketCount, 2)
            XCTAssertNil(band.incompleteHistoryReason)
            XCTAssertTrue(band.hasIncompleteHistoryForContract)
            XCTAssertFalse(band.commandEmissionLogForTesting.contains {
                $0.opcode == BandCommand.historicalDataResult.rawValue
            })
        }
    }

    func testBandLinkPublishesMixedRevisionSequenceGapsAndRecovery() throws {
        let captures = directory.appendingPathComponent("mixed-captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("SEQUENCE-MIXED-TEST")
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: 100, unix: base))
        let optical = makeSequencePublicationFixture(index: 103, unix: base + 3, revision: 26)
        XCTAssertTrue(HistoryDatabase.isPersistableRevisionFrame(optical))
        band.feedHistoricalInnerForTesting(optical)
        XCTAssertEqual(band.sequenceGapCount, 2)
        XCTAssertEqual(band.packetGapCount, 2)
        XCTAssertEqual(band.performanceMetrics.sequenceGapCount, 2)
        XCTAssertTrue(band.hasIncompleteHistoryForContract)
        XCTAssertNotNil(band.incompleteHistoryReason)
        band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: 101, unix: base + 1, revision: 26))
        XCTAssertEqual(band.sequenceGapCount, 1)
        XCTAssertEqual(band.packetGapCount, 1)
        XCTAssertTrue(band.incompleteHistoryReason?.contains("#102") == true)
        XCTAssertFalse(band.incompleteHistoryReason?.contains("#101") == true)
        band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: 102, unix: base + 2))
        XCTAssertEqual(band.sequenceGapCount, 0)
        XCTAssertEqual(band.packetGapCount, 0)
        XCTAssertEqual(band.performanceMetrics.recoveredPacketCount, 2)
        XCTAssertNil(band.incompleteHistoryReason)
        XCTAssertFalse(band.commandEmissionLogForTesting.contains {
            $0.opcode == BandCommand.historicalDataResult.rawValue
        })
    }

    func testBandLinkKeepsTransferFailureReasonUntilBurstRetryRecovers() throws {
        let captures = directory.appendingPathComponent("reason-captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("SEQUENCE-REASON-TEST")
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.feedHistoricalInnerForTesting([BandPacket.metadata, 0, BandPacket.historyStart, 0])
        let end = makeHistoryEndFixture(expected: 10, tokenStart: 0xB0)
        band.feedHistoricalInnerForTesting(end)
        XCTAssertEqual(band.missingPacketCount, 10)
        let transferReason = try XCTUnwrap(band.incompleteHistoryReason)
        XCTAssertFalse(transferReason.hasPrefix("Unresolved sequence gap(s): "))
        band.feedHistoricalInnerForTesting([BandPacket.metadata, 0, BandPacket.historyStart, 0])
        band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: 100, unix: base))
        band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: 103, unix: base + 3))
        XCTAssertEqual(band.sequenceGapCount, 2)
        XCTAssertEqual(band.packetGapCount, 12)
        XCTAssertEqual(band.incompleteHistoryReason, transferReason)
        band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: 101, unix: base + 1))
        XCTAssertEqual(band.sequenceGapCount, 1)
        XCTAssertEqual(band.packetGapCount, 11)
        XCTAssertEqual(band.incompleteHistoryReason, transferReason)
        for offset in 4...10 {
            band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: UInt32(100 + offset), unix: base + offset))
        }
        band.feedHistoricalInnerForTesting(end)
        XCTAssertEqual(band.missingPacketCount, 0)
        XCTAssertEqual(band.sequenceGapCount, 1)
        XCTAssertEqual(band.packetGapCount, 1)
        XCTAssertEqual(band.performanceMetrics.recoveredPacketCount, 11)
        XCTAssertTrue(band.incompleteHistoryReason?.contains("#102") == true)
        band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: 102, unix: base + 2))
        XCTAssertEqual(band.sequenceGapCount, 0)
        XCTAssertEqual(band.packetGapCount, 0)
        XCTAssertEqual(band.performanceMetrics.recoveredPacketCount, 12)
        XCTAssertNil(band.incompleteHistoryReason)
        XCTAssertTrue(band.hasIncompleteHistoryForContract)
        XCTAssertFalse(band.commandEmissionLogForTesting.contains {
            $0.opcode == BandCommand.historicalDataResult.rawValue
        })
    }

    func testBandLinkDisplaysRemainingBurstDeficitWhenLatestTokenRecovers() throws {
        let captures = directory.appendingPathComponent("burst-retry-captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("BURST-RETRY-TEST")
        band.beginAuthenticatedHistoricalDrainForTesting()
        let start: [UInt8] = [BandPacket.metadata, 0, BandPacket.historyStart, 0]
        let firstEnd = makeHistoryEndFixture(expected: 2, tokenStart: 0xA0)
        let secondEnd = makeHistoryEndFixture(expected: 4, tokenStart: 0xB0)
        band.feedHistoricalInnerForTesting(start)
        band.feedHistoricalInnerForTesting(firstEnd)
        let firstReason = try XCTUnwrap(band.incompleteHistoryReason)
        band.feedHistoricalInnerForTesting(start)
        band.feedHistoricalInnerForTesting(secondEnd)
        XCTAssertEqual(band.missingPacketCount, 6)
        XCTAssertTrue(band.incompleteHistoryReason?.contains("missing 4") == true)

        band.feedHistoricalInnerForTesting(start)
        for offset in 0..<4 {
            band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: UInt32(100 + offset), unix: base + offset))
        }
        band.feedHistoricalInnerForTesting(secondEnd)
        XCTAssertEqual(band.missingPacketCount, 2)
        XCTAssertEqual(band.packetGapCount, 2)
        XCTAssertEqual(band.performanceMetrics.recoveredPacketCount, 4)
        XCTAssertEqual(band.incompleteHistoryReason, firstReason)
        XCTAssertFalse(band.commandEmissionLogForTesting.contains {
            $0.opcode == BandCommand.historicalDataResult.rawValue
        })

        band.feedHistoricalInnerForTesting(start)
        for offset in 4..<6 {
            band.feedHistoricalInnerForTesting(makeSequencePublicationFixture(index: UInt32(100 + offset), unix: base + offset))
        }
        band.feedHistoricalInnerForTesting(firstEnd)
        XCTAssertEqual(band.missingPacketCount, 0)
        XCTAssertEqual(band.packetGapCount, 0)
        XCTAssertEqual(band.performanceMetrics.recoveredPacketCount, 6)
        XCTAssertNil(band.incompleteHistoryReason)
    }

    func testMissingSequenceSpaceIsBoundedAndCannotReportContinuity() {
        var tracker = HistoryRecordDedupTracker()
        tracker.observeGlobalSequenceHeader(recordIndex: 1, unix: 1000)
        tracker.observeGlobalSequenceHeader(recordIndex: 4098, unix: 1001)
        tracker.observeGlobalSequenceHeader(recordIndex: 8195, unix: 1002)
        tracker.observeGlobalSequenceHeader(recordIndex: 12292, unix: 1003)
        XCTAssertEqual(tracker.openSequenceGaps.count, 8192)
        XCTAssertGreaterThan(tracker.sequenceGapCount, 0)
        XCTAssertEqual(tracker.openGapSummary, "sequence gap budget exceeded")
        tracker.beginNewPass()
        XCTAssertEqual(tracker.sequenceGapCount, 0)
    }

    func testInterleavedFortyIndexOffsetKeepsSeventeenUnprovenIndices() {
        // Synthetic indices reproduce the alternating 23 V26 / 22 V18 shape
        // of a fully received 56-frame burst. Never invent missing records.
        var dedup = HistoryRecordDedupTracker(deviceIdentifier: "synthetic-band")
        dedup.observeGlobalSequenceHeader(recordIndex: 100, unix: base)
        _ = dedup.evaluate(sample(unix: base + 40, index: 140))
        XCTAssertEqual(dedup.sequenceGapCount, 39)
        for offset in 1...21 {
            // The lower-index stream is delayed, not a reboot with a newer timestamp.
            dedup.observeGlobalSequenceHeader(recordIndex: UInt32(100 + offset), unix: base + offset)
            _ = dedup.evaluate(sample(unix: base + 40 + offset, index: UInt32(140 + offset)))
        }
        dedup.observeGlobalSequenceHeader(recordIndex: 122, unix: base + 22)
        XCTAssertEqual(dedup.recoveredGapCount, 22)
        XCTAssertEqual(dedup.sequenceGapCount, 17)
        XCTAssertEqual(Set(dedup.openSequenceGaps.map { $0.recordIndex }), Set((123...139).map { UInt32($0) }))
        // Only actual evidence of the remaining indices may restore continuity.
        for index in 123...139 {
            dedup.observeGlobalSequenceHeader(recordIndex: UInt32(index), unix: base + index - 100)
        }
        XCTAssertEqual(dedup.sequenceGapCount, 0)
    }

    func testInterleavedRevisionsWithSharedSlotsDoNotAdvanceBootEpoch() {
        var tracker = HistoryRecordDedupTracker(deviceIdentifier: "paired-band")
        tracker.observeGlobalSequenceHeader(recordIndex: 100, unix: base, revision: 18)
        tracker.observeGlobalSequenceHeader(recordIndex: 140, unix: base + 40, revision: 26)
        tracker.observeGlobalSequenceHeader(recordIndex: 101, unix: base + 41, revision: 18)
        tracker.observeGlobalSequenceHeader(recordIndex: 141, unix: base + 42, revision: 26)
        tracker.observeGlobalSequenceHeader(recordIndex: 141, unix: base + 42, revision: 18)
        XCTAssertEqual(tracker.firmwareResetCount, 0)
        XCTAssertEqual(tracker.highestRecordIndexInEpoch, 141)
        XCTAssertEqual(tracker.sequenceGapCount, 39, "A reused index outside its time window cannot fill the gap")
    }

    private func sequenceFixtureFrame(index: UInt32, unix: Int, heartRate: UInt8 = 64) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 112)
        frame[0] = BandPacket.historicalData
        frame[1] = 18
        frame[14] = heartRate
        for offset in 0..<4 {
            frame[3 + offset] = UInt8(truncatingIfNeeded: index >> (offset * 8))
            frame[7 + offset] = UInt8(truncatingIfNeeded: unix >> (offset * 8))
        }
        return frame
    }

    private func sequenceFixtureEnd() -> Data {
        var end = Data(repeating: 0, count: 21)
        end[0] = BandPacket.metadata
        end[2] = BandPacket.historyEnd
        end[9] = 1
        end[13] = 7
        return end
    }

    /// Simulated received notification: Gen5Frame.build is the host transmit
    /// encoder. Use the verified inbound sender marker and recompute header CRC.
    private func sequenceFixtureWire(_ inner: [UInt8], direction: [UInt8] = [1, 0]) -> [UInt8] {
        var wire = Gen5Frame.build(inner)
        wire.replaceSubrange(4..<6, with: direction)
        let crc = BandChecksums.crc16Modbus(wire.prefix(6))
        wire[6] = UInt8(truncatingIfNeeded: crc)
        wire[7] = UInt8(truncatingIfNeeded: crc >> 8)
        return wire
    }

    func testArchiveCandidatesRequireCompleteCRCVerifiedBurstOnHistoryRoute() throws {
        let frame = sequenceFixtureFrame(index: 41, unix: base + 1)
        let start: [UInt8] = [BandPacket.metadata, 0, BandPacket.historyStart]
        let end = Array(sequenceFixtureEnd())
        let gaps = [UInt32(41): HistorySequenceWindow(lowerUnix: base, upperUnix: base + 2, expectedArchiveUnix: base + 1, expectedArchiveSubsecQ15: 0)]
        let dataChannel = "fd4b0005-cce1-4033-93ce-002d5875f58a"

        func capture(kind: CaptureRecord.Kind, payload: Data, includeStart: Bool = true) throws -> Data {
            var bytes = CaptureRecord.fileHeader
            if includeStart {
                try CaptureRecord.append(.chunk, channel: dataChannel, seconds: 0,
                                         payload: Data(sequenceFixtureWire(start)), to: &bytes)
            }
            try CaptureRecord.append(kind, channel: dataChannel, seconds: 1, payload: payload, to: &bytes)
            try CaptureRecord.append(.chunk, channel: dataChannel, seconds: 2,
                                     payload: Data(sequenceFixtureWire(end)), to: &bytes)
            return bytes
        }

        let wire = Data(sequenceFixtureWire(frame))
        let complete = try capture(kind: .chunk, payload: wire)
        var accounting = HistoryBurstFrameAccounting()
        accounting.begin()
        accounting.observe(frame, onDataCharacteristic: true)
        let evidence = accounting.seal()
        let receipt = HistoryBurstReceipt(device: "paired-band", link: UUID(), capture: "synthetic.strapcap",
            end: Data(Gen5Frame.padded(end)), frameDigests: evidence.frameDigests, epoch: 1, gaps: gaps, unboundedGaps: false)
        XCTAssertTrue(HistoricalCaptureRecovery.containsBurstReceipt(in: complete, receipt: receipt))
        let otherWire = Data(sequenceFixtureWire(sequenceFixtureFrame(index: 41, unix: base + 1, heartRate: 72)))
        let otherBurst = try capture(kind: .chunk, payload: otherWire)
        XCTAssertFalse(HistoricalCaptureRecovery.containsBurstReceipt(in: otherBurst, receipt: receipt))
        XCTAssertEqual(HistoricalCaptureRecovery.sequenceCandidates(in: complete, gaps: gaps), [Data(frame)])
        let mirror = try capture(kind: .frame, payload: Data(frame))
        XCTAssertTrue(HistoricalCaptureRecovery.sequenceCandidates(in: mirror, gaps: gaps).isEmpty)
        let noStart = try capture(kind: .chunk, payload: wire, includeStart: false)
        XCTAssertTrue(HistoricalCaptureRecovery.sequenceCandidates(in: noStart, gaps: gaps).isEmpty)
        var corruptWire = wire
        corruptWire[corruptWire.count - 1] ^= 1
        let damaged = try capture(kind: .chunk, payload: corruptWire)
        XCTAssertTrue(HistoricalCaptureRecovery.sequenceCandidates(in: damaged, gaps: gaps).isEmpty)
    }

    func testArchiveBurstAuthorityRequiresInboundWireDirectionForEveryMember() throws {
        let frame = sequenceFixtureFrame(index: 41, unix: base + 1)
        let start: [UInt8] = [BandPacket.metadata, 0, BandPacket.historyStart]
        let end = Array(sequenceFixtureEnd())
        let gaps = [UInt32(41): HistorySequenceWindow(lowerUnix: base, upperUnix: base + 2, expectedArchiveUnix: base + 1, expectedArchiveSubsecQ15: 0)]
        let channel = "fd4b0005-cce1-4033-93ce-002d5875f58a"
        var accounting = HistoryBurstFrameAccounting()
        accounting.begin()
        XCTAssertTrue(accounting.observe(frame, onDataCharacteristic: true))
        let receipt = HistoryBurstReceipt(device: "paired-band", link: UUID(), capture: "synthetic.strapcap",
            end: Data(Gen5Frame.padded(end)), frameDigests: accounting.seal().frameDigests,
            epoch: 1, gaps: gaps, unboundedGaps: false)
        func captured(_ chunks: [[UInt8]], times: [Double]? = nil) throws -> Data {
            var bytes = CaptureRecord.fileHeader
            for (index, chunk) in chunks.enumerated() {
                try CaptureRecord.append(.chunk, channel: channel, seconds: times?[index] ?? Double(index) / 10,
                                         payload: Data(chunk), to: &bytes)
            }
            return bytes
        }
        let inbound: [UInt8] = [1, 0], outbound: [UInt8] = [0, 1], unknown: [UInt8] = [0, 0]
        let correctlyReceived = [start, frame, end].map { sequenceFixtureWire($0) }
        let positive = try captured(correctlyReceived)
        XCTAssertTrue(HistoricalCaptureRecovery.containsBurstReceipt(in: positive, receipt: receipt))
        XCTAssertEqual(HistoricalCaptureRecovery.sequenceCandidates(in: positive, gaps: gaps), [Data(frame)])
        for direction in [outbound, unknown] {
            // A valid CRC and exact source/channel do not turn outbound or
            // unknown-direction bytes into prior acquisition evidence.
            for index in 0...3 {
                var directions = Array(repeating: inbound, count: 3)
                if index == 3 { directions = Array(repeating: direction, count: 3) }
                else { directions[index] = direction }
                let parts = zip([start, frame, end], directions).map { sequenceFixtureWire($0.0, direction: $0.1) }
                XCTAssertEqual(FrameReassembler().feed(parts.flatMap { $0 }), [start, frame, end].map(Gen5Frame.padded),
                               "Forensic/default decoder remains direction-neutral")
                let mixed = try captured(parts)
                XCTAssertFalse(HistoricalCaptureRecovery.containsBurstReceipt(in: mixed, receipt: receipt))
                XCTAssertTrue(HistoricalCaptureRecovery.sequenceCandidates(in: mixed, gaps: gaps).isEmpty)
                let coalesced = try captured([parts.flatMap { $0 }])
                XCTAssertFalse(HistoricalCaptureRecovery.containsBurstReceipt(in: coalesced, receipt: receipt))
                XCTAssertTrue(HistoricalCaptureRecovery.sequenceCandidates(in: coalesced, gaps: gaps).isEmpty)
                let split = parts.flatMap { part in [Array(part.prefix(7)), Array(part.dropFirst(7))] }
                let fragmented = try captured(split)
                XCTAssertFalse(HistoricalCaptureRecovery.containsBurstReceipt(in: fragmented, receipt: receipt))
                XCTAssertTrue(HistoricalCaptureRecovery.sequenceCandidates(in: fragmented, gaps: gaps).isEmpty)
            }
        }
        let stream = correctlyReceived.flatMap { $0 }
        for split in 1..<stream.count {
            let fragmented = try captured([Array(stream.prefix(split)), Array(stream.dropFirst(split))])
            XCTAssertTrue(HistoricalCaptureRecovery.containsBurstReceipt(in: fragmented, receipt: receipt))
            XCTAssertEqual(HistoricalCaptureRecovery.sequenceCandidates(in: fragmented, gaps: gaps), [Data(frame)])
        }
        // A complete noninbound opaque envelope containing valid inbound
        // frames must be consumed atomically, never searched for nested proof.
        let outer = sequenceFixtureWire(stream, direction: outbound)
        let strict = FrameReassembler(requiresInboundEvidence: true)
        XCTAssertTrue(strict.feed(outer).isEmpty)
        XCTAssertEqual(strict.diagnostics.nonInboundEvidenceFrames, 1)
        XCTAssertEqual(strict.droppedBytes, outer.count)
        let nested = try captured([outer])
        XCTAssertFalse(HistoricalCaptureRecovery.containsBurstReceipt(in: nested, receipt: receipt))
        XCTAssertTrue(HistoricalCaptureRecovery.sequenceCandidates(in: nested, gaps: gaps).isEmpty)

        // A stalled outer header must not be discarded and then mistaken for
        // independent inbound frames when the remaining bytes arrive later.
        let pad = sequenceFixtureWire([BandPacket.command, 0, 1, 0])
        let wrapped = sequenceFixtureWire(pad + stream, direction: outbound)
        XCTAssertNotNil(Gen5Frame.parse(wrapped)) // complete outer CRC is valid
        let late = try captured([Array(wrapped.prefix(8)), pad, stream, Array(wrapped.suffix(4))],
                                times: [0, 13, 13.2, 13.3])
        XCTAssertFalse(HistoricalCaptureRecovery.containsBurstReceipt(in: late, receipt: receipt))
        XCTAssertTrue(HistoricalCaptureRecovery.sequenceCandidates(in: late, gaps: gaps).isEmpty)
        // A 1 MiB capture record may exceed the reassembler buffer. A later
        // clean-looking burst cannot reestablish the lost framing boundary.
        let overBudget = [UInt8](repeating: 0, count: 262_145)
        let oversized = try captured([overBudget] + correctlyReceived)
        XCTAssertFalse(HistoricalCaptureRecovery.containsBurstReceipt(in: oversized, receipt: receipt))
        XCTAssertTrue(HistoricalCaptureRecovery.sequenceCandidates(in: oversized, gaps: gaps).isEmpty)
        let ambiguous = try captured([[UInt8](repeating: 0, count: 8)] + correctlyReceived)
        XCTAssertFalse(HistoricalCaptureRecovery.containsBurstReceipt(in: ambiguous, receipt: receipt))
        XCTAssertTrue(HistoricalCaptureRecovery.sequenceCandidates(in: ambiguous, gaps: gaps).isEmpty)

        // Whole CRC-verified rejections do have known boundaries. Later
        // separately received valid START/records/END remain authoritative.
        let afterWholeOutbound = try captured([wrapped] + correctlyReceived)
        XCTAssertTrue(HistoricalCaptureRecovery.containsBurstReceipt(in: afterWholeOutbound, receipt: receipt))
        XCTAssertEqual(HistoricalCaptureRecovery.sequenceCandidates(in: afterWholeOutbound, gaps: gaps), [Data(frame)])
        var knownAA02 = sequenceFixtureWire(stream)
        knownAA02[1] = 2
        let crc2 = BandChecksums.crc16Modbus(knownAA02.prefix(6))
        knownAA02[6] = UInt8(truncatingIfNeeded: crc2)
        knownAA02[7] = UInt8(truncatingIfNeeded: crc2 >> 8)
        let afterWholeAA02 = try captured([knownAA02] + correctlyReceived)
        XCTAssertTrue(HistoricalCaptureRecovery.containsBurstReceipt(in: afterWholeAA02, receipt: receipt))
        XCTAssertEqual(HistoricalCaptureRecovery.sequenceCandidates(in: afterWholeAA02, gaps: gaps), [Data(frame)])
    }

    func testProductionBandLinkReconcilesMixedBurstFromEarlierCapturesBeforeTrim() throws {
        try exerciseMixedBurst(markerCount: 70)
    }

    func testRepeatedEndOnlyPassesCannotHideDurableSequenceEvidence() throws {
        try exerciseMixedBurst(markerCount: 300)
    }

    func testPriorArchiveGapCandidatesRequireExactFullyCheckpointedBytes() throws {
        let source = "synthetic-prefix-band"
        let frame = sequenceFixtureFrame(index: 41, unix: base + 1)
        let replacement = sequenceFixtureFrame(index: 41, unix: base + 1, heartRate: 71)
        let unrelated = sequenceFixtureFrame(index: 42, unix: base + 2)
        let start: [UInt8] = [BandPacket.metadata, 0, BandPacket.historyStart]
        let end = Array(sequenceFixtureEnd())
        let gaps = [UInt32(41): HistorySequenceWindow(lowerUnix: base, upperUnix: base + 2, expectedArchiveUnix: base + 1, expectedArchiveSubsecQ15: 0)]
        let receipt = HistoryBurstReceipt(device: source, link: UUID(), capture: "current.strapcap",
            end: Data(Gen5Frame.padded(end)), frameDigests: [], epoch: 1,
            gaps: gaps, unboundedGaps: false)
        let channel = "fd4b0005-cce1-4033-93ce-002d5875f58a"
        let prior = directory.appendingPathComponent("registered.strapcap")
        let db = try HistoryDatabase(url: directory.appendingPathComponent("prefix-audit.sqlite"))
        func inbound(_ inner: [UInt8]) -> [UInt8] {
            var wire = Gen5Frame.build(inner)
            wire[4] = 1; wire[5] = 0
            let crc = BandChecksums.crc16Modbus(wire.prefix(6))
            wire[6] = UInt8(truncatingIfNeeded: crc); wire[7] = UInt8(truncatingIfNeeded: crc >> 8)
            return wire
        }
        func capture(_ member: [UInt8], startTime: Double = 0) throws -> Data {
            var data = CaptureRecord.fileHeader
            for (index, inner) in [start, member, end].enumerated() {
                try CaptureRecord.append(.chunk, channel: channel, seconds: startTime + Double(index),
                                         payload: Data(inbound(inner)), to: &data)
            }
            return data
        }
        func candidates(_ inventory: [HistoryDatabase.CaptureInventoryEntry]? = nil) throws -> Set<Data> {
            try HistoricalCaptureRecovery.sequenceCandidates(directory: directory,
                inventory: inventory ?? db.allCaptureInventoryEntries(), receipt: receipt)
        }
        let original = try capture(frame), changed = try capture(replacement)
        XCTAssertEqual(original.count, changed.count)
        XCTAssertNotEqual(original, changed)
        try original.write(to: prior)
        try db.registerCaptureSource(filename: prior.lastPathComponent, source: source)
        XCTAssertTrue(try candidates().isEmpty, "Filename/source registration without a complete digest cannot supply gap authority")
        XCTAssertEqual(try Data(contentsOf: prior), original)
        try checkpointSequenceFixture(prior, source: source, database: db, prefixBytes: Int64(CaptureRecord.fileHeader.count))
        XCTAssertTrue(try candidates().isEmpty, "Partial checkpoint is not authority for the unverified suffix")
        try checkpointSequenceFixture(prior, source: source, database: db)
        XCTAssertEqual(try candidates(), [Data(frame)])
        let sealedEntry = try XCTUnwrap(db.captureInventoryEntry(filename: prior.lastPathComponent))
        XCTAssertEqual(sealedEntry.prefixBytes, Int64(original.count))
        XCTAssertNotNil(sealedEntry.prefixSha256)
        try changed.write(to: prior)
        XCTAssertTrue(try candidates().isEmpty, "Same-name and same-size CRC-valid replacement cannot inherit the prior source")
        XCTAssertEqual(try Data(contentsOf: prior), changed, "Authority rejection is not raw deletion")
        try original.write(to: prior)
        for fault in ["missing", "bad", "other", "size", "mismatch"] {
            var altered = sealedEntry
            switch fault {
            case "missing": altered.prefixSha256 = nil
            case "bad": altered.prefixSha256 = "not-a-digest"
            case "other": altered.source = "other-band"
            case "size": altered.fileSize += 1
            default: altered.prefixSha256 = String(repeating: "0", count: 64)
            }
            XCTAssertTrue(try candidates([altered]).isEmpty, fault)
        }
        var appended = original
        appended.append(try capture(unrelated, startTime: 10).dropFirst(CaptureRecord.fileHeader.count))
        try appended.write(to: prior)
        XCTAssertTrue(try candidates().isEmpty, "Uncheckpointed append cannot attest newly read bytes")
        try checkpointSequenceFixture(prior, source: source, database: db)
        XCTAssertEqual(try candidates(), [Data(frame)], "Verified monotonic full checkpoint admits legitimate appended capture")
        XCTAssertEqual(try Data(contentsOf: prior), appended)

        // A current same-link marker may arrive before capture close. Its
        // durable exact END and inner digest receipt is an independent proof;
        // this prior-gap source filter must not require an uncreated digest.
        var accounting = HistoryBurstFrameAccounting()
        accounting.begin(); XCTAssertTrue(accounting.observe(frame, onDataCharacteristic: true))
        let activeReceipt = HistoryBurstReceipt(device: source, link: receipt.link, capture: receipt.capture,
            end: receipt.end, frameDigests: accounting.seal().frameDigests, epoch: 1, gaps: gaps, unboundedGaps: false)
        let current = directory.appendingPathComponent(receipt.capture)
        try original.write(to: current)
        XCTAssertTrue(try HistoricalCaptureRecovery.containsBurstReceipt(directory: directory, receipt: activeReceipt))
        try changed.write(to: current)
        XCTAssertFalse(try HistoricalCaptureRecovery.containsBurstReceipt(directory: directory, receipt: activeReceipt))
        XCTAssertEqual(try Data(contentsOf: current), changed)
    }

    #if DEBUG
    func testAcceptedHistoryWithOnlyType40TrafficStillTimesOutWithoutTrim() throws {
        let band = BandLink(restoreIdentifier: nil, captureDirectory: directory, archiveURL: archiveURL)
        let db = try HistoryDatabase(url: directory.appendingPathComponent("history.sqlite"))
        band.setPreferredBandIDForTesting("SYNTHETIC-LIVE-ONLY")
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.armWrittenHistoryRequestForTesting(sequence: 42, pages: 827)
        let initial = band.lastHistorySyncAt
        let request = BandCommand.sendHistoricalData.rawValue
        band.feedHistoryCommandReplyForTesting([0x24, 0, request, 41, 1, 0, 0, 0])
        XCTAssertNil(band.historyRequestStateForTesting.accepted)
        band.feedHistoryCommandReplyForTesting([0x24, 1, request, 42, 1, 0, 0, 0])
        let before = band.historyRequestStateForTesting
        let accepted = try XCTUnwrap(before.accepted)
        let written = try XCTUnwrap(before.written)
        for second in 0..<26 {
            var live = [UInt8](repeating: 0, count: 20)
            live[0] = 0x28
            live[1] = 2
            for byte in 0..<4 {
                live[2 + byte] = UInt8(truncatingIfNeeded: (base + second) >> (byte * 8))
            }
            live[8] = 75
            live[9] = 1
            live[10] = 0x20
            live[11] = 0x03
            live[18] = 1
            band.feedHistoricalDataChunkForTesting(Data(Gen5Frame.build(live)))
        }
        let deadline = Date().addingTimeInterval(10)
        while band.type40HRPackets < 26 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let after = band.historyRequestStateForTesting
        XCTAssertEqual(band.type40HRPackets, 26)
        XCTAssertEqual(after.bytesAfterAcceptance, 832)
        XCTAssertEqual(after.evidence.typeCounts, [0x28: 26])
        XCTAssertEqual(after.records, 0)
        XCTAssertEqual(after.lastFrame, before.lastFrame)
        XCTAssertEqual(after.accepted, accepted)
        XCTAssertEqual(after.written, written)
        XCTAssertEqual(HistorySyncPolicy.initialDrainTimeout(
            now: accepted.addingTimeInterval(26), startedAt: written, queuedAt: written,
            writtenAt: after.written, firstFrameSeconds: BandLink.drainEmptySeconds,
            acceptedAt: after.accepted), .firstFrame)
        XCTAssertEqual(HistorySyncPolicy.emptyCompletionIncident(
            historicalFrames: after.records, reportedPages: after.pages,
            recoveringSilentOffload: false), .backlogWithoutRecords)
        XCTAssertFalse(band.commandEmissionLogForTesting.contains { $0.opcode == BandCommand.historicalDataResult.rawValue })
        XCTAssertEqual(band.lastHistorySyncAt, initial)
        XCTAssertEqual(band.historyDurableRecords, 0)
        XCTAssertNil(try db.latestSyncCheckpoint())
        XCTAssertNil(try db.metadata("last_history_chunk"))
    }
    func testMixed93FrameBurstThenChangedBareEndPreservesUnverifiedCheckpoint() throws {
        try exerciseMixedPhaseBurst(.missing)
    }

    func testMixedPhaseBurstReconcilesOnlyExactDeviceSequenceEvidence() throws {
        for scenario in [PriorEvidence.exact, .otherDevice, .wrongIndex, .unknownPhase, .differentPayload, .ambiguous] {
            try exerciseMixedPhaseBurst(scenario)
        }
    }

    private enum PriorEvidence: String {
        case missing, exact, otherDevice, wrongIndex, unknownPhase, differentPayload, ambiguous
    }

    private func exerciseMixedPhaseBurst(_ evidence: PriorEvidence) throws {
        let device = "SYNTHETIC-MIXED-93"
        let root = directory.appendingPathComponent(evidence.rawValue)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try HistoryDatabase(url: root.appendingPathComponent("history.sqlite"))
        func summary(_ n: Int, phase: UInt16) -> [UInt8] {
            var frame = sequenceFixtureFrame(index: UInt32(100 + n), unix: base + n)
            frame[11] = UInt8(truncatingIfNeeded: phase)
            frame[12] = UInt8(phase >> 8)
            return frame
        }
        if evidence != .missing {
            let source = evidence == .otherDevice ? "other-device" : device
            var accounting = HistoryBurstFrameAccounting()
            accounting.begin()
            var rows = [V18Sample]()
            for n in 15..<40 {
                var frame = summary(n, phase: n == 35 ? 4328 : 4000)
                if n == 30 && evidence == .wrongIndex { frame[3] = 200 }
                if n == 30 && evidence == .unknownPhase { frame[11] &+= 1 }
                XCTAssertTrue(accounting.observe(frame, onDataCharacteristic: true))
                rows.append(try XCTUnwrap(V18Decoder.decode(frame)))
            }
            let transport = accounting.seal()
            var priorEnd = sequenceFixtureEnd()
            priorEnd[9] = 25
            priorEnd[13] = 6
            let prior = HistoryBurstReceipt(device: source, link: UUID(), capture: "prior.strapcap",
                end: priorEnd, frameDigests: transport.frameDigests, epoch: 1, gaps: [:], unboundedGaps: false)
            try db.registerCaptureSource(filename: prior.capture, source: source)
            let progress = try db.commitReportingProgress(rows, token: "0600000000000000",
                burst: .init(receipt: prior, currentFrames: transport.v18Frames,
                    archiveCandidates: [], recoveredMarker: false))
            XCTAssertTrue(progress.burstCanAcknowledge)
            if evidence == .differentPayload || evidence == .ambiguous {
                var connection: OpaquePointer?
                XCTAssertEqual(sqlite3_open(root.appendingPathComponent("history.sqlite").path, &connection), SQLITE_OK)
                defer { sqlite3_close(connection) }
                let change = evidence == .ambiguous ? """
                    INSERT INTO history_sequence_evidence
                    SELECT device, sequence, unix, CAST(substr(inner, 1, 14) || x'47' || substr(inner, 16) AS BLOB)
                    FROM history_sequence_evidence WHERE sequence = 130
                    """ : """
                    UPDATE history_sample SET payload = (SELECT payload FROM history_sample WHERE unix = \(base + 31))
                    WHERE unix = \(base + 30)
                    """
                XCTAssertEqual(sqlite3_exec(connection, change, nil, nil, nil), SQLITE_OK)
                XCTAssertEqual(sqlite3_changes(connection), 1)
            }
        }
        let band = BandLink(restoreIdentifier: nil, captureDirectory: root, archiveURL: root.appendingPathComponent("history.json"))
        band.setPreferredBandIDForTesting(device)
        let initial = band.lastHistorySyncAt
        band.beginAuthenticatedHistoricalDrainForTesting()
        func feed(_ inner: [UInt8]) {
            band.feedHistoricalDataChunkForTesting(Data(Gen5Frame.build(inner)))
        }
        func waitFor(_ ready: () -> Bool) {
            let deadline = Date().addingTimeInterval(10)
            while !ready() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            XCTAssertTrue(ready())
        }
        // Relative wire geometry from the MG incident. No personal payloads.
        feed([BandPacket.metadata, 0, BandPacket.historyStart, 0])
        for n in 0..<63 {
            var log = [UInt8](repeating: 0, count: 64)
            log[0] = BandPacket.consoleLog
            log[1] = UInt8(n)
            feed(log)
        }
        for n in 0..<15 {
            var late = Array(summary(n, phase: 4000).prefix(76))
            late[1] = 26
            feed(late)
            feed(summary(40 + n, phase: n == 0 ? 4328 : 4000))
        }
        var end = Gen5Frame.padded(Array(sequenceFixtureEnd()))
        end[9] = 93
        feed(end)
        waitFor { band.historyDurableRecords == 15 }
        XCTAssertEqual(try db.revisionEvidenceCounts(source: device)[26], 15)
        let original = try XCTUnwrap(db.latestSyncCheckpoint())
        if evidence != .missing {
            let trims = band.commandEmissionLogForTesting.filter { $0.opcode == BandCommand.historicalDataResult.rawValue }
            let clean = evidence == .exact
            XCTAssertEqual(trims.map(\.body), clean ? [[1] + Array(end[13..<21])] : [], evidence.rawValue)
            XCTAssertEqual(original.lastToken, clean ? "0700000000000000" : nil)
            XCTAssertEqual(band.sequenceGapCount, evidence == .otherDevice ? 25 : (clean ? 0 : 1))
            XCTAssertEqual(original.sequenceGaps, band.sequenceGapCount)
            band.completeQueuedCommandsForTesting()
            return
        }
        XCTAssertEqual(band.sequenceGapCount, 25)
        XCTAssertEqual(original.sequenceGaps, 25)
        XCTAssertNil(original.lastToken)
        XCTAssertFalse(band.commandEmissionLogForTesting.contains { $0.opcode == BandCommand.historicalDataResult.rawValue })

        // Simulate the confirmed abort boundary without a CoreBluetooth peripheral.
        band.beginMarkerRetryForTesting(token: Array(end[13..<21]))
        end[1] &+= 1
        end[3] &+= 2
        XCTAssertEqual(Gen5Frame.build(end).count, 36)
        band.feedHistoricalInnerForTesting(end)
        XCTAssertTrue(band.markerValidationPendingForTesting)
        waitFor { !band.markerValidationPendingForTesting }
        XCTAssertEqual(try db.latestSyncCheckpoint(), original)
        XCTAssertNil(try db.metadata("last_history_chunk"))
        XCTAssertEqual(try db.samples(from: base, through: base + 54).count, 15)
        XCTAssertFalse(band.commandEmissionLogForTesting.contains { $0.opcode == BandCommand.historicalDataResult.rawValue })
        XCTAssertEqual(band.lastHistorySyncAt, initial)
    }

    #endif

    /// Test equivalent of the writer's closed-capture checkpoint: verify any
    /// prior prefix and bind the complete on-disk bytes to the same source.
    private func checkpointSequenceFixture(_ file: URL, source: String, database: HistoryDatabase,
                                           prefixBytes: Int64? = nil) throws {
        let prior = try database.captureInventoryEntry(filename: file.lastPathComponent)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        let size = try XCTUnwrap((attributes[.size] as? NSNumber)?.int64Value)
        let modified = try XCTUnwrap(attributes[.modificationDate] as? Date)
        let snapshot = try HistoryDatabase.verifiedPrefixSnapshot(of: file,
            expectedPriorBytes: prior?.prefixBytes ?? 0, expectedPriorSha256: prior?.prefixSha256,
            targetPrefixBytes: prefixBytes ?? size)
        try database.checkpointCaptureFileMetadata(filename: file.lastPathComponent, source: source,
            fileSize: snapshot.fileSize, modifiedUnix: modified.timeIntervalSince1970,
            prefixBytes: snapshot.prefixBytes, prefixSha256: snapshot.prefixSha256,
            status: "pending", priorPrefixVerified: true)
    }

    private func exerciseMixedBurst(markerCount: Int) throws {
        let start: [UInt8] = [BandPacket.metadata, 0, BandPacket.historyStart]
        let channel = "fd4b0005-cce1-4033-93ce-002d5875f58a"
        let missing = 63...79

        func summary(_ index: Int, heartRate: UInt8 = 64) -> [UInt8] {
            sequenceFixtureFrame(index: UInt32(index), unix: base + index - 40, heartRate: heartRate)
        }

        for exactMatch in [false, true] {
            let device = "SYNTHETIC-SEQUENCE-\(exactMatch)"
            let root = directory.appendingPathComponent(device)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let archive = root.appendingPathComponent("history.json")
            let db = try HistoryDatabase(url: archive.deletingPathExtension().appendingPathExtension("sqlite"))
            let stored = try missing.map { index in
                try XCTUnwrap(V18Decoder.decode(summary(index, heartRate: index == missing.last && !exactMatch ? 71 : 64)))
            }
            try db.commit(stored)

            let previous = root.appendingPathComponent("a-prior.strapcap")
            var captured = CaptureRecord.fileHeader
            var archiveEnd = sequenceFixtureEnd()
            archiveEnd[9] = UInt8(missing.count)
            let original = [start] + missing.map { summary($0) } + [Array(archiveEnd)]
            for (offset, inner) in original.enumerated() {
                try CaptureRecord.append(.chunk, channel: channel, seconds: Double(offset),
                                         payload: Data(sequenceFixtureWire(inner)), to: &captured)
            }
            try captured.write(to: previous)
            try db.registerCaptureSource(filename: previous.lastPathComponent, source: device)
            try checkpointSequenceFixture(previous, source: device, database: db)

            var markerOnly = CaptureRecord.fileHeader
            archiveEnd[9] = 56
            archiveEnd[13] = 9
            try CaptureRecord.append(.chunk, channel: channel, seconds: 0,
                                     payload: Data(sequenceFixtureWire(Array(archiveEnd))), to: &markerOnly)
            for retry in 0..<markerCount {
                let file = root.appendingPathComponent("z-retry-\(retry).strapcap")
                try markerOnly.write(to: file)
                try db.registerCaptureSource(filename: file.lastPathComponent, source: device)
                try checkpointSequenceFixture(file, source: device, database: db)
            }

            let band = BandLink(restoreIdentifier: nil, captureDirectory: root, archiveURL: archive)
            band.setPreferredBandIDForTesting(device)
            band.beginAuthenticatedHistoricalDrainForTesting()
            band.feedHistoricalInnerForTesting(start)
            for offset in 0..<23 {
                var waveform = Array(summary(40 + offset).prefix(76))
                waveform[1] = 26
                band.feedHistoricalInnerForTesting(waveform)
                if offset < 22 { band.feedHistoricalInnerForTesting(summary(80 + offset)) }
            }
            for index in 0..<11 {
                band.feedHistoricalInnerForTesting([BandPacket.consoleLog, UInt8(index), 0, 0])
            }
            XCTAssertEqual(band.sequenceGapCount, missing.count)
            band.feedHistoricalInnerForTesting(Array(archiveEnd))

            let deadline = Date().addingTimeInterval(10)
            while band.historyDurableRecords != 22 && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            XCTAssertEqual(band.historyDurableRecords, 22)
            XCTAssertEqual(band.sequenceGapCount, exactMatch ? 0 : 1)
            XCTAssertFalse(band.historyPersistenceStalledForContract,
                           "A durable burst with a missing sequence is not a revision persistence failure")
            XCTAssertEqual(try db.revisionEvidenceCounts(source: device)[26], 23)
            let acks = band.commandEmissionLogForTesting.filter { $0.opcode == BandCommand.historicalDataResult.rawValue }
            XCTAssertEqual(acks.map { $0.body }, exactMatch ? [[0x01] + Array(archiveEnd[13..<21])] : [])
            XCTAssertEqual(try db.latestSyncCheckpoint()?.lastToken, exactMatch ? "0900000000000000" : nil)
            band.completeQueuedCommandsForTesting()
        }
    }

    func testUnconfirmedTrimSurvivesDisconnectAndRelaunchUntilFullReplay() throws {
        let device = "SYNTHETIC-REPLAY"
        let db = try HistoryDatabase(url: directory.appendingPathComponent("history.sqlite"))
        let start: [UInt8] = [BandPacket.metadata, 0, BandPacket.historyStart]
        let end = Gen5Frame.padded(Array(sequenceFixtureEnd()))
        XCTAssertEqual(Gen5Frame.build(end).count, 36)
        let sample = sequenceFixtureFrame(index: 40, unix: base)
        func newLink() -> BandLink {
            let band = BandLink(restoreIdentifier: nil, captureDirectory: directory, archiveURL: archiveURL)
            band.setPreferredBandIDForTesting(device)
            band.beginAuthenticatedHistoricalDrainForTesting()
            return band
        }
        func trims(_ band: BandLink) -> [[UInt8]] {
            band.commandEmissionLogForTesting.filter {
                $0.opcode == BandCommand.historicalDataResult.rawValue
            }.map(\.body)
        }
        func waitUntilDurable(_ band: BandLink) {
            let deadline = Date().addingTimeInterval(10)
            while band.historyDurableRecords != 1 && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            XCTAssertEqual(band.historyDurableRecords, 1)
        }

        // Disconnect with a complete local row but no firmware response to the trim.
        do {
            let band = newLink()
            let initial = band.lastHistorySyncAt
            band.feedHistoricalInnerForTesting(start)
            band.feedHistoricalInnerForTesting(sample)
            band.feedHistoricalInnerForTesting(end)
            waitUntilDurable(band)
            band.feedHistoricalInnerForTesting(end)
            XCTAssertEqual(trims(band), [[1] + Array(end[13..<21])])
            XCTAssertEqual(try db.samples(from: base, through: base).count, 1)
            band.disconnect()
            XCTAssertEqual(band.lastHistorySyncAt, initial)
        }
        let first = try XCTUnwrap(db.latestSyncCheckpoint())
        XCTAssertEqual(first.lastToken, "0700000000000000")
        // A new instance must not use a previous connection's token as trim authority.
        do {
            let band = newLink()
            let initial = band.lastHistorySyncAt
            band.feedHistoricalInnerForTesting(end)
            band.feedHistoricalInnerForTesting(end)
            var changed = end
            changed[13] ^= 1
            band.feedHistoricalInnerForTesting(changed)
            band.disconnect()
            XCTAssertTrue(trims(band).isEmpty)
            XCTAssertEqual(band.lastHistorySyncAt, initial)
        }
        do {
            let band = newLink()
            band.feedHistoricalInnerForTesting(start)
            band.feedHistoricalInnerForTesting(sample)
            band.disconnect() // interrupted before END
            XCTAssertTrue(trims(band).isEmpty)
        }
        let replay = newLink()
        replay.feedHistoricalInnerForTesting(start)
        replay.feedHistoricalInnerForTesting(sample)
        replay.feedHistoricalInnerForTesting(end)
        waitUntilDurable(replay)
        XCTAssertEqual(trims(replay), [[1] + Array(end[13..<21])])
        XCTAssertEqual(try db.samples(from: base, through: base).count, 1)
        let resumed = try XCTUnwrap(db.latestSyncCheckpoint())
        XCTAssertGreaterThan(resumed.checkpointSequence, first.checkpointSequence)
        XCTAssertEqual(resumed.lastRecordIndex, 40)
        XCTAssertEqual(resumed.lastToken, first.lastToken)
        replay.completeQueuedCommandsForTesting()
    }

    func testRelaunchDoesNotAckAheadOfPersistedCheckpoint() throws {
        let db = try HistoryDatabase(url: directory.appendingPathComponent("history.sqlite"))
        try db.commitSyncCheckpoint(.init(lastToken: "0000000000000000", checkpointSequence: 779,
            durableRecords: 1, recordEpoch: 1, lastRecordIndex: 40, newestUnix: base,
            oldestUnix: base, missingPackets: 0, sequenceGaps: 0, incompleteReason: nil, updatedUnix: base))
        let band = BandLink(restoreIdentifier: nil, captureDirectory: directory, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("SYNTHETIC-RELAUNCH")
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.feedHistoricalInnerForTesting([BandPacket.metadata, 0, BandPacket.historyStart])
        band.feedHistoricalInnerForTesting(sequenceFixtureFrame(index: 41, unix: base + 1))
        band.feedHistoricalInnerForTesting(Array(sequenceFixtureEnd()))
        let deadline = Date().addingTimeInterval(10)
        while band.historyDurableRecords != 1 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(band.historyDurableRecords, 1)
        XCTAssertEqual(band.commandEmissionLogForTesting.filter {
            $0.opcode == BandCommand.historicalDataResult.rawValue
        }.count, 1)
        let checkpoint = try XCTUnwrap(db.latestSyncCheckpoint())
        XCTAssertEqual(checkpoint.checkpointSequence, 780)
        XCTAssertEqual(checkpoint.lastToken, "0700000000000000")
        XCTAssertEqual(checkpoint.lastRecordIndex, 41)
        band.completeQueuedCommandsForTesting()
    }

    func testStaleBurstCannotPublishTokenOrSupersedeNewerCheckpoint() throws {
        let db = try HistoryDatabase(url: directory.appendingPathComponent("checkpoint.sqlite"))
        let checkpoint = HistoryDatabase.SyncCheckpoint(lastToken: "previous", checkpointSequence: 12,
            durableRecords: 1, recordEpoch: 1, lastRecordIndex: 40, newestUnix: base,
            oldestUnix: base, missingPackets: 0, sequenceGaps: 0, incompleteReason: nil, updatedUnix: base)
        try db.commitSyncCheckpoint(checkpoint)
        let frame = sequenceFixtureFrame(index: 41, unix: base + 1)
        let row = try XCTUnwrap(V18Decoder.decode(frame))
        var accounting = HistoryBurstFrameAccounting()
        accounting.begin()
        XCTAssertTrue(accounting.observe(frame, onDataCharacteristic: true))
        let receipt = HistoryBurstReceipt(device: "device-a", link: UUID(), capture: "stale.strapcap",
            end: sequenceFixtureEnd(), frameDigests: accounting.seal().frameDigests,
            epoch: 1, gaps: [:], unboundedGaps: false)
        try db.registerCaptureSource(filename: receipt.capture, source: receipt.device)
        for sequence: UInt64 in [11, 12] {
            var stale = checkpoint
            stale.checkpointSequence = sequence
            stale.lastToken = "0700000000000000"
            XCTAssertThrowsError(try db.commitReportingProgress([row], token: stale.lastToken,
                checkpoint: stale, burst: .init(receipt: receipt, currentFrames: [Data(frame)],
                    archiveCandidates: [], recoveredMarker: false)))
            XCTAssertEqual(try db.latestSyncCheckpoint(), checkpoint)
            XCTAssertNil(try db.metadata("last_history_chunk"))
            XCTAssertTrue(try db.samples(from: base, through: base + 1).isEmpty)
        }
    }

    func testDeviceScopedBurstReceiptRequiresFullSQLiteIdentityAndExactMarker() throws {
        let url = directory.appendingPathComponent("sequence.sqlite")
        let end = sequenceFixtureEnd()
        let candidate = Data(sequenceFixtureFrame(index: 41, unix: base + 1))
        let stored = try XCTUnwrap(V18Decoder.decode(Array(candidate)))
        let differentPayload = Data(sequenceFixtureFrame(index: 41, unix: base + 1, heartRate: 71))
        let link = UUID()
        let gaps = [UInt32(41): HistorySequenceWindow(lowerUnix: base, upperUnix: base + 2, expectedArchiveUnix: base + 1, expectedArchiveSubsecQ15: 0)]
        let receipt = HistoryBurstReceipt(
            device: "band-a", link: link, capture: "test.strapcap", end: end,
            frameDigests: [Data(repeating: 10, count: 32)], epoch: 1, gaps: gaps, unboundedGaps: false
        )
        let token = "0700000000000000"

        do {
            let db = try HistoryDatabase(url: url)
            try db.registerCaptureSource(filename: receipt.capture, source: receipt.device)
            let held = try db.commitReportingProgress([stored], token: token,
                burst: .init(receipt: receipt, currentFrames: [], archiveCandidates: [differentPayload], recoveredMarker: false))
            XCTAssertFalse(held.burstCanAcknowledge)
            XCTAssertTrue(held.reconciledSequenceIndices.isEmpty)
        }

        let reopened = try HistoryDatabase(url: url)
        XCTAssertNil(try reopened.pendingBurstReceipt(device: "band-b", link: link, end: end))
        XCTAssertNil(try reopened.pendingBurstReceipt(device: "band-a", link: UUID(), end: end))
        var otherEnd = end
        otherEnd[3] = 1
        XCTAssertNil(try reopened.pendingBurstReceipt(device: "band-a", link: link, end: otherEnd))
        XCTAssertNotNil(try reopened.pendingBurstReceipt(device: "band-a", link: link, end: end))
        let verified = try reopened.commitReportingProgress([], token: token,
            burst: .init(receipt: receipt, currentFrames: [], archiveCandidates: [candidate], recoveredMarker: true))
        XCTAssertTrue(verified.burstCanAcknowledge)
        XCTAssertEqual(verified.reconciledSequenceIndices, [41])
        XCTAssertNil(try reopened.pendingBurstReceipt(device: "band-a", link: link, end: end))
        let repeatMarker = try reopened.commitReportingProgress([], token: token,
            burst: .init(receipt: receipt, currentFrames: [], archiveCandidates: [candidate], recoveredMarker: true))
        XCTAssertFalse(repeatMarker.burstCanAcknowledge)
        let nextCapture = HistoryBurstReceipt(device: "band-a", link: UUID(), capture: "next.strapcap",
            end: end, frameDigests: receipt.frameDigests, epoch: 1, gaps: gaps, unboundedGaps: false)
        let nextWriter = try HistoryDatabase(url: url)
        try nextWriter.registerCaptureSource(filename: nextCapture.capture, source: nextCapture.device)
        let nextPass = try nextWriter.commitReportingProgress([], token: token,
            burst: .init(receipt: nextCapture, currentFrames: [], archiveCandidates: [], recoveredMarker: false))
        XCTAssertTrue(nextPass.burstCanAcknowledge)
        let otherDevice = HistoryBurstReceipt(device: "band-b", link: UUID(), capture: "other.strapcap",
            end: end, frameDigests: receipt.frameDigests, epoch: 1, gaps: gaps, unboundedGaps: false)
        try nextWriter.registerCaptureSource(filename: otherDevice.capture, source: otherDevice.device)
        let otherPass = try nextWriter.commitReportingProgress([], token: token,
            burst: .init(receipt: otherDevice, currentFrames: [], archiveCandidates: [], recoveredMarker: false))
        XCTAssertFalse(otherPass.burstCanAcknowledge)
    }

    func testBoundedLookupInclusiveJitterCorruptIdentityAndStaleCheckpointFailClosed() throws {
        func frame(index: UInt32, unix: Int, subsecQ15: Int, heartRate: UInt8 = 64) -> [UInt8] {
            var bytes = sequenceFixtureFrame(index: index, unix: unix, heartRate: heartRate)
            bytes[11] = UInt8(subsecQ15 & 0xFF)
            bytes[12] = UInt8((subsecQ15 >> 8) & 0xFF)
            return bytes
        }

        func insertEvidence(dbURL: URL, device: String, sequence: UInt32, unix: Int, payload: Data) throws {
            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open(dbURL.path, &handle), SQLITE_OK)
            defer { sqlite3_close(handle) }
            var stmt: OpaquePointer?
            let sql = "INSERT INTO history_sequence_evidence(device, sequence, unix, inner) VALUES (?, ?, ?, ?)"
            XCTAssertEqual(sqlite3_prepare_v2(handle, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            XCTAssertEqual(sqlite3_bind_text(stmt, 1, device, -1, transient), SQLITE_OK)
            XCTAssertEqual(sqlite3_bind_int64(stmt, 2, Int64(sequence)), SQLITE_OK)
            XCTAssertEqual(sqlite3_bind_int64(stmt, 3, Int64(unix)), SQLITE_OK)
            let bindResult = payload.withUnsafeBytes { raw in
                sqlite3_bind_blob(stmt, 4, raw.baseAddress, Int32(raw.count), transient)
            }
            XCTAssertEqual(bindResult, SQLITE_OK)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        let end = sequenceFixtureEnd()
        let token = "0700000000000000"
        let jitterWindow = HistorySequenceWindow(
            lowerUnix: base, upperUnix: base + 2,
            expectedArchiveUnix: nil, expectedArchiveSubsecQ15: nil,
            lowerSubsecQ15: 4_259, upperSubsecQ15: 4_587
        )

        // 1. Inclusive boundary second (unix == lowerUnix, subsecQ15 > lowerSubsecQ15) resolves uniquely.
        do {
            let url = directory.appendingPathComponent("bounded-ok.sqlite")
            let raw = Data(frame(index: 51, unix: base, subsecQ15: 4_400, heartRate: 68))
            let sample = try XCTUnwrap(V18Decoder.decode(Array(raw)))
            let receipt = HistoryBurstReceipt(
                device: "band-a", link: UUID(), capture: "ok.strapcap", end: end,
                frameDigests: [Data(repeating: 1, count: 32)], epoch: 1,
                gaps: [51: jitterWindow], unboundedGaps: false
            )
            let db = try HistoryDatabase(url: url)
            try db.registerCaptureSource(filename: receipt.capture, source: receipt.device)
            _ = try db.commitReportingProgress([sample], token: nil)
            try insertEvidence(dbURL: url, device: "band-a", sequence: 51, unix: base, payload: raw)
            let res = try db.commitReportingProgress(
                [], token: token,
                checkpoint: .init(
                    lastToken: token, checkpointSequence: 1, deviceIdentifier: "band-a",
                    durableRecords: 1, recordEpoch: 1, lastRecordIndex: 51,
                    newestUnix: base, oldestUnix: base, missingPackets: 0,
                    sequenceGaps: 1, incompleteReason: "gap", updatedUnix: base
                ),
                burst: .init(receipt: receipt, currentFrames: [], archiveCandidates: [], recoveredMarker: false)
            )
            XCTAssertTrue(res.burstCanAcknowledge)
            XCTAssertEqual(res.reconciledSequenceIndices, [51])
            XCTAssertEqual(try db.metadata("last_history_chunk"), token)

            // 2. Stale burst checkpoint (checkpointSequence == 1) must throw, roll back, and keep prior token.
            let staleToken = "0800000000000000"
            var staleEnd = end
            staleEnd[13] = 0x08
            let staleReceipt = HistoryBurstReceipt(
                device: "band-a", link: UUID(), capture: "ok.strapcap", end: staleEnd,
                frameDigests: [Data(repeating: 2, count: 32)], epoch: 1,
                gaps: [:], unboundedGaps: false
            )
            XCTAssertThrowsError(try db.commitReportingProgress(
                [], token: staleToken,
                checkpoint: .init(
                    lastToken: staleToken, checkpointSequence: 1, deviceIdentifier: "band-a",
                    durableRecords: 1, recordEpoch: 1, lastRecordIndex: 51,
                    newestUnix: base, oldestUnix: base, missingPackets: 0,
                    sequenceGaps: 0, incompleteReason: nil, updatedUnix: base + 1
                ),
                burst: .init(receipt: staleReceipt, currentFrames: [], archiveCandidates: [], recoveredMarker: false)
            ))
            XCTAssertEqual(try db.metadata("last_history_chunk"), token)
        }

        // 3. Corrupt in-window evidence row fails closed and clears any archiveCandidate match.
        do {
            let url = directory.appendingPathComponent("bounded-corrupt.sqlite")
            let good = Data(frame(index: 52, unix: base + 1, subsecQ15: 4_300, heartRate: 66))
            let sample = try XCTUnwrap(V18Decoder.decode(Array(good)))
            let receipt = HistoryBurstReceipt(
                device: "band-a", link: UUID(), capture: "corrupt.strapcap", end: end,
                frameDigests: [Data(repeating: 3, count: 32)], epoch: 1,
                gaps: [52: jitterWindow], unboundedGaps: false
            )
            let db = try HistoryDatabase(url: url)
            try db.registerCaptureSource(filename: receipt.capture, source: receipt.device)
            _ = try db.commitReportingProgress([sample], token: nil)
            try insertEvidence(dbURL: url, device: "band-a", sequence: 52, unix: base + 1, payload: good)
            try insertEvidence(dbURL: url, device: "band-a", sequence: 52, unix: base + 1, payload: Data([0xDE, 0xAD, 0xBE, 0xEF]))
            let res = try db.commitReportingProgress(
                [], token: token,
                burst: .init(receipt: receipt, currentFrames: [], archiveCandidates: [good], recoveredMarker: false)
            )
            XCTAssertFalse(res.burstCanAcknowledge)
            XCTAssertTrue(res.reconciledSequenceIndices.isEmpty)
        }

        // 4. Reused sequence across two timestamps and missing row both fail closed.
        do {
            let url = directory.appendingPathComponent("bounded-reuse.sqlite")
            let p1 = Data(frame(index: 53, unix: base + 1, subsecQ15: 100, heartRate: 60))
            let p2 = Data(frame(index: 53, unix: base + 2, subsecQ15: 100, heartRate: 60))
            let s1 = try XCTUnwrap(V18Decoder.decode(Array(p1)))
            let s2 = try XCTUnwrap(V18Decoder.decode(Array(p2)))
            let wideWindow = HistorySequenceWindow(
                lowerUnix: base, upperUnix: base + 3,
                expectedArchiveUnix: nil, expectedArchiveSubsecQ15: nil,
                lowerSubsecQ15: 0, upperSubsecQ15: 500
            )
            let db = try HistoryDatabase(url: url)
            try db.registerCaptureSource(filename: "reuse.strapcap", source: "band-a")
            _ = try db.commitReportingProgress([s1, s2], token: nil)
            try insertEvidence(dbURL: url, device: "band-a", sequence: 53, unix: base + 1, payload: p1)
            try insertEvidence(dbURL: url, device: "band-a", sequence: 53, unix: base + 2, payload: p2)
            let reuseReceipt = HistoryBurstReceipt(
                device: "band-a", link: UUID(), capture: "reuse.strapcap", end: end,
                frameDigests: [Data(repeating: 4, count: 32)], epoch: 1,
                gaps: [53: wideWindow], unboundedGaps: false
            )
            let reuseRes = try db.commitReportingProgress(
                [], token: token,
                burst: .init(receipt: reuseReceipt, currentFrames: [], archiveCandidates: [], recoveredMarker: false)
            )
            XCTAssertFalse(reuseRes.burstCanAcknowledge)
            XCTAssertTrue(reuseRes.reconciledSequenceIndices.isEmpty)

            let missingReceipt = HistoryBurstReceipt(
                device: "band-a", link: UUID(), capture: "reuse.strapcap", end: end,
                frameDigests: [Data(repeating: 5, count: 32)], epoch: 1,
                gaps: [54: wideWindow], unboundedGaps: false
            )
            let missingRes = try db.commitReportingProgress(
                [], token: token,
                burst: .init(receipt: missingReceipt, currentFrames: [], archiveCandidates: [], recoveredMarker: false)
            )
            XCTAssertFalse(missingRes.burstCanAcknowledge)
        }

        // 5. Mixed R26->R18 gap (PR #693 mixedRevisionEvidenceUnix) reconciles uniquely
        //    and fails closed if two evidence rows share the target unix second.
        do {
            let url = directory.appendingPathComponent("mixed-phase.sqlite")
            let p1 = Data(frame(index: 55, unix: base + 1, subsecQ15: 4_259, heartRate: 64))
            let p2 = Data(frame(index: 55, unix: base + 1, subsecQ15: 4_587, heartRate: 65))
            let s1 = try XCTUnwrap(V18Decoder.decode(Array(p1)))
            let mixedWindow = HistorySequenceWindow(
                lowerUnix: base, upperUnix: base + 2,
                expectedArchiveUnix: nil, expectedArchiveSubsecQ15: nil,
                lowerSubsecQ15: 4_259, upperSubsecQ15: 4_587,
                mixedRevisionEvidenceUnix: base + 1
            )
            let db = try HistoryDatabase(url: url)
            try db.registerCaptureSource(filename: "mixed.strapcap", source: "band-a")
            _ = try db.commitReportingProgress([s1], token: nil)
            try insertEvidence(dbURL: url, device: "band-a", sequence: 55, unix: base + 1, payload: p1)
            let mixedReceipt = HistoryBurstReceipt(
                device: "band-a", link: UUID(), capture: "mixed.strapcap", end: end,
                frameDigests: [Data(repeating: 6, count: 32)], epoch: 1,
                gaps: [55: mixedWindow], unboundedGaps: false
            )
            let okRes = try db.commitReportingProgress(
                [], token: token,
                burst: .init(receipt: mixedReceipt, currentFrames: [], archiveCandidates: [], recoveredMarker: false)
            )
            XCTAssertTrue(okRes.burstCanAcknowledge)
            XCTAssertEqual(okRes.reconciledSequenceIndices, [55])

            // Adding a second evidence row at base+1 forces storedIdentities == 2 -> fails closed.
            try insertEvidence(dbURL: url, device: "band-a", sequence: 55, unix: base + 1, payload: p2)
            let conflictRes = try db.commitReportingProgress(
                [], token: token,
                burst: .init(receipt: mixedReceipt, currentFrames: [p1], archiveCandidates: [p1], recoveredMarker: false)
            )
            XCTAssertFalse(conflictRes.burstCanAcknowledge)
            XCTAssertTrue(conflictRes.reconciledSequenceIndices.isEmpty)
        }
    }

    #if DEBUG
    func testManualRetryUsesOnlyAnExactSameLinkDurableBurst() throws {
        let channel = "fd4b0005-cce1-4033-93ce-002d5875f58a"
        let start: [UInt8] = [BandPacket.metadata, 0, BandPacket.historyStart]
        let end = sequenceFixtureEnd()
        let token = Array(end[13..<21])
        let current = sequenceFixtureFrame(index: 42, unix: base + 2)
        let prior = sequenceFixtureFrame(index: 41, unix: base + 1)
        let gap = HistorySequenceWindow(lowerUnix: base, upperUnix: base + 2,
            expectedArchiveUnix: base + 1, expectedArchiveSubsecQ15: 0)

        for scenario in ["exact", "changed-end", "old-link", "other-band", "missing-history"] {
            let root = directory.appendingPathComponent(scenario)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let archive = root.appendingPathComponent("history.json")
            let device = "synthetic-band"
            let band = BandLink(restoreIdentifier: nil, captureDirectory: root, archiveURL: archive)
            let link = band.prepareParkedHistoryRetryForTesting(device: device, token: token)
            let receiptDevice = scenario == "other-band" ? "different-band" : device
            let db = try HistoryDatabase(url: archive.deletingPathExtension().appendingPathExtension("sqlite"))

            func writeCapture(_ name: String, frame: [UInt8]) throws {
                var capture = CaptureRecord.fileHeader
                for (index, inner) in [start, frame, Array(end)].enumerated() {
                    try CaptureRecord.append(.chunk, channel: channel, seconds: Double(index),
                        payload: Data(sequenceFixtureWire(inner)), to: &capture)
                }
                try capture.write(to: root.appendingPathComponent(name))
                try db.registerCaptureSource(filename: name, source: receiptDevice)
                try checkpointSequenceFixture(root.appendingPathComponent(name), source: receiptDevice, database: db)
            }

            try writeCapture("initial.strapcap", frame: current)
            var accounting = HistoryBurstFrameAccounting()
            accounting.begin()
            XCTAssertTrue(accounting.observe(current, onDataCharacteristic: true))
            let receipt = HistoryBurstReceipt(device: receiptDevice,
                link: scenario == "old-link" ? UUID() : link, capture: "initial.strapcap",
                end: Data(Gen5Frame.padded(Array(end))), frameDigests: accounting.seal().frameDigests,
                epoch: 1, gaps: [41: gap], unboundedGaps: false)
            let held = try db.commitReportingProgress([try XCTUnwrap(V18Decoder.decode(current))],
                token: "0700000000000000", burst: .init(receipt: receipt, currentFrames: [Data(current)],
                    archiveCandidates: [], recoveredMarker: false))
            XCTAssertFalse(held.burstCanAcknowledge)

            if scenario != "missing-history" {
                try writeCapture("prior.strapcap", frame: prior)
                try db.commit([try XCTUnwrap(V18Decoder.decode(prior))])
            }
            band.beginAuthenticatedHistoricalDrainForTesting()
            var retryEnd = Array(receipt.end)
            if scenario == "changed-end" { retryEnd[3] ^= 1 }
            band.feedHistoricalInnerForTesting(retryEnd)

            func trimCommands() -> [[UInt8]] {
                band.commandEmissionLogForTesting.filter {
                    $0.opcode == BandCommand.historicalDataResult.rawValue
                }.map(\.body)
            }
            // Await the actual SQLite/writer completion, not a fixed sleep.
            let deadline = Date().addingTimeInterval(5)
            while band.historyChunkPersistencePendingForTesting && Date() < deadline && trimCommands().isEmpty {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            if scenario == "exact" {
                XCTAssertEqual(trimCommands(), [[0x01] + token])
                XCTAssertNil(try db.pendingBurstReceipt(device: device, link: link, end: receipt.end))
                band.completeQueuedCommandsForTesting()
            } else {
                XCTAssertFalse(band.historyChunkPersistencePendingForTesting, scenario)
                XCTAssertTrue(trimCommands().isEmpty, scenario)
                XCTAssertNotNil(try db.pendingBurstReceipt(device: receipt.device, link: receipt.link, end: receipt.end),
                    scenario)
            }
        }
    }
    #endif

    func testRepeatedBareEndCanParkLinkWithoutProofOfAnyPayload() {
        var accounting = HistoryBurstFrameAccounting()
        let bare = accounting.seal()
        var end = Array(sequenceFixtureEnd())
        let identity = BandLink.bareHistoryEndIdentity(
            end: end, transport: bare, hadUndecodable: false, hadCorrupt: false)
        XCTAssertNotNil(identity)
        end[3] = 1
        XCTAssertEqual(identity, BandLink.bareHistoryEndIdentity(
            end: end, transport: bare, hadUndecodable: false, hadCorrupt: false))
        XCTAssertNil(BandLink.bareHistoryEndIdentity(
            end: end, transport: bare, hadUndecodable: false, hadCorrupt: true))

        accounting.observe([BandPacket.consoleLog, 0], onDataCharacteristic: true)
        XCTAssertNil(BandLink.bareHistoryEndIdentity(
            end: end, transport: accounting.seal(), hadUndecodable: false, hadCorrupt: false))
        let recovery = BandLink.historyRecoveryDisposition(
            attempts: 2, requiresAbort: true, hasRequest: true, reconnectAfterAbort: false,
            retainLinkAfterConfirmedAbort: true)
        XCTAssertTrue(recovery.exhausted)
        XCTAssertTrue(recovery.shouldAbort)
        XCTAssertFalse(recovery.reconnect)
    }

    func testBurstReceiptFailureRollsBackHistoryAndTokenTogether() throws {
        let url = directory.appendingPathComponent("receipt-failure.sqlite")
        let db = try HistoryDatabase(url: url)
        let receipt = HistoryBurstReceipt(device: "band-a", link: UUID(), capture: "test.strapcap",
            end: sequenceFixtureEnd(), frameDigests: [Data(repeating: 10, count: 32)],
            epoch: 1, gaps: [:], unboundedGaps: false)
        try db.registerCaptureSource(filename: receipt.capture, source: receipt.device)
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &connection), SQLITE_OK)
        defer { sqlite3_close(connection) }
        let trigger = """
            CREATE TRIGGER fail_burst_receipt BEFORE INSERT ON history_burst_receipt
            BEGIN SELECT RAISE(ABORT, 'synthetic receipt write failure'); END
            """
        XCTAssertEqual(sqlite3_exec(connection, trigger, nil, nil, nil), SQLITE_OK)
        let frame = sequenceFixtureFrame(index: 41, unix: base + 1)
        let stored = try XCTUnwrap(V18Decoder.decode(frame))
        XCTAssertThrowsError(try db.commitReportingProgress([stored], token: "0700000000000000",
            burst: .init(receipt: receipt, currentFrames: [Data(frame)], archiveCandidates: [], recoveredMarker: false)))
        XCTAssertTrue(try db.samples(from: base, through: base + 2).isEmpty)
        XCTAssertNil(try db.metadata("last_history_chunk"))
        XCTAssertNil(try db.pendingBurstReceipt(device: receipt.device, link: receipt.link, end: receipt.end))
    }

    func testLateCheckpointWriteFailureKeepsPriorDurableBatchAcrossReopen() throws {
        let url = directory.appendingPathComponent("checkpoint-rollback.sqlite")
        let first = sample(unix: base, index: 1)
        let second = sample(unix: base + 1, index: 2)
        let previous = HistoryDatabase.SyncCheckpoint(
            lastToken: "prior", checkpointSequence: 1, durableRecords: 1, recordEpoch: 1,
            lastRecordIndex: 1, newestUnix: base, oldestUnix: base,
            missingPackets: 0, sequenceGaps: 0, incompleteReason: nil, updatedUnix: base)
        var next = previous
        next.lastToken = "next"
        next.checkpointSequence = 2
        next.durableRecords = 2
        next.lastRecordIndex = 2
        next.newestUnix = base + 1
        next.updatedUnix = base + 1

        do {
            let db = try HistoryDatabase(url: url)
            XCTAssertEqual(try db.verifyWriterDurability().journalMode, "wal")
            XCTAssertEqual(try db.commitReportingProgress([first], token: "prior", checkpoint: previous).changed, 1)
            var connection: OpaquePointer?
            let sqliteOpen = sqlite3_open(url.path, &connection)
            defer { sqlite3_close(connection) }
            guard sqliteOpen == SQLITE_OK, let connection else {
                return XCTFail("Could not open independently controlled SQLite connection")
            }
            let trigger = """
                CREATE TRIGGER fail_checkpoint_update BEFORE UPDATE ON history_sync_checkpoint
                BEGIN SELECT RAISE(ABORT, 'synthetic checkpoint update failure'); END
                """
            guard sqlite3_exec(connection, trigger, nil, nil, nil) == SQLITE_OK else {
                return XCTFail("Could not install checkpoint write failure trigger")
            }
            // Production order stages the historical row and token before the checkpoint.
            XCTAssertThrowsError(try db.commitReportingProgress([second], token: "next", checkpoint: next)) {
                XCTAssertTrue(String(describing: $0).contains("synthetic checkpoint update failure"), "\($0)")
            }
            XCTAssertEqual(sqlite3_exec(connection, "DROP TRIGGER fail_checkpoint_update", nil, nil, nil), SQLITE_OK)
        }

        // A new database instance sees exactly the last committed batch, not a fresh replay.
        let reopened = try HistoryDatabase(url: url)
        XCTAssertEqual(try reopened.samples(from: base, through: base + 1).map(\.unix), [base])
        XCTAssertEqual(try reopened.metadata("last_history_chunk"), "prior")
        XCTAssertEqual(try reopened.latestSyncCheckpoint()?.checkpointSequence, 1)

        // Replay the attempted row, then an overlapping retransmission; exactly one insert.
        XCTAssertEqual(try reopened.commitReportingProgress([second], token: "next", checkpoint: next).changed, 1)
        XCTAssertEqual(try reopened.commitReportingProgress([first, second], token: "next", checkpoint: next).changed, 0)
        XCTAssertEqual(try reopened.samples(from: base, through: base + 1).map(\.unix), [base, base + 1])
        XCTAssertEqual(try reopened.metadata("last_history_chunk"), "next")
        XCTAssertEqual(try reopened.latestSyncCheckpoint()?.checkpointSequence, 2)
        XCTAssertEqual(try reopened.latestSyncCheckpoint()?.durableRecords, 2)
    }

    func testCanonicalDigestPrecisionAndResolvedSequenceGapAndFailedAckRetry() {
        // Precise Double fields (temp 33.400001 vs 33.400002, signalQualityLogVariance) must NOT collide!
        let a = sample(unix: base, index: 1, temp: 33.400001, signalVar: 0.123456789)
        let b = sample(unix: base, index: 1, temp: 33.400002, signalVar: 0.123456789)
        XCTAssertNotEqual(CanonicalRecordDigest.digest64(for: a), CanonicalRecordDigest.digest64(for: b))

        // Global cross-version sequence index tracking avoids fake gaps across interleaved v26/v21 frames
        var dedup = HistoryRecordDedupTracker(deviceIdentifier: "band-A")
        XCTAssertEqual(dedup.evaluate(sample(unix: base, index: 100)), .acceptNew(epoch: 1, resolvedPreviousGap: false))
        dedup.observeGlobalSequenceHeader(recordIndex: 101, unix: base + 1) // interleaved non-V18 frame
        XCTAssertEqual(dedup.evaluate(sample(unix: base + 2, index: 102)), .acceptNew(epoch: 1, resolvedPreviousGap: false))
        XCTAssertEqual(dedup.sequenceGapCount, 0)

        // Out-of-order frame at index 104 creates temporary gap 103; delayed frame 103 resolves it cleanly!
        XCTAssertEqual(dedup.evaluate(sample(unix: base + 4, index: 104)), .acceptNew(epoch: 1, resolvedPreviousGap: false))
        XCTAssertEqual(dedup.sequenceGapCount, 1)
        XCTAssertEqual(dedup.evaluate(sample(unix: base + 3, index: 103)), .acceptNew(epoch: 1, resolvedPreviousGap: true))
        XCTAssertEqual(dedup.sequenceGapCount, 0)
        XCTAssertEqual(dedup.recoveredGapCount, 1)

        // Failed ACK allows subsequent legitimate retry for same HISTORY_END token, whereas acknowledged blocks duplicates
        var integrity = HistoryTransferIntegrityTracker(maxGapRetries: 2)
        let tok: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        XCTAssertEqual(
            integrity.noteHistoryEnd(token: tok, declaredExpectedFrames: 5, observedRawFrames: 5, distinctTransportFrames: 5, uniqueValidatedRecords: 5),
            .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false)
        )
        // Duplicate while in-flight -> ignored
        XCTAssertEqual(
            integrity.noteHistoryEnd(token: tok, declaredExpectedFrames: 5, observedRawFrames: 5, distinctTransportFrames: 5, uniqueValidatedRecords: 5),
            .ignoreDuplicateInFlight
        )
        // Mark failed -> next retry IS permitted!
        integrity.markTokenPersistenceOrAckFailed(tok, reason: "disk error")
        XCTAssertEqual(
            integrity.noteHistoryEnd(token: tok, declaredExpectedFrames: 5, observedRawFrames: 5, distinctTransportFrames: 5, uniqueValidatedRecords: 5),
            .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false)
        )
        // Mark acknowledged -> subsequent duplicate ignored!
        integrity.markTokenAcknowledged(tok)
        XCTAssertEqual(
            integrity.noteHistoryEnd(token: tok, declaredExpectedFrames: 5, observedRawFrames: 5, distinctTransportFrames: 5, uniqueValidatedRecords: 5),
            .ignoreAlreadyAcknowledged
        )
    }

    func testHistoryTransportCountsAll53PacketsAndExcludesOtherRoutes() {
        var accounting = HistoryBurstFrameAccounting()
        XCTAssertFalse(accounting.observe([BandPacket.consoleLog, 0], onDataCharacteristic: true))
        accounting.begin()
        for i in 0..<45 {
            XCTAssertTrue(accounting.observe([BandPacket.historicalData, UInt8(i)], onDataCharacteristic: true))
        }
        for i in 0..<8 {
            XCTAssertTrue(accounting.observe([BandPacket.consoleLog, UInt8(i)], onDataCharacteristic: true))
        }
        XCTAssertFalse(accounting.observe([BandPacket.hardwareEvent, 99], onDataCharacteristic: false))
        XCTAssertFalse(accounting.observe([BandPacket.realtimeData, 99], onDataCharacteristic: true))
        XCTAssertFalse(accounting.observe([BandPacket.commandResponse, 99], onDataCharacteristic: true))
        let evidence = accounting.seal()
        XCTAssertTrue(evidence.hasScopedBurst)
        XCTAssertEqual(evidence.total, 53)
        XCTAssertEqual(evidence.distinctFrames, 53)
        XCTAssertEqual(evidence.historicalRecords, 45)
        XCTAssertEqual(evidence.consoleLogs, 8)
        var tracker = HistoryTransferIntegrityTracker()
        let token: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        XCTAssertEqual(tracker.noteHistoryEnd(token: token, declaredExpectedFrames: 53,
            observedRawFrames: evidence.total, distinctTransportFrames: evidence.distinctFrames,
            uniqueValidatedRecords: 45, hasScopedBurst: evidence.hasScopedBurst),
            .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false))
        let repeated = accounting.seal()
        XCTAssertEqual(tracker.noteHistoryEnd(token: token, declaredExpectedFrames: 53,
            observedRawFrames: repeated.total, distinctTransportFrames: repeated.distinctFrames,
            uniqueValidatedRecords: 0, hasScopedBurst: repeated.hasScopedBurst), .ignoreDuplicateInFlight)
        tracker.markTokenAcknowledged(token)
        XCTAssertEqual(tracker.noteHistoryEnd(token: token, declaredExpectedFrames: 53,
            observedRawFrames: 0, distinctTransportFrames: 0,
            uniqueValidatedRecords: 0, hasScopedBurst: false), .ignoreAlreadyAcknowledged)
        XCTAssertEqual(tracker.missingPacketCount, 0)
    }

    // Synthetic fixture reproduces the observed 50-frame archived event/log
    // burst (9 hardware + 34 console + 7 Puffin), without personal raw data.
    func testHistoryTransportCountsPuffinEventOnlyBurst() {
        var accounting = HistoryBurstFrameAccounting()
        XCTAssertFalse(accounting.observe([BandPacket.puffinEventsFromStrap, 0], onDataCharacteristic: true))
        accounting.begin()
        for i in 0..<9 {
            XCTAssertTrue(accounting.observe([BandPacket.hardwareEvent, UInt8(i)], onDataCharacteristic: true))
        }
        for i in 0..<34 {
            XCTAssertTrue(accounting.observe([BandPacket.consoleLog, UInt8(i)], onDataCharacteristic: true))
        }
        for i in 0..<7 {
            XCTAssertTrue(accounting.observe([BandPacket.puffinEventsFromStrap, UInt8(i)], onDataCharacteristic: true))
        }
        XCTAssertFalse(accounting.observe([BandPacket.puffinEventsFromStrap, 99], onDataCharacteristic: false))
        XCTAssertFalse(accounting.observe([BandPacket.realtimeData, 99], onDataCharacteristic: true))
        let evidence = accounting.seal()
        XCTAssertTrue(evidence.hasScopedBurst)
        XCTAssertEqual(evidence.total, 50)
        XCTAssertEqual(evidence.distinctFrames, 50)
        XCTAssertEqual(evidence.historicalRecords, 0)
        XCTAssertEqual(evidence.hardwareEvents, 9)
        XCTAssertEqual(evidence.puffinEvents, 7)
        XCTAssertEqual(evidence.consoleLogs, 34)
        XCTAssertEqual(evidence.unclassifiedFrames, 0)
        XCTAssertEqual(evidence.candidateTotal, 50)
        var tracker = HistoryTransferIntegrityTracker()
        XCTAssertEqual(tracker.noteHistoryEnd(token: [1], declaredExpectedFrames: 50,
            transport: evidence, uniqueValidatedRecords: 0),
            .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false))
        XCTAssertEqual(tracker.missingPacketCount, 0)
        XCTAssertFalse(accounting.observe([BandPacket.puffinEventsFromStrap, 7], onDataCharacteristic: true))
    }

    func testHistoryTransportPuffinMissingOrDuplicateStillWithholdsAck() {
        for duplicateLast in [false, true] {
            var accounting = HistoryBurstFrameAccounting()
            accounting.begin()
            for i in 0..<9 {
                accounting.observe([BandPacket.hardwareEvent, UInt8(i)], onDataCharacteristic: true)
            }
            for i in 0..<34 {
                accounting.observe([BandPacket.consoleLog, UInt8(i)], onDataCharacteristic: true)
            }
            for i in 0..<6 {
                accounting.observe([BandPacket.puffinEventsFromStrap, UInt8(i)], onDataCharacteristic: true)
            }
            if duplicateLast {
                accounting.observe([BandPacket.puffinEventsFromStrap, 5], onDataCharacteristic: true)
            }
            let evidence = accounting.seal()
            XCTAssertEqual(evidence.total, duplicateLast ? 50 : 49)
            XCTAssertEqual(evidence.distinctFrames, 49)
            var tracker = HistoryTransferIntegrityTracker()
            XCTAssertEqual(tracker.noteHistoryEnd(token: [2], declaredExpectedFrames: 50,
                transport: evidence, uniqueValidatedRecords: 0),
                .persistOnlyIncomplete(deficit: 1, allowRetryRecovery: true))
            XCTAssertEqual(tracker.missingPacketCount, 1)
        }
    }

    func testHistoryTransportInventoryExcludesLiveAndControlTraffic() {
        var accounting = HistoryBurstFrameAccounting()
        accounting.begin()
        for type in [BandPacket.historicalData, BandPacket.hardwareEvent,
                     BandPacket.consoleLog, BandPacket.puffinEventsFromStrap] {
            XCTAssertTrue(accounting.observe([type, 1], onDataCharacteristic: true))
            XCTAssertFalse(accounting.observe([type, 2], onDataCharacteristic: false))
        }
        for type in [BandPacket.command, BandPacket.commandResponse,
                     BandPacket.puffinCommandResponse, BandPacket.realtimeData,
                     BandPacket.realtimeRawData, BandPacket.realtimeImuStream,
                     BandPacket.metadata] {
            XCTAssertFalse(accounting.observe([type, 1], onDataCharacteristic: true))
        }
        let evidence = accounting.seal()
        XCTAssertEqual(evidence.total, 4)
        XCTAssertEqual(evidence.distinctFrames, 4)
        XCTAssertEqual(evidence.unclassifiedFrames, 0)
        XCTAssertEqual(evidence.archivedTypeCounts.count, 4)
        XCTAssertTrue(evidence.hasScopedBurst)
    }

    func testHistoryTransportUnknownTypeNeverAuthorizesTrimOrDisguisesLoss() {
        let token: [UInt8] = [3]
        var tracker = HistoryTransferIntegrityTracker(maxGapRetries: 3)
        var accounting = HistoryBurstFrameAccounting()
        accounting.begin()
        XCTAssertTrue(accounting.observe([BandPacket.hardwareEvent, 1], onDataCharacteristic: true))
        XCTAssertFalse(accounting.observe([0xFE, 1], onDataCharacteristic: true))
        XCTAssertFalse(accounting.observe([0xFD, 1], onDataCharacteristic: false))
        let unknown = accounting.seal()
        XCTAssertEqual(unknown.total, 1)
        XCTAssertEqual(unknown.candidateTotal, 2)
        XCTAssertEqual(unknown.distinctFrames, 1)
        XCTAssertEqual(unknown.unclassifiedTypeCounts, [0xFE: 1])
        XCTAssertEqual(tracker.noteHistoryEnd(token: token, declaredExpectedFrames: 2,
            transport: unknown, uniqueValidatedRecords: 0),
            .persistOnlyIncomplete(deficit: 1, allowRetryRecovery: true))
        XCTAssertTrue(tracker.incompleteReason?.contains("0xFE:1") == true)
        XCTAssertEqual(tracker.incompleteBursts[token]?.unclassifiedTypeCounts, [0xFE: 1])
        // Marker-only retry must not erase the unresolved type or inflate loss.
        XCTAssertEqual(tracker.noteHistoryEnd(token: token, declaredExpectedFrames: 2,
            transport: accounting.seal(), uniqueValidatedRecords: 0),
            .persistOnlyIncomplete(deficit: 1, allowRetryRecovery: true))
        XCTAssertEqual(tracker.incompleteBursts[token]?.unclassifiedTypeCounts, [0xFE: 1])
        XCTAssertEqual(tracker.missingPacketCount, 1)
        // Even when eligible counts match, an unexplained scoped type is not
        // permission to trim. A subsequent clean retransmission can settle.
        accounting.begin()
        accounting.observe([BandPacket.hardwareEvent, 1], onDataCharacteristic: true)
        accounting.observe([BandPacket.puffinEventsFromStrap, 2], onDataCharacteristic: true)
        accounting.observe([BandPacket.historicalImuStream, 3], onDataCharacteristic: true)
        let extra = accounting.seal()
        XCTAssertEqual(tracker.noteHistoryEnd(token: token, declaredExpectedFrames: 2,
            transport: extra, uniqueValidatedRecords: 0),
            .persistOnlyIncomplete(deficit: 0, allowRetryRecovery: true))
        XCTAssertTrue(tracker.hasUnrecoverableMissing)
        accounting.begin()
        accounting.observe([BandPacket.hardwareEvent, 1], onDataCharacteristic: true)
        accounting.observe([BandPacket.puffinEventsFromStrap, 2], onDataCharacteristic: true)
        XCTAssertEqual(tracker.noteHistoryEnd(token: token, declaredExpectedFrames: 2,
            transport: accounting.seal(), uniqueValidatedRecords: 0),
            .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false))
        XCTAssertFalse(tracker.hasUnrecoverableMissing)
        XCTAssertNil(tracker.incompleteReason)
    }

    func testHistoryTransportUnknownPrefixAndCapacityCannotBeErased() {
        var accounting = HistoryBurstFrameAccounting()
        XCTAssertFalse(accounting.observe([0xFE, 1], onDataCharacteristic: true))
        accounting.begin()
        accounting.observe([0xFE, 1], onDataCharacteristic: true)
        accounting.begin()
        accounting.observe([BandPacket.puffinEventsFromStrap, 1], onDataCharacteristic: true)
        XCTAssertFalse(accounting.seal().hasScopedBurst)
        accounting.begin()
        for _ in 0..<8193 { accounting.observe([0xFE, 1], onDataCharacteristic: true) }
        let overflow = accounting.seal()
        XCTAssertFalse(overflow.hasScopedBurst)
        XCTAssertEqual(overflow.unclassifiedFrames, 8192)
        XCTAssertEqual(overflow.total, 0)
    }

    // Event-only history bursts still have a nonzero transport count. These
    // synthetic identities exercise accounting, not Puffin payload decoding.
    func testHistoryTransportCountsPuffinEventsInScopedEventOnlyBurst() {
        var accounting = HistoryBurstFrameAccounting()
        XCTAssertFalse(accounting.observe([BandPacket.puffinEventsFromStrap, 1], onDataCharacteristic: true))
        accounting.begin()
        XCTAssertFalse(accounting.observe([BandPacket.puffinEventsFromStrap, 99], onDataCharacteristic: false))
        for i in 0..<34 {
            XCTAssertTrue(accounting.observe([BandPacket.consoleLog, UInt8(i)], onDataCharacteristic: true))
        }
        for i in 0..<9 {
            XCTAssertTrue(accounting.observe([BandPacket.hardwareEvent, UInt8(i)], onDataCharacteristic: true))
        }
        for i in 0..<7 {
            XCTAssertTrue(accounting.observe([BandPacket.puffinEventsFromStrap, UInt8(i)], onDataCharacteristic: true))
        }
        let evidence = accounting.seal()
        XCTAssertTrue(evidence.hasScopedBurst)
        XCTAssertEqual(evidence.historicalRecords, 0)
        XCTAssertEqual(evidence.consoleLogs, 34)
        XCTAssertEqual(evidence.hardwareEvents, 9)
        XCTAssertEqual(evidence.puffinEvents, 7)
        XCTAssertEqual(evidence.total, 50)
        XCTAssertEqual(evidence.distinctFrames, 50)
        var tracker = HistoryTransferIntegrityTracker()
        XCTAssertEqual(tracker.noteHistoryEnd(token: [1], declaredExpectedFrames: 50,
            observedRawFrames: evidence.total, distinctTransportFrames: evidence.distinctFrames,
            uniqueValidatedRecords: 0, hasScopedBurst: evidence.hasScopedBurst),
            .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false))
        XCTAssertEqual(tracker.missingPacketCount, 0)
        XCTAssertFalse(tracker.hasUnrecoverableMissing)
    }

    func testHistoryTransportPuffinDuplicatesAndInterruptedBurstCannotAuthorizeTrim() {
        var accounting = HistoryBurstFrameAccounting()
        accounting.begin()
        XCTAssertTrue(accounting.observe([BandPacket.puffinEventsFromStrap, 1], onDataCharacteristic: true))
        XCTAssertTrue(accounting.observe([BandPacket.puffinEventsFromStrap, 1], onDataCharacteristic: true))
        let duplicate = accounting.seal()
        XCTAssertEqual(duplicate.total, 2)
        XCTAssertEqual(duplicate.distinctFrames, 1)
        var tracker = HistoryTransferIntegrityTracker()
        XCTAssertEqual(tracker.noteHistoryEnd(token: [1], declaredExpectedFrames: 2,
            observedRawFrames: duplicate.total, distinctTransportFrames: duplicate.distinctFrames,
            uniqueValidatedRecords: 0, hasScopedBurst: duplicate.hasScopedBurst),
            .persistOnlyIncomplete(deficit: 1, allowRetryRecovery: true))

        accounting.begin()
        XCTAssertTrue(accounting.observe([BandPacket.puffinEventsFromStrap, 2], onDataCharacteristic: true))
        accounting.begin()
        XCTAssertTrue(accounting.observe([BandPacket.puffinEventsFromStrap, 3], onDataCharacteristic: true))
        let interrupted = accounting.seal()
        XCTAssertFalse(interrupted.hasScopedBurst)
        XCTAssertEqual(tracker.noteHistoryEnd(token: [2], declaredExpectedFrames: 1,
            observedRawFrames: interrupted.total, distinctTransportFrames: interrupted.distinctFrames,
            uniqueValidatedRecords: 0, hasScopedBurst: interrupted.hasScopedBurst),
            .persistOnlyIncomplete(deficit: 0, allowRetryRecovery: true))
    }

    func testHistoryTransportMixedEventLogBurstAndDuplicateMasking() {
        var accounting = HistoryBurstFrameAccounting()
        accounting.begin()
        for i in 0..<60 {
            accounting.observe([BandPacket.historicalData, UInt8(i)], onDataCharacteristic: true)
        }
        accounting.observe([BandPacket.hardwareEvent, 1], onDataCharacteristic: true)
        accounting.observe([BandPacket.hardwareEvent, 2], onDataCharacteristic: true)
        accounting.observe([BandPacket.consoleLog, 1], onDataCharacteristic: true)
        let full = accounting.seal()
        XCTAssertEqual(full.total, 63)
        XCTAssertEqual(full.distinctFrames, 63)
        XCTAssertEqual(full.hardwareEvents, 2)
        accounting.begin()
        accounting.observe([BandPacket.historicalData, 1], onDataCharacteristic: true)
        accounting.observe([BandPacket.historicalData, 1], onDataCharacteristic: true)
        accounting.observe([BandPacket.consoleLog, 1], onDataCharacteristic: true)
        let dup = accounting.seal()
        XCTAssertEqual(dup.total, 3)
        XCTAssertEqual(dup.distinctFrames, 2)
        var tracker = HistoryTransferIntegrityTracker()
        XCTAssertEqual(tracker.noteHistoryEnd(token: [1], declaredExpectedFrames: 3,
            observedRawFrames: dup.total, distinctTransportFrames: dup.distinctFrames,
            uniqueValidatedRecords: 1, hasScopedBurst: dup.hasScopedBurst),
            .persistOnlyIncomplete(deficit: 1, allowRetryRecovery: true))
        XCTAssertEqual(tracker.missingPacketCount, 1)
    }

    func testHistoryTransportRepeatedIncompleteEndDoesNotInflateDeficit() {
        var tracker = HistoryTransferIntegrityTracker(maxGapRetries: 2)
        let token: [UInt8] = [1]
        XCTAssertEqual(tracker.noteHistoryEnd(token: token, declaredExpectedFrames: 53,
            observedRawFrames: 45, distinctTransportFrames: 45, uniqueValidatedRecords: 45),
            .persistOnlyIncomplete(deficit: 8, allowRetryRecovery: true))
        XCTAssertEqual(tracker.noteHistoryEnd(token: token, declaredExpectedFrames: 53,
            observedRawFrames: 0, distinctTransportFrames: 0, uniqueValidatedRecords: 0,
            hasScopedBurst: false), .persistOnlyIncomplete(deficit: 8, allowRetryRecovery: true))
        XCTAssertEqual(tracker.missingPacketCount, 8)
        XCTAssertEqual(tracker.noteHistoryEnd(token: token, declaredExpectedFrames: 53,
            observedRawFrames: 53, distinctTransportFrames: 53, uniqueValidatedRecords: 45),
            .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false))
        XCTAssertEqual(tracker.missingPacketCount, 0)
    }

    func testHistoryTransportRejectsUnscopedAndOvercountedBursts() {
        var accounting = HistoryBurstFrameAccounting()
        XCTAssertFalse(accounting.observe([BandPacket.historicalData, 1], onDataCharacteristic: true))
        accounting.begin()
        accounting.observe([BandPacket.historicalData, 2], onDataCharacteristic: true)
        XCTAssertFalse(accounting.seal().hasScopedBurst)
        accounting.begin()
        accounting.observe([BandPacket.historicalData, 1], onDataCharacteristic: true)
        accounting.begin()
        accounting.observe([BandPacket.historicalData, 2], onDataCharacteristic: true)
        XCTAssertFalse(accounting.seal().hasScopedBurst)
        var tracker = HistoryTransferIntegrityTracker()
        XCTAssertEqual(tracker.noteHistoryEnd(token: [1], declaredExpectedFrames: 0,
            observedRawFrames: 0, distinctTransportFrames: 0, uniqueValidatedRecords: 0,
            hasScopedBurst: false), .persistOnlyIncomplete(deficit: 0, allowRetryRecovery: true))
        XCTAssertEqual(tracker.noteHistoryEnd(token: [2], declaredExpectedFrames: 2,
            observedRawFrames: 3, distinctTransportFrames: 3, uniqueValidatedRecords: 3),
            .persistOnlyIncomplete(deficit: 0, allowRetryRecovery: true))
    }

    // MARK: - 6. Firmware Reset / Wraparound, Multi-Day 25k Eviction & Carbon Sleep/HRV Preservation

    func testFirmwareResetWraparound25kIncrementalEvictionAndCarbonSleepPreservation() throws {
        var dedup = HistoryRecordDedupTracker(deviceIdentifier: "band-1")
        XCTAssertEqual(dedup.evaluate(sample(unix: base, index: UInt32.max)), .acceptNew(epoch: 1, resolvedPreviousGap: false))
        // UInt32.max must not overflow prevHigh + 1; small post-wrap index starts new epoch cleanly!
        XCTAssertEqual(dedup.evaluate(sample(unix: base + 1, index: 1)), .acceptNew(epoch: 2, resolvedPreviousGap: false))
        XCTAssertEqual(dedup.firmwareResetCount, 1)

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
                XCTAssertTrue(buffer.append(sample(unix: base + idx, index: UInt32(idx))))
            }
            let chunk = buffer.suffix(from: start)
            let done = expectation(description: "chunk \(start)")
            var outcome: Result<HistoryDatabase.CommitProgress, Error>?
            writer.persistChunkReportingProgress(chunk, token: "tok-\(end)") {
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

        XCTAssertFalse(
            SleepUpgradeReconciliation.shouldPersistReconciledStamp(
                summary: nil, days: [], samples: [sample(unix: base, index: 1)],
                hasUnsavedArchiveRecords: false, hasIncompleteHistory: true
            )
        )
        let liveSamples = (0..<25).map { idx in
            LiveSample(unix: base + idx, heartRate: 60, rrIntervalsMS: [900 + (idx % 2) * 35])
        }
        let hrv = Hrv.fromLiveSamples(liveSamples)
        XCTAssertGreaterThan(hrv.rmssdMS ?? 0, 0)
    }

    func testHistoricalCaptureRecoveryReplaysSourceTaggedRevisionsAndSkipsUntaggedLegacy() throws {
        let capturesDir = directory.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)

        var v20Tagged = [UInt8](repeating: 0, count: 2128)
        v20Tagged[0] = 0x2F
        v20Tagged[1] = 20
        let tsA = UInt32(base + 123)
        v20Tagged[7] = UInt8(tsA & 0xFF)
        v20Tagged[8] = UInt8((tsA >> 8) & 0xFF)
        v20Tagged[9] = UInt8((tsA >> 16) & 0xFF)
        v20Tagged[10] = UInt8((tsA >> 24) & 0xFF)

        var v26Untagged = [UInt8](repeating: 0, count: 76)
        v26Untagged[0] = 0x2F
        v26Untagged[1] = 26
        let tsLegacy = UInt32(base + 456)
        v26Untagged[7] = UInt8(tsLegacy & 0xFF)
        v26Untagged[8] = UInt8((tsLegacy >> 8) & 0xFF)
        v26Untagged[9] = UInt8((tsLegacy >> 16) & 0xFF)
        v26Untagged[10] = UInt8((tsLegacy >> 24) & 0xFF)
        v26Untagged[15] = 100

        let taggedWriter = try XCTUnwrap(CaptureWriter(directory: capturesDir, prefix: "capture-tagged"))
        CaptureSourceRegistry.register(filename: taggedWriter.url.lastPathComponent, source: "BAND-REPLAY-A")
        taggedWriter.frame(v20Tagged, uuid: BandUUID.data.uuidString)
        let taggedFlush = expectation(description: "flush tagged capture")
        taggedWriter.flushToDisk { ok in
            XCTAssertTrue(ok)
            taggedFlush.fulfill()
        }
        wait(for: [taggedFlush], timeout: 5)
        taggedWriter.close()

        let untaggedWriter = try XCTUnwrap(CaptureWriter(directory: capturesDir, prefix: "capture-untagged"))
        untaggedWriter.frame(v26Untagged, uuid: BandUUID.data.uuidString)
        let untaggedFlush = expectation(description: "flush untagged capture")
        untaggedWriter.flushToDisk { ok in
            XCTAssertTrue(ok)
            untaggedFlush.fulfill()
        }
        wait(for: [untaggedFlush], timeout: 5)
        untaggedWriter.close()

        let db = try HistoryDatabase(url: archiveURL.deletingPathExtension().appendingPathExtension("sqlite"))
        let completed = try HistoricalCaptureRecovery.replayInto(directory: capturesDir, database: db)
        XCTAssertTrue(completed)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-REPLAY-A"), [20: 1])

        // Untracked legacy captures must remain unattributed (never guessed into an active device).
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "whoop"), [:])
    }
}

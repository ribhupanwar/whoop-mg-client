import Foundation
import SQLite3
import XCTest
@testable import Strap

private func historySample(_ unix: Int, hr: Int = 60, rr: [Int] = [900], temp: Double? = 33,
                           motion: Double? = 0.01, recordIndex: UInt32? = nil,
                           spo2: Int? = nil) -> V18Sample {
    let oxygen = V18Decoder.spo2Candidate(raw: spo2)
    return V18Sample(
        header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: recordIndex ?? UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
        heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: motion,
        gravityXG: 0, gravityYG: 0, gravityZG: 1,
        stepCounter: 10, stepCadence: nil, activityClass: 0,
        skinTempC: temp, tempAux1C: nil, tempAux2C: nil,
        sleepStateByte: nil, sleepState: 2, cardiacFlags: nil, hrQualityFlags: 5,
        spo2CandidateRaw: spo2, spo2CandidatePct: oxygen.pct, spo2CandidateKind: oxygen.kind,
        signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
    )
}

final class HistoryDatabaseTests: XCTestCase {
    func testHistoryCoverageCountsChannelsBySecondAcrossReplayAndOutOfOrderRecords() {
        let rows = [
            historySample(1003),
            historySample(1000, hr: 0, rr: [900], motion: nil),
            historySample(1000, rr: [], motion: 0.02),
            historySample(1003)
        ]
        let coverage = HistoryCoverage(rows)
        XCTAssertEqual(coverage.observedSeconds, 2)
        XCTAssertEqual(coverage.heartRateSeconds, 2)
        XCTAssertEqual(coverage.rrSeconds, 2)
        XCTAssertEqual(coverage.motionSeconds, 2)
        XCTAssertEqual(coverage.missingSeconds, 2)
        XCTAssertEqual(coverage.repeatedSecondRecords, 2)
        XCTAssertEqual(coverage.backwardsTransitions, 1)
        XCTAssertEqual(HistoryCoverage([]).missingSeconds, 0)
    }

    func testNightTemperatureRequiresMeasuredCoverageAndDoesNotCountReplays() {
        let rows = (1000..<1300).map { historySample($0) }
        let session = SleepSession.make(samples: rows, period: SleepPeriod(startUnix: 1000, endUnix: 1299,
            quietFraction: 1, meanHR: 60, wakeEvents: 0))
        let measurement = NightTemperature.measure(rows + rows + [historySample(999, temp: 40)], session: session)
        XCTAssertEqual(measurement.seconds, 300)
        XCTAssertEqual(measurement.celsius, 33)
        XCTAssertNil(NightTemperature.measure(Array(rows.dropLast()), session: session).celsius)
        let bad = (1000..<1300).map { historySample($0, temp: .nan, motion: nil) }
        XCTAssertNil(NightTemperature.measure(bad, session: session).celsius)
        let negativeMotion = (1000..<1300).map { historySample($0, motion: -0.01) }
        XCTAssertNil(NightTemperature.measure(negativeMotion, session: session).celsius)
        XCTAssertEqual(NightTemperature.measure(bad, session: session).seconds, 0)
    }
    func testNightTemperatureFunnelCountsFirstFailureAndReplay() {
        let rows = (1000..<1300).map { historySample($0) }
        let session = SleepSession.make(samples: rows, period: SleepPeriod(startUnix: 1000, endUnix: 1299,
            quietFraction: 1, meanHR: 60, wakeEvents: 0))
        let bad = [
            historySample(1000, hr: 0),
            historySample(1001, hr: 30),
            historySample(1002, motion: nil),
            historySample(1003, motion: -0.01),
            historySample(1004, motion: 10),
            historySample(1005, temp: nil),
            historySample(1006, temp: .nan)
        ]
        let good = Array(rows.dropFirst(7))
        let funnel = NightTemperature.funnel(bad + good + good + [historySample(999)], session: session)
        XCTAssertTrue(funnel.hasSession)
        XCTAssertEqual(funnel.uniqueSeconds, 300)
        XCTAssertEqual(funnel.rejectedWearing, 1)
        XCTAssertEqual(funnel.rejectedHR, 1)
        XCTAssertEqual(funnel.rejectedMissingMotion, 1)
        XCTAssertEqual(funnel.rejectedInvalidMotion, 1)
        XCTAssertEqual(funnel.rejectedActiveMotion, 1)
        XCTAssertEqual(funnel.rejectedMissingTemperature, 1)
        XCTAssertEqual(funnel.rejectedInvalidTemperature, 1)
        XCTAssertEqual(funnel.eligibleSeconds, 293)
        XCTAssertNil(funnel.candidateCelsius)
        XCTAssertEqual(funnel.inSessionRecords, 593)
        XCTAssertFalse(NightTemperature.funnel(good, session: nil).hasSession)
    }

    func testStorageMetricsAndIdleMaintenanceGuardrails() throws {
        let db = try HistoryDatabase(url: url)
        XCTAssertEqual(try db.commit([historySample(2000), historySample(2001)]), 2)

        let metrics = try db.storageMetrics()
        XCTAssertGreaterThan(metrics.pageCount, 0)
        XCTAssertGreaterThan(metrics.pageSize, 0)
        XCTAssertEqual(metrics.databaseBytes, metrics.pageCount * metrics.pageSize)
        XCTAssertGreaterThanOrEqual(metrics.freelistCount, 0)

        // Must refuse maintenance while sync is active.
        let skippedSync = try db.performIdleMaintenance(isSyncActive: true, isCharging: true, walCheckpointThresholdBytes: 0)
        XCTAssertEqual(skippedSync, .skippedSyncActive)

        // Below threshold is a no-op.
        if case .skippedBelowThreshold(let reported) = try db.performIdleMaintenance(
            isSyncActive: false,
            isCharging: false,
            walCheckpointThresholdBytes: Int64.max
        ) {
            XCTAssertEqual(reported.databaseBytes, metrics.databaseBytes)
        } else {
            XCTFail("Expected skippedBelowThreshold")
        }

        // Passive WAL checkpoint works safely when idle and preserves all raw rows.
        if case .completed(_, _, _, let vacuumed) = try db.performIdleMaintenance(
            isSyncActive: false,
            isCharging: true,
            walCheckpointThresholdBytes: 0
        ) {
            XCTAssertFalse(vacuumed, "auto_vacuum != INCREMENTAL must not trigger incremental_vacuum")
        } else {
            XCTFail("Expected completed maintenance")
        }
        XCTAssertEqual(try db.samples(from: 2000, through: 2001).count, 2)
    }

    func testIdleMaintenanceReportsPartialCheckpointWhileReaderPinsWAL() throws {
        let db = try HistoryDatabase(url: url)
        XCTAssertEqual(try db.commit([historySample(2000)]), 1)

        var reader: OpaquePointer?
        let openResult = sqlite3_open_v2(url.path, &reader, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(reader) }
        guard openResult == SQLITE_OK, let reader else {
            return XCTFail("Could not open a separate archive reader")
        }
        // BEGIN alone is deferred; the SELECT pins the pre-write WAL snapshot.
        guard sqlite3_exec(reader, "BEGIN; SELECT COUNT(*) FROM history_sample", nil, nil, nil) == SQLITE_OK else {
            return XCTFail("Could not pin the reader snapshot")
        }
        defer { _ = sqlite3_exec(reader, "ROLLBACK", nil, nil, nil) }
        XCTAssertEqual(try db.commit([historySample(2001)]), 1)

        if case .walCheckpointPartial(_, let logFrames, let checkpointedFrames) =
            try db.performIdleMaintenance(isSyncActive: false, isCharging: false, walCheckpointThresholdBytes: 0) {
            XCTAssertGreaterThan(logFrames, checkpointedFrames)
            XCTAssertGreaterThanOrEqual(checkpointedFrames, 0)
        } else {
            XCTFail("Expected a partial checkpoint for the pinned reader")
        }
        XCTAssertEqual(sqlite3_exec(reader, "ROLLBACK", nil, nil, nil), SQLITE_OK)

        if case .completed(_, let logFrames, let checkpointedFrames, let vacuumed) =
            try db.performIdleMaintenance(isSyncActive: false, isCharging: false, walCheckpointThresholdBytes: 0) {
            XCTAssertGreaterThan(logFrames, 0)
            XCTAssertEqual(checkpointedFrames, logFrames)
            XCTAssertFalse(vacuumed)
        } else {
            XCTFail("Expected a complete checkpoint after releasing the reader")
        }
        XCTAssertEqual(try db.samples(from: 2000, through: 2001).count, 2)
    }

    func testIdleMaintenanceDoesNotWriteThroughReadOnlyArchive() throws {
        let writer = try HistoryDatabase(url: url)
        XCTAssertEqual(try writer.commit([historySample(2000)]), 1)
        let reader = try HistoryDatabase(url: url, readOnly: true)

        if case .skippedReadOnly = try reader.performIdleMaintenance(
            isSyncActive: false, isCharging: true, walCheckpointThresholdBytes: 0
        ) {
            XCTAssertEqual(try writer.samples(from: 2000, through: 2000).count, 1)
        } else {
            XCTFail("Expected maintenance to skip the read-only archive")
        }
    }

    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("history.sqlite") }
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    func testCompleteOxygenCoverageRequiresEveryAnalyzedAndCommittedSecond() throws {
        let night = NightSpan(startUnix: 1000, endUnix: 1004)
        let database = try HistoryDatabase(url: url)
        let first = historySample(1000)
        try database.commit([historySample(999), first, first, historySample(1001),
                             historySample(1003), historySample(1004)])

        // Both endpoints exist, and a replay plus out-of-night rows cannot fill the gap.
        XCTAssertFalse(try database.hasCompleteOxygenCoverage(in: night, analyzedSeconds: 4))

        try database.commit([historySample(1002)])
        let reopened = try HistoryDatabase(url: url)
        // An analysis snapshot taken before the gap was filled is still incomplete.
        XCTAssertFalse(try reopened.hasCompleteOxygenCoverage(in: night, analyzedSeconds: 3))
        XCTAssertTrue(try reopened.hasCompleteOxygenCoverage(in: night, analyzedSeconds: 4))

        let shifted = NightSpan(startUnix: 1002, endUnix: 1006)
        XCTAssertFalse(try reopened.hasCompleteOxygenCoverage(in: shifted, analyzedSeconds: 4))
    }

    func testReadOnlyOxygenCoverageSeesBackfillOnlyAfterCommit() throws {
        let night = NightSpan(startUnix: 1000, endUnix: 1003)
        let writer = try HistoryDatabase(url: url)
        try writer.commit([historySample(1000), historySample(1002)])

        var coverageReader: HistoryDatabase?
        try writer.restoreMissing([historySample(1001)], token: "oxygen-backfill") {
            let reader = try HistoryDatabase(url: url, readOnly: true)
            XCTAssertFalse(try reader.hasCompleteOxygenCoverage(in: night, analyzedSeconds: 3))
            coverageReader = reader
        }

        let reader = try XCTUnwrap(coverageReader)
        XCTAssertTrue(try reader.hasCompleteOxygenCoverage(in: night, analyzedSeconds: 3))
    }

    func testLegacyMigrationIsLosslessAndDoesNotRepeatAfterReopen() throws {
        let legacy = directory.appendingPathComponent("history.json")
        let rows = [historySample(1000, rr: [900, 900]), historySample(999)]
        let original = try JSONEncoder().encode(rows)
        try original.write(to: legacy)
        do {
            let database = try HistoryDatabase(url: url)
            try database.migrateLegacyJSON(at: legacy)
            XCTAssertEqual(try database.samples(from: 0, through: 2000), Array(rows.reversed()))
            XCTAssertEqual(try database.commit([historySample(1001)], token: "chunk-a"), 1)
        }
        let reopened = try HistoryDatabase(url: url)
        try reopened.migrateLegacyJSON(at: legacy)
        XCTAssertEqual(try reopened.samples(from: 0, through: 2000).count, 3)
        XCTAssertEqual(try reopened.metadata("last_history_chunk"), "chunk-a")
        XCTAssertEqual(try Data(contentsOf: legacy), original, "Keep the old file for recovery")
    }

    func testBoundedLegacyMigrationMatchesFullCommitAndRollsBackMalformedTail() throws {
        let legacy = directory.appendingPathComponent("bounded-history.json")
        let rows = (1000..<3003).reversed().map { historySample($0) }
            + [historySample(1500, rr: [910, 920])]
        let original = try JSONEncoder().encode(rows)
        try original.write(to: legacy)
        var batchSizes: [Int] = []
        var readRows: [V18Sample] = []
        try LegacyJSONArrayReader.forEachBatch(V18Sample.self, at: legacy) { batch in
            batchSizes.append(batch.count)
            readRows.append(contentsOf: batch)
        }
        XCTAssertGreaterThan(batchSizes.count, 2)
        XCTAssertTrue(batchSizes.allSatisfy { $0 <= LegacyJSONArrayReader.maximumBatchRows })
        XCTAssertEqual(readRows, rows)

        let database = try HistoryDatabase(url: url)
        let retained = historySample(999)
        try database.commit([retained])
        var damaged = original
        damaged.removeLast() // remove the closing array delimiter
        damaged.append(Data(",{".utf8)) // interruption after multiple full batches
        try damaged.write(to: legacy)
        try database.migrateLegacyJSON(at: legacy)
        XCTAssertNil(try database.metadata("legacy_json_imported"))
        XCTAssertEqual(try database.samples(from: 0, through: 4000), [retained])
        XCTAssertEqual(try Data(contentsOf: legacy), damaged)
        let preserved = legacy.deletingPathExtension()
            .appendingPathExtension("invalid-" + PersistenceDiagnostics.digest(damaged) + ".json")
        XCTAssertEqual(try Data(contentsOf: preserved), damaged)

        try original.write(to: legacy)
        try database.migrateLegacyJSON(at: legacy)
        let reference = try HistoryDatabase(url: directory.appendingPathComponent("reference.sqlite"))
        try reference.commit([retained] + rows)
        XCTAssertEqual(try database.samples(from: 0, through: 4000),
                       try reference.samples(from: 0, through: 4000))
        XCTAssertEqual(try database.metadata("legacy_json_imported"), "1")
        XCTAssertEqual(try Data(contentsOf: legacy), original)
    }

    func testLegacyReaderHandlesEscapedStructuralBytesAndRejectsTrailingComma() throws {
        struct Fixture: Codable, Equatable {
            let detail: String
            let nested: [[String]]
        }
        let file = directory.appendingPathComponent("reader.json")
        let item = Fixture(detail: "quoted \" brace } bracket ] backslash \\", nested: [["a,b", "{"]])
        var bytes = Data([0xEF, 0xBB, 0xBF])
        bytes.append(try JSONEncoder().encode([item]))
        try bytes.write(to: file)
        var decoded: [Fixture] = []
        try LegacyJSONArrayReader.forEachBatch(Fixture.self, at: file) { decoded.append(contentsOf: $0) }
        XCTAssertEqual(decoded, [item])
        bytes.removeLast()
        bytes.append(Data(",]".utf8))
        try bytes.write(to: file)
        XCTAssertThrowsError(try LegacyJSONArrayReader.forEachBatch(Fixture.self, at: file) { _ in })
    }

    func testPriorityReadOnlyConnectionSeesCommittedRowsDuringWriterLifetime() throws {
        let writer = try HistoryDatabase(url: url)
        let rows = [historySample(1000), historySample(1001), historySample(1002)]
        try writer.commit(Array(rows.prefix(2)))
        let priorityReader = try HistoryDatabase(url: url, readOnly: true)
        XCTAssertEqual(try priorityReader.samples(from: 1001, through: 1002), [rows[1]])
        XCTAssertThrowsError(try priorityReader.commit([rows[2]]))
        try writer.commit([rows[2]])
        XCTAssertEqual(try priorityReader.samples(from: 1001, through: 1002), Array(rows.suffix(2)))
        XCTAssertEqual(try writer.samples(from: 1000, through: 1002), rows)
    }

    func testRawHistorySurvivesBeyondBoundedAnalysisWindow() throws {
        let database = try HistoryDatabase(url: url)
        let rows = [historySample(1000), historySample(1000 + 10 * 86400)]
        try database.commit(rows)
        XCTAssertEqual(try database.recentSamples(), [rows[1]])
        XCTAssertEqual(try database.samples(from: 0, through: 1000), [rows[0]])
        let reopened = try HistoryDatabase(url: url)
        XCTAssertEqual(try reopened.samples(from: 0, through: 2_000_000), rows)
    }

    func testReplayedChunksAreIdempotentAndKeepBetterPackets() throws {
        let database = try HistoryDatabase(url: url)
        let original = historySample(1000)
        let invalid = historySample(1000, hr: 0, rr: [800, 900, 1000])
        let richer = historySample(1000, rr: [900, 910])
        XCTAssertEqual(try database.commit([original], token: "a"), 1)
        XCTAssertEqual(try database.commit([original, invalid], token: "a"), 0)
        XCTAssertEqual(try database.commit([richer], token: "b"), 1)
        XCTAssertEqual(try database.commit([original, richer], token: "b"), 0)
        XCTAssertEqual(try database.recentSamples(), [richer])
    }

    func testEquivalentReplayPersistsNewlyArrivedOxygenCandidate() throws {
        let database = try HistoryDatabase(url: url)
        let absent = historySample(1000, recordIndex: 1)
        let valid = historySample(1000, recordIndex: 2, spo2: 96)
        XCTAssertEqual(try database.commit([absent], token: "absent"), 1)
        XCTAssertEqual(try database.commit([valid], token: "candidate"), 1)
        XCTAssertEqual(try database.commit([absent], token: "replay"), 0)

        let stored = try database.samples(from: 1000, through: 1000)
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].heartRate, valid.heartRate)
        XCTAssertEqual(stored[0].rrIntervalsMS, valid.rrIntervalsMS)
        XCTAssertEqual(stored[0].spo2CandidatePct, 96)
        XCTAssertEqual(Recovery.spo2Summary(stored).pct, 96)

        let reopened = try HistoryDatabase(url: url)
        XCTAssertEqual(try reopened.samples(from: 1000, through: 1000)[0].spo2CandidatePct, 96)
    }

    func testPersistedContinuationFrontierIgnoresDuplicatesAndRowUpgrades() throws {
        let database = try HistoryDatabase(url: url)
        let first = historySample(1_000)
        XCTAssertEqual(try database.commitReportingProgress([first], token: "first").newestInserted, 1_000)
        XCTAssertNil(try database.commitReportingProgress([first], token: "replay").newestInserted)
        let upgrade = try database.commitReportingProgress([historySample(1_000, rr: [900, 920])], token: "upgrade")
        XCTAssertEqual(upgrade.changed, 1)
        XCTAssertNil(upgrade.newestInserted)
        let tail = try database.commitReportingProgress([first, historySample(1_100)], token: "tail")
        XCTAssertEqual(tail.newestInserted, 1_100)
        XCTAssertEqual(try database.metadata("last_history_chunk"), "tail")
    }

    func testFailedChunkRollsBackRowsAndCursorTogether() throws {
        let database = try HistoryDatabase(url: url)
        var probe: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &probe), SQLITE_OK)
        defer { sqlite3_close(probe) }
        let sql = "CREATE TRIGGER reject_fixture BEFORE INSERT ON history_sample WHEN NEW.unix=1001 BEGIN SELECT RAISE(ABORT, 'fixture write failure'); END"
        XCTAssertEqual(sqlite3_exec(probe, sql, nil, nil, nil), SQLITE_OK)
        let rows = [historySample(1000), historySample(1001)]
        XCTAssertThrowsError(try database.commit(rows, token: "not-durable"))
        XCTAssertTrue(try database.recentSamples().isEmpty)
        XCTAssertNil(try database.metadata("last_history_chunk"))
        XCTAssertEqual(sqlite3_exec(probe, "DROP TRIGGER reject_fixture", nil, nil, nil), SQLITE_OK)
        try database.commit(rows, token: "durable")
        XCTAssertEqual(try database.recentSamples(), rows)
        XCTAssertEqual(try database.metadata("last_history_chunk"), "durable")
    }

    func testFragmentedHistoryReplayReopensAndCompletesFourDailyMetrics() throws {
        let start = 1_800_000_000
        let dates = (0..<4).map { start + $0 * 86_400 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        func replay(day: Int) -> [V18Sample] {
            let decoder = FrameReassembler()
            return (0..<360).flatMap { offset -> [V18Sample] in
                let unix = UInt32(dates[day] + offset)
                var inner = [UInt8](repeating: 0, count: 112)
                inner[0] = 0x2F
                inner[1] = 18
                for byte in 0..<4 {
                    // The record index starts over on each simulated transfer.
                    inner[3 + byte] = UInt8(truncatingIfNeeded: offset >> (8 * byte))
                    inner[7 + byte] = UInt8(truncatingIfNeeded: unix >> (8 * byte))
                }
                inner[14] = 60
                let frame = Gen5Frame.build(inner)
                let prefix = decoder.feed(Array(frame.prefix(19)))
                return (prefix + decoder.feed(Array(frame.dropFirst(19)))).compactMap(V18Decoder.decode)
            }
        }

        let cache = try HistoryAnalysisCache(url: url)
        do {
            let database = try HistoryDatabase(url: url)
            for day in [1, 0] {
                XCTAssertEqual(try database.commit(replay(day: day), token: "first-\(day)"), 360)
            }
            _ = DailyAnalysis.metrics(from: try database.samples(from: start, through: dates[3] + 359),
                                      sex: .male, maxHR: 190, calendar: calendar,
                                      analyzedSleepSessions: [], analysisCache: cache)
        }

        let reopened = try HistoryDatabase(url: url)
        XCTAssertEqual(try reopened.metadata("last_history_chunk"), "first-0")
        XCTAssertEqual(try reopened.commit(replay(day: 1), token: "replay-1"), 0)
        for day in [3, 2] {
            XCTAssertEqual(try reopened.commit(replay(day: day), token: "second-\(day)"), 360)
        }
        let rows = try reopened.samples(from: start, through: dates[3] + 359)
        XCTAssertEqual(rows.count, 1_440)

        var progress: [Int] = []
        var reuse: [Bool] = []
        let cancelled = DailyAnalysis.metrics(from: rows, sex: .male, maxHR: 190, calendar: calendar,
                                              analyzedSleepSessions: [], analysisCache: cache,
                                              shouldContinue: { progress.count < 3 }, progress: {
            completed, _, reused in
            progress.append(completed)
            reuse.append(reused)
        })
        XCTAssertEqual(cancelled.count, 3)
        XCTAssertEqual(progress, [1, 2, 3])
        XCTAssertEqual(reuse, [true, true, false])
        progress = []
        reuse = []
        let result = DailyAnalysis.metrics(from: rows, sex: .male, maxHR: 190, calendar: calendar,
                                           analyzedSleepSessions: [], analysisCache: cache, progress: {
            completed, total, reused in
            XCTAssertEqual(total, 4)
            progress.append(completed)
            reuse.append(reused)
        })
        XCTAssertEqual(progress, [1, 2, 3, 4])
        XCTAssertEqual(reuse, [true, true, true, false])
        XCTAssertEqual(result.count, 4)
        XCTAssertEqual(try reopened.commit(replay(day: 3), token: "replay-3"), 0)
        XCTAssertEqual(DailyAnalysis.metrics(
            from: try reopened.samples(from: start, through: dates[3] + 359),
            sex: .male, maxHR: 190, calendar: calendar, analyzedSleepSessions: [], analysisCache: cache
        ), result)
    }

    func testAnalysisResumesCompletedNightAndInvalidatesChangedInput() throws {
        let start = 1_800_000_000
        let period = SleepPeriod(startUnix: start, endUnix: start + 3599,
                                 quietFraction: 0.9, meanHR: 60, wakeEvents: 0)
        let rows = (start..<(start + 3600)).map { historySample($0) }
        let first: SleepSession
        do {
            let cache = try HistoryAnalysisCache(url: url)
            let result = cache.night(samples: rows, period: period, correctedTimes: nil)
            XCTAssertFalse(result.1)
            first = result.0
        }
        let resumed = try HistoryAnalysisCache(url: url)
        let repeated = resumed.night(samples: rows, period: period, correctedTimes: nil)
        XCTAssertTrue(repeated.1)
        XCTAssertEqual(repeated.0, first)
        var corrected = rows
        corrected[30] = historySample(start + 30, hr: 70, rr: [900, 910])
        XCTAssertFalse(resumed.night(samples: corrected, period: period, correctedTimes: nil).1)
        let times = [start + 60, start + 3500]
        let edited = resumed.night(samples: corrected, period: period, correctedTimes: times)
        XCTAssertFalse(edited.1)
        XCTAssertEqual(edited.0.startUnix, times[0])
        XCTAssertEqual(edited.0.endUnix, times[1])
        XCTAssertTrue(resumed.night(samples: corrected, period: period, correctedTimes: times).1)
    }

    func testDailyCheckpointReusesWorkAndInvalidatesSettingsAndLateData() throws {
        let start = 1_800_000_000
        let rows = (start..<(start + 600)).map { historySample($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let cache = try HistoryAnalysisCache(url: url)
        var reuse: [Bool] = []
        let first = DailyAnalysis.metrics(from: rows, sex: .male, maxHR: 190,
                                          calendar: calendar, analyzedSleepSessions: [], analysisCache: cache, progress: {
            _, _, reused in reuse.append(reused)
        })
        XCTAssertEqual(reuse, [false])
        reuse = []
        let resumed = try HistoryAnalysisCache(url: url)
        let second = DailyAnalysis.metrics(from: rows, sex: .male, maxHR: 190,
                                           calendar: calendar, analyzedSleepSessions: [], analysisCache: resumed, progress: {
            _, _, reused in reuse.append(reused)
        })
        XCTAssertEqual(second, first)
        XCTAssertEqual(reuse, [true])
        reuse = []
        _ = DailyAnalysis.metrics(from: rows, sex: .female, maxHR: 190,
                                  calendar: calendar, analyzedSleepSessions: [], analysisCache: resumed, progress: {
            _, _, reused in reuse.append(reused)
        })
        XCTAssertEqual(reuse, [false])
        reuse = []
        _ = DailyAnalysis.metrics(from: rows + [historySample(start + 601)], sex: .female, maxHR: 190,
                                  calendar: calendar, analyzedSleepSessions: [], analysisCache: resumed, progress: {
            _, _, reused in reuse.append(reused)
        })
        XCTAssertEqual(reuse, [false])
    }

    func testDailyRHRRecipeDoesNotReusePreMedianCheckpoint() throws {
        let cache = try HistoryAnalysisCache(url: url)
        let date = "2026-11-21"
        let old = try XCTUnwrap(cache.ticket(key: "day:\(date)", samples: [], context: date))
        let new = try XCTUnwrap(cache.ticket(key: HistoryAnalysisCache.dailyKey(date), samples: [], context: date))
        XCTAssertEqual(old.fingerprint, new.fingerprint)
        cache.save([59.0], ticket: old)
        XCTAssertNil(cache.load([Double].self, ticket: new))
        cache.save([67.0], ticket: new)
        let reopened = try HistoryAnalysisCache(url: url)
        XCTAssertEqual(reopened.load([Double].self, ticket: new), [67.0])
        XCTAssertEqual(reopened.load([Double].self, ticket: old), [59.0])
    }

    func testBoundedSampleCursorPreservesInclusiveRangeAndStopsOnConsumerError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.sqlite")
        let writer = try HistoryDatabase(url: url)
        let expected = (1000..<5003).map { historySample($0) }
        _ = try writer.commit(Array(expected.reversed()))
        let reader = try HistoryDatabase(url: url, readOnly: true)
        var sizes: [Int] = []
        var actual: [V18Sample] = []
        try reader.forEachSampleBatch(from: 1000, through: 5002, batchSize: 2000) { batch in
            sizes.append(batch.count)
            actual.append(contentsOf: batch)
        }
        XCTAssertEqual(sizes, [2000, 2000, 3])
        XCTAssertEqual(actual, expected)
        try reader.forEachSampleBatch(from: 5003, through: 6000) { _ in
            XCTFail("Empty range must not emit a batch")
        }
        enum Stop: Error { case requested }
        XCTAssertThrowsError(try reader.forEachSampleBatch(from: 1000, through: 5002) { _ in
            throw Stop.requested
        })
        XCTAssertEqual(try reader.historySampleCount(), 4003)
        XCTAssertEqual(try reader.samples(from: 5001, through: 5002), Array(expected.suffix(2)))
    }

    func testAnalysisCacheRequiresMatchingFingerprint() throws {
        let database = try HistoryDatabase(url: url)
        try database.cache([1, 2, 3], key: "test", fingerprint: "input-a")
        XCTAssertEqual(try database.cached([Int].self, key: "test", fingerprint: "input-a"), [1, 2, 3])
        XCTAssertNil(try database.cached([Int].self, key: "test", fingerprint: "input-b"))
    }

    func testUnchangedCacheAndReplayMetadataDoNotIssueSQLUpdates() throws {
        let database = try HistoryDatabase(url: url)
        let payload = [1, 2, 3]
        try database.cache(payload, key: "stable", fingerprint: "input-a")
        try database.markRawReplayComplete(key: "replay", fingerprint: "file-a")

        var probe: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &probe), SQLITE_OK)
        defer { sqlite3_close(probe) }
        // Audit actual UPDATE execution, not file-size guesses: SQLite WAL
        // can recycle pages, so a constant file size is not proof of no write.
        XCTAssertEqual(sqlite3_exec(probe, """
            CREATE TABLE write_audit (kind TEXT NOT NULL);
            CREATE TRIGGER audit_cache AFTER UPDATE ON analysis_checkpoint
                BEGIN INSERT INTO write_audit VALUES ('cache'); END;
            CREATE TRIGGER audit_meta AFTER UPDATE ON history_meta
                BEGIN INSERT INTO write_audit VALUES ('meta'); END;
            """, nil, nil, nil), SQLITE_OK)

        func updateCount() throws -> Int {
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(probe, "SELECT COUNT(*) FROM write_audit",
                                             -1, &statement, nil), SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
            return Int(sqlite3_column_int64(statement, 0))
        }
        for _ in 0..<20 {
            try database.cache(payload, key: "stable", fingerprint: "input-a")
            try database.markRawReplayComplete(key: "replay", fingerprint: "file-a")
        }
        XCTAssertEqual(try updateCount(), 0)
        try database.cache([4, 5, 6], key: "stable", fingerprint: "input-a")
        try database.cache([4, 5, 6], key: "stable", fingerprint: "input-b")
        try database.markRawReplayComplete(key: "replay", fingerprint: "file-b")
        XCTAssertEqual(try updateCount(), 3)
        XCTAssertNil(try database.cached([Int].self, key: "stable", fingerprint: "input-a"))
        XCTAssertEqual(try database.cached([Int].self, key: "stable", fingerprint: "input-b"), [4, 5, 6])
        XCTAssertEqual(try database.metadata("replay"), "file-b")
        let reopened = try HistoryDatabase(url: url)
        XCTAssertEqual(try reopened.cached([Int].self, key: "stable", fingerprint: "input-b"), [4, 5, 6])
        XCTAssertEqual(try reopened.metadata("replay"), "file-b")
    }

    func testSteadyHistoryHydrationReusesOnlyUnchangedDurableSnapshot() throws {
        let writer = HistoricalArchiveWriter(url: url.deletingPathExtension().appendingPathExtension("json"))
        let external = try HistoryDatabase(url: writer.databaseURL)
        let original = historySample(1000)
        try external.commit([original])
        func hydrate(_ incoming: [V18Sample] = []) throws -> [V18Sample] {
            let done = expectation(description: "hydrate steady history")
            var outcome: Result<[V18Sample], Error>?
            writer.mergeReportingProgress(incoming) {
                outcome = $0.map { $0.samples }
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
            return try XCTUnwrap(outcome).get()
        }
        XCTAssertEqual(try hydrate(), [original])
        XCTAssertEqual(writer.hydrationCount, 1)
        XCTAssertEqual(try hydrate([original]), [original])
        XCTAssertEqual(writer.hydrationCount, 1)
        let richer = historySample(1000, rr: [900, 910])
        XCTAssertEqual(try hydrate([richer]), [richer])
        XCTAssertEqual(writer.hydrationCount, 2, "Same-timestamp row upgrades invalidate the cache")
        try external.commit([historySample(1001)])
        XCTAssertEqual(try hydrate(), [richer, historySample(1001)])
        XCTAssertEqual(writer.hydrationCount, 3, "External replay invalidates the cache")
        XCTAssertEqual(try hydrate(), [richer, historySample(1001)])
        XCTAssertEqual(writer.hydrationCount, 3)
        let reopened = try HistoryDatabase(url: writer.databaseURL)
        XCTAssertEqual(try reopened.recentSamples(), [richer, historySample(1001)])
    }

    func testNightEndingTodayIncludesPreviousDaysPacketsInDailyFingerprint() throws {
        let midnight = (1_800_000_000 / 86400) * 86400
        let rows = ((midnight - 300)..<(midnight + 300)).map { historySample($0) }
        let period = SleepPeriod(startUnix: midnight - 300, endUnix: midnight + 299,
                                 quietFraction: 1, meanHR: 60, wakeEvents: 0)
        let session = SleepSession.make(samples: rows, period: period)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let cache = try HistoryAnalysisCache(url: url)
        _ = DailyAnalysis.metrics(from: rows, sex: .male, maxHR: 190,
                                  calendar: calendar, analyzedSleepSessions: [session], analysisCache: cache)
        var changed = rows
        changed[0] = historySample(midnight - 300, hr: 70, rr: [850, 900])
        var reuse: [Bool] = []
        _ = DailyAnalysis.metrics(from: changed, sex: .male, maxHR: 190,
                                  calendar: calendar, analyzedSleepSessions: [session], analysisCache: cache, progress: {
            _, _, reused in reuse.append(reused)
        })
        XCTAssertEqual(reuse, [false, false], "Today's overnight HRV depends on yesterday's part of the night")
    }

    func testPersistOnlyEmptyDrainReadsDeviceBoundCheckpointOnColdWriter() throws {
        let legacy = directory.appendingPathComponent("empty-frontier.json")
        let databaseURL = legacy.deletingPathExtension().appendingPathExtension("sqlite")
        let checkpoint = HistoryDatabase.SyncCheckpoint(lastToken: "first", checkpointSequence: 1,
            deviceIdentifier: "band-a", receivedRecords: 1, durableRecords: 1,
            recordEpoch: 0, lastRecordIndex: 1000, newestUnix: 1000, oldestUnix: 1000,
            contiguousDurableUnix: 1000, missingPackets: 0, sequenceGaps: 0,
            incompleteReason: nil, updatedUnix: 1000)
        do {
            let database = try HistoryDatabase(url: databaseURL)
            try database.commit([historySample(2000)])
            XCTAssertNil(try database.verifiedEmptyDrainFrontier(for: "band-a"),
                         "Unattributed rows must not establish freshness")
            _ = try database.commitReportingProgress([historySample(1000)], token: "first", checkpoint: checkpoint)
        }
        // No hydrate or merge call has occurred on this fresh writer.
        let writer = HistoricalArchiveWriter(url: legacy)
        let same = expectation(description: "Cold persist-only frontier")
        let other = expectation(description: "Different device cannot borrow frontier")
        let ordinary = expectation(description: "Ordinary persistence does not query frontier")
        writer.persistRecordsReportingProgress([], emptyDrainDeviceID: "band-a") { result in
            do {
                let progress = try result.get()
                XCTAssertEqual(progress.changed, 0)
                XCTAssertEqual(progress.verifiedEmptyDrainFrontierUnix, 1000)
            } catch { XCTFail("Cold durable frontier failed: \(error)") }
            same.fulfill()
        }
        writer.persistRecordsReportingProgress([], emptyDrainDeviceID: "band-b") { result in
            do { XCTAssertNil(try result.get().verifiedEmptyDrainFrontierUnix) }
            catch { XCTFail("Unexpected writer error: \(error)") }
            other.fulfill()
        }
        writer.persistRecordsReportingProgress([]) { result in
            do { XCTAssertNil(try result.get().verifiedEmptyDrainFrontierUnix) }
            catch { XCTFail("Unexpected writer error: \(error)") }
            ordinary.fulfill()
        }
        wait(for: [same, other, ordinary], timeout: 10)
    }

    func testEmptyDrainFrontierRejectsIncompleteCheckpointAndMissingRow() throws {
        let database = try HistoryDatabase(url: url)
        var checkpoint = HistoryDatabase.SyncCheckpoint(lastToken: "first", checkpointSequence: 1,
            deviceIdentifier: "band-a", receivedRecords: 1, durableRecords: 1,
            recordEpoch: 0, lastRecordIndex: 1000, newestUnix: 1000, oldestUnix: 1000,
            contiguousDurableUnix: 1000, missingPackets: 1, sequenceGaps: 0,
            incompleteReason: "gap", updatedUnix: 1000)
        _ = try database.commitReportingProgress([historySample(1000)], token: "first", checkpoint: checkpoint)
        XCTAssertNil(try database.verifiedEmptyDrainFrontier(for: "band-a"))
        checkpoint.checkpointSequence += 1
        checkpoint.missingPackets = 0
        checkpoint.incompleteReason = nil
        checkpoint.newestUnix = 1001
        checkpoint.contiguousDurableUnix = 1001
        try database.commitSyncCheckpoint(checkpoint)
        XCTAssertNil(try database.verifiedEmptyDrainFrontier(for: "band-a"),
                     "Checkpoint alone cannot prove a missing SQLite row")
    }

    func testWarmEmptyDrainRetainsExactPriorPositiveProofWithoutChangingTransportCheckpoint() throws {
        let database = try HistoryDatabase(url: url)
        let positive = HistoryDatabase.SyncCheckpoint(lastToken: "positive", checkpointSequence: 10,
            deviceIdentifier: "band-a", receivedRecords: 1, durableRecords: 1,
            recordEpoch: 0, lastRecordIndex: 1000, newestUnix: 1000, oldestUnix: 1000,
            contiguousDurableUnix: 1000, missingPackets: 0, sequenceGaps: 0,
            incompleteReason: nil, updatedUnix: 1000)
        _ = try database.commitReportingProgress([historySample(1000)], token: "positive", checkpoint: positive)
        XCTAssertEqual(try database.verifiedEmptyDrainFrontier(for: "band-a"), 1000)
        let prior = try XCTUnwrap(database.priorEmptyDrainFrontier(for: "band-a", checkpointSequence: 10))
        XCTAssertNil(try database.priorEmptyDrainFrontier(for: "band-b", checkpointSequence: 10))
        XCTAssertNil(try database.priorEmptyDrainFrontier(for: "band-a", checkpointSequence: 9))
        XCTAssertNil(try database.priorEmptyDrainFrontier(for: "band-a", checkpointSequence: 0))
        XCTAssertNil(try database.priorEmptyDrainFrontier(for: "band-a", checkpointSequence: UInt64.max))
        var empty = positive
        empty.lastToken = "empty"; empty.checkpointSequence = 11
        empty.receivedRecords = 0; empty.durableRecords = 0
        empty.newestUnix = nil; empty.oldestUnix = nil; empty.contiguousDurableUnix = nil
        _ = try database.commitReportingProgress([], token: "empty", checkpoint: empty)
        let written = try XCTUnwrap(database.latestSyncCheckpoint())
        XCTAssertEqual(written.checkpointSequence, 11)
        XCTAssertEqual(written.lastToken, "empty")
        XCTAssertEqual(written.receivedRecords, 0)
        XCTAssertEqual(written.durableRecords, 0)
        XCTAssertEqual(written.contiguousDurableUnix, 1000)
        XCTAssertNil(try database.verifiedEmptyDrainFrontier(for: "band-a"),
            "The latest zero checkpoint cannot be used as a new positive proof")
        XCTAssertNil(try database.priorEmptyDrainFrontier(for: "band-a", checkpointSequence: 11))
        let recheck = HistoryDatabase.EmptyDrainFrontierRecheck(prior: prior,
            emptyCheckpointSequence: 11, acknowledgedToken: "empty")
        XCTAssertEqual(try database.reverifiedEmptyDrainFrontier(recheck), 1000)
        XCTAssertNil(try database.reverifiedEmptyDrainFrontier(.init(prior: prior,
            emptyCheckpointSequence: 11, acknowledgedToken: "wrong")))
        XCTAssertNil(try database.reverifiedEmptyDrainFrontier(.init(prior: prior,
            emptyCheckpointSequence: 12, acknowledgedToken: "empty")))
        XCTAssertNil(try database.reverifiedEmptyDrainFrontier(.init(prior: prior,
            emptyCheckpointSequence: 0, acknowledgedToken: "empty")))
        XCTAssertEqual(try database.samples(from: 1000, through: 1000), [historySample(1000)])

        var probe: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &probe, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(probe) }
        let changed = try JSONEncoder().encode(historySample(1000, hr: 99))
            .map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(sqlite3_exec(probe, "UPDATE history_sample SET payload=X'"+changed+"' WHERE unix=1000",
                                   nil, nil, nil), SQLITE_OK)
        XCTAssertNil(try database.reverifiedEmptyDrainFrontier(recheck),
            "Identical timestamp is not identical durable evidence")
        XCTAssertEqual(sqlite3_exec(probe, "DELETE FROM history_sample WHERE unix=1000", nil,nil,nil), SQLITE_OK)
        XCTAssertNil(try database.reverifiedEmptyDrainFrontier(recheck))
    }

    func testWarmEmptyDrainProofReadPrecedesWriterCommitAndFailedCheckpointCannotCertify() throws {
        let legacy = directory.appendingPathComponent("warm-empty-frontier.json")
        let archive = legacy.deletingPathExtension().appendingPathExtension("sqlite")
        let database = try HistoryDatabase(url: archive)
        let seeded = HistoryDatabase.SyncCheckpoint(lastToken: "seeded", checkpointSequence: 100,
            deviceIdentifier: "band-a", receivedRecords: 1, durableRecords: 1,
            recordEpoch: 0, lastRecordIndex: 1000, newestUnix: 1000, oldestUnix: 1000,
            contiguousDurableUnix: 1000, missingPackets: 0, sequenceGaps: 0,
            incompleteReason: nil, updatedUnix: 1000)
        _ = try database.commitReportingProgress([historySample(1000)], token: "seeded", checkpoint: seeded)
        // Actual writer starts a new process-local sequence at one, not the
        // already durable database value. Its first commit anchors base=100.
        var positive = seeded
        positive.lastToken = "positive"; positive.checkpointSequence = 1
        var empty = positive
        empty.lastToken = "empty"; empty.checkpointSequence = 2; empty.receivedRecords = 0; empty.durableRecords = 0
        empty.newestUnix = nil; empty.oldestUnix = nil; empty.contiguousDurableUnix = nil
        let writer = HistoricalArchiveWriter(url: legacy)
        let done = expectation(description: "Serial anchored positive proof, empty checkpoint and post-save recheck")
        var prior: HistoricalArchiveWriter.WarmPriorEmptyDrainFrontier?
        writer.readPriorEmptyDrainFrontier(deviceID: "band-a", checkpointSequence: 100) { proof in
            XCTAssertNil(proof, "A cold reader cannot initialize a sequence base from a durable checkpoint")
        }
        writer.persistRecordsReportingProgress([historySample(1000)], checkpoint: positive) { result in
            do { _ = try result.get() } catch { XCTFail("Positive write failed: \(error)") }
        }
        writer.readPriorEmptyDrainFrontier(deviceID: "band-a", checkpointSequence: 1) { proof in
            prior = proof
            XCTAssertEqual(proof?.localCheckpointSequence, 1)
            XCTAssertEqual(proof?.checkpointBase, 100)
            XCTAssertEqual(proof?.frontier.checkpointSequence, 101)
        }
        writer.readPriorEmptyDrainFrontier(deviceID: "band-a", checkpointSequence: 101) { proof in
            XCTAssertNil(proof, "An anchored sequence must not be interpreted as a local ordinal")
        }
        writer.readPriorEmptyDrainFrontier(deviceID: "band-a", checkpointSequence: UInt64.max) { proof in
            XCTAssertNil(proof, "Overflow cannot wrap into another checkpoint")
        }
        writer.persistRecordsReportingProgress([], checkpoint: empty) { result in
            do {
                _ = try result.get()
                let captured = try XCTUnwrap(prior)
                XCTAssertEqual(try database.latestSyncCheckpoint()?.checkpointSequence, 102)
                XCTAssertNil(try database.verifiedEmptyDrainFrontier(for: "band-a"))
                writer.persistRecordsReportingProgress([], emptyDrainDeviceID: "band-a",
                    emptyDrainRecheck: .init(prior: captured, localEmptyCheckpointSequence: 2, acknowledgedToken: "empty")) { result in
                    do {
                        let progress = try result.get()
                        XCTAssertEqual(progress.verifiedEmptyDrainFrontierUnix, 1000)
                    } catch { XCTFail("Unexpected frontier error: \(error)") }
                    writer.persistRecordsReportingProgress([], emptyDrainDeviceID: "band-a",
                        emptyDrainRecheck: .init(prior: captured, localEmptyCheckpointSequence: 102, acknowledgedToken: "empty")) { invalid in
                        do {
                            let progress = try invalid.get()
                            XCTAssertNil(progress.verifiedEmptyDrainFrontierUnix)
                        } catch { XCTFail("Unexpected frontier error: \(error)") }
                        done.fulfill()
                    }
                }
            } catch { XCTFail("Unexpected writer error: \(error)"); done.fulfill() }
        }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(writer.hydrationCount, 0)
        var probe: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(archive.path, &probe, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(probe) }
        // Failed transport checkpoint still cannot borrow earlier positive proof.
        var next = empty; next.checkpointSequence = 103; next.lastToken = "failed"
        XCTAssertEqual(sqlite3_exec(probe, """
            CREATE TRIGGER deny_empty_checkpoint BEFORE UPDATE ON history_sync_checkpoint
            WHEN NEW.checkpoint_sequence=103 BEGIN SELECT RAISE(ABORT,'fixture failure'); END
            """, nil,nil,nil), SQLITE_OK)
        XCTAssertThrowsError(try database.commitSyncCheckpoint(next))
        XCTAssertEqual(try database.latestSyncCheckpoint()?.checkpointSequence, 102)
        let proof = try XCTUnwrap(prior)
        XCTAssertNil(try database.reverifiedEmptyDrainFrontier(.init(prior: proof.frontier,
            emptyCheckpointSequence: 103, acknowledgedToken: "failed")))
    }

    func testWarmEmptyDrainPriorAndCurrentIntegrityMustBothQualify() throws {
        let database = try HistoryDatabase(url: url)
        var positive = HistoryDatabase.SyncCheckpoint(lastToken: "positive", checkpointSequence: 1,
            deviceIdentifier: "band-a", receivedRecords: 1, durableRecords: 1,
            recordEpoch: 0, lastRecordIndex: 1000, newestUnix: 1000, oldestUnix: 1000,
            contiguousDurableUnix: 1000, missingPackets: 0, sequenceGaps: 0,
            incompleteReason: nil, updatedUnix: 1000)
        _ = try database.commitReportingProgress([historySample(1000)], token: "positive", checkpoint: positive)
        for invalidate in [
            { (c: inout HistoryDatabase.SyncCheckpoint) in c.missingPackets = 1 },
            { (c: inout HistoryDatabase.SyncCheckpoint) in c.sequenceGaps = 1 },
            { (c: inout HistoryDatabase.SyncCheckpoint) in c.corruptFrames = 1 },
            { (c: inout HistoryDatabase.SyncCheckpoint) in c.unknownRecords = 1 },
            { (c: inout HistoryDatabase.SyncCheckpoint) in c.incompleteReason = "fixture gap" }
        ] {
            var dirty = positive; dirty.checkpointSequence += 1; invalidate(&dirty)
            try database.commitSyncCheckpoint(dirty)
            XCTAssertNil(try database.priorEmptyDrainFrontier(for: "band-a", checkpointSequence: dirty.checkpointSequence))
            positive.checkpointSequence = dirty.checkpointSequence + 1
            try database.commitSyncCheckpoint(positive)
            let proof = try XCTUnwrap(database.priorEmptyDrainFrontier(for: "band-a", checkpointSequence: positive.checkpointSequence))
            var empty = positive; empty.checkpointSequence += 1; empty.lastToken = "empty"
            empty.receivedRecords = 0; empty.durableRecords = 0
            empty.newestUnix = nil; empty.oldestUnix = nil; empty.contiguousDurableUnix = nil
            invalidate(&empty)
            try database.commitSyncCheckpoint(empty)
            XCTAssertNil(try database.reverifiedEmptyDrainFrontier(.init(prior: proof,
                emptyCheckpointSequence: empty.checkpointSequence, acknowledgedToken: "empty")))
            positive.checkpointSequence = empty.checkpointSequence + 1
            try database.commitSyncCheckpoint(positive)
        }
    }

    func testChunkWriterCommitsBeforeCompletionAndSurvivesReopen() throws {
        let writer = HistoricalArchiveWriter(url: directory.appendingPathComponent("old.json"))
        let done = expectation(description: "Chunk is durable before an ACK can be sent")
        writer.persistChunk([historySample(1000)], token: "first") { result in
            do {
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertEqual(try result.get(), 1)
                let reopened = try HistoryDatabase(url: writer.databaseURL)
                XCTAssertEqual(try reopened.metadata("last_history_chunk"), "first")
                XCTAssertEqual(try reopened.recentSamples(), [historySample(1000)])
                writer.persistChunk([historySample(1000), historySample(1001)], token: "second") { result in
                    do {
                        XCTAssertEqual(try result.get(), 1)
                        let database = try HistoryDatabase(url: writer.databaseURL)
                        XCTAssertEqual(try database.metadata("last_history_chunk"), "second")
                        XCTAssertEqual(try database.recentSamples().count, 2)
                    } catch { XCTFail("Second chunk was not durable: \(error)") }
                    done.fulfill()
                }
            } catch { XCTFail("First chunk was not durable: \(error)"); done.fulfill() }
        }
        wait(for: [done], timeout: 10)
    }

    func testInterruptedOffloadResumesWithReplayAndFillsMissingSecond() throws {
        let url = directory.appendingPathComponent("old.json")

        func persist(_ rows: [V18Sample], token: String, using writer: HistoricalArchiveWriter) throws -> Int {
            let done = expectation(description: "History chunk \(token) committed")
            var outcome: Result<Int, Error>?
            writer.persistChunk(rows, token: token) { result in
                outcome = result
                done.fulfill()
            }
            wait(for: [done], timeout: 10)
            return try XCTUnwrap(outcome).get()
        }

        let first = historySample(1000)
        let missing = historySample(1001)
        let later = historySample(1002)
        do {
            let writer = HistoricalArchiveWriter(url: url)
            XCTAssertEqual(try persist([first, later], token: "before-disconnect", using: writer), 2)
        }

        // A reconnect can replay already committed rows along with missing data.
        let resumed = HistoricalArchiveWriter(url: url)
        let database = try HistoryDatabase(url: resumed.databaseURL)
        XCTAssertEqual(try database.metadata("last_history_chunk"), "before-disconnect")
        XCTAssertEqual(try persist([first, missing, later, later], token: "after-reconnect", using: resumed), 1)
        XCTAssertEqual(try database.recentSamples(), [first, missing, later])
        XCTAssertEqual(try database.metadata("last_history_chunk"), "after-reconnect")
    }

    func testFailedWriterRetainsPendingRowsForRetry() throws {
        let writer = HistoricalArchiveWriter(url: directory.appendingPathComponent("old.json"))
        // A directory at the database path makes sqlite_open fail without
        // depending on platform-specific file permissions or disk exhaustion.
        try FileManager.default.createDirectory(at: writer.databaseURL, withIntermediateDirectories: true)

        // Keep filesystem repair on the test's own control flow. A callback
        // arriving after a timeout must not mutate a torn-down test fixture
        // or report a failure against the next test.
        let failed = expectation(description: "Initial database write fails")
        var initial: Result<Int, Error>?
        writer.persistChunk([historySample(1000)], token: "failed") { result in
            initial = result
            failed.fulfill()
        }
        guard XCTWaiter.wait(for: [failed], timeout: 30) == .completed else {
            XCTFail("Initial write did not complete")
            return
        }
        switch try XCTUnwrap(initial) {
        case .success:
            XCTFail("Fixture must fail the initial write")
            return
        case .failure:
            break
        }

        try FileManager.default.removeItem(at: writer.databaseURL)
        let retried = expectation(description: "Failed write can be retried without another BLE drain")
        var retry: Result<[V18Sample], Error>?
        writer.merge([]) { result in
            retry = result
            retried.fulfill()
        }
        guard XCTWaiter.wait(for: [retried], timeout: 30) == .completed else {
            XCTFail("Pending-row retry did not complete")
            return
        }
        XCTAssertEqual(try XCTUnwrap(retry).get(), [historySample(1000)])
    }

    func testFailedTransactionRetriesAllPendingChunksWithoutAdvancingCursor() throws {
        let writer = HistoricalArchiveWriter(url: directory.appendingPathComponent("old.json"))
        func commit(_ rows: [V18Sample], token: String) throws -> Int {
            let done = expectation(description: "durable chunk completion")
            var outcome: Result<Int, Error>?
            writer.persistChunk(rows, token: token) { outcome = $0; done.fulfill() }
            wait(for: [done], timeout: 20)
            return try XCTUnwrap(outcome).get()
        }
        XCTAssertEqual(try commit([historySample(1000)], token: "initial"), 1)
        var probe: OpaquePointer?
        XCTAssertEqual(sqlite3_open(writer.databaseURL.path, &probe), SQLITE_OK)
        defer { sqlite3_close(probe) }
        let sql = "CREATE TRIGGER reject_retry BEFORE INSERT ON history_sample WHEN NEW.unix=1001 BEGIN SELECT RAISE(ABORT, 'fixture transaction failure'); END"
        XCTAssertEqual(sqlite3_exec(probe, sql, nil, nil, nil), SQLITE_OK)
        XCTAssertThrowsError(try commit([historySample(1001)], token: "failed-a"))
        XCTAssertThrowsError(try commit([historySample(1002)], token: "failed-b"))
        let stored = try HistoryDatabase(url: writer.databaseURL)
        XCTAssertEqual(try stored.metadata("last_history_chunk"), "initial")
        XCTAssertEqual(try stored.recentSamples(), [historySample(1000)])
        XCTAssertEqual(sqlite3_exec(probe, "DROP TRIGGER reject_retry", nil, nil, nil), SQLITE_OK)
        let retried = expectation(description: "empty retry recovers every pending chunk")
        writer.merge([]) { result in
            do {
                let rows = try result.get()
                XCTAssertEqual(rows, [historySample(1000), historySample(1001), historySample(1002)])
            } catch { XCTFail("Retry failed: \(error)") }
            retried.fulfill()
        }
        wait(for: [retried], timeout: 20)
        XCTAssertEqual(try commit([historySample(1001), historySample(1002)], token: "replayed"), 0)
        XCTAssertEqual(try stored.metadata("last_history_chunk"), "replayed")
    }
}

extension HistoryDatabaseTests {
    func testInvalidLegacyFileDoesNotMarkMigrationCompleteAndCanBeRetried() throws {
        let legacy = directory.appendingPathComponent("history.json")
        let damaged = Data("{interrupted-json".utf8)
        try damaged.write(to: legacy)
        do {
            let database = try HistoryDatabase(url: url)
            try database.migrateLegacyJSON(at: legacy)
            XCTAssertNil(try database.metadata("legacy_json_imported"))
            XCTAssertEqual(try Data(contentsOf: legacy), damaged)
            try database.commit([historySample(2000)])
        }
        let repaired = [historySample(1000)]
        try JSONEncoder().encode(repaired).write(to: legacy)
        let reopened = try HistoryDatabase(url: url)
        try reopened.migrateLegacyJSON(at: legacy)
        XCTAssertEqual(try reopened.samples(from: 0, through: 3000), repaired + [historySample(2000)])
        XCTAssertEqual(try reopened.metadata("legacy_json_imported"), "1")
    }
}


extension HistoryDatabaseTests {
    func testRawSensorAndLiveRRRestoreShareOneRollbackBoundary() throws {
        let database = try HistoryDatabase(url: url)
        let original = historySample(1000)
        try database.commit([original])
        let rr = LiveRRRecord(id: "rollback-fixture", source: "synthetic", receivedAtUnix: 1001.25,
            sample: LiveSample(unix: 1001, heartRate: 60, rrIntervalsMS: [1000]))
        enum Injected: Error { case unavailableDisk }
        XCTAssertThrowsError(try database.restoreMissing(token: "combined-failure",
            stream: { accept in try accept([historySample(1001)]) },
            liveRRStream: { accept in try accept([rr]) }, accompanyingWrites: { throw Injected.unavailableDisk }))
        XCTAssertEqual(try database.samples(from: 0, through: 2000), [original])
        XCTAssertEqual(try database.liveRRCount(), 0)
        XCTAssertNil(try database.metadata("restore:combined-failure"))
    }
}

extension HistoryDatabaseTests {
    func testPhase4RevisionEvidenceReplayIsolationAndRollback() throws {
        let database = try HistoryDatabase(url: url)
        var frame = [UInt8](repeating: 0, count: 24)
        frame[0] = 0x2f; frame[1] = 24
        frame[7] = 100; frame[12] = 0x40
        XCTAssertEqual(try database.commitRevisionEvidence(source: "test-device", frames: [frame,frame]), 1)
        XCTAssertEqual(try database.commitRevisionEvidence(source: "test-device", frames: [frame]), 0)
        XCTAssertEqual(try database.revisionEvidenceLatest(source: "test-device", revision: 24), 100.5)
        XCTAssertNil(try database.revisionEvidenceLatest(source: "other-device", revision: 24))
        XCTAssertNil(try database.revisionEvidenceLatest(source: "test-device", revision: 18))
        var newer = frame; newer[7] = 101
        var invalid = frame; invalid[1] = 23
        XCTAssertThrowsError(try database.commitRevisionEvidence(source: "test-device", frames: [newer,invalid]))
        XCTAssertEqual(try database.revisionEvidenceLatest(source: "test-device", revision: 24), 100.5)
        XCTAssertEqual(try database.commitRevisionEvidence(source: "test-device", frames: [newer]), 1)
        XCTAssertEqual(try database.revisionEvidenceLatest(source: "test-device", revision: 24), 101.5)
        XCTAssertNil(try database.metadata("last_history_chunk"))
    }
}

extension HistoryDatabaseTests {
    private func writeLE32(_ value: UInt32, into bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8(value & 0xff)
        bytes[offset + 1] = UInt8((value >> 8) & 0xff)
        bytes[offset + 2] = UInt8((value >> 16) & 0xff)
        bytes[offset + 3] = UInt8((value >> 24) & 0xff)
    }

    private func writeLE16(_ value: UInt16, into bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8(value & 0xff)
        bytes[offset + 1] = UInt8((value >> 8) & 0xff)
    }

    private func makeCleanV26RespiratoryFrames(startUnix: Int, count: Int) -> [[UInt8]] {
        (0..<count).map { s in
            var v26 = [UInt8](repeating: 0, count: 76)
            v26[0] = 0x2F; v26[1] = 26; v26[2] = 0x80
            writeLE32(UInt32(200 + s), into: &v26, offset: 3)
            writeLE32(UInt32(startUnix + s), into: &v26, offset: 7)
            let mod = sin(2.0 * Double.pi * Double(s) / 4.0) // 15.0 breaths/min
            let baseline = 5000.0 + 200.0 * mod
            let amplitude = 1000.0 + 300.0 * mod
            let codes = (0..<25).map { i -> Int32 in
                Int32((baseline + amplitude * sin(2.0 * Double.pi * Double(i) / 25.0)).rounded())
            }
            writeLE32(UInt32(bitPattern: codes[0]), into: &v26, offset: 15)
            for j in 1..<25 {
                writeLE16(UInt16(bitPattern: Int16(codes[j] - codes[j - 1])), into: &v26, offset: 19 + 2 * (j - 1))
            }
            writeLE32(Float(0.01).bitPattern, into: &v26, offset: 67)
            v26[74] = 1
            return v26
        }
    }

    func testLegacyOpticalBurstSchemaMigrationPreservesRawHistoryAndDropsStaleRecipeCandidates() throws {
        // Seed a legacy pre-recipe SQLite DB (4-column optical_respiratory_burst without recipe)
        // alongside raw history_sample and revision_evidence rows.
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let setupSQL = """
            CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE revision_evidence (source TEXT NOT NULL, revision INTEGER NOT NULL, epoch INTEGER NOT NULL, subsec INTEGER NOT NULL, sequence INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(source, revision, epoch, subsec, sequence, payload)) WITHOUT ROWID;
            CREATE TABLE optical_respiratory_burst (source TEXT NOT NULL, revision INTEGER NOT NULL, end_unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(source, revision, end_unix)) WITHOUT ROWID;
            CREATE TABLE history_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            """
        XCTAssertEqual(sqlite3_exec(handle, setupSQL, nil, nil, nil), SQLITE_OK)

        let rawRow = try JSONEncoder().encode(historySample(1_800_000_000, hr: 56, rr: [1071]))
        let staleCandidate = V26RespiratoryEvidence.Candidate(
            endUnix: 1_800_000_039, breathsPerMinute: 12.0,
            intensityConcentration: 0.70, amplitudeConcentration: 0.70, morphology: nil
        )
        let stalePayload = try JSONEncoder().encode(staleCandidate)
        let v24Frame = [UInt8]([0x2F, 24, 0x80, 1, 0, 0, 0, 0x80, 0x3b, 0x4b, 0x6b, 0, 0] + [UInt8](repeating: 0, count: 11))

        var st: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, "INSERT INTO history_sample (unix, payload) VALUES (?, ?)", -1, &st, nil), SQLITE_OK)
        sqlite3_bind_int64(st, 1, 1_800_000_000)
        rawRow.withUnsafeBytes { _ = sqlite3_bind_blob(st, 2, $0.baseAddress, Int32(rawRow.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        XCTAssertEqual(sqlite3_step(st), SQLITE_DONE)
        sqlite3_finalize(st)

        XCTAssertEqual(sqlite3_prepare_v2(handle, "INSERT INTO revision_evidence (source, revision, epoch, subsec, sequence, payload) VALUES ('BAND-MIG', 24, 1800000000, 0, 1, ?)", -1, &st, nil), SQLITE_OK)
        v24Frame.withUnsafeBytes { _ = sqlite3_bind_blob(st, 1, $0.baseAddress, Int32(v24Frame.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        XCTAssertEqual(sqlite3_step(st), SQLITE_DONE)
        sqlite3_finalize(st)

        XCTAssertEqual(sqlite3_prepare_v2(handle, "INSERT INTO optical_respiratory_burst (source, revision, end_unix, payload) VALUES ('BAND-MIG', 26, 1800000039, ?)", -1, &st, nil), SQLITE_OK)
        stalePayload.withUnsafeBytes { _ = sqlite3_bind_blob(st, 1, $0.baseAddress, Int32(stalePayload.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        XCTAssertEqual(sqlite3_step(st), SQLITE_DONE)
        sqlite3_finalize(st)
        sqlite3_close(handle)

        // Open through HistoryDatabase and run recipe currency check (simulating IPA upgrade).
        let upgraded = try HistoryDatabase(url: url)
        _ = try upgraded.ensureOpticalRespiratoryBurstsCurrent(source: "BAND-MIG")

        // Raw history & raw revision frames are 100% preserved; stale unversioned burst cannot reappear.
        XCTAssertEqual(try upgraded.samples(from: 0, through: Int.max).count, 1)
        XCTAssertEqual(try upgraded.revisionEvidenceCounts(source: "BAND-MIG")[24], 1)
        XCTAssertTrue(try upgraded.opticalRespiratoryBursts(source: "BAND-MIG").v26.isEmpty)
        XCTAssertEqual(try upgraded.opticalRespiratoryBurstRecipe(source: "BAND-MIG"), HistoryDatabase.opticalRespiratoryBurstRecipe)
    }

    func testVersionedOpticalBurstInvalidationRebuildsChronologicallyAcrossOutOfOrderAndDuplicateChunks() throws {
        let baseUnix = 1_800_000_000
        let v26Frames = makeCleanV26RespiratoryFrames(startUnix: baseUnix, count: 40)
        let db = try HistoryDatabase(url: url)
        try db.commit([historySample(baseUnix, hr: 54, rr: [1110])])

        // Inject stale recipe=5 burst alongside real raw V26 frames in revision_evidence.
        try db.commitRevisionEvidence(source: "BAND-UPG", frames: v26Frames)
        let stale = V26RespiratoryEvidence.Candidate(
            endUnix: UInt32(baseUnix + 999), breathsPerMinute: 11.0,
            intensityConcentration: 0.71, amplitudeConcentration: 0.69, morphology: nil
        )
        try db.commitOpticalRespiratoryBursts(source: "BAND-UPG", v26: [stale], v20: [], recipe: 5)

        // Archive writer upgrade hydration must purge stale recipe=5, rebuild canonical burst, and preserve raw data.
        let writer = HistoricalArchiveWriter(url: directory.appendingPathComponent("history.json"))
        let exp = expectation(description: "hydrate after upgrade")
        var snapshot: HistoricalArchiveWriter.RevisionEvidenceSnapshotResult?
        writer.revisionEvidenceWithOpticalBursts(source: "BAND-UPG") { res in
            snapshot = try? res.get()
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)
        let loaded = try XCTUnwrap(snapshot)
        XCTAssertEqual(loaded.opticalV26Bursts.map(\.endUnix), [UInt32(baseUnix + 39)])
        XCTAssertFalse(loaded.opticalV26Bursts.contains(where: { $0.endUnix == UInt32(baseUnix + 999) }))
        XCTAssertEqual(try db.samples(from: 0, through: Int.max).count, 1)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-UPG")[26], 40)
        XCTAssertEqual(HistoryDatabase.opticalRespiratoryBurstRecipe, 6)
        XCTAssertEqual(try db.opticalRespiratoryBurstRecipe(source: "BAND-UPG"), 6)

        // Out-of-order reverse BLE chunks + duplicate delivery across app restart must yield the same 1 burst.
        let oooDir = directory.appendingPathComponent("ooo", isDirectory: true)
        try FileManager.default.createDirectory(at: oooDir, withIntermediateDirectories: true)
        let oooJSON = oooDir.appendingPathComponent("history.json")
        let writerA = HistoricalArchiveWriter(url: oooJSON)
        let batch1 = HistoricalArchiveWriter.RevisionBatch(source: "BAND-OOO", frames: Array(v26Frames[20..<40].reversed()))
        let batch2 = HistoricalArchiveWriter.RevisionBatch(source: "BAND-OOO", frames: Array(v26Frames[0..<20].reversed()) + [v26Frames[10]])

        let e1 = expectation(description: "chunk 1")
        writerA.persistChunkReportingProgress([], token: "c1", revisionBatches: [batch1]) { _ in e1.fulfill() }
        wait(for: [e1], timeout: 5.0)

        let e2 = expectation(description: "chunk 2")
        writerA.persistChunkReportingProgress([], token: "c2", revisionBatches: [batch2]) { _ in e2.fulfill() }
        wait(for: [e2], timeout: 5.0)

        // Simulated relaunch with fresh writer instance:
        let writerB = HistoricalArchiveWriter(url: oooJSON)
        let e3 = expectation(description: "relaunch hydrate")
        var oooSnap: HistoricalArchiveWriter.RevisionEvidenceSnapshotResult?
        writerB.revisionEvidenceWithOpticalBursts(source: "BAND-OOO") { res in
            oooSnap = try? res.get()
            e3.fulfill()
        }
        wait(for: [e3], timeout: 5.0)
        XCTAssertEqual(oooSnap?.opticalV26Bursts.map(\.endUnix), [UInt32(baseUnix + 39)])
        XCTAssertEqual(oooSnap?.opticalV26Bursts.first?.breathsPerMinute ?? 0, 15.0, accuracy: 0.5)

        // Identical duplicate retransmission of already-persisted frames must insert 0 rows and trigger 0 rebuilds.
        let oooDBURL = oooJSON.deletingPathExtension().appendingPathExtension("sqlite")
        let oooDBBeforeDup = try HistoryDatabase(url: oooDBURL)
        let dupExpect = expectation(description: "identical retransmission")
        writerB.persistChunkReportingProgress([], token: "c2-dup", revisionBatches: [
            HistoricalArchiveWriter.RevisionBatch(source: "BAND-OOO", frames: v26Frames)
        ]) { _ in dupExpect.fulfill() }
        wait(for: [dupExpect], timeout: 5.0)
        XCTAssertNil(try oooDBBeforeDup.opticalRespiratoryBurstDirtyState(source: "BAND-OOO"))

        // Keep the dirty-state observation deterministic: the existing writer pause
        // holds derived maintenance, but still permits the durable conflicting commit.
        // The first writer remains in scope; drain its serial queue before that commit.
        writerB.setOpticalMaintenancePaused(true)
        defer { writerB.setOpticalMaintenancePaused(false) }
        let predecessorFlush = expectation(description: "finish predecessor archive work")
        writerA.flush { result in
            if case .failure(let error) = result {
                XCTFail("Predecessor archive flush failed: \(error)")
            }
            predecessorFlush.fulfill()
        }
        wait(for: [predecessorFlush], timeout: 5.0)

        // True conflicting same-unix payload must invalidate the derived 40s burst
        // on rebuild while retaining raw revision_evidence rows.
        var conflicting = v26Frames[15]
        conflicting[67] = conflicting[67] ^ 0x01
        let e4 = expectation(description: "conflicting frame chunk")
        writerB.persistChunkReportingProgress([], token: "c3", revisionBatches: [
            HistoricalArchiveWriter.RevisionBatch(source: "BAND-OOO", frames: [conflicting])
        ]) { _ in e4.fulfill() }
        wait(for: [e4], timeout: 5.0)

        let oooDBMid = try HistoryDatabase(url: oooDBURL)
        // Before coalesced rebuild completes: primary raw evidence stays deterministic (40 frames),
        // the conflicting payload is isolated in revision_evidence_conflict (1 row -> 41 total raw frames),
        // and dirty optical bursts refuse publication.
        XCTAssertEqual(try oooDBMid.revisionEvidenceCounts(source: "BAND-OOO")[26], 40)
        XCTAssertEqual(try oooDBMid.revisionEvidenceConflictCount(source: "BAND-OOO"), 1)
        XCTAssertNotNil(try oooDBMid.opticalRespiratoryBurstDirtyState(source: "BAND-OOO"))
        XCTAssertThrowsError(try oooDBMid.opticalRespiratoryBursts(source: "BAND-OOO"))

        writerB.setOpticalMaintenancePaused(false)
        let flushExp = expectation(description: "coalesced rebuild flush")
        writerB.flush { flushRes in
            if case .failure(let error) = flushRes {
                XCTFail("Coalesced rebuild flush failed: \(error)")
            }
            flushExp.fulfill()
        }
        wait(for: [flushExp], timeout: 5.0)

        let oooDB = try HistoryDatabase(url: oooDBURL)
        XCTAssertTrue(try oooDB.opticalRespiratoryBursts(source: "BAND-OOO").v26.isEmpty)
        XCTAssertEqual(try oooDB.revisionEvidenceCounts(source: "BAND-OOO")[26], 40)
        XCTAssertEqual(try oooDB.revisionEvidenceConflictCount(source: "BAND-OOO"), 1)
    }

    func testInterruptedOpticalRebuildLeavesRawRowsAndDirtyMarkerForRetry() throws {
        let db = try HistoryDatabase(url: url)
        let source = "interrupted-optical"
        let frames = makeCleanV26RespiratoryFrames(startUnix: 1_800_100_000, count: 80)
        _ = try db.commitRevisionEvidenceBatched(source: source, frames: frames)
        let dirty = try XCTUnwrap(db.opticalRespiratoryBurstDirtyState(source: source))
        var checks = 0
        XCTAssertThrowsError(try db.ensureOpticalRespiratoryBurstsCurrent(source: source, shouldContinue: {
            checks += 1
            return checks <= 6
        })) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(try db.revisionEvidenceCounts(source: source)[26], frames.count)
        XCTAssertEqual(try db.opticalRespiratoryBurstDirtyState(source: source), dirty)
        XCTAssertThrowsError(try db.opticalRespiratoryBursts(source: source))

        _ = try db.ensureOpticalRespiratoryBurstsCurrent(source: source)
        XCTAssertNil(try db.opticalRespiratoryBurstDirtyState(source: source))
        XCTAssertFalse(try db.opticalRespiratoryBursts(source: source).v26.isEmpty)
    }

    func testOpticalBurstRebuildRetainsMoreThan128BurstsUpTo2048Limit() throws {
        let baseUnix = 1_800_100_000
        let totalBursts = 140
        let frames = makeCleanV26RespiratoryFrames(startUnix: baseUnix, count: totalBursts * 40)
        let db = try HistoryDatabase(url: url)
        _ = try db.commitRevisionEvidenceBatched(source: "BAND-140", frames: frames)
        XCTAssertEqual(try db.opticalRespiratoryBurstDirtyState(source: "BAND-140"),
                       .range(minUnix: UInt32(baseUnix), maxUnix: UInt32(baseUnix + totalBursts * 40 - 1)))

        let rebuilt = try db.rebuildOpticalRespiratoryBurstsFromRevisionEvidence(source: "BAND-140")
        // Underlying physiological detector keeps its 128-item rolling property unchanged,
        // while SQLite rebuild retains all 140 bursts (up to 2048 per revision).
        XCTAssertEqual(rebuilt.v26.acceptedBursts.count, 128)
        let persisted = try db.opticalRespiratoryBursts(source: "BAND-140", limitPerRevision: 2048)
        XCTAssertEqual(persisted.v26.count, totalBursts)
        XCTAssertEqual(persisted.v26.first?.endUnix, UInt32(baseUnix + 39))
        XCTAssertEqual(persisted.v26.last?.endUnix, UInt32(baseUnix + totalBursts * 40 - 1))
        XCTAssertNil(try db.opticalRespiratoryBurstDirtyState(source: "BAND-140"))
    }

    func testIdenticalRetransmissionAndDirtyFailureRetryPreserveIntegrity() throws {
        let baseUnix = 1_800_200_000
        let frames80 = makeCleanV26RespiratoryFrames(startUnix: baseUnix, count: 80)
        let db = try HistoryDatabase(url: url)

        // First sequential chunk [0..<40] marks dirty and rebuilds cleanly once.
        let p1 = try db.commitReportingProgress(
            [], token: "t1",
            revisionBatches: [(source: "BAND-DIRTY", frames: Array(frames80[0..<40]))]
        )
        XCTAssertEqual(p1.insertedOpticalSources, ["BAND-DIRTY"])
        _ = try db.ensureOpticalRespiratoryBurstsCurrent(source: "BAND-DIRTY")
        let countAfterFirst = db.opticalBurstRebuildCount
        XCTAssertEqual(countAfterFirst, 1)
        XCTAssertNil(try db.opticalRespiratoryBurstDirtyState(source: "BAND-DIRTY"))

        // Identical retransmission of the exact same 40 frames must NOT dirty or trigger any rebuild.
        let pDup = try db.commitReportingProgress(
            [], token: "t1-dup",
            revisionBatches: [(source: "BAND-DIRTY", frames: Array(frames80[0..<40]))]
        )
        XCTAssertTrue(pDup.insertedOpticalSources.isEmpty)
        XCTAssertNil(try db.opticalRespiratoryBurstDirtyState(source: "BAND-DIRTY"))
        XCTAssertNil(try db.ensureOpticalRespiratoryBurstsCurrent(source: "BAND-DIRTY"))
        XCTAssertEqual(db.opticalBurstRebuildCount, countAfterFirst)

        // Append second burst [40..<80] while injecting rebuild failure: dirty state stays set and
        // opticalRespiratoryBursts must throw rather than return only the partial/stale candidate.
        _ = try db.commitRevisionEvidenceBatched(source: "BAND-DIRTY", frames: Array(frames80[40..<80]))
        XCTAssertEqual(try db.opticalRespiratoryBurstDirtyState(source: "BAND-DIRTY"),
                       .range(minUnix: UInt32(baseUnix + 40), maxUnix: UInt32(baseUnix + 79)))

        db.opticalBurstRebuildErrorForTesting = HistoryDatabase.Failure(message: "injected optical failure")
        XCTAssertThrowsError(try db.ensureOpticalRespiratoryBurstsCurrent(source: "BAND-DIRTY"))
        XCTAssertNotNil(try db.opticalRespiratoryBurstDirtyState(source: "BAND-DIRTY"))
        XCTAssertThrowsError(try db.opticalRespiratoryBursts(source: "BAND-DIRTY"))

        // Retry succeeds cleanly once the transient error clears.
        db.opticalBurstRebuildErrorForTesting = nil
        _ = try db.ensureOpticalRespiratoryBurstsCurrent(source: "BAND-DIRTY")
        XCTAssertNil(try db.opticalRespiratoryBurstDirtyState(source: "BAND-DIRTY"))
        let bursts = try db.opticalRespiratoryBursts(source: "BAND-DIRTY").v26
        XCTAssertEqual(bursts.map(\.endUnix), [UInt32(baseUnix + 39), UInt32(baseUnix + 79)])
    }
}


extension HistoryDatabaseTests {
    func testStreamingLegacyMigrationAcrossBatchesMatchesExistingRecordSelection() throws {
        let legacy = directory.appendingPathComponent("history-stream.json")
        let expectedURL = directory.appendingPathComponent("expected.sqlite")
        var rows = (1000..<2500).reversed().map { historySample($0) }
        rows.append(historySample(1000, rr: [900, 920]))
        rows.append(historySample(1700, hr: 0, rr: [800, 900]))
        rows.append(historySample(2499, rr: [900, 910, 920]))
        let original = try JSONEncoder().encode(rows)
        try original.write(to: legacy)
        let expected = try HistoryDatabase(url: expectedURL)
        try expected.commit(rows)
        let migrated = try HistoryDatabase(url: url)
        try migrated.migrateLegacyJSON(at: legacy)
        XCTAssertEqual(try migrated.samples(from: 0, through: 3000),
                       try expected.samples(from: 0, through: 3000))
        XCTAssertEqual(try migrated.historySampleCount(), 1500)
        XCTAssertEqual(try migrated.metadata("legacy_json_imported"), "1")
        XCTAssertEqual(try Data(contentsOf: legacy), original)
    }

    func testStreamingLegacyMigrationRollsBackAllEarlierBatchesOnTrailingDamage() throws {
        let legacy = directory.appendingPathComponent("history-stream.json")
        let rows = (1000..<1800).map { historySample($0) }
        let valid = try JSONEncoder().encode(rows)
        var damaged = Data(valid.dropLast())
        damaged.append(contentsOf: ",{".utf8)
        try damaged.write(to: legacy)
        let database = try HistoryDatabase(url: url)
        let preexisting = historySample(3000)
        try database.commit([preexisting])
        try database.migrateLegacyJSON(at: legacy)
        XCTAssertEqual(try database.samples(from: 0, through: 4000), [preexisting])
        XCTAssertNil(try database.metadata("legacy_json_imported"))
        let evidence = legacy.deletingPathExtension()
            .appendingPathExtension("invalid-\(PersistenceDiagnostics.digest(damaged)).json")
        XCTAssertEqual(try Data(contentsOf: evidence), damaged)
        XCTAssertEqual(try Data(contentsOf: legacy), damaged)
        try valid.write(to: legacy)
        try database.migrateLegacyJSON(at: legacy)
        XCTAssertEqual(try database.historySampleCount(), 801)
        XCTAssertEqual(try database.metadata("legacy_json_imported"), "1")
    }

    func testStressMinuteLegacySchemaMigratesAndIsolatesByDevice() throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(
            sqlite3_exec(
                handle,
                "CREATE TABLE stress_minute (model_version INTEGER NOT NULL, unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY (model_version, unix))",
                nil,
                nil,
                nil
            ),
            SQLITE_OK
        )
        let legacyMinute = StressEngineV2.StressMinute(
            unix: 1_700_000_000,
            index: 1.1,
            unclampedScore: 1.1,
            method: .hrv,
            confidence: .high,
            source: .historical,
            rrBeats: 40,
            hr: 60,
            measuredDurationSeconds: 60,
            estimated: false,
            provenance: "legacy"
        )
        let payload = try JSONEncoder().encode(legacyMinute)
        var insertStmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(handle, "INSERT INTO stress_minute (model_version, unix, payload) VALUES (2, 1700000000, ?)", -1, &insertStmt, nil),
            SQLITE_OK
        )
        defer { sqlite3_finalize(insertStmt) }
        payload.withUnsafeBytes { raw in
            _ = sqlite3_bind_blob(insertStmt, 1, raw.baseAddress, Int32(payload.count), nil)
        }
        XCTAssertEqual(sqlite3_step(insertStmt), SQLITE_DONE)
        sqlite3_finalize(insertStmt)
        insertStmt = nil
        sqlite3_close(handle)
        handle = nil

        // A read-only launch must replay the personal history before migration.
        do {
            let coldReader = try HistoryDatabase(url: url, readOnly: true)
            XCTAssertEqual(try coldReader.personalStressMinutes(modelVersion: 2, from: 0,
                                                               through: 1_800_000_000), [legacyMinute])
        }

        let db = try HistoryDatabase(url: url)
        XCTAssertEqual(try db.stressMinuteCount(modelVersion: 2), 1)
        XCTAssertEqual(try db.stressMinutes(modelVersion: 2, from: 0, through: 1_800_000_000, deviceID: "band-A").count, 0)

        let minuteA = StressEngineV2.StressMinute(
            unix: 1_700_000_060, index: 1.25, unclampedScore: 1.25, method: .hrv,
            confidence: .high, source: .historical, rrBeats: 50, hr: 62,
            measuredDurationSeconds: 60, estimated: false, provenance: "band-A")
        let minuteB = StressEngineV2.StressMinute(
            unix: 1_700_000_060, index: 2.35, unclampedScore: 2.35, method: .hrv,
            confidence: .high, source: .historical, rrBeats: 50, hr: 75,
            measuredDurationSeconds: 60, estimated: false, provenance: "band-B")
        XCTAssertEqual(try db.commitStressMinutes([minuteA], modelVersion: 2, deviceID: "band-A"), 1)
        XCTAssertEqual(try db.commitStressMinutes([minuteB], modelVersion: 2, deviceID: "band-B"), 1)

        XCTAssertEqual(try db.stressMinutes(modelVersion: 2, from: 0, through: 1_800_000_000, deviceID: "band-A"), [minuteA])
        XCTAssertEqual(try db.stressMinutes(modelVersion: 2, from: 0, through: 1_800_000_000, deviceID: "band-B"), [minuteB])
        XCTAssertEqual(try db.latestStressMinute(modelVersion: 2, atOrBefore: 1_800_000_000, deviceID: "band-A"), minuteA)
        XCTAssertEqual(try db.latestStressMinute(modelVersion: 2, atOrBefore: 1_800_000_000, deviceID: "band-B"), minuteB)

        // Deliberately collide on time across all three namespaces.
        let personal = StressEngineV2.StressMinute(
            unix: minuteA.unix, index: 1.8, unclampedScore: 1.8, method: .hrv,
            confidence: .high, source: .historical, rrBeats: 45, hr: 66,
            measuredDurationSeconds: 60, estimated: false, provenance: "personal")
        XCTAssertEqual(try db.commitStressMinutes([personal], modelVersion: 2), 1)
        XCTAssertEqual(try db.personalStressMinutes(modelVersion: 2, from: 0, through: 1_800_000_000),
                       [legacyMinute, personal])
        XCTAssertEqual(try db.stressMinutes(modelVersion: 2, from: minuteA.unix,
                                             through: minuteA.unix, deviceID: "band-A"), [minuteA])
        XCTAssertEqual(try db.stressMinutes(modelVersion: 2, from: minuteB.unix,
                                             through: minuteB.unix, deviceID: "band-B"), [minuteB])
        XCTAssertEqual(try db.stressMinuteCount(modelVersion: 2), 4)
    }

    func testBandLinkHydratesPersistedStressAndYieldsRecoveryWithoutStarvation() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bandlink-stress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = UserDefaults.standard
        let priorPreferred = defaults.object(forKey: "strap.band.preferred.id.v1")
        defer { defaults.set(priorPreferred, forKey: "strap.band.preferred.id.v1") }

        let band = BandLink(
            restoreIdentifier: nil,
            captureDirectory: dir.appendingPathComponent("captures", isDirectory: true),
            archiveURL: dir.appendingPathComponent("history.json")
        )
        let db = try HistoryDatabase(url: band.databaseURLForTesting)
        let now = Int(Date().timeIntervalSince1970)
        let bandA = "11111111-1111-1111-1111-111111111111"
        let bandB = "22222222-2222-2222-2222-222222222222"
        let minute = StressEngineV2.StressMinute(
            unix: now - 60,
            index: 1.55,
            unclampedScore: 1.55,
            method: .hrv,
            confidence: .high,
            source: .historical,
            rrBeats: 48,
            hr: 65,
            measuredDurationSeconds: 60,
            estimated: false,
            provenance: "test-hydrate"
        )
        let scopedOnly = StressEngineV2.StressMinute(
            unix: minute.unix, index: 2.15, unclampedScore: 2.15, method: .hrv,
            confidence: .high, source: .historical, rrBeats: 50, hr: 72,
            measuredDurationSeconds: 60, estimated: false, provenance: "legacy-scoped")
        try db.commitStressMinutes([scopedOnly], modelVersion: StressEngineV2.modelVersion, deviceID: bandA)
        try db.commitStressMinutes([minute], modelVersion: StressEngineV2.modelVersion)
        band.setPreferredBandIDForTesting(bandA)
        XCTAssertEqual(band.persistedStressMinutes, [minute])

        band.setPreferredBandIDForTesting(bandB)
        XCTAssertEqual(band.persistedStressMinutes, [minute])
        let relaunched = BandLink(
            restoreIdentifier: nil,
            captureDirectory: dir.appendingPathComponent("captures", isDirectory: true),
            archiveURL: dir.appendingPathComponent("history.json")
        )
        relaunched.setPreferredBandIDForTesting(bandB)
        XCTAssertEqual(relaunched.persistedStressMinutes, [minute])
        XCTAssertEqual(try db.stressMinutes(modelVersion: StressEngineV2.modelVersion, from: now - 120,
                                             through: now, deviceID: bandA), [scopedOnly])
        XCTAssertEqual(try db.stressMinuteCount(modelVersion: StressEngineV2.modelVersion, deviceID: bandB), 0)

        // When recovery hit the per-cycle foreground budget, recalculateRetainedMetrics
        // must proceed rather than bouncing indefinitely back to recoverSavedCaptures.
        band.setPreferredBandIDForTesting(bandA)
        band.historyForegroundDidBecomeActive()
        band.setHistorySamplesForTesting((0..<120).map { offset in
            V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(offset), unix: UInt32(now - 600 + offset), subsecQ15: 0),
                heartRate: 62,
                rrIntervalsMS: [offset.isMultiple(of: 2) ? 940 : 980],
                dynamicAccelG: 0.01,
                gravityXG: nil, gravityYG: nil, gravityZG: nil,
                stepCounter: nil, stepCadence: nil, activityClass: 0,
                skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
                sleepStateByte: nil, sleepState: nil,
                cardiacFlags: nil, hrQualityFlags: nil,
                spo2CandidateRaw: nil, spo2CandidatePct: nil,
                spo2CandidateKind: .absent,
                signalQualityLogVariance: nil, psnrB: nil, psnrA: nil,
                rrPaddingValid: true
            )
        })
        band.setConsecutiveForegroundRecoverySlicesForTesting(2, recoveryPending: true)
        band.recalculateRetainedMetrics()
        XCTAssertTrue(band.isAnalyzingHistory || band.summary != nil)
    }
}

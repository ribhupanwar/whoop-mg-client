import Foundation
import XCTest
@testable import Strap

final class DataRangeAndThroughputTests: XCTestCase {
    private let baseUnix = 1_780_000_000

    private func makePayload(
        rev: UInt8 = 1,
        rawOld: UInt32 = 10,
        readP: UInt32 = 20,
        writeP: UInt32 = 130,
        trimP: UInt32 = 100,
        wrapC: UInt32 = 0,
        totalP: UInt32 = 131072,
        usedRec: UInt32 = 5000,
        freeRec: UInt32 = 80000,
        oldestS: UInt32 = 1780000000,
        trimS: UInt32 = 1781000000,
        readS: UInt32 = 1782000000,
        newestS: UInt32 = 1786000000
    ) -> [UInt8] {
        var body = [UInt8]()
        body.append(rev)
        func appendU32(_ v: UInt32) {
            body.append(UInt8(v & 0xFF))
            body.append(UInt8((v >> 8) & 0xFF))
            body.append(UInt8((v >> 16) & 0xFF))
            body.append(UInt8((v >> 24) & 0xFF))
        }
        appendU32(rawOld)
        appendU32(readP)
        appendU32(writeP)
        appendU32(trimP)
        appendU32(wrapC)
        appendU32(totalP)
        appendU32(usedRec)
        appendU32(freeRec)
        appendU32(oldestS); appendU32(0)
        appendU32(trimS); appendU32(0)
        appendU32(readS); appendU32(0)
        appendU32(newestS); appendU32(0)
        return body
    }

    private func makeV18(unix: Int, hr: Int = 65) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix % 100_000), unix: UInt32(unix), subsecQ15: 0),
            heartRate: hr,
            rrIntervalsMS: [900],
            dynamicAccelG: 0.02,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: 100, stepCadence: nil, activityClass: 0,
            skinTempC: 34.0, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 0,
            cardiacFlags: nil, hrQualityFlags: 5,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
        )
    }

    // MARK: - 1. GET_DATA_RANGE Unknown Clocks, Invalid Geometry & Zero Backlog

    func testUnknownClockClearsStaleNewestHintAndRefusesEmptyDrainConfirmation() {
        let now = Date(timeIntervalSince1970: 1_786_000_120)
        XCTAssertTrue(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now,
            completed: true,
            persistClean: true,
            integrityClean: true,
            generationMatches: true,
            connectionMatches: true,
            clockRevisionMatches: true,
            authenticated: true,
            rangePreflightConfirmed: true,
            reportedPages: 0,
            reportedUsedRecords: 0,
            strapReportedNewestUnix: 1_786_000_000,
            durableFrontierUnix: 1_786_000_000
        ))

        // Pages behind == 0, yet usedRecords > 0 (records in active/wrapped page): NEVER confirm empty!
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now,
            completed: true,
            persistClean: true,
            integrityClean: true,
            generationMatches: true,
            connectionMatches: true,
            clockRevisionMatches: true,
            authenticated: true,
            rangePreflightConfirmed: true,
            reportedPages: 0,
            reportedUsedRecords: 42,
            strapReportedNewestUnix: 1_786_000_000,
            durableFrontierUnix: 1_786_000_000
        ))

        // Unknown strap clock clears newest hint and cannot confirm archive up-to-date
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now,
            completed: true,
            persistClean: true,
            integrityClean: true,
            generationMatches: true,
            connectionMatches: true,
            clockRevisionMatches: true,
            authenticated: true,
            rangePreflightConfirmed: true,
            reportedPages: 0,
            reportedUsedRecords: 0,
            strapReportedNewestUnix: nil,
            durableFrontierUnix: 1_786_000_000
        ))
    }

    func testBandLinkRejectsInvalidRingGeometryAndClearsStaleClockOnUnknownReply() throws {
        let band = BandLink(restoreIdentifier: nil)
        let seq1: UInt8 = 11
        let validBody = makePayload(writeP: 100, trimP: 100, totalP: 131072, usedRec: 0, newestS: 1_786_000_000)
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.armHistoryRangePreflightForTesting(sequence: seq1)
        band.feedHistoryCommandReplyForTesting([0x24, 0x01, BandCommand.getDataRange.rawValue, seq1, 0x01] + validBody)
        XCTAssertEqual(band.lastDataRangeResponse?.hasZeroBacklog, true)

        // Next reply on unknown clock (0xFFFFFFFF) must not crash and must increment RTC failures
        let seq2: UInt8 = 12
        let unknownClockBody = makePayload(writeP: 105, trimP: 100, totalP: 131072, usedRec: 120, newestS: 0xFFFFFFFF)
        band.armHistoryRangePreflightForTesting(sequence: seq2)
        band.feedHistoryCommandReplyForTesting([0x24, 0x01, BandCommand.getDataRange.rawValue, seq2, 0x01] + unknownClockBody)
        XCTAssertNil(band.lastDataRangeResponse?.newestUnix)
        XCTAssertFalse(band.fallbackDatingActive)

        // Invalid ring geometry (trim >= total) never triggers fallback dating or negative pages
        let seq3: UInt8 = 13
        let badGeom = makePayload(writeP: 10, trimP: 200, totalP: 100, usedRec: 500, newestS: 1_786_000_000)
        band.armHistoryRangePreflightForTesting(sequence: seq3)
        band.feedHistoryCommandReplyForTesting([0x24, 0x01, BandCommand.getDataRange.rawValue, seq3, 0x01] + badGeom)
        XCTAssertEqual(band.lastDataRangeResponse?.hasValidRingGeometry, false)
        XCTAssertNil(band.lastDataRangeResponse?.validatedPagesBehind)
        XCTAssertEqual(band.lastDataRangeResponse?.pagesBehind, 0)
        XCTAssertFalse(band.fallbackDatingActive)
    }

    // MARK: - 2. Safe Sync Throughput, Contiguous Frontier & Rollback Invariants

    func testHistoryDrainBufferO1EvictionPreservesAbsoluteOffsetsAcrossCompaction() {
        var buf = HistoryDrainBuffer<Int>(capacity: 2_048)
        for i in 0..<1_200 {
            XCTAssertTrue(buf.append(i))
        }
        XCTAssertEqual(buf.count, 1_200)
        XCTAssertEqual(buf.retainedCount, 1_200)

        // Partial evictions under threshold + across compaction threshold (512)
        XCTAssertTrue(buf.evictDurablePrefix(through: 300))
        XCTAssertEqual(buf.base, 300)
        XCTAssertEqual(buf.retainedCount, 900)
        XCTAssertEqual(buf.suffix(from: 895).prefix(3), [895, 896, 897])

        XCTAssertTrue(buf.evictDurablePrefix(through: 700))
        XCTAssertEqual(buf.base, 700)
        XCTAssertEqual(buf.retainedCount, 500)
        XCTAssertEqual(buf.suffix(from: 700).first, 700)
        XCTAssertEqual(buf.suffix(from: 700).last, 1_199)

        XCTAssertTrue(buf.evictDurablePrefix(through: 1_200))
        XCTAssertEqual(buf.base, 1_200)
        XCTAssertEqual(buf.retainedCount, 0)
        XCTAssertTrue(buf.suffix(from: 1_200).isEmpty)
    }

    func testContiguousFrontierOnlyAdvancesWithoutGapsAndRollsBackCleanlyOnSQLiteFailure() throws {
        var tracker = ContiguousDurablePrefixTracker()
        // Burst [32..<64] finishes first while [0..<32] is still writing: frontier stays at 0
        XCTAssertEqual(tracker.markCommitted(start: 32, end: 64), 0)
        // Burst [0..<32] commits -> frontier leaps cleanly to 64
        XCTAssertEqual(tracker.markCommitted(start: 0, end: 32), 64)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("strap-db-perf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        let db = try HistoryDatabase(url: url)

        let durability = try db.verifyWriterDurability()
        XCTAssertEqual(durability.journalMode, "wal")
        XCTAssertEqual(durability.synchronous, 2) // PRAGMA synchronous=FULL preserved

        let rows = (0..<1_024).map { makeV18(unix: baseUnix + $0, hr: 60 + ($0 % 40)) }
        let started = ProcessInfo.processInfo.systemUptime
        let inserted = try db.commit(rows, token: "token_batch_1")
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        XCTAssertEqual(inserted, 1_024)
        XCTAssertLessThan(elapsed, 10.0)
        XCTAssertTrue(HistoryDatabase.quickCheckIntegrity(at: url).ok)

        // Exact token + rollback invariant: verify failed transaction commits zero partial rows or tokens
        struct SimulatedFailure: Error {}
        let beforeCount = try db.historySampleCount()
        XCTAssertThrowsError(try db.restoreMissing(
            token: "failed-rollback-check",
            stream: { accept in try accept([makeV18(unix: baseUnix + 9_999, hr: 75)]) },
            liveRRStream: { accept in
                try accept([LiveRRRecord(
                    id: "rollback-rr", source: "synthetic", receivedAtUnix: Double(baseUnix + 9_999),
                    sample: LiveSample(unix: baseUnix + 9_999, heartRate: 75, rrIntervalsMS: [800])
                )])
            },
            accompanyingWrites: { throw SimulatedFailure() }
        ))
        XCTAssertEqual(try db.historySampleCount(), beforeCount, "SQLite rollback must leave zero partial rows")
        XCTAssertNil(try db.metadata("restore:failed-rollback-check"))
    }
}

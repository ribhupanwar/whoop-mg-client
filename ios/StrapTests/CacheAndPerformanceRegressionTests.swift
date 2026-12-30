import Foundation
import SQLite3
import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import Strap

private func cacheSample(_ unix: Int,
                         hr: Int = 60,
                         rr: [Int] = [900],
                         temp: Double? = 33.1,
                         motion: Double? = 0.02,
                         spo2Raw: Int? = 0x62,
                         nativeRespRate: Int? = nil,
                         statusWord2: Int? = nil,
                         rrDeclaredCount: Int? = nil,
                         rrInvalidSlotMask: Int? = nil,
                         auxiliaryDiagnostics: V18AuxiliaryDiagnostics? = nil) -> V18Sample {
    let oxygen = V18Decoder.spo2Candidate(raw: spo2Raw)
    return V18Sample(
        header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
        heartRate: hr,
        rrIntervalsMS: rr,
        dynamicAccelG: motion,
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
        spo2CandidateRaw: spo2Raw,
        spo2CandidatePct: oxygen.pct,
        spo2CandidateKind: oxygen.kind,
        signalQualityLogVariance: 0.1,
        psnrB: 12,
        psnrA: 14,
        rrPaddingValid: true,
        rrDeclaredCount: rrDeclaredCount,
        rrInvalidSlotMask: rrInvalidSlotMask,
        nativeRespRateRPM: nativeRespRate,
        heartRateAlt: nil,
        statusWord: nil,
        statusWord1: nil,
        statusWord2: statusWord2,
        auxiliaryDiagnostics: auxiliaryDiagnostics
    )
}

final class CacheAndPerformanceRegressionTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testDailyCheckpointBindsLegacyPrimaryClassificationToCapturedCalendar() throws {
        func calendar(_ id: String) throws -> Calendar {
            var result = Calendar(identifier: .gregorian)
            result.timeZone = try XCTUnwrap(TimeZone(identifier: id))
            return result
        }
        let grouping = try calendar("UTC")
        let india = try calendar("Asia/Kolkata")
        let california = try calendar("America/Los_Angeles")
        let aStart = 1_798_344_000 // Dec 27, 04:00 UTC
        let bStart = 1_798_387_200 // Dec 27, 16:00 UTC
        func session(start: Int, hours: Int, zone: String?) -> SleepSession {
            let end = start + hours * 3600
            return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
                startUnix: start, endUnix: end,
                staging: SleepStaging(segments: [SleepStageSegment(startUnix: start, endUnix: end, stage: .light)],
                    deepMinutes: 0, lightMinutes: Double(hours * 60), remMinutes: 0, wakeMinutes: 0,
                    epochs: hours * 120, hrCoverage: 1, reason: nil),
                heartRate: [], movementBouts: 0, isEdited: false,
                sourceEndUnix: end, bandSleepConfirmed: true, timezoneIdentifier: zone)
        }
        let rows = [cacheSample(aStart), cacheSample(bStart)]
        let recordedZones: [String?] = [nil, "invalid-recorded-zone", "UTC"]
        for (index, zone) in recordedZones.enumerated() {
            let sessions = [session(start: aStart, hours: 4, zone: zone),
                            session(start: bStart, hours: 6, zone: zone)]
            let url = directory.appendingPathComponent("classification-\(index).sqlite")
            func run(_ cache: HistoryAnalysisCache?, fallback: Calendar) -> ([DayMetrics], [Bool]) {
                var reused: [Bool] = []
                let days = DailyAnalysis.metrics(from: rows, sex: .male, maxHR: 180,
                    calendar: grouping, classificationCalendar: fallback, analyzedSleepSessions: sessions,
                    analysisCache: cache, progress: { _, _, hit in reused.append(hit) })
                return (days, reused)
            }
            let firstReference = run(nil, fallback: india).0
            let secondReference = run(nil, fallback: california).0
            XCTAssertEqual(firstReference.count, 1)
            XCTAssertEqual(secondReference.count, 1)
            if zone == "UTC" {
                XCTAssertEqual(firstReference, secondReference)
            } else {
                XCTAssertEqual(firstReference.first?.sleepStartUnix, bStart)
                XCTAssertEqual(secondReference.first?.sleepStartUnix, aStart)
            }
            let cache = try HistoryAnalysisCache(url: url)
            let first = run(cache, fallback: india)
            XCTAssertEqual(first.0, firstReference)
            XCTAssertEqual(first.1, [false])
            let repeated = run(cache, fallback: india)
            XCTAssertEqual(repeated.0, firstReference)
            XCTAssertEqual(repeated.1, [true])
            let changed = run(cache, fallback: california)
            XCTAssertEqual(changed.0, secondReference)
            XCTAssertEqual(changed.1, [zone == "UTC"])
            let reopened = run(try HistoryAnalysisCache(url: url), fallback: california)
            XCTAssertEqual(reopened.0, secondReference)
            XCTAssertEqual(reopened.1, [true])
        }
    }

    func testCanonicalHistoryAnalysisCacheInvalidatesOnAnySampleOrContextMutationAndServesL1Hits() throws {
        let dbURL = directory.appendingPathComponent("cache.sqlite")
        let cache = try HistoryAnalysisCache(url: dbURL, maxMemoryEntries: 8)
        let start = 1_800_000_000
        let period = SleepPeriod(startUnix: start, endUnix: start + 1800, quietFraction: 1.0, meanHR: 58, wakeEvents: 0)
        var samples = (0..<1801).map { cacheSample(start + $0) }

        let (first, firstHit) = cache.night(samples: samples, period: period, correctedTimes: nil, timezoneIdentifier: "America/Los_Angeles")
        XCTAssertFalse(firstHit)

        // Identical request hits in-memory L1 without SQLite roundtrip.
        let (second, secondHit) = cache.night(samples: samples, period: period, correctedTimes: nil, timezoneIdentifier: "America/Los_Angeles")
        XCTAssertTrue(secondHit)
        XCTAssertEqual(first.startUnix, second.startUnix)
        XCTAssertEqual(first.endUnix, second.endUnix)
        XCTAssertGreaterThanOrEqual(cache.telemetrySnapshot().l1Hits, 1)

        // Clear memory L1 and reopen DB -> hits persistent L2 SQLite checkpoint.
        cache.invalidateMemoryCache()
        let reopened = try HistoryAnalysisCache(url: dbURL, maxMemoryEntries: 8)
        let (_, l2Hit) = reopened.night(samples: samples, period: period, correctedTimes: nil, timezoneIdentifier: "America/Los_Angeles")
        XCTAssertTrue(l2Hit)
        XCTAssertEqual(reopened.telemetrySnapshot().l2Hits, 1)

        // Mutating timezone must invalidate checkpoint.
        let (_, tzHit) = reopened.night(samples: samples, period: period, correctedTimes: nil, timezoneIdentifier: "Asia/Kolkata")
        XCTAssertFalse(tzHit)

        // Mutating manual sleep correction must invalidate checkpoint.
        let (_, editHit) = reopened.night(samples: samples, period: period, correctedTimes: [start + 60, start + 1740], timezoneIdentifier: "America/Los_Angeles")
        XCTAssertFalse(editHit)

        // Mutating a single subtle sample field (statusWord2 / negative-zero boundary) must change canonical digest.
        let baseTicket = try XCTUnwrap(reopened.ticket(key: "k", samples: samples, context: "ctx"))
        samples[900] = cacheSample(start + 900, statusWord2: 0x3000)
        let mutatedTicket = try XCTUnwrap(reopened.ticket(key: "k", samples: samples, context: "ctx"))
        XCTAssertNotEqual(baseTicket.fingerprint, mutatedTicket.fingerprint)
    }

    func testHistoryCacheByteBudgetEvictsOnlyMemoryAndPreservesDiskCheckpoints() throws {
        let cache = try HistoryAnalysisCache(url: directory.appendingPathComponent("budget.sqlite"),
                                             maxMemoryEntries: 8, maxMemoryBytes: 200)
        let a = HistoryAnalysisCache.Ticket(key: "budget-a", fingerprint: "v1")
        let b = HistoryAnalysisCache.Ticket(key: "budget-b", fingerprint: "v1")
        let big = HistoryAnalysisCache.Ticket(key: "budget-big", fingerprint: "v1")
        let small = String(repeating: "a", count: 120)
        let large = String(repeating: "b", count: 512)

        cache.save(small, ticket: a)
        cache.save(small, ticket: b)
        XCTAssertEqual(cache.telemetrySnapshot().l1EntryCount, 1)
        XCTAssertLessThanOrEqual(cache.telemetrySnapshot().l1PayloadBytes, 200)
        XCTAssertEqual(cache.load(String.self, ticket: a), small)
        XCTAssertEqual(cache.telemetrySnapshot().l2Hits, 1)

        cache.save(large, ticket: big)
        XCTAssertLessThanOrEqual(cache.telemetrySnapshot().l1PayloadBytes, 200)
        XCTAssertEqual(cache.load(String.self, ticket: big), large)
        XCTAssertEqual(cache.telemetrySnapshot().l2Hits, 2)

        let revised = HistoryAnalysisCache.Ticket(key: a.key, fingerprint: "v2")
        cache.save(large, ticket: revised)
        XCTAssertEqual(cache.telemetrySnapshot().l1EntryCount, 0)
        XCTAssertEqual(cache.telemetrySnapshot().l1PayloadBytes, 0)
        XCTAssertNil(cache.load(String.self, ticket: a))
        XCTAssertEqual(cache.load(String.self, ticket: revised), large)
        cache.invalidateMemoryCache()
        XCTAssertEqual(cache.telemetrySnapshot().l1PayloadBytes, 0)
    }

    func testDurableCheckpointEncodesOnceAndIdenticalInputsReuseFingerprint() throws {
        final class Counter { var calls = 0 }
        struct Probe: Encodable {
            let counter: Counter
            func encode(to encoder: Encoder) throws {
                counter.calls += 1
                var container = encoder.singleValueContainer()
                try container.encode("checkpoint")
            }
        }
        let url = directory.appendingPathComponent("single-encoding.sqlite")
        let cache = try HistoryAnalysisCache(url: url)
        let samples = [cacheSample(1000), cacheSample(1001)]
        let first = try XCTUnwrap(cache.ticket(key: "day", samples: samples, context: "same"))
        let related = try XCTUnwrap(cache.pairedTicket(from: first, key: "incremental"))
        XCTAssertEqual(related, cache.ticket(key: "incremental", samples: samples, context: "same"))
        XCTAssertNil(cache.pairedTicket(from: nil, key: "incremental"))
        let counter = Counter()
        cache.save(Probe(counter: counter), ticket: first)
        XCTAssertEqual(counter.calls, 1)
        cache.invalidateMemoryCache()
        XCTAssertEqual(cache.load(String.self, ticket: first), "checkpoint")
        XCTAssertEqual(cache.telemetrySnapshot().l2Hits, 1)
        XCTAssertEqual(counter.calls, 1)
        let reopened = try HistoryAnalysisCache(url: url, maxMemoryBytes: 0)
        XCTAssertEqual(reopened.load(String.self, ticket: first), "checkpoint")
        XCTAssertEqual(reopened.telemetrySnapshot().l1PayloadBytes, 0)
    }

    func testMetricTimelineMemoizerReusesIdenticalQueriesAndInvalidatesImmediatelyOnAnyChange() {
        let memoizer = MetricTimelineMemoizer(maxEntries: 4)
        PerformanceProfiler.resetForTesting()

        let cal = Calendar(identifier: .gregorian)
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        let dayKey = JournalStore.dayKey(for: end, calendar: cal)
        var days = [
            DayMetrics(
                dateKey: dayKey,
                state: "sleep",
                restingHR: 52,
                lnRMSSD: 4.1,
                hrvWindowSeconds: 300,
                sleepHours: 7.5,
                sleepStartUnix: 1_799_960_000,
                sleepEndUnix: 1_799_987_000,
                strain: 11.4,
                steps: 6400
            )
        ]

        let a = memoizer.timeline(days: days, live: [], manual: [], caloriesByDay: [dayKey: 2100], ending: end, count: 7, sleepNeedHours: 8, imported: [:], calendar: cal)
        let b = memoizer.timeline(days: days, live: [], manual: [], caloriesByDay: [dayKey: 2100], ending: end, count: 7, sleepNeedHours: 8, imported: [:], calendar: cal)
        XCTAssertEqual(a.map(\.key), b.map(\.key))
        XCTAssertEqual(a.last?.recorded?.strain, b.last?.recorded?.strain)
        XCTAssertEqual(PerformanceProfiler.snapshot().timelineCacheMisses, 1)
        XCTAssertEqual(PerformanceProfiler.snapshot().timelineCacheHits, 1)

        // Mutate strain inside DayMetrics -> must recompute immediately (zero stale results).
        days[0] = DayMetrics(
            dateKey: dayKey,
            state: "sleep",
            restingHR: 52,
            lnRMSSD: 4.1,
            hrvWindowSeconds: 300,
            sleepHours: 7.5,
            sleepStartUnix: 1_799_960_000,
            sleepEndUnix: 1_799_987_000,
            strain: 14.2,
            steps: 6400
        )
        let c = memoizer.timeline(days: days, live: [], manual: [], caloriesByDay: [dayKey: 2100], ending: end, count: 7, sleepNeedHours: 8, imported: [:], calendar: cal)
        XCTAssertEqual(c.last?.recorded?.strain, 14.2)
        XCTAssertEqual(PerformanceProfiler.snapshot().timelineCacheMisses, 2)
    }

    func testHistoryAnalysisCacheBudgetEvictsLRUAndPreservesSQLiteResults() throws {
        let url = directory.appendingPathComponent("budget.sqlite")
        let cache = try HistoryAnalysisCache(url: url, maxMemoryBytes: 256)
        let value = String(repeating: "x", count: 100)
        let a = HistoryAnalysisCache.Ticket(key: "a", fingerprint: "v1")
        let b = HistoryAnalysisCache.Ticket(key: "b", fingerprint: "v1")
        let c = HistoryAnalysisCache.Ticket(key: "c", fingerprint: "v1")
        cache.save(value, ticket: a)
        cache.save(value, ticket: b)
        XCTAssertEqual(cache.load(String.self, ticket: a), value) // a is MRU
        cache.save(value, ticket: c)
        XCTAssertEqual(cache.telemetrySnapshot().l1EntryCount, 2)
        XCTAssertLessThanOrEqual(cache.telemetrySnapshot().l1PayloadBytes, 256)
        let before = cache.telemetrySnapshot()
        XCTAssertEqual(cache.load(String.self, ticket: b), value)
        XCTAssertEqual(cache.telemetrySnapshot().l2Hits, before.l2Hits + 1)
        cache.invalidateMemoryCache()
        XCTAssertEqual(cache.telemetrySnapshot().l1PayloadBytes, 0)
        let reopened = try HistoryAnalysisCache(url: url, maxMemoryBytes: 0)
        for ticket in [a, b, c] {
            XCTAssertEqual(reopened.load(String.self, ticket: ticket), value)
        }
        XCTAssertEqual(reopened.telemetrySnapshot().l1EntryCount, 0)
    }

    private final class CheckpointEncodingProbe: Codable {
        static var encodingCalls = 0
        let value: String
        init(_ value: String) { self.value = value }
        required init(from decoder: Decoder) throws {
            value = try decoder.singleValueContainer().decode(String.self)
        }
        func encode(to encoder: Encoder) throws {
            Self.encodingCalls += 1
            var container = encoder.singleValueContainer()
            try container.encode(value)
        }
    }

    func testCheckpointReceiptsReportActualL1L2MissAndNoTicket() throws {
        let url = directory.appendingPathComponent("receipt.sqlite")
        let cache = try HistoryAnalysisCache(url: url)
        let ticket = try XCTUnwrap(cache.ticket(key: "receipt", samples: [], context: "A"))
        let changed = try XCTUnwrap(cache.ticket(key: "receipt", samples: [], context: "B"))
        XCTAssertNotEqual(ticket.fingerprint, changed.fingerprint)
        XCTAssertEqual(cache.loadReportingOutcome([Int].self, ticket: nil).outcome, .noTicket)
        XCTAssertEqual(cache.save([1, 2], ticket: nil), .noTicket)
        XCTAssertEqual(cache.loadReportingOutcome([Int].self, ticket: ticket).outcome, .miss)
        XCTAssertEqual(cache.save([1, 2], ticket: ticket), .persisted)
        let cached = cache.loadReportingOutcome([Int].self, ticket: ticket)
        XCTAssertEqual(cached.value, [1, 2])
        XCTAssertEqual(cached.outcome, .l1)
        let reopened = try HistoryAnalysisCache(url: url)
        let saved = reopened.loadReportingOutcome([Int].self, ticket: ticket)
        XCTAssertEqual(saved.value, [1, 2])
        XCTAssertEqual(saved.outcome, .l2)
        XCTAssertEqual(reopened.loadReportingOutcome([Int].self, ticket: changed).outcome, .miss)
        XCTAssertEqual(cache.telemetrySnapshot().noTicketReads, 1)
        XCTAssertEqual(cache.telemetrySnapshot().noTicketWrites, 1)
        XCTAssertEqual(cache.telemetrySnapshot().persistedWrites, 1)
        XCTAssertEqual(cache.telemetrySnapshot().failedWrites, 0)
        XCTAssertEqual(reopened.telemetrySnapshot().l2Hits, 1)
    }

    func testCheckpointFailedSQLiteWriteDoesNotClaimDurability() throws {
        let url = directory.appendingPathComponent("failed-receipt.sqlite")
        let cache = try HistoryAnalysisCache(url: url)
        let ticket = try XCTUnwrap(cache.ticket(key: "receipt", samples: [], context: "A"))
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let db = try XCTUnwrap(connection)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TRIGGER reject_checkpoint BEFORE INSERT ON analysis_checkpoint
            BEGIN SELECT RAISE(ABORT, 'synthetic checkpoint failure'); END
            """, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(cache.save([3, 4], ticket: ticket), .failed)
        XCTAssertNotNil(cache.lastError)
        let computedOnly = cache.loadReportingOutcome([Int].self, ticket: ticket)
        // The existing reconstructible in-process value remains usable, not durable.
        XCTAssertEqual(computedOnly.value, [3, 4])
        XCTAssertEqual(computedOnly.outcome, .l1)
        let reopened = try HistoryAnalysisCache(url: url)
        XCTAssertEqual(reopened.loadReportingOutcome([Int].self, ticket: ticket).outcome, .miss)
        XCTAssertEqual(cache.telemetrySnapshot().persistedWrites, 0)
        XCTAssertEqual(cache.telemetrySnapshot().failedWrites, 1)
        XCTAssertEqual(sqlite3_exec(db, "DROP TRIGGER reject_checkpoint", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(cache.save([3, 4], ticket: ticket), .persisted)
        let retried = try HistoryAnalysisCache(url: url).loadReportingOutcome([Int].self, ticket: ticket)
        XCTAssertEqual(retried.value, [3, 4])
        XCTAssertEqual(retried.outcome, .l2)
        XCTAssertEqual(cache.telemetrySnapshot().persistedWrites, 1)
        XCTAssertEqual(cache.telemetrySnapshot().failedWrites, 1)
    }

    func testCheckpointDecodeMissDoesNotCountAsL1Hit() throws {
        let url = directory.appendingPathComponent("decode-receipt.sqlite")
        let cache = try HistoryAnalysisCache(url: url)
        let ticket = try XCTUnwrap(cache.ticket(key: "receipt", samples: [], context: "A"))
        XCTAssertEqual(cache.save("wrong type", ticket: ticket), .persisted)
        let invalid = cache.loadReportingOutcome(Int.self, ticket: ticket)
        XCTAssertNil(invalid.value)
        XCTAssertEqual(invalid.outcome, .miss)
        XCTAssertEqual(cache.telemetrySnapshot().l1Hits, 0)
        XCTAssertEqual(cache.telemetrySnapshot().l2Hits, 0)
        XCTAssertEqual(cache.telemetrySnapshot().misses, 1)
        XCTAssertEqual(cache.loadReportingOutcome(String.self, ticket: ticket).outcome, .l1)
    }

    func testDailyCheckpointDiagnosticsSeparateComputedFromDurableResults() throws {
        let url = directory.appendingPathComponent("daily-receipt.sqlite")
        let cache = try HistoryAnalysisCache(url: url)
        let rows = (0..<120).map { cacheSample(1_800_000_000 + $0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func run(_ cache: HistoryAnalysisCache?) -> ([DayMetrics], [String]) {
            var stages: [String] = []
            let days = DailyAnalysis.metrics(from: rows, sex: .unspecified, maxHR: 190,
                                             calendar: calendar, analyzedSleepSessions: [],
                                             analysisCache: cache,
                                             diagnostic: { _, stage, _ in stages.append(stage) })
            return (days, stages)
        }
        let uncached = run(nil)
        XCTAssertFalse(uncached.0.isEmpty)
        XCTAssertTrue(uncached.1.contains("checkpoint computed dayWrite=unavailable incrementalWrite=not_requested"))
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let db = try XCTUnwrap(connection)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TRIGGER reject_checkpoint BEFORE INSERT ON analysis_checkpoint
            BEGIN SELECT RAISE(ABORT, 'synthetic checkpoint failure'); END
            """, nil, nil, nil), SQLITE_OK)
        let failed = run(cache)
        XCTAssertEqual(failed.0, uncached.0)
        XCTAssertTrue(failed.1.contains("checkpoint computed dayWrite=failed incrementalWrite=failed"))
        XCTAssertEqual(cache.telemetrySnapshot().persistedWrites, 0)
        XCTAssertEqual(cache.telemetrySnapshot().failedWrites, 2)
        XCTAssertEqual(sqlite3_exec(db, "DROP TRIGGER reject_checkpoint", nil, nil, nil), SQLITE_OK)
        let retry = run(try HistoryAnalysisCache(url: url))
        XCTAssertEqual(retry.0, uncached.0)
        XCTAssertTrue(retry.1.contains("checkpoint computed dayWrite=persisted incrementalWrite=persisted"))
        let durable = run(try HistoryAnalysisCache(url: url))
        XCTAssertEqual(durable.0, uncached.0)
        XCTAssertTrue(durable.1.contains("cache hit dayRead=l2 incrementalRead=l2 incrementalWrite=not_requested"))
    }

    func testHistoryCheckpointEncodesOnceAndDiskHitReusesOriginalBytes() throws {
        let url = directory.appendingPathComponent("shared-checkpoint.sqlite")
        let ticket = HistoryAnalysisCache.Ticket(key: "shared", fingerprint: "v1")
        CheckpointEncodingProbe.encodingCalls = 0
        let cache = try HistoryAnalysisCache(url: url)
        cache.save(CheckpointEncodingProbe("value"), ticket: ticket)
        XCTAssertEqual(CheckpointEncodingProbe.encodingCalls, 1)
        XCTAssertEqual(cache.load(CheckpointEncodingProbe.self, ticket: ticket)?.value, "value")

        let reader = try HistoryDatabase(url: url, readOnly: true)
        XCTAssertEqual(try reader.cached(String.self, key: ticket.key, fingerprint: ticket.fingerprint), "value")
        let reopened = try HistoryAnalysisCache(url: url)
        XCTAssertEqual(reopened.load(CheckpointEncodingProbe.self, ticket: ticket)?.value, "value")
        XCTAssertEqual(reopened.telemetrySnapshot().l2Hits, 1)
        XCTAssertEqual(reopened.load(CheckpointEncodingProbe.self, ticket: ticket)?.value, "value")
        XCTAssertEqual(reopened.telemetrySnapshot().l1Hits, 1)
        XCTAssertEqual(CheckpointEncodingProbe.encodingCalls, 1)
    }

    func testOversizedHistoryCacheReplacementDoesNotPinOldPayload() throws {
        let url = directory.appendingPathComponent("oversized.sqlite")
        let cache = try HistoryAnalysisCache(url: url, maxMemoryBytes: 128)
        let old = HistoryAnalysisCache.Ticket(key: "day", fingerprint: "old")
        let new = HistoryAnalysisCache.Ticket(key: "day", fingerprint: "new")
        let large = String(repeating: "z", count: 4096)
        cache.save("old", ticket: old)
        XCTAssertGreaterThan(cache.telemetrySnapshot().l1PayloadBytes, 0)
        cache.save(large, ticket: new)
        XCTAssertEqual(cache.telemetrySnapshot().l1EntryCount, 0)
        XCTAssertEqual(cache.telemetrySnapshot().l1PayloadBytes, 0)
        XCTAssertNil(cache.load(String.self, ticket: old))
        XCTAssertEqual(cache.load(String.self, ticket: new), large)
        XCTAssertEqual(cache.telemetrySnapshot().l1PayloadBytes, 0)
        cache.save("small", ticket: new)
        cache.invalidateMemoryCache(forKey: new.key)
        XCTAssertEqual(cache.telemetrySnapshot().l1PayloadBytes, 0)
        XCTAssertEqual(cache.load(String.self, ticket: new), "small")
    }

    func testTimelineMultipleWindowsShareOneGenerationAndOldGenerationIsReleased() {
        let memo = MetricTimelineMemoizer()
        PerformanceProfiler.resetForTesting()
        let calendar = Calendar(identifier: .gregorian)
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        let day = JournalStore.dayKey(for: end, calendar: calendar)
        func query(_ strain: Double, count: Int) -> [MetricDay] {
            memo.timeline(days: [DayMetrics(dateKey: day, state: "awake",
                restingHR: 58, lnRMSSD: nil, hrvWindowSeconds: 0, sleepHours: 0,
                sleepStartUnix: nil, sleepEndUnix: nil, strain: strain, steps: 100)],
                live: [], manual: [], caloriesByDay: [:], ending: end,
                count: count, sleepNeedHours: 8, calendar: calendar)
        }
        _ = query(3, count: 7)
        _ = query(3, count: 30)
        _ = query(3, count: 7)
        XCTAssertEqual(PerformanceProfiler.snapshot().timelineCacheHits, 1)
        XCTAssertEqual(query(8, count: 7).last?.recorded?.strain, 8)
        let misses = PerformanceProfiler.snapshot().timelineCacheMisses
        XCTAssertEqual(query(3, count: 30).last?.recorded?.strain, 3)
        XCTAssertEqual(PerformanceProfiler.snapshot().timelineCacheMisses, misses + 1)
        memo.clear()
        _ = query(3, count: 30)
        XCTAssertEqual(PerformanceProfiler.snapshot().timelineCacheMisses, misses + 2)
    }

    #if canImport(UIKit)
    func testMemoryWarningReleasesDerivedCacheWithoutDeletingDiskCheckpoint() throws {
        let cache = try HistoryAnalysisCache(url: directory.appendingPathComponent("pressure.sqlite"))
        let ticket = HistoryAnalysisCache.Ticket(key: "day", fingerprint: "current")
        cache.save("durable", ticket: ticket)
        let memo = MetricTimelineMemoizer()
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        func query() {
            _ = memo.timeline(days: [], live: [], manual: [], caloriesByDay: [:],
                              ending: end, count: 7, sleepNeedHours: 8)
        }
        PerformanceProfiler.resetForTesting()
        query()
        query()
        XCTAssertEqual(PerformanceProfiler.snapshot().timelineCacheHits, 1)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(cache.telemetrySnapshot().l1PayloadBytes, 0)
        XCTAssertEqual(cache.load(String.self, ticket: ticket), "durable")
        XCTAssertEqual(cache.telemetrySnapshot().l2Hits, 1)
        query()
        XCTAssertEqual(PerformanceProfiler.snapshot().timelineCacheMisses, 2)
    }
    #endif

    func testBLEDiagnosticLogRotatesDualFilesWithoutTruncatingRecentLines() throws {
        let logURL = directory.appendingPathComponent("ble-test.log")
        let logger = BLEDiagnosticLog(url: logURL, maxBytes: 1_024)
        for idx in 0..<40 {
            logger.log("event-\(idx) \(String(repeating: "x", count: 48))")
        }
        logger.flushForTesting()

        let sizes = logger.fileSizes()
        XCTAssertGreaterThan(sizes.primaryBytes, 0)
        XCTAssertGreaterThan(sizes.backupBytes, 0)
        XCTAssertLessThanOrEqual(sizes.primaryBytes, 1_024)
        let primaryText = try String(contentsOf: logger.exportURL(), encoding: .utf8)
        XCTAssertTrue(primaryText.contains("event-39"))
    }

    func testDeferredBackupSkipsPreferenceMaterializationWhenDisabled() async throws {
        let suiteName = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.set(false, forKey: DailyLocalBackup.enabledKey)
        let triggered = await DailyLocalBackup.shared.runIfDueDeferred(now: Date(), defaults: defaults)
        XCTAssertFalse(triggered)
    }
}


extension CacheAndPerformanceRegressionTests {
    func testSlicedFingerprintAndPairedTicketPreserveExistingDigestAndNamespace() throws {
        let cache = try HistoryAnalysisCache(url: directory.appendingPathComponent("slice.sqlite"))
        let samples = (0..<700).map { cacheSample(1_800_000_000 + $0) }
        let slices = [samples[0..<300], samples[400..<700]]
        let copied = Array(samples[0..<300]) + Array(samples[400..<700])
        let old = try XCTUnwrap(cache.ticket(key: "daily", samples: copied, context: "unchanged"))
        let sliced = try XCTUnwrap(cache.ticket(key: "daily", sampleSlices: slices, context: "unchanged"))
        XCTAssertEqual(sliced, old)
        let beforePair = cache.telemetrySnapshot().fingerprintedSampleCount
        let paired = try XCTUnwrap(cache.pairedTicket(from: sliced, key: "incremental"))
        XCTAssertEqual(cache.telemetrySnapshot().fingerprintedSampleCount, beforePair)
        let oldPair = try XCTUnwrap(cache.ticket(key: "incremental", samples: copied, context: "unchanged"))
        XCTAssertEqual(paired, oldPair)
        XCTAssertNotEqual(paired.key, sliced.key)
        cache.save("day value", ticket: old)
        cache.save("feature value", ticket: paired)
        XCTAssertEqual(cache.load(String.self, ticket: sliced), "day value")
        XCTAssertEqual(cache.load(String.self, ticket: oldPair), "feature value")
        XCTAssertNotEqual(cache.ticket(key: "daily", sampleSlices: slices.reversed().map { $0 }, context: "unchanged"), sliced)
        var checks = 0
        let cancelled = cache.ticket(key: "daily", sampleSlices: slices, context: "unchanged", shouldContinue: {
            checks += 1
            return checks < 3
        })
        XCTAssertNil(cancelled)
        XCTAssertEqual(cache.load(String.self, ticket: sliced), "day value")
    }

    func testDayCheckpointSlicesMatchOldFilterAcrossOverlapsGapsAndReplaySeconds() {
        let base = 1_800_000_000
        let samples = (0..<50).flatMap { i in
            [cacheSample(base + i), cacheSample(base + i, hr: 61)]
        }
        func period(_ start: Int, _ end: Int) -> SleepPeriod {
            SleepPeriod(startUnix: base + start, endUnix: base + end,
                        quietFraction: 0.9, meanHR: 60, wakeEvents: 0)
        }
        let periods = [period(6, 12), period(10, 24), period(38, 41), period(41, 45)]
        let first = base + 20, last = base + 30
        let expected = samples.filter { row in
            (first <= row.unix && row.unix <= last)
                || periods.contains { $0.startUnix <= row.unix && row.unix <= $0.endUnix }
        }
        let slices = DailyAnalysis.dayCheckpointSlices(in: samples, first: first, last: last, periods: periods)
        XCTAssertEqual(slices.count, 2)
        XCTAssertEqual(slices.flatMap { $0 }, expected)
    }

    func testDayRangeENMOMatchesPriorWholeArchiveAccumulatorExactly() {
        let base = 1_800_000_000
        let samples = [
            cacheSample(base, motion: nil), cacheSample(base, motion: 0.02),
            cacheSample(base, motion: 0.08), cacheSample(base + 1, motion: -1),
            cacheSample(base + 2, motion: 0.001), cacheSample(base + 3, motion: 0.1),
            cacheSample(base + 3, motion: 0.002), cacheSample(base + 5, motion: 0.5),
            cacheSample(base + 10, motion: nil), cacheSample(base + 11, motion: 0.01)
        ]
        var original = IncrementalEnmoAccumulator()
        for sample in samples {
            if let acceleration = sample.dynamicAccelG {
                original.append(unix: sample.unix, enmoG: acceleration)
            }
        }
        for start in (base - 1)...(base + 12) {
            for end in (base - 1)...(base + 12) {
                let expected = original.summary(from: start, through: end)
                let actual = DailyAnalysis.checkpointEnmoSummary(in: samples, from: start, through: end)
                XCTAssertEqual(actual.count, expected.count)
                XCTAssertEqual(actual.meanEnmoG?.bitPattern, expected.meanEnmoG?.bitPattern)
                XCTAssertEqual(actual.immobileFraction?.bitPattern, expected.immobileFraction?.bitPattern)
            }
        }
    }

    func testIncrementalDayAppendReusesUntouchedDayAndHashesEachDependencyOnlyOnce() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let base = 1_800_000_000
        let first = (0..<360).map { cacheSample(base + $0) }
        let second = (0..<360).map { cacheSample(base + 86_400 + $0) }
        let rows = first + second
        let url = directory.appendingPathComponent("incremental-days.sqlite")
        let cache = try HistoryAnalysisCache(url: url)
        var built = 0
        let initial = DailyAnalysis.metrics(from: rows, sex: .male, maxHR: 180, calendar: calendar,
            analyzedSleepSessions: [], analysisCache: cache, checkpointObserver: { _, reused in
                if !reused { built += 1 }
            })
        XCTAssertEqual(initial.count, 2)
        XCTAssertEqual(built, 2)
        XCTAssertEqual(cache.telemetrySnapshot().fingerprintedSampleCount, UInt64(rows.count))

        // Reopen to prove the reused day was durable, not just an L1 hit.
        let reopened = try HistoryAnalysisCache(url: url)
        let appended = rows + [cacheSample(base + 86_400 + 360, hr: 70)]
        var reusedKeys: [String] = []
        var rebuiltKeys: [String] = []
        let incremental = DailyAnalysis.metrics(from: appended, sex: .male, maxHR: 180, calendar: calendar,
            analyzedSleepSessions: [], analysisCache: reopened, checkpointObserver: { checkpoint, reused in
                if reused { reusedKeys.append(checkpoint.dateKey) }
                else { rebuiltKeys.append(checkpoint.dateKey) }
            })
        let baseline = DailyAnalysis.metrics(from: appended, sex: .male, maxHR: 180, calendar: calendar,
            analyzedSleepSessions: [])
        XCTAssertEqual(incremental, baseline)
        XCTAssertEqual(reusedKeys, [initial[0].dateKey])
        XCTAssertEqual(rebuiltKeys, [initial[1].dateKey])
        XCTAssertEqual(reopened.telemetrySnapshot().fingerprintedSampleCount, UInt64(appended.count))
    }

    func testExactDetectorCheckpointRejectsChangedRowsAndCalendarAndReusesDurableResult() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let base = 1_800_000_000
        var samples = (0..<600).map { cacheSample(base + $0, hr: 75, motion: 0.2) }
        samples += (600..<4500).map { cacheSample(base + $0, hr: 55, motion: 0.01) }
        let url = directory.appendingPathComponent("sleep-detector.sqlite")
        let reference = SleepDetect.detect(samples, calendar: calendar)
        let cache = try HistoryAnalysisCache(url: url)
        let fresh = cache.sleepPeriods(samples: samples, calendar: calendar)
        XCTAssertFalse(fresh.reused)
        XCTAssertEqual(fresh.periods, reference)
        let reopened = try HistoryAnalysisCache(url: url)
        var reusedTrace = false
        let hit = reopened.sleepPeriods(samples: samples, calendar: calendar, traceSink: { trace in
            reusedTrace = trace["gate"] as? String == "exactWindowCheckpoint"
        })
        XCTAssertTrue(hit.reused)
        XCTAssertTrue(reusedTrace)
        XCTAssertEqual(hit.periods, reference)
        samples[0] = cacheSample(base, hr: 76, motion: 0.2)
        let cancelled = reopened.sleepPeriods(samples: samples, calendar: calendar, shouldContinue: { false })
        XCTAssertFalse(cancelled.reused)
        let changed = reopened.sleepPeriods(samples: samples, calendar: calendar)
        XCTAssertFalse(changed.reused)
        XCTAssertEqual(changed.periods, SleepDetect.detect(samples, calendar: calendar))
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        XCTAssertFalse(reopened.sleepPeriods(samples: samples, calendar: calendar).reused)
    }

    func testExactCaptureWindowPhasesPreserveFullSummaryAcrossReopenAndInteriorRestore() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let base = 1_800_000_000
        let rows = (0..<720).filter { $0 != 310 }.map {
            cacheSample(base + $0, hr: 58 + $0 % 4, rr: [970 + $0 % 37], motion: 0.02)
        }
        let archive = directory.appendingPathComponent("summary-cache.sqlite")
        let db = try HistoryDatabase(url: archive)
        _ = try db.commit(rows, token: "first")
        let hydrated = try db.recentSamples()
        let expected = CaptureSummary.make(samples: hydrated, sex: .male, maxHR: 180,
            sleepCalendar: calendar, deferStressV2: true, deferStressWindows: true)
        let cache = try HistoryAnalysisCache(url: archive)
        let fresh = CaptureSummary.make(samples: hydrated, sex: .male, maxHR: 180,
            analysisCache: cache, sleepCalendar: calendar, deferStressV2: true, deferStressWindows: true)
        XCTAssertEqual(fresh, expected)
        // New allocation-only phase keys share the detector digest. Short
        // fixture has no qualifying night to introduce another fingerprint.
        XCTAssertTrue(fresh.sleepPeriods.isEmpty)
        XCTAssertEqual(cache.telemetrySnapshot().fingerprintedSampleCount, UInt64(hydrated.count))
        let reopened = try HistoryAnalysisCache(url: archive, maxMemoryBytes: 0)
        let replayed = CaptureSummary.make(samples: hydrated, sex: .male, maxHR: 180,
            analysisCache: reopened, sleepCalendar: calendar, deferStressV2: true, deferStressWindows: true)
        XCTAssertEqual(replayed, expected)
        XCTAssertEqual(reopened.telemetrySnapshot().fingerprintedSampleCount, UInt64(hydrated.count))
        let revision = SleepUpgradeReconciliation.BuildStamp.current().buildRevision.utf8
        let verified = revision.count == 40 && revision.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
        XCTAssertEqual(reopened.telemetrySnapshot().l2Hits, verified ? 6 : 1)
        // A backup can restore a missing interior second without advancing
        // the tail. Same tail is not an equivalence proof.
        try db.restoreMissing([cacheSample(base + 310, hr: 85, rr: [650], motion: 0.17)],
                              token: "interior", accompanyingWrites: {})
        let changed = try db.recentSamples()
        XCTAssertEqual(changed.last?.unix, hydrated.last?.unix)
        XCTAssertEqual(changed.count, hydrated.count + 1)
        let restoredCache = try HistoryAnalysisCache(url: archive, maxMemoryBytes: 0)
        let restored = CaptureSummary.make(samples: changed, sex: .male, maxHR: 180,
            analysisCache: restoredCache, sleepCalendar: calendar, deferStressV2: true, deferStressWindows: true)
        let uncached = CaptureSummary.make(samples: changed, sex: .male, maxHR: 180,
            sleepCalendar: calendar, deferStressV2: true, deferStressWindows: true)
        XCTAssertEqual(restored, uncached)
        XCTAssertEqual(restoredCache.telemetrySnapshot().l2Hits, 0)
        XCTAssertEqual(restoredCache.telemetrySnapshot().fingerprintedSampleCount, UInt64(changed.count))
    }

    func testExactCaptureWindowQualificationCancellationAndDurableUnavailable() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let base = 1_800_000_000
        let rows = (0..<120).map { cacheSample(base + $0, hr: 0, rr: [], motion: nil) }
        let archive = directory.appendingPathComponent("window-phase-cache.sqlite")
        let build = SleepUpgradeReconciliation.BuildStamp(buildRevision: String(repeating: "a", count: 40),
            bundleVersion: "1", sleepAlgorithmVersion: SleepSession.algorithmVersion,
            historyCacheRecipe: HistoryAnalysisCache.recipe)
        let cache = try HistoryAnalysisCache(url: archive)
        let checkpoint = cache.exactWindowCheckpoint(samples: rows, calendar: calendar, build: build)
        var runs = 0
        let missing: Double?? = cache.captureWindowValue(.restingHR, checkpoint: checkpoint,
                                                        shouldContinue: { true }) {
            runs += 1
            return Hrv.restingHeartRate(rows)
        }
        guard case .some(nil) = missing else { return XCTFail("Completed unavailable must not be a miss") }
        XCTAssertEqual(runs, 1)
        var continueWork = true
        let cancelled: RespRate? = cache.captureWindowValue(.respiration, checkpoint: checkpoint,
                                                           shouldContinue: { continueWork }) {
            continueWork = false
            return Respiration.estimate(rows)
        }
        XCTAssertNil(cancelled)
        XCTAssertEqual(cache.telemetrySnapshot().persistedWrites, 1)
        let reopened = try HistoryAnalysisCache(url: archive, maxMemoryBytes: 0)
        let same = reopened.exactWindowCheckpoint(samples: rows, calendar: calendar, build: build)
        let cached: Double?? = reopened.captureWindowValue(.restingHR, checkpoint: same,
                                                         shouldContinue: { true }) {
            runs += 1
            return 999
        }
        guard case .some(nil) = cached else { return XCTFail("Unavailable result must be reusable") }
        XCTAssertEqual(runs, 1)
        let resumed: RespRate? = reopened.captureWindowValue(.respiration, checkpoint: same,
                                                           shouldContinue: { true }) {
            runs += 1
            return Respiration.estimate(rows)
        }
        XCTAssertEqual(resumed, Respiration.estimate(rows))
        XCTAssertEqual(runs, 2)
        XCTAssertEqual(reopened.telemetrySnapshot().l2Hits, 1)
        XCTAssertEqual(reopened.telemetrySnapshot().fingerprintedSampleCount, UInt64(rows.count))

        let changedBuild = SleepUpgradeReconciliation.BuildStamp(buildRevision: String(repeating: "b", count: 40),
            bundleVersion: "1", sleepAlgorithmVersion: SleepSession.algorithmVersion,
            historyCacheRecipe: HistoryAnalysisCache.recipe)
        let next = reopened.exactWindowCheckpoint(samples: rows, calendar: calendar, build: changedBuild)
        let invalidated: Double?? = reopened.captureWindowValue(.restingHR, checkpoint: next,
                                                              shouldContinue: { true }) { runs += 1; return nil }
        guard case .some(nil) = invalidated else { return XCTFail("Changed build must compute") }
        XCTAssertEqual(runs, 3)
        let unknown = SleepUpgradeReconciliation.BuildStamp(buildRevision: "local",
            bundleVersion: "1", sleepAlgorithmVersion: SleepSession.algorithmVersion,
            historyCacheRecipe: HistoryAnalysisCache.recipe)
        let local = reopened.exactWindowCheckpoint(samples: rows, calendar: calendar, build: unknown)
        for _ in 0..<2 {
            let fresh: Double?? = reopened.captureWindowValue(.restingHR, checkpoint: local,
                                                             shouldContinue: { true }) { runs += 1; return nil }
            guard case .some(nil) = fresh else { return XCTFail("Unknown build must still compute") }
        }
        XCTAssertEqual(runs, 5)

        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let changedCalendar = reopened.exactWindowCheckpoint(samples: rows, calendar: calendar, build: changedBuild)
        let _: Double?? = reopened.captureWindowValue(.restingHR, checkpoint: changedCalendar,
                                                     shouldContinue: { true }) { runs += 1; return nil }
        let reordered = reopened.exactWindowCheckpoint(samples: Array(rows.reversed()), calendar: calendar, build: changedBuild)
        let _: Double?? = reopened.captureWindowValue(.restingHR, checkpoint: reordered,
                                                     shouldContinue: { true }) { runs += 1; return nil }
        XCTAssertEqual(runs, 7)
        // Cancelled fingerprint cannot admit a reusable value.
        let cancelledWindow = reopened.exactWindowCheckpoint(samples: rows, calendar: calendar,
                                                              build: changedBuild, shouldContinue: { false })
        let _: Double?? = reopened.captureWindowValue(.restingHR, checkpoint: cancelledWindow,
                                                      shouldContinue: { true }) { runs += 1; return nil }
        XCTAssertEqual(runs, 8)
    }

    func testCaptureWindowReceiptRejectsValidJSONCorruptionAndWrongScopeBeforeCacheHit() throws {
        struct DetectorContext: Codable {
            let build: SleepUpgradeReconciliation.BuildStamp
            let onsetRecipe: Int
            let calendar: Calendar
            let operatingSystem: String
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let base = 1_800_000_000
        let rows = (0..<720).map { cacheSample(base + $0, hr: 60) }
        let changed = (0..<720).map { cacheSample(base + $0, hr: 80) }
        let build = SleepUpgradeReconciliation.BuildStamp(buildRevision: String(repeating: "a", count: 40),
            bundleVersion: "1", sleepAlgorithmVersion: SleepSession.algorithmVersion,
            historyCacheRecipe: HistoryAnalysisCache.recipe)
        let context = DetectorContext(build: build, onsetRecipe: SleepDetect.onsetRecipe,
            calendar: calendar, operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString)
        let url = directory.appendingPathComponent("sealed-window.sqlite")
        let db = try HistoryDatabase(url: url)
        let cache = try HistoryAnalysisCache(url: url)
        func metricTicket(_ rows: [V18Sample], key: String) throws -> HistoryAnalysisCache.Ticket {
            let detector = cache.ticket(key: "sleep-detector-exact-window-v1", samples: rows, context: context)
            return try XCTUnwrap(cache.pairedTicket(from: detector, key: "capture-window-metric-v1:\(key)"))
        }
        let originalTicket = try metricTicket(rows, key: "restingHR")
        let changedTicket = try metricTicket(changed, key: "restingHR")
        let window = cache.exactWindowCheckpoint(samples: rows, calendar: calendar, build: build)
        let initial: Double?? = cache.captureWindowValue(.restingHR, checkpoint: window, shouldContinue: { true }) {
            Hrv.restingHeartRate(rows)
        }
        XCTAssertEqual(initial, .some(.some(60)))
        let sealed = try XCTUnwrap(db.cachedPayload(key: originalTicket.key, fingerprint: originalTicket.fingerprint))
        let reopened = try HistoryAnalysisCache(url: url, maxMemoryBytes: 0)
        let warm = reopened.exactWindowCheckpoint(samples: rows, calendar: calendar, build: build)
        let reused: Double?? = reopened.captureWindowValue(.restingHR, checkpoint: warm, shouldContinue: { true }) {
            XCTFail("A valid seal must be reusable after reopen")
            return nil
        }
        XCTAssertEqual(reused, initial)
        XCTAssertEqual(reopened.telemetrySnapshot().l2Hits, 1)

        func refuses(_ data: Data, ticket: HistoryAnalysisCache.Ticket,
                     rows: [V18Sample], expected: Double) throws {
            try db.cacheEncoded(data, key: ticket.key, fingerprint: ticket.fingerprint)
            let cold = try HistoryAnalysisCache(url: url, maxMemoryBytes: 0)
            let cp = cold.exactWindowCheckpoint(samples: rows, calendar: calendar, build: build)
            var recomputed = 0
            let actual: Double?? = cold.captureWindowValue(.restingHR, checkpoint: cp, shouldContinue: { true }) {
                recomputed += 1
                return Hrv.restingHeartRate(rows)
            }
            XCTAssertEqual(actual, .some(.some(expected)))
            XCTAssertEqual(recomputed, 1)
            XCTAssertEqual(cold.telemetrySnapshot().l1Hits, 0)
            XCTAssertEqual(cold.telemetrySnapshot().l2Hits, 0)
            XCTAssertEqual(cold.telemetrySnapshot().persistedWrites, 1)
        }

        // Valid JSON of the correct scalar type is not proof of integrity.
        var tampered = try XCTUnwrap(JSONSerialization.jsonObject(with: sealed) as? [String: Any])
        tampered["payload"] = Data("{\"value\":90}".utf8).base64EncodedString()
        try refuses(JSONSerialization.data(withJSONObject: tampered), ticket: originalTicket, rows: rows, expected: 60)
        // Old unsealed rows cannot accidentally become trusted checkpoints.
        try refuses(Data("{\"value\":90}".utf8), ticket: originalTicket, rows: rows, expected: 60)

        // A correctly sealed payload from another metric or another exact raw
        // fingerprint cannot substitute for this result.
        let stepsTicket = try metricTicket(rows, key: "steps")
        let _: Int?? = cache.captureWindowValue(.steps, checkpoint: window, shouldContinue: { true }) { 90 }
        let otherMetric = try XCTUnwrap(db.cachedPayload(key: stepsTicket.key, fingerprint: stepsTicket.fingerprint))
        try refuses(otherMetric, ticket: originalTicket, rows: rows, expected: 60)
        try refuses(sealed, ticket: changedTicket, rows: changed, expected: 80)

        // An invalid L1 decoded object must not count as a hit either; the
        // ordinary load fallback tries disk and then recomputes exact results.
        struct LegacyValue: Codable { let value: Double }
        let memory = try HistoryAnalysisCache(url: url)
        memory.save(LegacyValue(value: 90), ticket: originalTicket)
        let cp = memory.exactWindowCheckpoint(samples: rows, calendar: calendar, build: build)
        let recomputed: Double?? = memory.captureWindowValue(.restingHR, checkpoint: cp, shouldContinue: { true }) {
            Hrv.restingHeartRate(rows)
        }
        XCTAssertEqual(recomputed, initial)
        XCTAssertEqual(memory.telemetrySnapshot().l1Hits, 0)
        XCTAssertEqual(memory.telemetrySnapshot().l2Hits, 0)
    }

    func testDeferredLegacyStressPassDoesNotChangeOtherSummaryFields() {
        let base = 1_800_000_000
        let rows = (0..<360).map { cacheSample(base + $0, hr: 75, motion: 0.2) }
        var expected = CaptureSummary.make(samples: rows, sex: .male, maxHR: 180, deferStressV2: true)
        expected.awakeStress = nil
        expected.outsideWorkoutStress = nil
        expected.stressSeries = nil
        let deferred = CaptureSummary.make(samples: rows, sex: .male, maxHR: 180,
            deferStressV2: true, deferStressWindows: true)
        XCTAssertEqual(deferred, expected)
    }

    func testCache01FingerprintCoversAuxiliaryDiagnosticsAndRRSlotMetadata() throws {
        XCTAssertGreaterThanOrEqual(HistoryAnalysisCache.recipe, 7)
        let dbURL = directory.appendingPathComponent("aux-cache.sqlite")
        let cache = try HistoryAnalysisCache(url: dbURL, maxMemoryEntries: 8)
        let start = 1_800_000_000
        let period = SleepPeriod(startUnix: start, endUnix: start + 1800, quietFraction: 1.0, meanHR: 58, wakeEvents: 0)

        var raw1 = [UInt8](repeating: 0, count: 112)
        raw1[0] = 0x2F
        raw1[1] = 18
        raw1[56] = 0x00
        raw1[97] = 0x10
        let auxBase = try XCTUnwrap(V18AuxiliaryDiagnostics(inner: raw1))

        var raw56 = raw1
        raw56[56] = 0x10
        let aux56 = try XCTUnwrap(V18AuxiliaryDiagnostics(inner: raw56))

        var raw97 = raw1
        raw97[97] = 0x40
        let aux97 = try XCTUnwrap(V18AuxiliaryDiagnostics(inner: raw97))

        let nilSamples = (0..<1801).map { cacheSample(start + $0) }
        var presentSamples = nilSamples
        presentSamples[10] = cacheSample(start + 10, auxiliaryDiagnostics: auxBase)
        var mutated56 = nilSamples
        mutated56[10] = cacheSample(start + 10, auxiliaryDiagnostics: aux56)
        var mutated97 = nilSamples
        mutated97[10] = cacheSample(start + 10, auxiliaryDiagnostics: aux97)
        var mutatedMask = nilSamples
        mutatedMask[10] = cacheSample(start + 10, rrDeclaredCount: 3, rrInvalidSlotMask: 0b010)

        let tNil = try XCTUnwrap(cache.ticket(key: "day", samples: nilSamples, context: "ctx"))
        let tPresent = try XCTUnwrap(cache.ticket(key: "day", samples: presentSamples, context: "ctx"))
        let t56 = try XCTUnwrap(cache.ticket(key: "day", samples: mutated56, context: "ctx"))
        let t97 = try XCTUnwrap(cache.ticket(key: "day", samples: mutated97, context: "ctx"))
        let tMask = try XCTUnwrap(cache.ticket(key: "day", samples: mutatedMask, context: "ctx"))

        XCTAssertNotEqual(tNil.fingerprint, tPresent.fingerprint)
        XCTAssertNotEqual(tPresent.fingerprint, t56.fingerprint)
        XCTAssertNotEqual(tPresent.fingerprint, t97.fingerprint)
        XCTAssertNotEqual(tNil.fingerprint, tMask.fingerprint)

        // End-to-end cache invalidation across reopen when only auxiliary byte 56 or 97 changes.
        _ = cache.night(samples: presentSamples, period: period, correctedTimes: nil, timezoneIdentifier: "UTC")
        let reopened = try HistoryAnalysisCache(url: dbURL, maxMemoryEntries: 8)
        XCTAssertTrue(reopened.night(samples: presentSamples, period: period, correctedTimes: nil, timezoneIdentifier: "UTC").1)
        XCTAssertFalse(reopened.night(samples: mutated56, period: period, correctedTimes: nil, timezoneIdentifier: "UTC").1)
        XCTAssertFalse(reopened.night(samples: mutated97, period: period, correctedTimes: nil, timezoneIdentifier: "UTC").1)
    }
}

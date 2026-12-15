import Foundation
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
                         statusWord2: Int? = nil) -> V18Sample {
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
        nativeRespRateRPM: nativeRespRate,
        heartRateAlt: nil,
        statusWord: nil,
        statusWord1: nil,
        statusWord2: statusWord2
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
                restingHR: 58, lnRMSSD: nil, hrvWindowSeconds: 0, sleepHours: nil,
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

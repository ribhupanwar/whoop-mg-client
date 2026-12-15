import Foundation
import XCTest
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
        let related = try XCTUnwrap(HistoryAnalysisCache.ticketForIdenticalInputs(first, key: "incremental"))
        XCTAssertEqual(related, cache.ticket(key: "incremental", samples: samples, context: "same"))
        XCTAssertNil(HistoryAnalysisCache.ticketForIdenticalInputs(nil, key: "incremental"))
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

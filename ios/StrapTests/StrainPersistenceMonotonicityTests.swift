import XCTest
@testable import Strap

final class StrainPersistenceMonotonicityTests: XCTestCase {

    private func makeDay(
        dateKey: String = "2026-12-08",
        strain: Double?,
        zoneSeconds: [Int]? = nil,
        zoneStart: Int? = nil,
        zoneEnd: Int? = nil,
        restingHR: Double? = 65.0
    ) -> DayMetrics {
        DayMetrics(
            dateKey: dateKey,
            state: "sleep",
            restingHR: restingHR,
            lnRMSSD: log(48.0),
            hrvWindowSeconds: 600,
            sleepHours: 7.0,
            sleepStartUnix: 1_796_662_596,
            sleepEndUnix: 1_796_691_557,
            strain: strain,
            steps: 5000,
            sleepDurationReliable: true,
            respiratoryRate: 18.8,
            zoneSeconds: zoneSeconds,
            zoneCoverageStartUnix: zoneStart,
            zoneCoverageEndUnix: zoneEnd
        )
    }

    func testLegacyRowWithoutZoneCoverageNeverLosesStrainToPartialSyncTail() {
        // Legacy row has 11.7 strain but no zoneCoverageStartUnix/EndUnix metadata.
        let previous = makeDay(strain: 11.7, zoneSeconds: nil, zoneStart: nil, zoneEnd: nil)
        // A rolling-window edge tail arrives with 0.4 strain.
        let partialTail = makeDay(strain: 0.4, zoneSeconds: [600, 0, 0, 0, 0], zoneStart: 1_796_700_000, zoneEnd: 1_796_701_200)

        let merged = DailyAnalysis.mergeDay(previous: previous, fresh: partialTail, replacesSleep: false)
        XCTAssertEqual(merged.strain ?? 0, 11.7, accuracy: 0.001,
                       "A partial sync tail must never overwrite a legacy row's higher daily strain downward")
    }

    func testCanonicalRecomputationDoesNotUseIncompleteSleepRHRWithoutAwakeReference() {
        var previous = makeDay(strain: 7.2, zoneSeconds: [600, 0, 0, 0, 0],
                               zoneStart: 1_796_700_000, zoneEnd: 1_796_700_600)
        var fresh = makeDay(strain: nil)
        previous.sleepDurationReliable = false
        fresh.sleepDurationReliable = false
        var queried = false
        let result = DailyAnalysis.reconcilingCanonicalStrain(
            [fresh], against: [previous], sleepSessions: [], maxHR: 185
        ) { _, _ in
            queried = true
            return []
        }
        XCTAssertFalse(queried, "Unqualified anchors must stop canonical recomputation")
        XCTAssertEqual(result, [fresh])
    }

    func testPartialSyncWithHigherStrainAdvancesMonotonically() {
        let previous = makeDay(strain: 4.2, zoneSeconds: [3600, 600, 0, 0, 0], zoneStart: 1_796_695_000, zoneEnd: 1_796_710_000)
        // Fresh sync covers afternoon workout (higher strain 12.6, different start)
        let fresh = makeDay(strain: 12.6, zoneSeconds: [1800, 1800, 1200, 600, 0], zoneStart: 1_796_720_000, zoneEnd: 1_796_745_000)

        let merged = DailyAnalysis.mergeDay(previous: previous, fresh: fresh, replacesSleep: false)
        XCTAssertEqual(merged.strain ?? 0, 12.6, accuracy: 0.001)
    }

    func testAuthoritativeFullDaySupersetRecomputationCanReplacePreviousStrain() {
        let previous = makeDay(strain: 12.0, zoneSeconds: [3600, 600, 0, 0, 0], zoneStart: 1_796_695_000, zoneEnd: 1_796_740_000)
        let freshFull = makeDay(strain: 10.5, zoneSeconds: [7200, 1200, 300, 0, 0], zoneStart: 1_796_691_600, zoneEnd: 1_796_750_000)

        XCTAssertFalse(DailyAnalysis.requiresCanonicalStrainRecomputation(previous: previous, fresh: freshFull))
        let merged = DailyAnalysis.mergeDay(previous: previous, fresh: freshFull, replacesSleep: false)
        XCTAssertEqual(merged.strain ?? 0, 10.5, accuracy: 0.001,
                       "An authoritative full-day superset recomputation may update daily strain")
    }

    func testDisjointPartialWindowsFlagCanonicalRecomputationAndAccumulateWithoutDoubleCounting() throws {
        let baseUnix = 1_796_700_000
        func makeHR(_ unix: Int, bpm: Int) -> V18Sample {
            V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
                heartRate: bpm, rrIntervalsMS: [], dynamicAccelG: 0.05,
                gravityXG: nil, gravityYG: nil, gravityZG: nil,
                stepCounter: nil, stepCadence: nil, activityClass: 0,
                skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
                sleepStateByte: nil, sleepState: 0, cardiacFlags: nil, hrQualityFlags: nil,
                spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
                signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
            )
        }
        // Morning workout (30 min @ 145 bpm) + disjoint afternoon workout (30 min @ 145 bpm)
        let morning = (0..<1800).map { makeHR(baseUnix + $0, bpm: 145) }
        let afternoon = (0..<1800).map { makeHR(baseUnix + 18_000 + $0, bpm: 145) }

        let prevDay = makeDay(strain: 8.0, zoneSeconds: [0, 0, 1800, 0, 0],
                              zoneStart: baseUnix, zoneEnd: baseUnix + 1800)
        let freshDay = makeDay(strain: 8.0, zoneSeconds: [0, 0, 1800, 0, 0],
                               zoneStart: baseUnix + 18_000, zoneEnd: baseUnix + 19_800)
        XCTAssertTrue(DailyAnalysis.requiresCanonicalStrainRecomputation(previous: prevDay, fresh: freshDay))

        let sMorning = try XCTUnwrap(DailyAnalysis.canonicalDayStrain(from: morning, excludingSleep: [], restingHR: 60, maxHR: 185))
        let sAfternoon = try XCTUnwrap(DailyAnalysis.canonicalDayStrain(from: afternoon, excludingSleep: [], restingHR: 60, maxHR: 185))
        // Canonical union must exceed max(morning, afternoon)
        let sCombined = try XCTUnwrap(DailyAnalysis.canonicalDayStrain(from: morning + afternoon, excludingSleep: [], restingHR: 60, maxHR: 185))
        XCTAssertGreaterThan(sCombined, max(sMorning, sAfternoon),
                             "Canonical deduplicated union must accumulate disjoint partial-sync windows")
        // Duplicate packets must never inflate strain
        let sDuplicated = try XCTUnwrap(DailyAnalysis.canonicalDayStrain(from: morning + morning + afternoon, excludingSleep: [], restingHR: 60, maxHR: 185))
        XCTAssertEqual(sDuplicated, sCombined, accuracy: 1e-6)

        // End-to-end DailyAnalysis.reconcilingCanonicalStrain integration test
        let calendar = Calendar(identifier: .gregorian)
        let dayDate = Date(timeIntervalSince1970: TimeInterval(baseUnix))
        let dayKey = JournalStore.dayKey(for: dayDate, calendar: calendar)
        let prevWithKey = DayMetrics(
            dateKey: dayKey, state: "sleep", restingHR: 60, lnRMSSD: log(48.0),
            hrvWindowSeconds: 600, sleepHours: 7.0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: sMorning, steps: 2000, sleepDurationReliable: true,
            zoneSeconds: [0, 0, 1800, 0, 0],
            zoneCoverageStartUnix: baseUnix, zoneCoverageEndUnix: baseUnix + 1800
        )
        let freshWithKey = DayMetrics(
            dateKey: dayKey, state: "sleep", restingHR: 60, lnRMSSD: log(48.0),
            hrvWindowSeconds: 600, sleepHours: 7.0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: sAfternoon, steps: 2500, sleepDurationReliable: true,
            zoneSeconds: [0, 0, 1800, 0, 0],
            zoneCoverageStartUnix: baseUnix + 18_000, zoneCoverageEndUnix: baseUnix + 19_800
        )
        let reconciled = DailyAnalysis.reconcilingCanonicalStrain(
            [freshWithKey],
            against: [prevWithKey],
            sleepSessions: [],
            maxHR: 185,
            calendar: calendar
        ) { _, _ in morning + afternoon }
        XCTAssertEqual(reconciled.first?.strain ?? 0, sCombined, accuracy: 1e-6)

        // Identical short archive, changed prior score. The cached fallback
        // must not replay a decision made against a different saved day.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = try HistoryAnalysisCache(url: url)
        let partial = (0..<300).map { makeHR(baseUnix + $0, bpm: 60) }
        for score in [4.1, 3.6, 4.1] {
            let prior = makeDay(dateKey: dayKey, strain: score)
            let replay = DailyAnalysis.reconcileCanonicalStrain([freshWithKey], against: [prior],
                sleepSessions: [], maxHR: 185, calendar: calendar, analysisCache: cache) { _, _ in partial }
            XCTAssertTrue(replay.authoritativeKeys.isEmpty)
            XCTAssertEqual(replay.days.first?.strain, score)
        }
    }
}

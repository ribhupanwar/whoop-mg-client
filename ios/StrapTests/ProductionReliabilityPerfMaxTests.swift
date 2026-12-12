import XCTest
@testable import Strap

final class ProductionReliabilityPerfMaxTests: XCTestCase {

    private func makeSample(_ unix: Int, hr: Int = 62, accel: Double = 0.01, rr: [Int] = [960]) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
            heartRate: hr,
            rrIntervalsMS: rr,
            dynamicAccelG: accel,
            gravityXG: 0,
            gravityYG: 0,
            gravityZG: 1,
            stepCounter: nil,
            stepCadence: nil,
            activityClass: 0,
            skinTempC: nil,
            tempAux1C: nil,
            tempAux2C: nil,
            sleepStateByte: nil,
            sleepState: accel <= 0.08 ? 2 : 0,
            cardiacFlags: nil,
            hrQualityFlags: nil,
            spo2CandidateRaw: nil,
            spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil,
            psnrB: nil,
            psnrA: nil
        )
    }

    // MARK: - Priority 1A: SpO2 V2-to-V3 Migration & Provenance Preservation

    func testOxygenV2ProvenanceIsAcceptedWithoutRelabelingAsV3() {
        var rowV2 = DayMetrics(
            dateKey: "2026-12-01", state: "sleep", restingHR: 64, lnRMSSD: log(45.0),
            hrvWindowSeconds: 600, sleepHours: 7.0, sleepStartUnix: 1000, sleepEndUnix: 26_200,
            strain: 8.0, steps: 6000, sleepDurationReliable: true,
            oxygenCandidatePct: 95.0,
            oxygenCandidateRecipe: OxygenHighSignalEvidence.recipeV2
        )
        XCTAssertEqual(rowV2.qualifiedOxygenCandidate, 95.0)
        rowV2.removeStaleOxygenCandidate()
        XCTAssertEqual(rowV2.oxygenCandidateRecipe, OxygenHighSignalEvidence.recipeV2)

        // Fresh partial pass without oxygen must preserve V2 pct AND original V2 recipe.
        let freshWithoutO2 = DayMetrics(
            dateKey: "2026-12-01", state: "sleep", restingHR: 64, lnRMSSD: log(45.0),
            hrvWindowSeconds: 600, sleepHours: 7.0, sleepStartUnix: 1000, sleepEndUnix: 26_200,
            strain: 8.0, steps: 6000, sleepDurationReliable: true,
            oxygenCandidatePct: nil,
            oxygenCandidateRecipe: nil
        )
        let merged = DailyAnalysis.mergeDay(previous: rowV2, fresh: freshWithoutO2, replacesSleep: true,
                                          oxygenCoverageIsComplete: false)
        XCTAssertEqual(merged.oxygenCandidatePct, 95.0)
        XCTAssertEqual(merged.oxygenCandidateRecipe, OxygenHighSignalEvidence.recipeV2)

        // The status-aware recipe identifier must match #591 exactly.
        XCTAssertEqual(OxygenHighSignalEvidence.recipeV3,
                       "v18-byte74-low-motion-psnr-a-burst-median-status-v3")
        var rowV3 = rowV2
        rowV3.oxygenCandidateRecipe = OxygenHighSignalEvidence.recipeV3
        XCTAssertEqual(rowV3.qualifiedOxygenCandidate, 95.0)
        let refreshed = DailyAnalysis.mergeDay(previous: rowV2, fresh: rowV3,
                                              replacesSleep: true, oxygenCoverageIsComplete: true)
        XCTAssertEqual(refreshed.oxygenCandidateRecipe, OxygenHighSignalEvidence.recipeV3)

        // Unqualified/unknown recipe is stripped.
        var bad = rowV2
        bad.oxygenCandidateRecipe = "unverified-v1"
        XCTAssertNil(bad.qualifiedOxygenCandidate)
        bad.removeStaleOxygenCandidate()
        XCTAssertNil(bad.oxygenCandidatePct)
        XCTAssertNil(bad.oxygenCandidateRecipe)
    }

    // MARK: - Priority 1B: Beyond-72h Sleep Repair & Manual Edit Preservation

    func testReconcilingHistoricalBrokenSleepRepairsZeroAndTruncatedRowsBeyond72hAndPreservesEdits() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 5 * 3600 + 1800)!

        // Build a synthetic 7h overnight sleep on 2026-12-04 (wake at 06:59 IST)
        let wakeComps = DateComponents(year: 2026, month: 12, day: 4, hour: 7, minute: 0)
        let wakeDate = try XCTUnwrap(calendar.date(from: wakeComps))
        let wakeUnix = Int(wakeDate.timeIntervalSince1970)
        let sleepStartUnix = wakeUnix - 7 * 3600

        var samples: [V18Sample] = []
        // Active daytime context before sleep so activeMedian > restingHR + 5
        for u in (sleepStartUnix - 3600)..<sleepStartUnix {
            samples.append(makeSample(u, hr: 88, accel: 0.25))
        }
        for u in sleepStartUnix..<wakeUnix {
            samples.append(makeSample(u, hr: 60, accel: 0.01))
        }
        for u in wakeUnix..<(wakeUnix + 3600) {
            samples.append(makeSample(u, hr: 86, accel: 0.25))
        }

        let brokenZero = DayMetrics(
            dateKey: "2026-12-04", state: "sleep", restingHR: 60, lnRMSSD: log(48.0),
            hrvWindowSeconds: 600, sleepHours: 0.0, sleepStartUnix: sleepStartUnix, sleepEndUnix: wakeUnix - 1,
            strain: 0.0, steps: 0, sleepDurationReliable: false
        )
        let truncated = DayMetrics(
            dateKey: "2026-12-03", state: "sleep", restingHR: 60, lnRMSSD: log(48.0),
            hrvWindowSeconds: 600, sleepHours: 1.27, sleepStartUnix: sleepStartUnix - 86_400, sleepEndUnix: wakeUnix - 86_400,
            strain: 0.2, steps: 0, sleepDurationReliable: true
        )

        // Unedited broken row is repaired; manual SleepCorrectionStore entry prevents overwrite of truncated row.
        let overrides: [String: [Int]] = [
            String(truncated.sleepStartUnix!): [truncated.sleepStartUnix!, truncated.sleepEndUnix!]
        ]
        let repaired = DailyAnalysis.reconcilingHistoricalBrokenSleep(
            [brokenZero, truncated],
            excludingDateKeys: ["2026-12-10", "2026-12-11", "2026-12-12"],
            sleepCorrections: overrides,
            sex: .male,
            maxHR: 185,
            calendar: calendar
        ) { qStart, qEnd in
            samples.filter { $0.unix >= qStart && $0.unix <= qEnd }
        }

        XCTAssertEqual(repaired.map(\.dateKey), ["2026-12-04"])
        XCTAssertEqual(repaired.first?.sleepDurationReliable, true)
        XCTAssertGreaterThan(repaired.first?.sleepHours ?? 0, 6.0)
    }

    // MARK: - Priority 1C: Authoritative Downward Canonical Strain Correction

    func testCanonicalStrainPermitsAuthoritativeDownwardCorrectionAndMergeDaySupersetUpdates() throws {
        let baseUnix = 1_796_700_000
        let calendar = Calendar(identifier: .gregorian)
        let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: TimeInterval(baseUnix)), calendar: calendar)

        // 1 hour of awake moderate exercise (strain < inflated 15.0)
        let awakeExercise = (0..<3600).map { makeSample(baseUnix + $0, hr: 135, accel: 0.20, rr: []) }
        let expected = try XCTUnwrap(DailyAnalysis.canonicalDayStrain(from: awakeExercise, excludingSleep: [], restingHR: 60, maxHR: 185))
        XCTAssertLessThan(expected, 15.0)

        let inflatedPrev = DayMetrics(
            dateKey: key, state: "sleep", restingHR: 60, lnRMSSD: log(48.0),
            hrvWindowSeconds: 600, sleepHours: 7.0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 15.0, steps: 2000, sleepDurationReliable: true,
            zoneSeconds: nil, zoneCoverageStartUnix: nil, zoneCoverageEndUnix: nil
        )
        let partialFresh = DayMetrics(
            dateKey: key, state: "sleep", restingHR: 60, lnRMSSD: log(48.0),
            hrvWindowSeconds: 600, sleepHours: 7.0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 2.0, steps: 2000, sleepDurationReliable: true,
            zoneSeconds: [1800, 0, 0, 0, 0], zoneCoverageStartUnix: baseUnix, zoneCoverageEndUnix: baseUnix + 1800
        )

        let reconciled = DailyAnalysis.reconcilingCanonicalStrain(
            [partialFresh],
            against: [inflatedPrev],
            sleepSessions: [],
            maxHR: 185,
            calendar: calendar
        ) { _, _ in awakeExercise }

        XCTAssertEqual(reconciled.first?.strain ?? 0, expected, accuracy: 1e-6,
                       "Authoritative full-day canonical strain must be permitted to correct inflated strain downward")
    }

    // MARK: - Priority 2: HistoryAnalysisCache Numerical Equivalence

    func testIncrementalCacheHitMatchesFullUncachedRecomputationExactly() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("cache.sqlite")
        let cache = try HistoryAnalysisCache(url: dbURL)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = 1_796_000_000
        let samples = (0..<7200).map { offset in
            makeSample(start + offset, hr: offset < 3600 ? 60 : 120, accel: offset < 3600 ? 0.01 : 0.25)
        }

        let uncached = DailyAnalysis.metrics(from: samples, sex: .male, maxHR: 185, calendar: calendar)
        // Cold pass populates cache; warm pass hits L1/L2 cache.
        let coldCached = DailyAnalysis.metrics(from: samples, sex: .male, maxHR: 185, calendar: calendar, analysisCache: cache)
        let warmCached = DailyAnalysis.metrics(from: samples, sex: .male, maxHR: 185, calendar: calendar, analysisCache: cache)

        XCTAssertEqual(uncached, coldCached)
        XCTAssertEqual(uncached, warmCached)
        XCTAssertGreaterThan(cache.telemetrySnapshot().l1Hits, 0)
    }
}

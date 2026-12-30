import XCTest
import SQLite3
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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let baseUnix = 1_796_688_000 // 2026-12-07 00:00:00 UTC
        let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: TimeInterval(baseUnix)), calendar: calendar)

        // 12 hours (43,200s) of sufficient full-day awake moderate activity (strain < inflated 15.0).
        let fullDayAwake = (0..<(12 * 3600)).map { makeSample(baseUnix + $0, hr: 100, accel: 0.15, rr: []) }
        let expected = try XCTUnwrap(DailyAnalysis.canonicalDayStrain(from: fullDayAwake, excludingSleep: [], restingHR: 60, maxHR: 185))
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

        let reconciled = DailyAnalysis.reconcileCanonicalStrain(
            [partialFresh],
            against: [inflatedPrev],
            sleepSessions: [],
            maxHR: 185,
            calendar: calendar
        ) { _, _ in fullDayAwake }

        XCTAssertTrue(reconciled.authoritativeKeys.contains(key))
        let corrected = try XCTUnwrap(reconciled.days.first)
        XCTAssertEqual(corrected.strain ?? 0, expected, accuracy: 1e-6,
                       "Authoritative full-day canonical strain must be permitted to correct inflated strain downward")

        // Authoritative canonical strain must survive the final mergeDay persistence step.
        let nonAuthoritativeMerge = DailyAnalysis.mergeDay(
            previous: inflatedPrev,
            fresh: corrected,
            replacesSleep: false
        )
        XCTAssertEqual(nonAuthoritativeMerge.strain ?? 0, 15.0, accuracy: 1e-6,
                       "Without canonical authority, legacy nil coverage falls back to max(previous, fresh)")

        let authoritativeMerge = DailyAnalysis.mergeDay(
            previous: inflatedPrev,
            fresh: corrected,
            replacesSleep: false,
            canonicalStrainIsAuthoritative: reconciled.authoritativeKeys.contains(key)
        )
        XCTAssertEqual(authoritativeMerge.strain ?? 0, expected, accuracy: 1e-6,
                       "Downward canonical strain correction must survive final mergeDay persistence")
    }

    func testPartialHistoryCannotAuthorizeDownwardStrainCorrection() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let baseUnix = 1_796_688_000
        let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: TimeInterval(baseUnix)), calendar: calendar)

        // Only 1 hour (3,600s) of partial morning samples: insufficient to reduce valid 15.0 Strain.
        let partialSamples = (0..<3600).map { makeSample(baseUnix + $0, hr: 110, accel: 0.15, rr: []) }
        let legacyHigh = DayMetrics(
            dateKey: key, state: "sleep", restingHR: 60, lnRMSSD: log(48.0),
            hrvWindowSeconds: 600, sleepHours: 7.0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 15.0, steps: 2000, sleepDurationReliable: true,
            zoneSeconds: nil, zoneCoverageStartUnix: nil, zoneCoverageEndUnix: nil
        )
        let boundedHigh = DayMetrics(
            dateKey: key, state: "sleep", restingHR: 60, lnRMSSD: log(48.0),
            hrvWindowSeconds: 600, sleepHours: 7.0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 15.0, steps: 2000, sleepDurationReliable: true,
            zoneSeconds: [28_800, 0, 0, 0, 0],
            zoneCoverageStartUnix: baseUnix, zoneCoverageEndUnix: baseUnix + 28_800
        )
        let partialFresh = DayMetrics(
            dateKey: key, state: "sleep", restingHR: 60, lnRMSSD: log(48.0),
            hrvWindowSeconds: 600, sleepHours: 7.0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 1.5, steps: 2000, sleepDurationReliable: true,
            zoneSeconds: [3600, 0, 0, 0, 0],
            zoneCoverageStartUnix: baseUnix, zoneCoverageEndUnix: baseUnix + 3600
        )

        for prev in [legacyHigh, boundedHigh] {
            let reconciled = DailyAnalysis.reconcileCanonicalStrain(
                [partialFresh],
                against: [prev],
                sleepSessions: [],
                maxHR: 185,
                calendar: calendar
            ) { _, _ in partialSamples }
            XCTAssertFalse(reconciled.authoritativeKeys.contains(key))
            let day = try XCTUnwrap(reconciled.days.first)
            XCTAssertEqual(day.strain ?? 0, 15.0, accuracy: 1e-6)
            let merged = DailyAnalysis.mergeDay(
                previous: prev,
                fresh: day,
                replacesSleep: false,
                canonicalStrainIsAuthoritative: reconciled.authoritativeKeys.contains(key)
            )
            XCTAssertEqual(merged.strain ?? 0, 15.0, accuracy: 1e-6)
        }
    }

    func testHistoricalSleepRepairUpdatesCanonicalSessionsAndRejectsSparseArchives() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let baseUnix = 1_796_256_000
        let awakeBefore = (0..<7200).map { makeSample(baseUnix + $0, hr: 80, accel: 0.12, rr: []) }
        let sleepStartUnix = baseUnix + 7200
        // Production HRV gates stay untouched: a window needs RMSSD > 0 and its valid R-R sum may
        // not exceed 1.05x the covered wall time. A constant 1100 ms train fails both (zero
        // successive differences, and 1.1 s of beats per 1 s record), so Recovery was legitimately
        // unavailable. Use a deterministic, physiologically plausible varying R-R series instead
        // (mean ~997 ms, successive differences <= 65 ms, well inside the 20% NN deviation gate).
        let nightlyRR = [960, 1010, 985, 1035, 1000, 970, 1025]
        let fullSleep = (0..<(7 * 3600)).map { offset in
            makeSample(sleepStartUnix + offset, hr: 52 + (offset % 3), accel: 0.008,
                       rr: [nightlyRR[offset % nightlyRR.count]])
        }
        let wakeUnix = sleepStartUnix + 7 * 3600
        let awakeAfter = (0..<7200).map { makeSample(wakeUnix + $0, hr: 82, accel: 0.14, rr: []) }
        let completeSamples = awakeBefore + fullSleep + awakeAfter

        let dayKey = JournalStore.dayKey(for: Date(timeIntervalSince1970: TimeInterval(wakeUnix - 1)), calendar: calendar)
        let brokenZero = DayMetrics(
            dateKey: dayKey, state: "sleep", restingHR: 60, lnRMSSD: log(48.0),
            hrvWindowSeconds: 600, sleepHours: 0.0, sleepStartUnix: sleepStartUnix, sleepEndUnix: wakeUnix - 1,
            strain: 0.0, steps: 0, sleepDurationReliable: false
        )
        // Broken row originally persisted as "awake" with zero hours must NOT be skipped;
        // chart-only "whoop-imported" overlay must never be overwritten.
        let brokenAwakeZero = DayMetrics(
            dateKey: dayKey, state: "awake", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0.0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 2.0, steps: 0, sleepDurationReliable: false
        )
        let importedOverlay = DayMetrics(
            dateKey: dayKey, state: "whoop-imported", restingHR: 60, lnRMSSD: log(48.0),
            hrvWindowSeconds: 0, sleepHours: 0.0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 4.0, steps: nil, sleepDurationReliable: false
        )

        // Sparse archive with a 2-hour interior hole must be rejected even when endpoints exist.
        let sparseSamples = completeSamples.filter { $0.unix < sleepStartUnix + 3600 || $0.unix >= sleepStartUnix + 3 * 3600 }
        let sparseResult = DailyAnalysis.reconcileHistoricalBrokenSleep(
            [brokenZero],
            excludingDateKeys: [],
            sleepCorrections: [:],
            sex: .male,
            maxHR: 185,
            calendar: calendar
        ) { qStart, qEnd in
            sparseSamples.filter { $0.unix >= qStart && $0.unix <= qEnd }
        }
        XCTAssertTrue(sparseResult.days.isEmpty)
        XCTAssertTrue(sparseResult.sessions.isEmpty)

        let importedSkipped = DailyAnalysis.reconcileHistoricalBrokenSleep(
            [importedOverlay],
            excludingDateKeys: [],
            sleepCorrections: [:],
            sex: .male,
            maxHR: 185,
            calendar: calendar
        ) { qStart, qEnd in
            completeSamples.filter { $0.unix >= qStart && $0.unix <= qEnd }
        }
        XCTAssertTrue(importedSkipped.days.isEmpty)

        // Complete dense archive repairs BOTH DayMetrics (including zero-hour "awake" broken rows)
        // and canonical SleepSession, caches the result in HistoryAnalysisCache, and stays identical
        // across simulated app restart & IPA upgrade.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = try HistoryAnalysisCache(url: dir.appendingPathComponent("repair-cache.sqlite"))

        let cold = DailyAnalysis.reconcileHistoricalBrokenSleep(
            [brokenAwakeZero],
            excludingDateKeys: [],
            sleepCorrections: [:],
            sex: .male,
            maxHR: 185,
            calendar: calendar,
            analysisCache: cache
        ) { qStart, qEnd in
            completeSamples.filter { $0.unix >= qStart && $0.unix <= qEnd }
        }
        let warm = DailyAnalysis.reconcileHistoricalBrokenSleep(
            [brokenAwakeZero],
            excludingDateKeys: [],
            sleepCorrections: [:],
            sex: .male,
            maxHR: 185,
            calendar: calendar,
            analysisCache: cache
        ) { qStart, qEnd in
            completeSamples.filter { $0.unix >= qStart && $0.unix <= qEnd }
        }

        XCTAssertEqual(cold.days.map(\.dateKey), [dayKey])
        XCTAssertEqual(cold.sessions.count, 1)
        let repairedDay = try XCTUnwrap(cold.days.first)
        let repairedSession = try XCTUnwrap(cold.sessions.first)
        // Fail here, not in the Recovery assertions, if the repaired night loses qualified HRV/RHR.
        let repairedLnRMSSD = try XCTUnwrap(repairedDay.lnRMSSD, "repaired night must carry qualified HRV")
        XCTAssertTrue(repairedLnRMSSD.isFinite)
        XCTAssertNotNil(repairedDay.restingHR, "repaired night must carry resting HR")
        XCTAssertEqual(repairedSession.startUnix, repairedDay.sleepStartUnix)
        XCTAssertEqual(repairedSession.endUnix, repairedDay.sleepEndUnix.map { $0 + 1 })
        XCTAssertEqual(warm.days, cold.days)
        XCTAssertEqual(warm.sessions, cold.sessions)
        XCTAssertGreaterThan(cache.telemetrySnapshot().l1Hits, 0)

        // Simulated restart + IPA upgrade with only trailing >72h samples available:
        let baseline = Baseline(lnRMSSDMean: log(45.0), lnRMSSDSD: 0.15, rhrMean: 60.0, rhrSD: 3.0, days: 10)
        let recoveryBeforeRestart = Recovery.score(
            lnRMSSD: repairedDay.lnRMSSD, rhr: repairedDay.restingHR,
            sleepHours: repairedDay.sleepHours, sleepNeedHours: 8.0, baseline: baseline
        )
        var summary = CaptureSummary.make(samples: completeSamples, sex: .male, maxHR: 185, sleepCalendar: calendar)
        summary.sleepSessions = [repairedSession]
        let saved = SavedBandMetrics(days: [repairedDay], summary: summary, sleepAnalysis: nil, estimatedSleepPerformance: nil)
        let encoded = try JSONEncoder().encode(saved)
        let restored = try JSONDecoder().decode(SavedBandMetrics.self, from: encoded)
        let restoredDay = try XCTUnwrap(restored.days.first)

        // Simulate IPA upgrade with only newer samples outside the repaired night's coverage.
        let laterUnix = wakeUnix + 4 * 86_400
        let retainedSessions = SleepSession.retainingUncovered(
            previous: restored.summary?.sleepSessions ?? [],
            fresh: [],
            coverageStart: laterUnix,
            coverageEnd: laterUnix + 3600,
            upgradeReconcile: true
        )
        XCTAssertEqual(retainedSessions, [repairedSession])
        let recoveryAfterUpgrade = Recovery.score(
            lnRMSSD: restoredDay.lnRMSSD, rhr: restoredDay.restingHR,
            sleepHours: restoredDay.sleepHours, sleepNeedHours: 8.0, baseline: baseline
        )
        XCTAssertEqual(recoveryBeforeRestart.score, recoveryAfterUpgrade.score)
        XCTAssertNotNil(recoveryAfterUpgrade.score)
    }

    func testHistoricalRepairCheckpointInvalidatesSavedCorrectionAndCompleteEnvironment() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let base = 1_796_256_000
        let sleepStart = base + 7200
        let wake = sleepStart + 7 * 3600
        let rr = [960, 1010, 985, 1035, 1000, 970, 1025]
        let before = (0..<7200).map { makeSample(base + $0, hr: 80, accel: 0.12, rr: []) }
        let night = (0..<(7 * 3600)).map { index in
            makeSample(sleepStart + index, hr: 52 + index % 3, accel: 0.008, rr: [rr[index % rr.count]])
        }
        let after = (0..<7200).map { makeSample(wake + $0, hr: 82, accel: 0.14, rr: []) }
        let rows = before + night + after
        let wakeDate = Date(timeIntervalSince1970: Double(wake - 1))
        let key = JournalStore.dayKey(for: wakeDate, calendar: calendar)
        let previous = DayMetrics(dateKey: key, state: "awake", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 2, steps: 0, sleepDurationReliable: false)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("historical-repair-correction.sqlite")
        let database = try HistoryDatabase(url: url)
        func run(_ overrides: [String: [Int]], _ cache: HistoryAnalysisCache?,
                 calendar: Calendar) -> DailyAnalysis.HistoricalSleepRepairResult {
            DailyAnalysis.reconcileHistoricalBrokenSleep([previous], excludingDateKeys: [],
                sleepCorrections: overrides, sex: .male, maxHR: 185, calendar: calendar,
                analysisCache: cache) { lower, upper in
                    rows.filter { lower <= $0.unix && $0.unix <= upper }
                }
        }
        let unedited = run([:], nil, calendar: calendar)
        let actual = try XCTUnwrap(unedited.sessions.first)
        XCTAssertEqual(unedited.days.count, 1)
        XCTAssertFalse(actual.isEdited)
        let edits = [String(actual.sourceStartUnix): [actual.startUnix + 300, actual.endUnix - 300]]
        let updated = [String(actual.sourceStartUnix): [actual.startUnix + 600, actual.endUnix - 600]]
        let editedReference = run(edits, nil, calendar: calendar)
        let updatedReference = run(updated, nil, calendar: calendar)
        XCTAssertTrue(editedReference.days.isEmpty)
        XCTAssertTrue(editedReference.sessions.isEmpty)
        XCTAssertEqual(updatedReference.days, editedReference.days)
        XCTAssertEqual(updatedReference.sessions, editedReference.sessions)

        struct Payload: Codable {
            let day: DayMetrics?
            let session: SleepSession?
        }
        struct LegacyContext: Codable {
            var sleepRepairRecipe = 1
            let dateKey: String
            let previous: DayMetrics
            let sex: Sex
            let maxHR: Double?
            let calendar: String
            let zone: String
        }
        struct CurrentContext: Codable {
            var sleepRepairRecipe = 3
            let dateKey: String
            let previous: DayMetrics
            let sex: Sex
            let maxHR: Double?
            let sleepCorrections: [String: [Int]]
            let calendar: Calendar
            let currentCalendar: Calendar
            let build: SleepUpgradeReconciliation.BuildStamp
            let operatingSystem: String
            let onsetRecipe: Int
            let respirationRecipe: Int
            let temperaturePersistenceRecipe: Int
            let oxygenRecipe: String
        }
        let cache = try HistoryAnalysisCache(url: url, maxMemoryBytes: 0)
        let interval = try XCTUnwrap(calendar.dateInterval(of: .day, for: wakeDate))
        let lower = Int(interval.start.timeIntervalSince1970.rounded(.down)) - 12 * 3600
        let upper = Int(interval.end.timeIntervalSince1970.rounded(.up)) + 6 * 3600
        let contextRows = rows.filter { lower <= $0.unix && $0.unix <= upper }
        let repairKey = "historical-sleep-repair-v3:\(key)"
        let legacy = try XCTUnwrap(cache.ticket(key: repairKey, samples: contextRows,
            context: LegacyContext(dateKey: key, previous: previous, sex: .male, maxHR: 185,
                                   calendar: String(describing: calendar.identifier),
                                   zone: calendar.timeZone.identifier)))
        // Seed the exact prior cache identity with a refusal. New recipe must
        // miss this even when all raw rows and settings are otherwise unchanged.
        XCTAssertEqual(cache.save(Payload(day: nil, session: nil), ticket: legacy), .persisted)

        func verify(_ overrides: [String: [Int]], expected: DailyAnalysis.HistoricalSleepRepairResult,
                    calendar: Calendar, reuse: Bool) throws {
            let reopened = try HistoryAnalysisCache(url: url, maxMemoryBytes: 0)
            let result = run(overrides, reopened, calendar: calendar)
            XCTAssertEqual(result.days, expected.days)
            XCTAssertEqual(result.sessions, expected.sessions)
            if reuse {
                // Exact outer hit: no nested daily or detector re-evaluation.
                XCTAssertEqual(reopened.telemetrySnapshot().l2Hits, 1)
                XCTAssertEqual(reopened.telemetrySnapshot().persistedWrites, 0)
            } else {
                XCTAssertGreaterThan(reopened.telemetrySnapshot().persistedWrites, 0)
            }
        }
        try verify([:], expected: unedited, calendar: calendar, reuse: false)
        XCTAssertNil(try database.cachedPayload(key: legacy.key, fingerprint: legacy.fingerprint))
        try verify([:], expected: unedited, calendar: calendar, reuse: true)
        // Same immutable raw archive, same legacy nil-bound day: only saved
        // correction change invalidates the old automatic repair.
        try verify(edits, expected: editedReference, calendar: calendar, reuse: false)
        try verify(edits, expected: editedReference, calendar: calendar, reuse: true)
        try verify(updated, expected: updatedReference, calendar: calendar, reuse: false)
        try verify(updated, expected: updatedReference, calendar: calendar, reuse: true)
        try verify([:], expected: unedited, calendar: calendar, reuse: false)
        try verify([:], expected: unedited, calendar: calendar, reuse: true)

        let stamp = SleepUpgradeReconciliation.BuildStamp.current()
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        func context(build: SleepUpgradeReconciliation.BuildStamp, operatingSystem: String,
                     onsetRecipe: Int) -> CurrentContext {
            CurrentContext(dateKey: key, previous: previous, sex: .male, maxHR: 185,
                sleepCorrections: [:], calendar: calendar, currentCalendar: Calendar.current,
                build: build, operatingSystem: operatingSystem, onsetRecipe: onsetRecipe,
                respirationRecipe: DailyAnalysis.respirationRecipe,
                temperaturePersistenceRecipe: DailyAnalysis.temperaturePersistenceRecipe,
                oxygenRecipe: OxygenHighSignalEvidence.recipe)
        }
        let current = try XCTUnwrap(cache.ticket(key: repairKey, samples: contextRows,
            context: context(build: stamp, operatingSystem: os, onsetRecipe: SleepDetect.onsetRecipe)))
        // Prove the test context matches the real current stored fingerprint.
        XCTAssertNotNil(try database.cachedPayload(key: current.key, fingerprint: current.fingerprint))
        let otherStamp = SleepUpgradeReconciliation.BuildStamp(buildRevision: stamp.buildRevision + "-different",
            bundleVersion: stamp.bundleVersion, sleepAlgorithmVersion: stamp.sleepAlgorithmVersion,
            historyCacheRecipe: stamp.historyCacheRecipe)
        var olderRecipe = context(build: stamp, operatingSystem: os, onsetRecipe: SleepDetect.onsetRecipe)
        olderRecipe.sleepRepairRecipe = 2
        for foreign in [
            olderRecipe,
            context(build: otherStamp, operatingSystem: os, onsetRecipe: SleepDetect.onsetRecipe),
            context(build: stamp, operatingSystem: os + "-different", onsetRecipe: SleepDetect.onsetRecipe),
            context(build: stamp, operatingSystem: os, onsetRecipe: SleepDetect.onsetRecipe + 1)
        ] {
            let ticket = try XCTUnwrap(cache.ticket(key: repairKey, samples: contextRows, context: foreign))
            XCTAssertNotEqual(ticket.fingerprint, current.fingerprint)
            XCTAssertEqual(cache.save(Payload(day: nil, session: nil), ticket: ticket), .persisted)
            try verify([:], expected: unedited, calendar: calendar, reuse: false)
            try verify([:], expected: unedited, calendar: calendar, reuse: true)
        }

        // Full Calendar (including week configuration) is a dependency, even
        // when the queried day key and timezone are unchanged.
        var changedCalendar = calendar
        changedCalendar.firstWeekday = calendar.firstWeekday % 7 + 1
        let changedReference = run([:], nil, calendar: changedCalendar)
        try verify([:], expected: changedReference, calendar: changedCalendar, reuse: false)
        try verify([:], expected: changedReference, calendar: changedCalendar, reuse: true)
    }

    func testHistoricalRepairOuterMissRecomputesInsteadOfCertifyingOrdinaryDailyCheckpoint() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let base = 1_796_256_000
        let sleepStart = base + 7200
        let wake = sleepStart + 7 * 3600
        let rr = [960, 1010, 985, 1035, 1000, 970, 1025]
        let before = (0..<7200).map { makeSample(base + $0, hr: 80, accel: 0.12, rr: []) }
        let night = (0..<(7 * 3600)).map { index in
            makeSample(sleepStart + index, hr: 52 + index % 3, accel: 0.008, rr: [rr[index % rr.count]])
        }
        let after = (0..<7200).map { makeSample(wake + $0, hr: 82, accel: 0.14, rr: []) }
        let rows = before + night + after
        let wakeDate = Date(timeIntervalSince1970: Double(wake - 1))
        let key = JournalStore.dayKey(for: wakeDate, calendar: calendar)
        let previous = DayMetrics(dateKey: key, state: "awake", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 2, steps: 0, sleepDurationReliable: false)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("repair-inner-daily.sqlite")
        let db = try HistoryDatabase(url: url)
        let seed = try HistoryAnalysisCache(url: url, maxMemoryBytes: 0)
        func run(_ cache: HistoryAnalysisCache?, calendar: Calendar)
            -> DailyAnalysis.HistoricalSleepRepairResult {
            DailyAnalysis.reconcileHistoricalBrokenSleep([previous], excludingDateKeys: [],
                sleepCorrections: [:], sex: .male, maxHR: 185, calendar: calendar,
                analysisCache: cache) { lower, upper in
                    rows.filter { lower <= $0.unix && $0.unix <= upper }
                }
        }
        let reference = run(nil, calendar: calendar)
        let measured = try XCTUnwrap(reference.days.first?.restingHR)
        XCTAssertLessThan(measured, 60)
        XCTAssertEqual(run(seed, calendar: calendar).days, reference.days)

        // Ordinary daily analysis legitimately has a separate cache. Model a
        // previously computed, decodable result from another environment using
        // its actual existing key/fingerprint and identical sensor rows.
        let interval = try XCTUnwrap(calendar.dateInterval(of: .day, for: wakeDate))
        let lower = Int(interval.start.timeIntervalSince1970.rounded(.down)) - 12 * 3600
        let upper = Int(interval.end.timeIntervalSince1970.rounded(.up)) + 6 * 3600
        let contextRows = rows.filter { lower <= $0.unix && $0.unix <= upper }
        let periods = SleepDetect.detect(contextRows, calendar: calendar)
        let sessions = SleepSession.makeAll(samples: contextRows, periods: periods, overrides: [:], calendar: calendar)
        func ordinary(_ cache: HistoryAnalysisCache) -> [DayMetrics] {
            DailyAnalysis.metrics(from: contextRows, sex: .male, maxHR: 185, calendar: calendar,
                                  analyzedSleepSessions: sessions, analysisCache: cache)
        }
        XCTAssertEqual(ordinary(seed).first { $0.dateKey == key }?.restingHR, measured)
        let dailyKey = "recipe:\(HistoryAnalysisCache.recipe):\(HistoryAnalysisCache.dailyKey(key))"
        func storedInnerReceipt() throws -> (fingerprint: String, payload: Data) {
            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil), SQLITE_OK)
            let connection = try XCTUnwrap(handle)
            defer { sqlite3_close(connection) }
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(connection,
                "SELECT fingerprint,result FROM analysis_checkpoint WHERE key = ?", -1, &statement, nil), SQLITE_OK)
            let query = try XCTUnwrap(statement)
            defer { sqlite3_finalize(query) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            XCTAssertEqual(sqlite3_bind_text(query, 1, dailyKey, -1, transient), SQLITE_OK)
            XCTAssertEqual(sqlite3_step(query), SQLITE_ROW)
            let fingerprint = String(cString: try XCTUnwrap(sqlite3_column_text(query, 0)))
            let payload = Data(bytes: try XCTUnwrap(sqlite3_column_blob(query, 1)),
                               count: Int(sqlite3_column_bytes(query, 1)))
            return (fingerprint, payload)
        }
        let stored = try storedInnerReceipt()
        var oldResult = try XCTUnwrap(JSONSerialization.jsonObject(with: stored.payload) as? [String: Any])
        // It is still a valid old DayMetrics row, not an invalid cache record.
        oldResult["restingHR"] = 90.0
        let oldPayload = try JSONSerialization.data(withJSONObject: oldResult, options: [.sortedKeys])
        try db.cacheEncoded(oldPayload, key: dailyKey, fingerprint: stored.fingerprint)
        let ordinaryCache = try HistoryAnalysisCache(url: url, maxMemoryBytes: 0)
        XCTAssertEqual(ordinary(ordinaryCache).first { $0.dateKey == key }?.restingHR, 90)
        XCTAssertGreaterThan(ordinaryCache.telemetrySnapshot().l2Hits, 0)

        var changed = calendar
        changed.firstWeekday = calendar.firstWeekday % 7 + 1
        let expected = run(nil, calendar: changed)
        XCTAssertEqual(expected.days, reference.days)
        let reopened = try HistoryAnalysisCache(url: url, maxMemoryBytes: 0)
        let repaired = run(reopened, calendar: changed)
        XCTAssertEqual(repaired.days, expected.days)
        XCTAssertEqual(repaired.sessions, expected.sessions)
        XCTAssertEqual(repaired.days.first?.restingHR, measured)
        XCTAssertEqual(reopened.telemetrySnapshot().l2Hits, 0)
        XCTAssertEqual(reopened.telemetrySnapshot().persistedWrites, 1)
        XCTAssertEqual(reopened.telemetrySnapshot().fingerprintedSampleCount, UInt64(contextRows.count))
        // The now complete outer result is reusable, and no ordinary daily
        // checkpoint is overwritten just to make historical repair safe.
        let again = try HistoryAnalysisCache(url: url, maxMemoryBytes: 0)
        XCTAssertEqual(run(again, calendar: changed).days, expected.days)
        XCTAssertEqual(again.telemetrySnapshot().l2Hits, 1)
        XCTAssertEqual(again.telemetrySnapshot().persistedWrites, 0)
        XCTAssertEqual(try db.cachedPayload(key: dailyKey, fingerprint: stored.fingerprint), oldPayload)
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

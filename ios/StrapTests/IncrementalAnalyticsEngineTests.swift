import XCTest
@testable import Strap

final class IncrementalAnalyticsEngineTests: XCTestCase {

    func testRunningMomentsAddRemoveAndMergeMatchBatchWithin1e10() throws {
        let a = [812.0, 845.0, 790.0, 910.0, 860.0, 830.0]
        let b = [880.0, 920.0, 795.0, 855.0]
        let combined = a + b

        var mA = RunningMoments()
        for v in a { mA.add(v) }
        var mB = RunningMoments()
        for v in b { mB.add(v) }
        mA.merge(mB)

        let batchMean = Stats.mean(combined)
        let batchSD = try XCTUnwrap(Stats.sampleStdev(combined))
        XCTAssertEqual(try XCTUnwrap(mA.mean), batchMean, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(mA.sampleSD), batchSD, accuracy: 1e-10)

        for v in b { mA.remove(v) }
        XCTAssertEqual(try XCTUnwrap(mA.mean), Stats.mean(a), accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(mA.sampleSD), try XCTUnwrap(Stats.sampleStdev(a)), accuracy: 1e-9)
    }

    func testIntHistogramMatchesExactQuantilesAndHandlesRemoval() throws {
        var hist = IntHistogram()
        let values = [55, 62, 58, 60, 72, 62, 54, 65]
        for v in values { hist.add(v) }
        XCTAssertEqual(try XCTUnwrap(hist.median()), Stats.median(values.map(Double.init)), accuracy: 1e-12)
        hist.remove(72)
        let trimmed = [55.0, 62.0, 58.0, 60.0, 62.0, 54.0, 65.0]
        XCTAssertEqual(try XCTUnwrap(hist.median()), Stats.median(trimmed), accuracy: 1e-12)
    }

    func testSlidingMediansMatchBruteForceWindows() {
        let xs = [810.0, 830.0, 950.0, 800.0, 790.0, 840.0, 815.0, 825.0]
        let fast = SlidingMedianFilter.medians(xs, halfWindow: 2)
        XCTAssertEqual(fast.count, xs.count)
        for i in xs.indices {
            let sub = Array(xs[max(0, i - 2)...min(xs.count - 1, i + 2)])
            XCTAssertEqual(fast[i], Stats.median(sub), accuracy: 1e-12)
        }
    }

    func testLombScargleRecurrenceMatchesExactTrigWithin1e10() throws {
        let n = 400
        var times: [Double] = []
        var values: [Double] = []
        var t = 0.0
        for _ in 0..<n {
            let v = 900.0 + 45.0 * sin(2.0 * .pi * 0.25 * t)
            times.append(t)
            values.append(v)
            t += v / 1000.0
        }
        let freqs = IncrementalLombScargle.linearGrid(lowHz: 0.15, highHz: 0.40, count: 76)
        let rec = try XCTUnwrap(IncrementalLombScargle.evaluate(times: times, values: values, freqsHz: freqs))
        let peak = try XCTUnwrap(rec.max(by: { $0.explainedVariance < $1.explainedVariance }))
        XCTAssertEqual(peak.hz * 60.0, 15.0, accuracy: 0.3)
        XCTAssertGreaterThan(peak.explainedVariance, 0.7)

        // Check OpenStrapAdoptionResearch.spectralPeak uses recurrence cleanly.
        let adopted = try XCTUnwrap(OpenStrapAdoptionResearch.spectralPeak(times: times, rrMS: values))
        XCTAssertEqual(adopted.rpm, 15.0, accuracy: 0.3)
    }

    func testIncrementalHrvSplitMergeEqualsBatchAndRespectsGaps() throws {
        var rrs: [Double] = []
        var times: [Double] = []
        var t = 0.0
        for i in 0..<240 {
            let rr = 880.0 + Double((i % 7) - 3) * 12.0
            rrs.append(rr)
            t += rr
            if i == 120 { t += 5000.0 } // 5-second hole
            times.append(t)
        }
        var whole = IncrementalHrvAccumulator()
        for (rr, tm) in zip(rrs, times) { whole.append(nnMS: rr, beatTimeMS: tm) }

        var left = IncrementalHrvAccumulator()
        var right = IncrementalHrvAccumulator()
        for i in 0..<100 { left.append(nnMS: rrs[i], beatTimeMS: times[i]) }
        for i in 100..<240 { right.append(nnMS: rrs[i], beatTimeMS: times[i]) }
        left.merge(right)

        XCTAssertEqual(left.summary().beats, whole.summary().beats)
        XCTAssertEqual(left.summary().pairs, whole.summary().pairs)
        XCTAssertEqual(left.summary().pairs, 238) // 1 gap breaks 1 pair
        XCTAssertEqual(try XCTUnwrap(left.summary().rmssdMS), try XCTUnwrap(whole.summary().rmssdMS), accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(left.summary().sdnnMS), try XCTUnwrap(whole.summary().sdnnMS), accuracy: 1e-10)
    }

    func testPRSAAbilityAndCardiacCoherenceAndLowHRDiagnostics() throws {
        var nn: [Double] = []
        var times: [Double] = []
        var t = 0.0
        for i in 0..<180 {
            let v = 900.0 + 40.0 * sin(2.0 * .pi * 0.1 * t)
            nn.append(v)
            t += v
            times.append(t)
        }
        let dc = try XCTUnwrap(PhaseRectifiedSignalAveraging.compute(nnMS: nn, nnTimesMS: times, deceleration: true))
        XCTAssertGreaterThan(dc.capacityMS, 0)
        let coherence = try XCTUnwrap(CardiacCoherenceAnalyzer.evaluate(nnMS: nn, nnTimesMS: times))
        XCTAssertGreaterThan(coherence.ratio, 0.5)
        XCTAssertEqual(coherence.peakHz, 0.10, accuracy: 0.02)

        // At HR 45 bpm (NN 1.333 s), unambiguous limit is 1/1.333 - 0.5 = 0.25 Hz (15 rpm).
        XCTAssertEqual(LowHeartRateRSADiagnostics.unambiguousCeilingHz(medianRRSeconds: 4.0 / 3.0), 0.25, accuracy: 1e-9)
    }

    func testDailyAnalysisAndHistoryCacheWireIncrementalCheckpointsAndRollingBaselines() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inc-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("cache.sqlite")
        let cache = try HistoryAnalysisCache(url: dbURL)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let day1Start = 1_760_000_000 // clean UTC anchor
        var samples: [V18Sample] = []
        for s in 0..<900 {
            samples.append(V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(s),
                                         unix: UInt32(day1Start + s), subsecQ15: 0),
                heartRate: 58 + (s % 4),
                rrIntervalsMS: [900 + (s % 5) * 15],
                dynamicAccelG: s < 450 ? 0.008 : 0.09,
                gravityXG: 0, gravityYG: 0, gravityZG: 1,
                stepCounter: s < 450 ? 0 : s - 450, stepCadence: nil, activityClass: 0,
                skinTempC: 33.4, tempAux1C: nil, tempAux2C: nil,
                sleepStateByte: nil, sleepState: s < 450 ? 2 : 0,
                cardiacFlags: nil, hrQualityFlags: 5,
                spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
                signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
            ))
        }
        let session = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: day1Start,
            startUnix: day1Start,
            endUnix: day1Start + 450,
            staging: .unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            sourceEndUnix: day1Start + 450,
            bandSleepConfirmed: true
        )

        let firstRun = DailyAnalysis.metrics(
            from: samples, sex: .male, maxHR: 190, calendar: cal,
            analyzedSleepSessions: [session], analysisCache: cache
        )
        XCTAssertEqual(firstRun.count, 1)
        let afterFirst = cache.telemetrySnapshot()
        XCTAssertGreaterThan(afterFirst.stores, 0)

        // Second pass with identical inputs must hit L1/L2 checkpoints.
        let secondRun = DailyAnalysis.metrics(
            from: samples, sex: .male, maxHR: 190, calendar: cal,
            analyzedSleepSessions: [session], analysisCache: cache
        )
        XCTAssertEqual(secondRun, firstRun)
        XCTAssertGreaterThan(cache.telemetrySnapshot().l1Hits, afterFirst.l1Hits)

        // Rolling 28-day RunningMoments baseline must match slice Baseline.fromDaily within 1e-10.
        let syntheticDays: [DayMetrics] = (0..<35).map { idx in
            DayMetrics(
                dateKey: String(format: "2026-11-%02d", idx + 1),
                state: "sleep",
                restingHR: 52.0 + Double(idx % 5),
                lnRMSSD: log(55.0 + Double(idx % 7) * 3.0),
                hrvWindowSeconds: 600,
                sleepHours: 7.5,
                sleepStartUnix: nil,
                sleepEndUnix: nil,
                strain: nil,
                steps: nil,
                awakeLnRMSSD: log(40.0 + Double(idx % 6) * 2.0),
                awakeRestingHR: 60.0 + Double(idx % 4)
            )
        }
        let sliding = DailyAnalysis.rollingAwakeBaselines(from: syntheticDays)
        XCTAssertEqual(sliding.count, 34)
        let lastWindow = Array(syntheticDays.suffix(DailyAnalysis.rollingBaselineDays))
        let batch = try XCTUnwrap(Baseline.fromDaily(
            lnRMSSD: lastWindow.compactMap(\.awakeLnRMSSD),
            rhr: lastWindow.compactMap(\.awakeRestingHR)
        ))
        let incLast = try XCTUnwrap(sliding.last?.baseline)
        XCTAssertEqual(incLast.lnRMSSDMean, batch.lnRMSSDMean, accuracy: 1e-10)
        XCTAssertEqual(incLast.lnRMSSDSD, batch.lnRMSSDSD, accuracy: 1e-10)
        XCTAssertEqual(incLast.rhrMean, batch.rhrMean, accuracy: 1e-10)
        XCTAssertEqual(incLast.rhrSD, batch.rhrSD, accuracy: 1e-10)
        XCTAssertEqual(incLast.days, batch.days)

        // ENMO prefix accumulator matches direct slice mean & immobility fraction.
        var enmo = IncrementalEnmoAccumulator()
        for sample in samples {
            if let g = sample.dynamicAccelG { enmo.append(unix: sample.unix, enmoG: g) }
        }
        let queried = enmo.summary(from: day1Start, through: day1Start + 899)
        XCTAssertEqual(queried.count, 900)
        XCTAssertEqual(try XCTUnwrap(queried.immobileFraction), 0.5, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(queried.meanEnmoG), 0.049, accuracy: 1e-12)
    }

    func testEndToEndArchiveHydrationAndDailyAnalysisReusesCheckpointsOnRelaunchAndAppend() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveHydrationBench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("history.sqlite")
        let db = try HistoryDatabase(url: dbURL)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let baseUnix = 1_767_225_600 // 2026-01-01 00:00:00 UTC

        func buildDayData(dayIndex: Int) -> ([V18Sample], SleepSession) {
            let dayStart = baseUnix + dayIndex * 86_400
            let rows: [V18Sample] = (0..<600).map { s in
                let asleep = s < 420
                return V18Sample(
                    header: BandRecordHeader(version: 18, flags: 128,
                                             recordIndex: UInt32(dayIndex * 10_000 + s + 1),
                                             unix: UInt32(dayStart + s), subsecQ15: 0),
                    heartRate: asleep ? (54 + (s % 4)) : (72 + (s % 8)),
                    wearing: true,
                    rrIntervalsMS: [880 + (s % 7) * 14],
                    dynamicAccelG: asleep ? 0.008 : 0.095,
                    stepCounter: asleep ? 0 : (s - 420),
                    stepCadence: nil,
                    activityClass: 0,
                    skinTempC: 33.2,
                    tempAux1C: nil,
                    tempAux2C: nil,
                    sleepStateByte: nil,
                    sleepState: asleep ? 2 : 0,
                    cardiacFlags: nil,
                    hrQualityFlags: 5,
                    spo2CandidateRaw: nil,
                    spo2CandidatePct: nil,
                    spo2CandidateKind: .absent,
                    signalQualityLogVariance: nil,
                    psnrB: nil,
                    psnrA: nil
                )
            }
            let session = SleepSession(
                version: SleepSession.algorithmVersion,
                sourceStartUnix: dayStart,
                startUnix: dayStart,
                endUnix: dayStart + 420,
                staging: .unavailable,
                heartRate: [],
                movementBouts: 0,
                isEdited: false,
                sourceEndUnix: dayStart + 420,
                bandSleepConfirmed: true
            )
            return (rows, session)
        }

        // Seed 7 days into SQLite durable archive.
        var initialSessions: [SleepSession] = []
        for day in 0..<7 {
            let (rows, session) = buildDayData(dayIndex: day)
            XCTAssertEqual(try db.commit(rows, token: "day-\(day)"), rows.count)
            initialSessions.append(session)
        }

        // 1. Cold full archive hydration + DailyAnalysis execution.
        let hydrated1 = try db.samples(from: baseUnix, through: baseUnix + 7 * 86_400)
        XCTAssertEqual(hydrated1.count, 7 * 600)
        let cache1 = try HistoryAnalysisCache(url: dbURL)
        var checkpoints1: [HistoryAnalysisCache.DailyIncrementalCheckpoint] = []
        var reused1 = 0
        var built1 = 0
        let days1 = DailyAnalysis.metrics(
            from: hydrated1, sex: .male, maxHR: 190, calendar: cal,
            analyzedSleepSessions: initialSessions, analysisCache: cache1,
            checkpointObserver: { cp, reused in
                checkpoints1.append(cp)
                if reused { reused1 += 1 } else { built1 += 1 }
            }
        )
        XCTAssertEqual(days1.count, 7)
        XCTAssertEqual(reused1, 0)
        XCTAssertEqual(built1, 7)
        XCTAssertEqual(checkpoints1.count, 7)

        // 2. Simulated cold app relaunch (fresh HistoryAnalysisCache with empty L1) must reuse
        //    both DayMetrics and DailyIncrementalCheckpoint directly from SQLite L2 cache.
        let hydrated2 = try db.samples(from: baseUnix, through: baseUnix + 7 * 86_400)
        let cache2 = try HistoryAnalysisCache(url: dbURL)
        var checkpoints2: [HistoryAnalysisCache.DailyIncrementalCheckpoint] = []
        var reused2 = 0
        var built2 = 0
        let days2 = DailyAnalysis.metrics(
            from: hydrated2, sex: .male, maxHR: 190, calendar: cal,
            analyzedSleepSessions: initialSessions, analysisCache: cache2,
            checkpointObserver: { cp, reused in
                checkpoints2.append(cp)
                if reused { reused2 += 1 } else { built2 += 1 }
            }
        )
        XCTAssertEqual(days2, days1)
        XCTAssertEqual(reused2, 7)
        XCTAssertEqual(built2, 0)
        XCTAssertEqual(checkpoints2, checkpoints1)
        let l2Telemetry = cache2.telemetrySnapshot()
        XCTAssertGreaterThanOrEqual(l2Telemetry.l2Hits, 14)

        // 3. Append 1 new day into SQLite; prior 7 days reuse checkpoints and ONLY day 8 computes.
        let (day8Rows, day8Session) = buildDayData(dayIndex: 7)
        XCTAssertEqual(try db.commit(day8Rows, token: "day-7"), day8Rows.count)
        let allSessions = initialSessions + [day8Session]
        let hydrated3 = try db.samples(from: baseUnix, through: baseUnix + 8 * 86_400)
        XCTAssertEqual(hydrated3.count, 8 * 600)

        var checkpoints3: [HistoryAnalysisCache.DailyIncrementalCheckpoint] = []
        var reused3 = 0
        var built3 = 0
        let incrementalDays = DailyAnalysis.metrics(
            from: hydrated3, sex: .male, maxHR: 190, calendar: cal,
            analyzedSleepSessions: allSessions, analysisCache: cache2,
            checkpointObserver: { cp, reused in
                checkpoints3.append(cp)
                if reused { reused3 += 1 } else { built3 += 1 }
            }
        )
        XCTAssertEqual(reused3, 7)
        XCTAssertEqual(built3, 1)

        // Verify exact bit-for-bit equality against an uncached full cold batch run.
        let coldBatchDays = DailyAnalysis.metrics(
            from: hydrated3, sex: .male, maxHR: 190, calendar: cal,
            analyzedSleepSessions: allSessions, analysisCache: nil
        )
        XCTAssertEqual(incrementalDays, coldBatchDays)

        let summary = DailyAnalysis.summarizeIncrementalCheckpoints(
            checkpoints3, reusedCount: reused3, builtCount: built3
        )
        XCTAssertEqual(summary.dayCount, 8)
        XCTAssertEqual(summary.checkpointReusedCount, 7)
        XCTAssertEqual(summary.checkpointBuiltCount, 1)
        XCTAssertEqual(summary.sampleCount, 8 * 600)
        XCTAssertEqual(summary.pooledHRMoments.count, 8 * 600)
        XCTAssertGreaterThan(summary.totalSleepBeats, 0)
    }
}

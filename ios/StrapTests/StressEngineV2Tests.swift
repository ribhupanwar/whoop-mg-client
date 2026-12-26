import XCTest
@testable import Strap

final class StressEngineV2Tests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    // MARK: - Helpers

    private func makeHeader(unix: Int) -> BandRecordHeader {
        BandRecordHeader(
            version: 18, flags: 0x80, recordIndex: UInt32(unix),
            unix: UInt32(unix), subsecQ15: 0
        )
    }

    /// One quiet-awake minute of V18 samples: wearing, HR 60, motion 0.01g,
    /// 60 valid RR intervals (~1000 ms each).
    private func quietMinute(unix: Int, rrMS: Int = 1000) -> [V18Sample] {
        (0..<60).map { offset in
            V18Sample(
                header: makeHeader(unix: unix + offset),
                heartRate: 60,
                rrIntervalsMS: [rrMS + (offset.isMultiple(of: 2) ? -20 : 20)],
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
        }
    }

    /// N consecutive days of quiet-awake data, starting at noon UTC.
    /// Each day has `quietMinutesPerDay` minutes with valid RR and HR.
    private func quietAwakeDays(
        dayCount: Int, quietMinutesPerDay: Int = 60, startUnix: Int = 1_700_049_600,
        rrMS: Int = 1000, hr: Int = 60, motion: Double = 0.01
    ) -> [V18Sample] {
        var samples: [V18Sample] = []
        let daySeconds = 86_400
        for day in 0..<dayCount {
            let dayStart = startUnix + day * daySeconds
            for minute in 0..<quietMinutesPerDay {
                let minuteStart = dayStart + minute * 60
                for offset in 0..<60 {
                    let unix = minuteStart + offset
                    samples.append(
                        V18Sample(
                            header: makeHeader(unix: unix),
                            heartRate: hr,
                            rrIntervalsMS: [rrMS + (offset.isMultiple(of: 2) ? -20 : 20)],
                            dynamicAccelG: motion,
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
                    )
                }
            }
        }
        return samples
    }

    // MARK: - Availability gates

    func testInsufficientCalibrationDaysReturnsUnavailable() {
        // Only 2 days of quiet data, below the 3-day minimum.
        let samples = quietAwakeDays(dayCount: 2, quietMinutesPerDay: 60)
        let result = StressEngineV2.build(samples: samples, nowUnix: 1_700_049_600 + 172_800, calendar: utc)
        XCTAssertNil(result.reference)
        XCTAssertNotNil(result.reason)
        XCTAssertTrue(result.reason?.contains("days") == true)
        XCTAssertNil(result.latest)
        XCTAssertNil(result.live)
        XCTAssertTrue(result.minutes.isEmpty)
    }

    func testThreeCalibrationDaysProducesReferenceAndScores() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_049_600 + 3 * 86_400
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertNotNil(result.reference)
        XCTAssertNil(result.reason)
        XCTAssertEqual(result.reference?.calibrationDays, 3)
        XCTAssertFalse(result.minutes.isEmpty)
        // Every scored minute should have HRV method with high confidence.
        for m in result.minutes where m.method != .unavailable {
            XCTAssertEqual(m.method, .hrv)
            XCTAssertEqual(m.confidence, .high)
            XCTAssertGreaterThan(m.rrBeats, 0)
        }
    }

    func testFourteenDayCalibrationLookback() {
        // 20 days of data; only the most recent 14 should be used.
        let samples = quietAwakeDays(dayCount: 20, quietMinutesPerDay: 60)
        let now = 1_700_049_600 + 20 * 86_400
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertEqual(result.reference?.calibrationDays, 14)
    }

    func testReconciledPriorDaysUnlockStressWithoutASecondEarlyScoringPass() {
        let start = 1_700_049_600
        let rows = quietMinute(unix: start)
        let now = start + 59
        let early = CaptureSummary.make(samples: rows, sex: .male, maxHR: 180,
            deferStressV2: true)
        XCTAssertNil(early.stressEngineV2)
        XCTAssertNil(StressEngineV2.build(samples: rows, nowUnix: now, calendar: utc).reference)
        let days = (1...3).map { offset in
            let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(start - offset * 86400)),
                                          calendar: utc)
            return DayMetrics(dateKey: key, state: "awake", restingHR: nil, lnRMSSD: nil,
                hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
                strain: nil, steps: nil, awakeLnRMSSD: log(40), awakeRestingHR: 65)
        }
        let result = StressEngineV2.build(samples: rows, priorDays: days, nowUnix: now, calendar: utc)
        XCTAssertEqual(result.reference?.calibrationDays, 3)
        XCTAssertNotNil(result.live)
    }

    // MARK: - HR-only fallback

    func testHROnlyFallbackWhenRRMissing() {
        // Establish three qualified HRV calibration days before testing HR-only scoring.
        var samples = quietAwakeDays(dayCount: 3)
        let daySeconds = 86_400
        let start = 1_700_049_600
        for day in 3..<4 {
            let dayStart = start + day * daySeconds
            for minute in 0..<60 {
                let minuteStart = dayStart + minute * 60
                for offset in 0..<60 {
                    samples.append(
                        V18Sample(
                            header: makeHeader(unix: minuteStart + offset),
                            heartRate: 75,
                            rrIntervalsMS: [],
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
                    )
                }
            }
        }
        let now = start + 3 * daySeconds + 3_600
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertNotNil(result.reference)
        let hrOnlyMinutes = result.minutes.filter { $0.method == .hrOnly }
        XCTAssertFalse(hrOnlyMinutes.isEmpty)
        for m in hrOnlyMinutes {
            XCTAssertEqual(m.confidence, .medium)
            XCTAssertEqual(m.rrBeats, 0)
            XCTAssertEqual(m.source, .none)
        }
    }

    func testSparseHRMinuteDoesNotClaimFullMinuteCoverageOrLoseLastMeasured() throws {
        let start = 1_700_049_600
        let sparseStart = start + 3 * 86_400
        var samples = quietAwakeDays(dayCount: 3)
        samples += [0, 2, 10].map { offset in
            V18Sample(header: makeHeader(unix: sparseStart + offset), heartRate: 75,
                rrIntervalsMS: [], dynamicAccelG: 0.01, gravityXG: nil, gravityYG: nil,
                gravityZG: nil, stepCounter: nil, stepCadence: nil, activityClass: 0,
                skinTempC: nil, tempAux1C: nil, tempAux2C: nil, sleepStateByte: nil,
                sleepState: nil, cardiacFlags: nil, hrQualityFlags: nil, spo2CandidateRaw: nil,
                spo2CandidatePct: nil, spo2CandidateKind: .absent, signalQualityLogVariance: nil,
                psnrB: nil, psnrA: nil, rrPaddingValid: true)
        }
        let result = StressEngineV2.build(samples: samples, nowUnix: sparseStart + 59, calendar: utc)
        let minute = try XCTUnwrap(result.minutes.last)
        XCTAssertEqual(minute.method, .hrOnly)
        let single = StressEngineV2.build(samples: Array(samples.dropLast(2)),
            nowUnix: sparseStart + 59, calendar: utc)
        XCTAssertEqual(single.minutes.last?.method, .unavailable)
        XCTAssertNil(single.live)
        XCTAssertEqual(minute.measuredDurationSeconds, 3)
        XCTAssertEqual(result.awakeSplit.measuredDurationSeconds, 3)
        XCTAssertEqual(result.awakeSplit.estimatedDurationSeconds, 0)
        XCTAssertEqual(result.awakeSplit.coveragePct, 5, accuracy: 0.1)
        XCTAssertEqual(result.lastMeasured?.unix, sparseStart)
    }

    func testLiveRRRetransmissionsDoNotBecomeCleanBeatsOrBridgeMissingSeconds() throws {
        let start = 1_700_049_600
        let current = start + 3 * 86_400
        let historical = quietAwakeDays(dayCount: 3) + quietMinute(unix: current)
        let a = LiveRRRecord.received(LiveSample(unix: current, heartRate: 60,
            rrIntervalsMS: [980, 1020]), source: "WHOOP Type-40")
        let b = LiveRRRecord.received(LiveSample(unix: current + 40, heartRate: 60,
            rrIntervalsMS: [990, 1010]), source: "WHOOP Type-40")
        let repeated = Array(repeating: a, count: 20) + [b]
        let result = StressEngineV2.build(samples: historical, liveRecords: repeated,
            nowUnix: current + 59, calendar: utc)
        let minute = try XCTUnwrap(result.minutes.last)
        XCTAssertEqual(minute.source, .type40)
        XCTAssertEqual(minute.rrBeats, 4)
        XCTAssertNotEqual(minute.method, .hrv)
    }

    func testSameDayCachedAggregatesCannotCalibrateEarlierReplay() {
        let start = 1_700_049_600
        let rows = quietAwakeDays(dayCount: 1, quietMinutesPerDay: 30)
        let keys = [-1, 0, 1].map { offset in
            utc.dateKey(for: Date(timeIntervalSince1970: Double(start + offset * 86_400)))
        }
        let days = keys.map { key in
            DayMetrics(dateKey: key, state: "awake", restingHR: nil, lnRMSSD: nil,
                hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
                strain: nil, steps: nil, awakeLnRMSSD: log(40), awakeRestingHR: 65)
        }
        let result = StressEngineV2.build(samples: rows, priorDays: days,
            nowUnix: start + 1800, calendar: utc)
        XCTAssertNil(result.reference)
    }

    // MARK: - Motion gating

    func testHighMotionDisqualifiesHRVScoring() {
        var samples: [V18Sample] = []
        let daySeconds = 86_400
        let start = 1_700_049_600
        for day in 0..<3 {
            let dayStart = start + day * daySeconds
            for minute in 0..<120 {
                let minuteStart = dayStart + minute * 60
                let motion: Double = minute < 60 ? 0.01 : 0.5 // one hour quiet, then one hour moving
                for offset in 0..<60 {
                    samples.append(
                        V18Sample(
                            header: makeHeader(unix: minuteStart + offset),
                            heartRate: 60,
                            rrIntervalsMS: [1000 + (offset.isMultiple(of: 2) ? -20 : 20)],
                            dynamicAccelG: motion,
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
                    )
                }
            }
        }
        let now = start + 3 * daySeconds
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertNotNil(result.reference)
        // High motion must never be scored with the HRV method.
        let movingMinutes = result.minutes.filter { ($0.unix - start) % daySeconds >= 3_600 }
        let quietMinutes = result.minutes.filter { ($0.unix - start) % daySeconds < 3_600 }
        XCTAssertFalse(quietMinutes.isEmpty)
        XCTAssertFalse(movingMinutes.isEmpty)
        XCTAssertTrue(quietMinutes.allSatisfy { $0.method == .hrv })
        XCTAssertTrue(movingMinutes.allSatisfy {
            $0.method == .unavailable || ($0.method == .hrOnly && $0.confidence == .low)
        })
    }

    // MARK: - EMA smoothing

    func testEMASmoothingResetsAcrossGaps() {
        // 3 days of data with a gap in the middle.
        var samples: [V18Sample] = []
        let daySeconds = 86_400
        let start = 1_700_049_600
        // Day 1: quiet
        samples.append(contentsOf: quietAwakeDays(dayCount: 1, quietMinutesPerDay: 60, startUnix: start))
        // Gap: skip day 2
        // Day 3: quiet
        samples.append(contentsOf: quietAwakeDays(dayCount: 2, quietMinutesPerDay: 60, startUnix: start + 2 * daySeconds))
        let now = start + 4 * daySeconds
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertNotNil(result.reference)
        // Minutes after the gap should not be EMA-contaminated by pre-gap values.
        // The first post-gap minute should have estimated == false (fresh EMA seed).
        let postGap = result.minutes.first { $0.unix >= start + 2 * daySeconds }
        XCTAssertNotNil(postGap)
        XCTAssertEqual(postGap?.estimated, false)
    }

    // MARK: - Day splits

    func testAwakeSplitHasDistribution() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        // Splits represent the current calendar day, not all retained history.
        // Keep now within the third sample day instead of the following day.
        let now = 1_700_049_600 + 2 * 86_400 + 3_600
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertNotNil(result.awakeSplit.lowPct)
        XCTAssertNotNil(result.awakeSplit.mediumPct)
        XCTAssertNotNil(result.awakeSplit.highPct)
        let total = (result.awakeSplit.lowPct ?? 0) +
                    (result.awakeSplit.mediumPct ?? 0) +
                    (result.awakeSplit.highPct ?? 0)
        XCTAssertEqual(total, 100.0, accuracy: 0.1)
    }

    func testSleepSplitWithNoSleepWindowsIsEmpty() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_049_600 + 3 * 86_400
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertNil(result.sleepSplit.lowPct)
        XCTAssertEqual(result.sleepSplit.windows, 0)
        XCTAssertNotNil(result.sleepSplit.reason)
    }

    // MARK: - Freshness

    func testLiveMinuteWithinFreshnessGate() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_049_600 + 2 * 86_400 + 3_600
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        // The last minute should be within the 10-minute freshness gate.
        XCTAssertNotNil(result.live)
        XCTAssertEqual(result.live?.unix, result.latest?.unix)
    }

    func testLastMeasuredMayBeStale() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_049_600 + 2 * 86_400 + 3_600 + 20 * 60 // 20 minutes after last data
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        // Live should be nil (stale), but lastMeasured should still be available.
        XCTAssertNil(result.live)
        XCTAssertNotNil(result.lastMeasured)
    }

    func testFutureSamplesCannotPublishStressMinutes() {
        let start = 1_700_049_600
        let samples = quietAwakeDays(dayCount: 4, startUnix: start)
        let now = start + 2 * 86_400 + 3_600
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertNotNil(result.live)
        XCTAssertTrue(result.minutes.allSatisfy { $0.unix <= now })
        XCTAssertLessThanOrEqual(result.latest?.unix ?? Int.max, now)
        XCTAssertNil(result.legacyStressResult(now: Date(timeIntervalSince1970:
            Double((result.live?.unix ?? now) - 1))).index)
    }

    func testRejectedDiagnosticsMatchUnavailableMinutes() {
        let samples = quietAwakeDays(dayCount: 2)
        let now = 1_700_049_600 + 2 * 86_400
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertEqual(result.diagnostics.rejectedMinutes, result.diagnostics.totalMinutes)
        XCTAssertEqual(result.diagnostics.rejectedMinutes,
                       result.diagnostics.totalMinutes - result.minutes.filter { $0.method != .unavailable }.count)
    }

    // MARK: - Diagnostics

    func testDiagnosticsReportsCalibrationAndSources() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_049_600 + 2 * 86_400 + 3_600
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertTrue(result.diagnostics.baselineAdmission)
        XCTAssertTrue(result.diagnostics.rrCoverage)
        XCTAssertTrue(result.diagnostics.motionEligibility)
        XCTAssertTrue(result.diagnostics.wristContact)
        XCTAssertTrue(result.diagnostics.staleTimestamps)
        XCTAssertEqual(result.diagnostics.eligibleCalibrationDays, 3)
        XCTAssertGreaterThan(result.diagnostics.totalMinutes, 0)
    }

    // MARK: - Idempotent replay

    func testSameInputProducesSameResult() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_049_600 + 3 * 86_400
        let first = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        let second = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertEqual(first.minutes, second.minutes)
        XCTAssertEqual(first.awakeSplit, second.awakeSplit)
        XCTAssertEqual(first.reference, second.reference)
    }

    // MARK: - Stress source separation

    func testLiveRRSourceNotDoubleCountedWithHistorical() {
        let historical = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_049_600 + 2 * 86_400 + 3_600
        // Add live records overlapping the last historical minute.
        let lastMinute = now - 60
        let liveRecord = LiveRRRecord.received(
            LiveSample(unix: lastMinute, heartRate: 60, rrIntervalsMS: [980, 1020, 980]),
            source: "WHOOP Type-40"
        )
        let duplicate = LiveRRRecord.received(
            LiveSample(unix: lastMinute, heartRate: 60, rrIntervalsMS: [980, 1020]),
            source: "Bluetooth 2A37"
        )
        let result = StressEngineV2.build(
            samples: historical, liveRecords: [liveRecord, duplicate], nowUnix: now, calendar: utc
        )
        XCTAssertNotNil(result.reference)
        // The overlapping minute should prefer the live source (Type-40).
        let liveMinute = result.minutes.first { $0.unix == lastMinute }
        XCTAssertNotNil(liveMinute)
        XCTAssertEqual(liveMinute?.source, .type40)
        XCTAssertEqual(liveMinute?.rrBeats, 3)
    }

    // MARK: - HRV deviation produces expected stress index

    func testLowerHRVThanBaselineProducesPositiveStress() {
        // Calibrate with alternating 980/1020ms RR (RMSSD 40ms).
        // Then score with alternating 995/1005ms RR (RMSSD 10ms).
        // Build 3 days at RR=1000 for calibration.
        let calibrationSamples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60, rrMS: 1000, hr: 60)
        // Add a scoring window with smaller beat-to-beat RR variation.
        var scoringSamples = calibrationSamples
        let scoringStart = 1_700_049_600 + 3 * 86_400
        for offset in 0..<300 {
            scoringSamples.append(
                V18Sample(
                    header: makeHeader(unix: scoringStart + offset),
                    heartRate: 60,
                    rrIntervalsMS: [1000 + (offset.isMultiple(of: 2) ? -5 : 5)],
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
            )
        }
        let now = scoringStart + 300
        let result = StressEngineV2.build(samples: scoringSamples, nowUnix: now, calendar: utc)
        // The low-HRV minute should score above 0 (stress detected).
        let scoringMinute = result.minutes.first { $0.unix == scoringStart }
        XCTAssertNotNil(scoringMinute)
        XCTAssertEqual(scoringMinute?.method, .hrv)
        XCTAssertGreaterThan(scoringMinute?.index ?? 0, 0)
    }

    // MARK: - Empty input

    func testEmptyInputReturnsEmptyResult() {
        let result = StressEngineV2.build(samples: [], nowUnix: 1_700_049_600, calendar: utc)
        XCTAssertTrue(result.minutes.isEmpty)
        XCTAssertNotNil(result.reason)
        XCTAssertEqual(result.reason, "no retained sensor history")
    }

    // MARK: - Physiological day boundary

    func testPhysiologicalDayAttributesPostSleepMinutesToWakeDate() {
        // A sleep window ending at 07:00 local; a minute at 09:00 the same
        // morning must share the wake date, not the post-midnight calendar day.
        let calendar = Calendar.current
        let wake = Date(timeIntervalSince1970: 1_700_000_000)
        let wakeKey = calendar.dateKey(for: wake)
        let sleepStart = Int(wake.timeIntervalSince1970) - 8 * 3600
        let windows = [(start: sleepStart, end: Int(wake.timeIntervalSince1970))]
        let morning = Int(wake.timeIntervalSince1970) + 2 * 3600
        let key = StressEngineV2.physiologicalDayKey(morning, sleepWindows: windows, calendar: calendar)
        XCTAssertEqual(key, wakeKey)
    }

    func testPhysiologicalDayFallsBackToCalendarWithoutSleep() {
        let calendar = Calendar.current
        let unix = 1_700_000_000
        let key = StressEngineV2.physiologicalDayKey(unix, sleepWindows: [], calendar: calendar)
        XCTAssertEqual(key, calendar.dateKey(for: Date(timeIntervalSince1970: Double(unix))))
    }

    // MARK: - Legacy adapter (view consumption)

    func testLegacyAdapterProducesSeriesAndResult() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = samples.last!.unix
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertFalse(result.legacySeries.isEmpty)
        let live = result.legacyStressResult(now: Date(timeIntervalSince1970: Double(now)))
        XCTAssertNotNil(live.index)
        XCTAssertNil(live.reason)
        let split = result.legacyAwakeSplit
        XCTAssertNotNil(split.lowPct)
        XCTAssertEqual(split.windows, result.awakeSplit.windows)
    }

    func testLegacyAdapterUnavailableCarriesLastMeasured() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_000_000 + 3 * 86_400 + 20 * 60 // 20 minutes stale
        let result = StressEngineV2.build(samples: samples, nowUnix: now)
        let legacy = result.legacyStressResult(now: Date(timeIntervalSince1970: Double(now)))
        XCTAssertNil(legacy.index)
        XCTAssertNotNil(legacy.diagnostics?.lastUpdateUnix)
    }

    // MARK: - Durable persistence + idempotent replay

    func testStressStorePersistsAndReplaysIdempotently() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("stress-store-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try HistoryDatabase(url: directory)
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_000_000 + 3 * 86_400
        let result = StressEngineV2.build(samples: samples, nowUnix: now)

        let firstInsert = try database.commitStressMinutes(result.minutes,
                                                          modelVersion: StressEngineV2.modelVersion)
        XCTAssertEqual(firstInsert, result.minutes.count)
        // Replaying the identical minutes must not duplicate or mutate history.
        let secondInsert = try database.commitStressMinutes(result.minutes,
                                                            modelVersion: StressEngineV2.modelVersion)
        XCTAssertEqual(secondInsert, 0)

        let start = result.minutes.first!.unix
        let end = result.minutes.last!.unix
        let replayed = StressStore.replay(database: database, from: start, through: end)
        XCTAssertEqual(replayed, result.minutes)

        let latest = StressStore.latest(database: database, atOrBefore: now)
        XCTAssertEqual(latest?.unix, result.minutes.last?.unix)
        XCTAssertEqual(try database.stressMinuteCount(modelVersion: StressEngineV2.modelVersion),
                       result.minutes.count)
    }

    func testStressStoreModelVersionIsolatesMinutes() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("stress-store-mv-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try HistoryDatabase(url: directory)
        let minute = StressEngineV2.StressMinute(
            unix: 1_700_000_000, index: 1.0, unclampedScore: 1.0, method: .hrv,
            confidence: .high, source: .historical, rrBeats: 20, hr: 60,
            measuredDurationSeconds: 60, estimated: false, provenance: "test")
        try database.commitStressMinutes([minute], modelVersion: 1)
        // A different model version sees none of version 1's minutes.
        XCTAssertTrue(StressStore.replay(database: database, modelVersion: 2,
                                         from: minute.unix, through: minute.unix).isEmpty)
        XCTAssertEqual(StressStore.replay(database: database, modelVersion: 1,
                                          from: minute.unix, through: minute.unix).count, 1)
    }

    // MARK: - Production monitor source selection

    func testRelaunchWithEmptyHistoryRetainsQualifiedCalibrationWithoutInventingStress() throws {
        let defaults = UserDefaults.standard
        let key = "strap.stress.engine.v2.calibration.v2"
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }
        let now = 1_700_049_600
        let reference = StressEngineV2.QuietAwakeReference(
            hrMean: 60, hrMAD: 4, lnRMSSDMedian: log(45), lnRMSSDMAD: 0.2,
            calibrationDays: 3, dateRangeStart: now - 4 * 86_400, dateRangeEnd: now - 86_400)
        let saved = StressEngineV2.CalibrationRecord(
            reference: reference, lastCalibratedUnix: now - 1, eligibleDays: 3)
        defaults.set(try JSONEncoder().encode(saved), forKey: key)

        let result = StressEngineV2.build(samples: [], nowUnix: now, calendar: utc, reuseCalibration: true)
        XCTAssertEqual(result.reference, reference)
        XCTAssertTrue(result.diagnostics.baselineAdmission)
        XCTAssertTrue(result.minutes.isEmpty)
        XCTAssertNil(result.live)
        XCTAssertNil(StressEngineV2.build(samples: [], nowUnix: now + 15 * 86_400,
                                           calendar: utc, reuseCalibration: true).reference)
    }

    func testMonitorSelectsV2AndExpiresWithoutRebuild() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = samples.last!.unix
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        let legacy = StressResult(index: 2.9, reason: nil, diagnostics: nil)
        let legacyPoints = [StressPoint(unix: now, index: 2.9)]
        let recent = StressMonitorPresentation(v2: result, legacy: legacy, legacySeries: legacyPoints,
            now: Date(timeIntervalSince1970: Double(now)), calendar: utc)
        XCTAssertTrue(recent.usesV2)
        XCTAssertEqual(recent.index, result.live?.index)
        XCTAssertTrue(recent.isRecent)
        XCTAssertFalse(recent.series.isEmpty)
        XCTAssertNotEqual(recent.series, legacyPoints)
        let later = StressMonitorPresentation(v2: result, legacy: legacy, legacySeries: legacyPoints,
            now: Date(timeIntervalSince1970: Double(now + StressEngineV2.freshnessSeconds + 60)), calendar: utc)
        XCTAssertTrue(later.usesV2)
        XCTAssertFalse(later.isRecent)
        XCTAssertEqual(later.band, "LAST ESTIMATE")
    }

    func testMonitorFallsBackWhenV2HasNoEvidence() {
        let now = 1_700_049_600
        let result = StressEngineV2.build(samples: [], nowUnix: now, calendar: utc)
        let legacy = StressResult(index: 1.4, reason: nil, diagnostics: nil)
        let points = [StressPoint(unix: now, index: 1.4)]
        let monitor = StressMonitorPresentation(v2: result, legacy: legacy, legacySeries: points,
            now: Date(timeIntervalSince1970: Double(now)), calendar: utc)
        XCTAssertFalse(monitor.usesV2)
        XCTAssertEqual(monitor.index, 1.4)
        XCTAssertEqual(monitor.series, points)
    }

    func testMonitorDoesNotShowFutureV2AsCurrent() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = samples.last!.unix
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        let legacy = StressResult(index: nil, reason: "unavailable", diagnostics: nil)
        let monitor = StressMonitorPresentation(v2: result, legacy: legacy, legacySeries: [],
            now: Date(timeIntervalSince1970: Double(samples.first!.unix - 60)), calendar: utc)
        XCTAssertFalse(monitor.usesV2)
        XCTAssertNil(monitor.index)
        XCTAssertFalse(monitor.isRecent)
    }

    func testLiveRecordsPopulateStressWithoutHistoricalV18Samples() throws {
        let now = 1_700_049_600
        let calibrationSamples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60, startUnix: now - 3 * 86_400)
        let deviceID = "live-only-\(UUID().uuidString)"
        let key = StressEngineV2.calibrationDefaultsKey(deviceID: deviceID)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let token = try XCTUnwrap(LiveRRRecord.stressDeviceToken(deviceID))
        let refResult = StressEngineV2.build(samples: calibrationSamples, nowUnix: now,
            calendar: utc, reuseCalibration: true, deviceID: deviceID)
        XCTAssertTrue(refResult.diagnostics.baselineAdmission)
        XCTAssertNotNil(UserDefaults.standard.data(forKey: key))

        var liveRecords: [LiveRRRecord] = []
        let targetMinute = now + 600
        for offset in 0..<60 {
            let t = targetMinute + offset
            let sample = LiveSample(
                unix: t,
                heartRate: 68,
                rrIntervalsMS: [offset.isMultiple(of: 2) ? 840 : 880]
            )
            liveRecords.append(LiveRRRecord.received(sample, source: "WHOOP Type-40",
                at: Date(timeIntervalSince1970: Double(t)), stressEligibleDeviceToken: token))
        }
        // Invalid out-of-range RR intervals must still be filtered by quality gates.
        liveRecords.append(LiveRRRecord.received(
            LiveSample(unix: targetMinute + 60, heartRate: 68, rrIntervalsMS: [150, 3500]),
            source: "WHOOP Type-40",
            at: Date(timeIntervalSince1970: Double(targetMinute + 60)), stressEligibleDeviceToken: token
        ))

        let built = StressEngineV2.build(
            samples: [],
            liveRecords: liveRecords,
            priorDays: [],
            nowUnix: targetMinute + 120,
            calendar: utc,
            reuseCalibration: true,
            deviceID: deviceID
        )
        XCTAssertFalse(built.minutes.isEmpty, "Wear-qualified, matching live evidence should score before V18 catches up")
        XCTAssertEqual(built.minutes.first?.unix, targetMinute)
        XCTAssertGreaterThan(built.minutes.first?.rrBeats ?? 0, 10)
        XCTAssertEqual(built.minutes.first?.confidence, .low)
        XCTAssertEqual(built.minutes.first?.method, .hrv)
        XCTAssertFalse(built.diagnostics.historicalSync)

        // Confirm legacy decode plus unmatched identity cannot assert wrist contact.
        let untagged = liveRecords.map { row -> LiveRRRecord in
            var row = row
            row.stressEligibleDeviceToken = nil
            return row
        }
        let restored = try JSONDecoder().decode([LiveRRRecord].self, from: JSONEncoder().encode(untagged))
        let otherToken = try XCTUnwrap(LiveRRRecord.stressDeviceToken("different-" + deviceID))
        let other = liveRecords.map { row -> LiveRRRecord in
            var row = row
            row.stressEligibleDeviceToken = otherToken
            return row
        }
        for rejected in [restored, other] {
            let result = StressEngineV2.build(samples: [], liveRecords: rejected, nowUnix: targetMinute + 120,
                calendar: utc, reuseCalibration: true, deviceID: deviceID)
            XCTAssertTrue(result.minutes.isEmpty)
            XCTAssertFalse(result.diagnostics.wristContact)
        }
    }

    func testBoundedReplayKeepsRecentDeviceMinutesAfterFiftyThousandUnqualifiedRows() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("strap-stress-replay-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dbURL = directory.appendingPathComponent("history.sqlite")
        let writer = try HistoryDatabase(url: dbURL)
        let deviceID = "stress-replay-" + UUID().uuidString
        let key = StressEngineV2.calibrationDefaultsKey(deviceID: deviceID)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let token = try XCTUnwrap(LiveRRRecord.stressDeviceToken(deviceID))
        let other = try XCTUnwrap(LiveRRRecord.stressDeviceToken(deviceID + "-other"))
        let now = 1_700_049_600
        let target = now + 600
        let start = now - 86_400

        let historical = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60,
                                        startUnix: now - 3 * 86_400)
        XCTAssertTrue(StressEngineV2.build(samples: historical, nowUnix: now, calendar: utc,
                                            reuseCalibration: true, deviceID: deviceID)
            .diagnostics.baselineAdmission)
        XCTAssertNotNil(UserDefaults.standard.data(forKey: key))

        func row(_ id: String, _ unix: Int, token: String?, rr: [Int] = [840],
                 receipt: Bool = true, source: String = "WHOOP Type-40") -> LiveRRRecord {
            LiveRRRecord(id: id, source: source, receivedAtUnix: receipt ? Double(unix) : nil,
                         sample: LiveSample(unix: unix, heartRate: 68, rrIntervalsMS: rr),
                         stressEligibleDeviceToken: token)
        }
        let old = (0..<50_000).map { i in
            row("old-\(i)", start + i, token: i.isMultiple(of: 2) ? other : nil,
                receipt: i.isMultiple(of: 2))
        }
        let recent = (0..<60).map { i in
            row("new-\(i)", target + i, token: token, rr: [i.isMultiple(of: 2) ? 840 : 880])
        }
        let rejected = [
            row("wrong-token", target + 60, token: other),
            row("unknown-receipt", target + 61, token: token, receipt: false),
            row("bad-rr", target + 62, token: token, rr: [150, 3500]),
            row("bad-source", target + 63, token: token, source: "retained-live-RR-preferences")
        ]
        XCTAssertEqual(try writer.commitLiveRR(old + recent + rejected), 50_064)
        let reader = try HistoryDatabase(url: dbURL, readOnly: true)
        let through = target + 120
        var count = 0
        let selected = try StressEngineV2.retainedLiveRRForAnalysis(database: reader, samples: [],
            from: start, through: through, deviceID: deviceID, limit: 60,
            shouldContinue: { count += 1; return true })
        XCTAssertEqual(selected, recent)
        XCTAssertLessThan(count, 100, "The read must stop before decoding the old archive prefix.")
        let score = StressEngineV2.build(samples: [], liveRecords: selected, nowUnix: through,
                                         calendar: utc, reuseCalibration: true, deviceID: deviceID)
        XCTAssertEqual(score.minutes.first?.unix, target)
        XCTAssertEqual(score.minutes.first?.method, .hrv)
        XCTAssertFalse(score.diagnostics.historicalSync)

        var cancellationChecks = 0
        let canceled = try StressEngineV2.retainedLiveRRForAnalysis(database: reader, samples: [],
            from: start, through: through, deviceID: deviceID,
            shouldContinue: { cancellationChecks += 1; return cancellationChecks < 5 })
        XCTAssertTrue(canceled.isEmpty)
        XCTAssertEqual(cancellationChecks, 5)
    }

    func testVerifiedLiveDeviceRejectsOtherAndUnscopedSummaryReferences() throws {
        let deviceA = "stress-origin-" + UUID().uuidString
        let deviceB = "stress-current-" + UUID().uuidString
        let keyB = StressEngineV2.calibrationDefaultsKey(deviceID: deviceB)
        defer { UserDefaults.standard.removeObject(forKey: keyB) }
        let now = 1_700_049_600
        let start = now - 3 * 86_400
        let dataA = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60, startUnix: start)
        let refA = try XCTUnwrap(StressEngineV2.build(samples: dataA, nowUnix: now,
            calendar: utc, reuseCalibration: false, deviceID: deviceA).reference)
        func live(_ owner: String?, on device: String) -> StressEngineV2.QuietAwakeReference? {
            StressEngineV2.referenceForVerifiedDeviceLive(summaryReference: refA,
                summaryModelVersion: StressEngineV2.modelVersion, summaryDeviceID: owner,
                nowUnix: now, verifiedDeviceID: device)
        }
        XCTAssertEqual(live(deviceA, on: deviceA), refA)
        XCTAssertNil(live(deviceA, on: deviceB))
        XCTAssertNil(live(nil, on: deviceB))

        let dataB = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60, startUnix: start, rrMS: 880, hr: 68)
        let refB = try XCTUnwrap(StressEngineV2.build(samples: dataB, nowUnix: now,
            calendar: utc, reuseCalibration: true, deviceID: deviceB).reference)
        XCTAssertNotEqual(refA, refB)
        XCTAssertEqual(live(deviceA, on: deviceB), refB)
        XCTAssertEqual(live(nil, on: deviceB), refB)
    }

    func testPersonalArchiveDoesNotRelabelSharedHistoryOrReuseOldDeviceCalibration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("stress.sqlite")
        let db = try HistoryDatabase(url: dbURL)
        let deviceA = "band-A-" + UUID().uuidString
        let deviceB = "band-B-" + UUID().uuidString
        let personalKey = StressEngineV2.calibrationDefaultsKey()
        let bKey = StressEngineV2.calibrationDefaultsKey(deviceID: deviceB)
        let defaults = UserDefaults.standard
        let priorPersonal = defaults.object(forKey: personalKey)
        defaults.removeObject(forKey: personalKey)
        defer {
            defaults.set(priorPersonal, forKey: personalKey)
            defaults.removeObject(forKey: bKey)
        }

        let now = 1_700_049_600
        let historyStart = now - 3 * 86_400
        let aHistory = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60, startUnix: historyStart)
        let afterSwitch = StressEngineV2.buildPersonalArchive(samples: aHistory, nowUnix: now,
            calendar: utc, liveEvidenceDeviceID: deviceB)
        let personalReference = try XCTUnwrap(afterSwitch.reference)
        XCTAssertNil(defaults.data(forKey: bKey))
        XCTAssertNotNil(defaults.data(forKey: personalKey))
        XCTAssertGreaterThan(try StressStore.persistPersonalArchive(afterSwitch, to: db), 0)
        XCTAssertEqual(try db.stressMinuteCount(modelVersion: StressEngineV2.modelVersion, deviceID: deviceB), 0)
        let reopened = try HistoryDatabase(url: dbURL, readOnly: true)
        XCTAssertEqual(StressStore.replayPersonalArchive(database: reopened, from: historyStart,
                                                        through: now), afterSwitch.minutes)

        let bHistory = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60,
                                     startUnix: historyStart, rrMS: 880, hr: 68)
        let oldB = try XCTUnwrap(StressEngineV2.build(samples: bHistory, nowUnix: now,
            calendar: utc, reuseCalibration: true, deviceID: deviceB).reference)
        XCTAssertNotEqual(oldB, personalReference)
        let oldBBytes = try XCTUnwrap(defaults.data(forKey: bKey))

        let tokenA = try XCTUnwrap(LiveRRRecord.stressDeviceToken(deviceA))
        let tokenB = try XCTUnwrap(LiveRRRecord.stressDeviceToken(deviceB))
        let target = now + 600
        func records(_ token: String) -> [LiveRRRecord] {
            (0..<60).map { offset in
                let unix = target + offset
                return LiveRRRecord.received(LiveSample(unix: unix, heartRate: 68,
                    rrIntervalsMS: [offset.isMultiple(of: 2) ? 840 : 880]),
                    source: "WHOOP Type-40", at: Date(timeIntervalSince1970: Double(unix)),
                    stressEligibleDeviceToken: token)
            }
        }
        let end = target + 120
        let wrong = StressEngineV2.buildPersonalArchive(samples: [], liveRecords: records(tokenA),
            nowUnix: end, calendar: utc, liveEvidenceDeviceID: deviceB)
        XCTAssertTrue(wrong.minutes.isEmpty)
        let unverified = StressEngineV2.buildPersonalArchive(samples: [], liveRecords: records(tokenB),
            nowUnix: end, calendar: utc, liveEvidenceDeviceID: nil)
        XCTAssertTrue(unverified.minutes.isEmpty)
        let active = StressEngineV2.buildPersonalArchive(samples: [], liveRecords: records(tokenB),
            nowUnix: end, calendar: utc, liveEvidenceDeviceID: deviceB)
        XCTAssertEqual(active.minutes.first?.unix, target)
        XCTAssertEqual(active.minutes.first?.method, .hrv)
        XCTAssertEqual(active.reference, personalReference)
        XCTAssertEqual(try db.commitStressArchive(active, deviceID: deviceB), 1)
        XCTAssertEqual(try db.stressHistoryForDisplay(from: target, through: end, deviceID: deviceB), active.minutes)
        XCTAssertTrue(try db.stressHistoryForDisplay(from: target, through: end, deviceID: deviceA).isEmpty)
        XCTAssertTrue(try db.stressHistoryForDisplay(from: target, through: end, deviceID: nil).isEmpty)
        XCTAssertEqual(StressEngineV2.personalArchiveReferenceForVerifiedLive(personalReference: nil,
            personalModelVersion: nil, nowUnix: end, verifiedDeviceID: deviceB), personalReference)
        XCTAssertEqual(defaults.data(forKey: bKey), oldBBytes)
    }

    func testDeviceIDScopesCalibrationPersistence() throws {
        let deviceA = "band-A-\(UUID().uuidString)"
        let deviceB = "band-B-\(UUID().uuidString)"
        let keyA = StressEngineV2.calibrationDefaultsKey(deviceID: deviceA)
        let keyB = StressEngineV2.calibrationDefaultsKey(deviceID: deviceB)
        XCTAssertNotEqual(keyA, keyB)
        defer {
            UserDefaults.standard.removeObject(forKey: keyA)
            UserDefaults.standard.removeObject(forKey: keyB)
        }
        let now = 1_700_049_600
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60, startUnix: now - 3 * 86_400)
        // Opting out can compute a reference but must not write a device calibration.
        let noReuse = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc,
            reuseCalibration: false, deviceID: deviceA)
        XCTAssertNotNil(noReuse.reference)
        XCTAssertNil(UserDefaults.standard.data(forKey: keyA))

        let builtA = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc,
            reuseCalibration: true, deviceID: deviceA)
        let savedReference = try XCTUnwrap(builtA.reference)
        XCTAssertNotNil(UserDefaults.standard.data(forKey: keyA))

        let builtB = StressEngineV2.build(samples: [], nowUnix: now, calendar: utc,
            reuseCalibration: true, deviceID: deviceB)
        XCTAssertNil(builtB.reference, "Device B must not inherit Device A calibration")
        XCTAssertNil(UserDefaults.standard.data(forKey: keyB))
        let builtAFromCache = StressEngineV2.build(samples: [], nowUnix: now, calendar: utc,
            reuseCalibration: true, deviceID: deviceA)
        XCTAssertEqual(builtAFromCache.reference, savedReference)
    }

    func testMonitorPreservesMidnightContinuityAndDayBoundedSeriesFromPersistedMinutes() throws {
        // 2023-11-15 00:00:00 UTC is 1_700_006_400
        let midnight = 1_700_006_400
        let preMidnightMinute = StressEngineV2.StressMinute(
            unix: midnight - 60,
            index: 1.42,
            unclampedScore: 1.42,
            method: .hrv,
            confidence: .high,
            source: .historical,
            rrBeats: 55,
            hr: 64,
            measuredDurationSeconds: 60,
            estimated: false,
            provenance: "test"
        )
        let legacy = StressResult(index: nil, reason: "unavailable", diagnostics: nil)
        let twoMinutesPastMidnight = Date(timeIntervalSince1970: Double(midnight + 120))
        let presentation = StressMonitorPresentation(
            v2: nil,
            persistedMinutes: [preMidnightMinute],
            legacy: legacy,
            legacySeries: [],
            now: twoMinutesPastMidnight,
            calendar: utc
        )
        XCTAssertTrue(presentation.usesV2)
        XCTAssertTrue(presentation.isRecent)
        XCTAssertEqual(presentation.index, 1.42)
        XCTAssertEqual(presentation.lastUnix, midnight - 60)
        XCTAssertEqual(presentation.rollingSeries.map(\.unix), [preMidnightMinute.unix])
        XCTAssertTrue(presentation.series.isEmpty, "Today's chart series must remain scoped to today's calendar day")

        let staleTime = Date(timeIntervalSince1970: Double(midnight - 60 + StressEngineV2.freshnessSeconds + 30))
        let expired = StressMonitorPresentation(
            v2: nil,
            persistedMinutes: [preMidnightMinute],
            legacy: legacy,
            legacySeries: [],
            now: staleTime,
            calendar: utc
        )
        XCTAssertTrue(expired.usesV2)
        XCTAssertFalse(expired.isRecent)
        XCTAssertEqual(expired.band, "LAST ESTIMATE")
    }

    func testStressConflictPolicySurvivesRelaunchInBothOrders() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let t = 1_800_000_000
        let good = StressEngineV2.StressMinute(unix: t, index: 0, unclampedScore: 0, method: .hrv,
            confidence: .high, source: .historical, rrBeats: 60, hr: 60,
            measuredDurationSeconds: 60, estimated: false, provenance: "qualified zero")
        let rejected = StressEngineV2.StressMinute(unix: t, index: 0, unclampedScore: nil, method: .unavailable,
            confidence: .none, source: .none, rrBeats: 0, hr: nil,
            measuredDurationSeconds: 0, estimated: false, provenance: "off wrist")
        let weak = StressEngineV2.StressMinute(unix: t, index: 2, unclampedScore: nil, method: .hrOnly,
            confidence: .medium, source: .none, rrBeats: 0, hr: 80,
            measuredDurationSeconds: 3, estimated: false, provenance: "partial")
        do {
            let db = try HistoryDatabase(url: url)
            XCTAssertEqual(try db.commitStressMinutes([rejected], modelVersion: 2), 1)
            XCTAssertEqual(try db.commitStressMinutes([weak], modelVersion: 2), 1)
            XCTAssertEqual(try db.commitStressMinutes([good], modelVersion: 2), 1)
            XCTAssertEqual(try db.commitStressMinutes([weak, rejected, good], modelVersion: 2), 0)
        }
        let db = try HistoryDatabase(url: url, readOnly: true)
        let replay = try db.stressHistoryForDisplay(from: t, through: t, deviceID: nil)
        XCTAssertEqual(replay, [good])
        let legacy = StressResult(index: nil, reason: nil, diagnostics: nil)
        func show(_ age: Int, live: StressEngineV2.StressMinute? = nil) -> StressMonitorPresentation {
            StressMonitorPresentation(v2: nil, persistedMinutes: replay + [weak, rejected],
                legacy: legacy, legacySeries: [], now: Date(timeIntervalSince1970: Double(t + age)),
                calendar: utc, provisionalLive: live)
        }
        XCTAssertNil(show(-1).index)
        XCTAssertTrue(show(599).isRecent)
        XCTAssertFalse(show(600).isRecent)
        XCTAssertEqual(show(86_400).index, 0)
        XCTAssertNil(show(86_401).index)
        XCTAssertTrue(show(86_401).rollingSeries.isEmpty)
        let live = StressEngineV2.StressMinute(unix: t + 719, index: 1.3, unclampedScore: 1.3,
            method: .hrv, confidence: .low, source: .type40, rrBeats: 100, hr: 64,
            measuredDurationSeconds: 0, estimated: true, provenance: "verified RR")
        XCTAssertFalse(show(718, live: live).isRecent)
        XCTAssertEqual(show(719, live: live).index, 1.3)
        XCTAssertTrue(show(808, live: live).isProvisionalLive)
        XCTAssertEqual(show(809, live: live).band, "LAST ESTIMATE")
        XCTAssertEqual(show(809, live: live).lastUnix, t)
        XCTAssertEqual(show(809, live: live).rollingSeries.count, 1)
        XCTAssertFalse(show(720).isRecent, "disconnected")
        XCTAssertTrue(show(721, live: live).isRecent, "qualified input returned")
    }

    func testPartialBuildCannotMaskSameTimestampPersistedMinute() throws {
        let start = 1_700_049_600
        let t = start + 3 * 86_400
        let partial = StressEngineV2.build(samples: quietAwakeDays(dayCount: 3) +
            [quietMinute(unix: t)[0]], nowUnix: t + 1, calendar: utc)
        XCTAssertEqual(partial.minutes.last?.method, .unavailable)
        let saved = StressEngineV2.StressMinute(unix: t, index: 1.25, unclampedScore: nil, method: .hrv,
            confidence: .high, source: .historical, rrBeats: 60, hr: 60,
            measuredDurationSeconds: 60, estimated: false, provenance: "saved")
        let display = StressMonitorPresentation(v2: partial, persistedMinutes: [saved],
            legacy: StressResult(index: nil, reason: nil, diagnostics: nil), legacySeries: [],
            now: Date(timeIntervalSince1970: Double(t + 1)), calendar: utc)
        XCTAssertEqual(display.index, saved.index)
        XCTAssertEqual(display.rollingSeries.last?.unix, t)
    }

    /// Research receipt; the asserted invariants remain true if the production
    /// attribution is later corrected. Do not lock the known discrepancy in.
    func testShadowBoundaryWitnessWithExactHRSupport() throws {
        let t = 1_700_049_600
        let days = (1...3).map { d in
            DayMetrics(dateKey: JournalStore.dayKey(
                for: Date(timeIntervalSince1970: Double(t - d * 86400)), calendar: utc),
                state: "awake", restingHR: nil, lnRMSSD: nil, hrvWindowSeconds: 0,
                sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil, strain: nil,
                steps: nil, awakeLnRMSSD: log(40), awakeRestingHR: 65)
        }
        // RR values intentionally outside the allowed range: measured method
        // must be HR-only; its duration is the distinct qualified HR seconds.
        let rows = Array(quietMinute(unix: t, rrMS: 0).dropFirst())
        let times = Set(rows.map(\.unix))
        let workout = (start: t + 1, end: t + 59), sleep = (start: t - 60, end: t)
        let actualWorkout = StressEngineV2.build(samples: rows, workoutWindows: [workout],
            priorDays: days, nowUnix: t + 59, calendar: utc, deferCalibrationWrite: true)
        let actualSleep = StressEngineV2.build(samples: rows, sleepWindows: [sleep],
            priorDays: days, nowUnix: t + 59, calendar: utc, deferCalibrationWrite: true)
        for result in [actualWorkout, actualSleep] {
            let last = try XCTUnwrap(result.minutes.last)
            XCTAssertEqual(last.method, .hrOnly)
            XCTAssertEqual(last.measuredDurationSeconds, times.count)
        }
        let exactOutside = times.filter { !(workout.start...workout.end).contains($0) }.count
        let exactAsleep = times.filter { (sleep.start...sleep.end).contains($0) }.count
        XCTAssertEqual(times.count, 59)
        XCTAssertEqual(exactOutside, 0)
        XCTAssertEqual(exactAsleep, 0)
        print("shadow-boundary HR-only: observed=\(times.count) outside production=\(actualWorkout.outsideWorkoutSplit.measuredDurationSeconds) exact=\(exactOutside); sleep production=\(actualSleep.sleepSplit.measuredDurationSeconds) exact=\(exactAsleep)")
    }

    func testDailyStressSplitsKeepWorkoutAndSleepBoundariesSeparate() {
        let t = 1_700_049_600 + 3 * 86_400
        let samples = quietAwakeDays(dayCount: 3) + quietMinute(unix: t)
            + quietMinute(unix: t + 60) + quietMinute(unix: t + 120)
        let result = StressEngineV2.build(samples: samples,
            sleepWindows: [(start: t, end: t + 59)],
            workoutWindows: [(start: t + 60, end: t + 119)], nowUnix: t + 179, calendar: utc)
        XCTAssertEqual(result.sleepSplit.windows, 1)
        XCTAssertEqual(result.awakeSplit.windows, 2)
        XCTAssertEqual(result.outsideWorkoutSplit.windows, 1)
    }

    func testCancelledBuildDoesNotChangePersonalCalibration() throws {
        let key = StressEngineV2.calibrationDefaultsKey()
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: key)
        defer { defaults.set(previous, forKey: key) }
        defaults.removeObject(forKey: key)
        let samples = quietAwakeDays(dayCount: 3)
        var pending = StressEngineV2.buildPersonalArchive(samples: samples,
            nowUnix: try XCTUnwrap(samples.last).unix, calendar: utc, liveEvidenceDeviceID: nil,
            deferCalibrationWrite: true)
        XCTAssertNotNil(pending.calibrationToSave)
        XCTAssertNil(defaults.data(forKey: key))
        StressEngineV2.acceptPersonalCalibration(&pending)
        XCTAssertNil(pending.calibrationToSave)
        XCTAssertNotNil(defaults.data(forKey: key))
    }

    func testStressPublicationStatesCoverageSeparationAndDurablePendingOnRelaunch() {
        let now = Date(timeIntervalSince1970: 1_800_049_600)
        let nowUnix = Int(now.timeIntervalSince1970)
        let emptyLegacy = StressResult(index: nil, reason: "Awaiting quiet awake baseline", diagnostics: nil)

        // 1. Durable completion without canonical publication stays analyzing/metricsPending on launch.
        XCTAssertEqual(
            HistorySyncPresentation(
                preparing: false, receiving: false, validating: false,
                saving: false, analyzing: false, failed: false,
                incomplete: false, hasDurableCompletion: true, metricsPending: true
            ),
            .analyzing
        )

        let defaults = UserDefaults.standard
        let syncKey = "strap.history.lastComplete.v1"
        let pubKey = "strap.history.lastPublishedCanonical.v1"
        let revKey = "strap.history.publishedRevision.v1"
        let incompleteKey = "strap.history.incomplete.v1"
        let prevIncomplete = defaults.object(forKey: incompleteKey)
        let prevSync = defaults.object(forKey: syncKey)
        let prevPub = defaults.object(forKey: pubKey)
        let prevRev = defaults.object(forKey: revKey)
        defer {
            if let prevSync { defaults.set(prevSync, forKey: syncKey) } else { defaults.removeObject(forKey: syncKey) }
            if let prevPub { defaults.set(prevPub, forKey: pubKey) } else { defaults.removeObject(forKey: pubKey) }
            if let prevRev { defaults.set(prevRev, forKey: revKey) } else { defaults.removeObject(forKey: revKey) }
            if let prevIncomplete { defaults.set(prevIncomplete, forKey: incompleteKey) } else { defaults.removeObject(forKey: incompleteKey) }
        }
        let durableReceipt = Date(timeIntervalSince1970: 1_800_049_500)
        defaults.set(durableReceipt, forKey: syncKey)
        defaults.removeObject(forKey: pubKey)
        defaults.removeObject(forKey: revKey)
        // This fixture represents a completed transfer, not an interrupted one.
        defaults.removeObject(forKey: incompleteKey)

        let relaunched = BandLink(restoreIdentifier: nil)
        XCTAssertEqual(relaunched.lastHistorySyncAt, durableReceipt)
        XCTAssertNil(relaunched.lastPublishedHistorySyncAt)
        XCTAssertTrue(relaunched.isCanonicalMetricsPending)
        XCTAssertEqual(relaunched.historySyncPresentation, .analyzing)
        let pendingPres = relaunched.stressPresentation(now: now)
        XCTAssertEqual(pendingPres.publicationStatus, .metricsPending)
        XCTAssertEqual(pendingPres.missingState, "METRICS PENDING")
        XCTAssertEqual(pendingPres.homeDetail, "Metrics pending")

        // 2. Old model version suppressed by StressMonitorPresentation while preserving R18 history
        let oldDiag = StressEngineV2.StressEngineDiagnostics(
            baselineAdmission: true, rrCoverage: true, motionEligibility: true,
            wristContact: true, historicalSync: true, cachePublished: true,
            staleTimestamps: false, liveRRConsumer: false,
            eligibleCalibrationDays: 3, totalCalibrationDays: 3,
            rejectedMinutes: 0, totalMinutes: 1, sources: [.historical],
            modelVersion: StressEngineV2.modelVersion - 1
        )
        let emptySplit = StressEngineV2.StressSplitV2(
            lowPct: nil, mediumPct: nil, highPct: nil, windows: 0,
            measuredDurationSeconds: 0, estimatedDurationSeconds: 0,
            reason: "old", dateKey: "", coveragePct: 0
        )
        let oldResult = StressEngineV2.Result(
            minutes: [], latest: nil, live: nil, lastMeasured: nil,
            awakeSplit: emptySplit, sleepSplit: emptySplit,
            outsideWorkoutSplit: emptySplit, reference: nil, calibration: nil,
            reason: "old", diagnostics: oldDiag
        )
        let staleMinute = StressEngineV2.StressMinute(
            unix: nowUnix - StressEngineV2.freshnessSeconds - 300,
            index: 1.4, unclampedScore: 1.4, method: .hrv, confidence: .high,
            source: .historical, rrBeats: 70, hr: 64,
            measuredDurationSeconds: 60, estimated: false, provenance: "r18"
        )
        let stalePres = StressMonitorPresentation(
            v2: oldResult, persistedMinutes: [staleMinute],
            legacy: emptyLegacy, legacySeries: [], now: now, calendar: utc,
            metricsPending: false, verifiedLiveCoverageSeconds: 42, generalLiveCoverageSeconds: 110
        )
        XCTAssertEqual(stalePres.publicationStatus, .staleRetained)
        XCTAssertEqual(stalePres.band, "LAST ESTIMATE")
        XCTAssertEqual(stalePres.index, 1.4)
        XCTAssertFalse(stalePres.rollingSeries.isEmpty)
        XCTAssertEqual(stalePres.verifiedLiveCoverageSeconds, 42)
        XCTAssertEqual(stalePres.generalLiveCoverageSeconds, 110)

        // 3. Actionable Home detail never collapses missing V2 state into "No reading"
        let insufficient = StressMonitorPresentation(
            v2: nil, persistedMinutes: [], legacy: emptyLegacy, legacySeries: [],
            now: now, calendar: utc, metricsPending: false,
            verifiedLiveCoverageSeconds: 37, generalLiveCoverageSeconds: 37,
            streamDiagnosticReason: .prolongedAbsentRR
        )
        XCTAssertEqual(insufficient.publicationStatus, .insufficientEvidence)
        XCTAssertEqual(insufficient.homeDetail, "Live RR 37/120s")

        let noRR = StressMonitorPresentation(
            v2: nil, persistedMinutes: [], legacy: emptyLegacy, legacySeries: [],
            now: now, calendar: utc, metricsPending: false,
            verifiedLiveCoverageSeconds: 0, generalLiveCoverageSeconds: 0,
            streamDiagnosticReason: .prolongedAbsentRR
        )
        XCTAssertEqual(noRR.homeDetail, "HR only · no live RR")
    }
}

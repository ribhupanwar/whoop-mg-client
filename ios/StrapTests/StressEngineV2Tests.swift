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

    func testProvisionalLiveHROnlyUsesPersonalCalibrationWithoutInventedRR() {
        let now = 1_700_400_000
        let reference = StressEngineV2.QuietAwakeReference(
            hrMean: 60, hrMAD: 5, lnRMSSDMedian: 3.7, lnRMSSDMAD: 0.25,
            calibrationDays: 3, dateRangeStart: now - 3 * 86_400,
            dateRangeEnd: now - 60
        )
        let point = StressEngineV2.estimateLiveHeartRate(
            hr: 75, observedUnix: now - 1, reference: reference,
            nowUnix: now, onWrist: true, workoutActive: false
        )
        XCTAssertEqual(point?.method, .hrOnly)
        XCTAssertEqual(point?.confidence, .low)
        XCTAssertEqual(point?.source, .none)
        XCTAssertEqual(point?.index, 3)
        XCTAssertEqual(point?.rrBeats, 0)
        XCTAssertEqual(point?.measuredDurationSeconds, 0)
        XCTAssertEqual(point?.estimated, true)
        XCTAssertTrue(point?.provenance.contains("motion unverified") == true)
    }

    func testProvisionalLiveHRRejectsStaleOffWristWorkoutAndMotion() {
        let now = 1_700_400_000
        let reference = StressEngineV2.QuietAwakeReference(
            hrMean: 60, hrMAD: 5, lnRMSSDMedian: 3.7, lnRMSSDMAD: 0.25,
            calibrationDays: 3, dateRangeStart: now - 3 * 86_400,
            dateRangeEnd: now - 60
        )
        func point(
            _ timestamp: Int? = nil, _ wrist: Bool = true,
            _ workout: Bool = false, _ motion: Double? = nil
        ) -> StressEngineV2.StressMinute? {
            StressEngineV2.estimateLiveHeartRate(
                hr: 75, observedUnix: timestamp ?? now, reference: reference,
                nowUnix: now, onWrist: wrist, workoutActive: workout,
                motionG: motion
            )
        }
        XCTAssertNil(point(now - 11))
        XCTAssertNil(point(now + 1))
        XCTAssertNil(point(now, false))
        XCTAssertNil(point(now, true, true))
        XCTAssertNil(point(now, true, false, 0.4))
        XCTAssertNil(point(now, true, false, .nan))
        XCTAssertNotNil(point(now, true, false, 0.01))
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

    func testMonitorLabelsProvisionalLiveHROnlyAndDoesNotInventHistory() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = samples.last!.unix + 20
        let result = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        guard let reference = result.reference else {
            XCTFail("Expected personal reference")
            return
        }
        let provisional = StressEngineV2.estimateLiveHeartRate(
            hr: 75, observedUnix: now - 1, reference: reference,
            nowUnix: now, onWrist: true, workoutActive: false
        )
        let legacy = StressResult(index: 2.9, reason: nil, diagnostics: nil)
        let monitor = StressMonitorPresentation(
            v2: result, legacy: legacy, legacySeries: [],
            now: Date(timeIntervalSince1970: Double(now)),
            calendar: utc, provisionalLive: provisional
        )
        XCTAssertTrue(monitor.isProvisionalLive)
        XCTAssertEqual(monitor.index, provisional?.index)
        XCTAssertEqual(monitor.method, .hrOnly)
        XCTAssertEqual(monitor.confidence, .low)
        XCTAssertTrue(monitor.status.contains("Live HR"))
        // Live HR fallback must not be backfilled as historical observations.
        XCTAssertEqual(monitor.series.count,
                       result.minutes.filter {
                           utc.isDate(Date(timeIntervalSince1970: Double($0.unix)),
                                      inSameDayAs: Date(timeIntervalSince1970: Double(now)))
                       }.count)
        let stale = StressMonitorPresentation(
            v2: result, legacy: legacy, legacySeries: [],
            now: Date(timeIntervalSince1970: Double(now + 91)),
            calendar: utc, provisionalLive: provisional
        )
        XCTAssertFalse(stale.isProvisionalLive)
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
}

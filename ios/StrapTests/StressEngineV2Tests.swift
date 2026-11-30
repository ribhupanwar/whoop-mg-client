import XCTest
@testable import Strap

final class StressEngineV2Tests: XCTestCase {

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
                rrIntervalsMS: [rrMS + (offset.isMultiple(of: 2) ? 20 : -20)],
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

    /// N consecutive days of quiet-awake data, starting at midnight UTC.
    /// Each day has `quietMinutesPerDay` minutes with valid RR and HR.
    private func quietAwakeDays(
        dayCount: Int, quietMinutesPerDay: Int = 60, startUnix: Int = 1_700_006_400,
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
                            rrIntervalsMS: [rrMS + (offset.isMultiple(of: 2) ? 20 : -20)],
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
        let result = StressEngineV2.build(samples: samples, nowUnix: 1_700_006_400 + 172_800)
        XCTAssertNil(result.reference)
        XCTAssertNotNil(result.reason)
        XCTAssertTrue(result.reason?.contains("days") == true)
        XCTAssertNil(result.latest)
        XCTAssertTrue(result.minutes.isEmpty)
    }

    func testThreeCalibrationDaysProducesReferenceAndScores() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_006_400 + 2 * 86_400 + 3600 - 1
        let result = StressEngineV2.build(samples: samples, nowUnix: now)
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
        let now = 1_700_006_400 + 20 * 86_400
        let result = StressEngineV2.build(samples: samples, nowUnix: now)
        XCTAssertEqual(result.reference?.calibrationDays, 14)
    }

    // MARK: - HR-only fallback

    func testHROnlyFallbackWhenRRMissing() {
        // 3 days of data with HR but no RR intervals.
        var samples: [V18Sample] = []
        let daySeconds = 86_400
        let start = 1_700_006_400
        for day in 0..<3 {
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
        let now = start + 3 * daySeconds
        let result = StressEngineV2.build(samples: samples, nowUnix: now)
        XCTAssertNotNil(result.reference)
        let hrOnlyMinutes = result.minutes.filter { $0.method == .hrOnly }
        XCTAssertFalse(hrOnlyMinutes.isEmpty)
        for m in hrOnlyMinutes {
            XCTAssertEqual(m.confidence, .medium)
            XCTAssertEqual(m.rrBeats, 0)
            XCTAssertEqual(m.source, .none)
        }
    }

    // MARK: - Motion gating

    func testHighMotionDisqualifiesHRVScoring() {
        var samples: [V18Sample] = []
        let daySeconds = 86_400
        let start = 1_700_006_400
        for day in 0..<3 {
            let dayStart = start + day * daySeconds
            for minute in 0..<120 {
                let minuteStart = dayStart + minute * 60
                let motion: Double = minute < 60 ? 0.01 : 0.5 // full quiet hour then motion
                for offset in 0..<60 {
                    samples.append(
                        V18Sample(
                            header: makeHeader(unix: minuteStart + offset),
                            heartRate: 60,
                            rrIntervalsMS: [1000 + (offset.isMultiple(of: 2) ? 20 : -20)],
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
        let result = StressEngineV2.build(samples: samples, nowUnix: now)
        XCTAssertNotNil(result.reference)
        // Quiet minutes should score via HRV; moving minutes should not.
        let quietMinutes = result.minutes.filter { m in
            m.method == .hrv || m.method == .hrOnly
        }
        let movingMinutes = result.minutes.filter { m in
            m.method == .unavailable && m.provenance.contains("motion")
        }
        XCTAssertGreaterThan(quietMinutes.count, 0)
        XCTAssertGreaterThan(movingMinutes.count, 0)
    }

    // MARK: - EMA smoothing

    func testEMASmoothingResetsAcrossGaps() {
        // 3 days of data with a gap in the middle.
        var samples: [V18Sample] = []
        let daySeconds = 86_400
        let start = 1_700_006_400
        // Day 1: quiet
        samples.append(contentsOf: quietAwakeDays(dayCount: 1, quietMinutesPerDay: 60, startUnix: start))
        samples.append(contentsOf: quietAwakeDays(dayCount: 1, quietMinutesPerDay: 60, startUnix: start + daySeconds))
        // Gap: skip day 3; day 4 is the third observed calibration day.
        samples.append(contentsOf: quietAwakeDays(dayCount: 1, quietMinutesPerDay: 60, startUnix: start + 3 * daySeconds))
        let now = start + 3 * daySeconds + 3600
        let result = StressEngineV2.build(samples: samples, nowUnix: now)
        XCTAssertNotNil(result.reference)
        // Minutes after the gap should not be EMA-contaminated by pre-gap values.
        // The first post-gap minute should have estimated == false (fresh EMA seed).
        let postGap = result.minutes.first { $0.unix >= start + 3 * daySeconds }
        XCTAssertNotNil(postGap)
        XCTAssertFalse(postGap?.estimated ?? true)
    }

    // MARK: - Day splits

    func testAwakeSplitHasDistribution() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_006_400 + 2 * 86_400 + 3600 - 1
        let result = StressEngineV2.build(samples: samples, nowUnix: now)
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
        let now = 1_700_006_400 + 2 * 86_400 + 3600 - 1
        let result = StressEngineV2.build(samples: samples, nowUnix: now)
        XCTAssertNil(result.sleepSplit.lowPct)
        XCTAssertEqual(result.sleepSplit.windows, 0)
        XCTAssertNotNil(result.sleepSplit.reason)
    }

    // MARK: - Freshness

    func testLiveMinuteWithinFreshnessGate() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_006_400 + 2 * 86_400 + 3600 - 1
        let result = StressEngineV2.build(samples: samples, nowUnix: now)
        // The last minute should be within the 10-minute freshness gate.
        XCTAssertNotNil(result.live)
        XCTAssertEqual(result.live?.unix, result.latest?.unix)
    }

    func testLastMeasuredMayBeStale() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_006_400 + 2 * 86_400 + 3600 + 20 * 60 // 20 minutes after last data
        let result = StressEngineV2.build(samples: samples, nowUnix: now)
        // Live should be nil (stale), but lastMeasured should still be available.
        XCTAssertNil(result.live)
        XCTAssertNotNil(result.lastMeasured)
    }

    // MARK: - Diagnostics

    func testDiagnosticsReportsCalibrationAndSources() {
        let samples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_006_400 + 2 * 86_400 + 3600 - 1
        let result = StressEngineV2.build(samples: samples, nowUnix: now)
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
        let now = 1_700_006_400 + 2 * 86_400 + 3600 - 1
        let first = StressEngineV2.build(samples: samples, nowUnix: now)
        let second = StressEngineV2.build(samples: samples, nowUnix: now)
        XCTAssertEqual(first.minutes, second.minutes)
        XCTAssertEqual(first.awakeSplit, second.awakeSplit)
        XCTAssertEqual(first.reference, second.reference)
    }

    // MARK: - Stress source separation

    func testLiveRRSourceNotDoubleCountedWithHistorical() {
        let historical = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60)
        let now = 1_700_006_400 + 2 * 86_400 + 3600 - 1
        // Add a live Type-40 record overlapping the last historical minute.
        let lastMinute = (now / 60) * 60
        let liveRecord = LiveRRRecord.received(
            LiveSample(unix: lastMinute, heartRate: 60, rrIntervalsMS: [1000, 1000]),
            source: "WHOOP Type-40"
        )
        let result = StressEngineV2.build(
            samples: historical, liveRecords: [liveRecord], nowUnix: now
        )
        XCTAssertNotNil(result.reference)
        // The overlapping minute should prefer the live source (Type-40).
        let liveMinute = result.minutes.first { $0.unix == lastMinute }
        XCTAssertNotNil(liveMinute)
        XCTAssertEqual(liveMinute?.source, .type40)
    }

    // MARK: - HRV deviation produces expected stress index

    func testLowerHRVThanBaselineProducesPositiveStress() {
        // Calibrate with alternating RR around 1000ms (40ms RMSSD).
        // Score with lower beat-to-beat variation at the same mean RR.
        let calibrationSamples = quietAwakeDays(dayCount: 3, quietMinutesPerDay: 60, rrMS: 1000, hr: 60)
        // Add a scoring window with 10ms RMSSD.
        var scoringSamples = calibrationSamples
        let scoringStart = 1_700_006_400 + 3 * 86_400
        for offset in 0..<300 {
            scoringSamples.append(
                V18Sample(
                    header: makeHeader(unix: scoringStart + offset),
                    heartRate: 60,
                    rrIntervalsMS: [1000 + (offset.isMultiple(of: 2) ? 5 : -5)],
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
        let result = StressEngineV2.build(samples: scoringSamples, nowUnix: now)
        // The low-HRV minute should score above 0 (stress detected).
        let scoringMinute = result.minutes.first { $0.unix == scoringStart }
        XCTAssertNotNil(scoringMinute)
        XCTAssertGreaterThan(scoringMinute?.index ?? -1, 0)
    }

    // MARK: - Empty input

    func testEmptyInputReturnsEmptyResult() {
        let result = StressEngineV2.build(samples: [], nowUnix: 1_700_006_400)
        XCTAssertTrue(result.minutes.isEmpty)
        XCTAssertNotNil(result.reason)
        XCTAssertEqual(result.reason, "no retained sensor history")
    }
}

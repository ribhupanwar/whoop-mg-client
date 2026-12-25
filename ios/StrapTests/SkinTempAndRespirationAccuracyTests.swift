import XCTest
@testable import Strap

final class SkinTempAndRespirationAccuracyTests: XCTestCase {
    private func sample(
        _ unix: Int,
        hr: Int = 60,
        rr: [Int] = [950],
        motion: Double? = 0.005,
        temp: Double? = 34.2,
        aux1: Double? = 32.1,
        aux2: Double? = 32.9
    ) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18,
                flags: 0x80,
                recordIndex: UInt32(unix),
                unix: UInt32(unix),
                subsecQ15: 0
            ),
            heartRate: hr,
            rrIntervalsMS: rr,
            dynamicAccelG: motion,
            skinTempC: temp,
            tempAux1C: aux1,
            tempAux2C: aux2
        )
    }

    private func overnightSession(start: Int = 1_799_000_000, hours: Int = 8) -> SleepSession {
        let end = start + hours * 3600
        return SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: start,
            startUnix: start,
            endUnix: end,
            staging: SleepStaging.unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            sourceEndUnix: end,
            bandSleepConfirmed: true,
            timezoneIdentifier: "UTC"
        )
    }

    // MARK: - NightTemperature representative coverage & warm-up filtering

    func testWholeRowRetransmissionsAndRoundingMatchTemperatureReplayVectors() {
        let start = 1_000_000
        let short = overnightSession(start: start, hours: 1)
        let good = (0..<300).map { sample(start + $0) }
        let dropout = (0..<300).map { sample(start + $0, hr: 0) }
        for rows in [good + dropout, dropout + good] {
            let reading = NightTemperature.measure(rows, session: short)
            XCTAssertEqual(reading.celsius, 34.2)
            XCTAssertEqual(reading.seconds, 300)
        }
        let richerWithoutTemp = (0..<300).map { sample(start + $0, rr: [810, 820], temp: nil) }
        for rows in [good + richerWithoutTemp, richerWithoutTemp + good] {
            let reading = NightTemperature.measure(rows, session: short)
            XCTAssertNil(reading.celsius)
            XCTAssertEqual(reading.seconds, 0)
        }

        let end = start + 7202
        let night = SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: .unavailable, heartRate: [],
            movementBouts: 0, isEdited: false)
        var rows = (0..<1800).map { sample(start + $0 * 4) }
        let below = NightTemperature.funnel(rows, session: night)
        XCTAssertEqual(below.requiredEligibleSeconds, 1801)
        XCTAssertNil(below.candidateCelsius)
        rows.append(sample(start + 7200))
        XCTAssertEqual(NightTemperature.measure(rows, session: night).celsius, 34.2)
    }

    func testSparse300sInsideEightHourSleepIsRejected() {
        let session = overnightSession()
        let rows = (0..<300).map { sample(session.startUnix + $0, temp: 33.9) }
        let funnel = NightTemperature.funnel(rows, session: session)
        XCTAssertNil(funnel.candidateCelsius)
        XCTAssertEqual(funnel.eligibleSeconds, 300)
        XCTAssertEqual(funnel.requiredEligibleSeconds, 7200)
    }

    func testConcentratedFirstThirdOnlyIsRejected() {
        let session = overnightSession()
        let rows = (0..<8000).map { sample(session.startUnix + $0, temp: 33.9) }
        let funnel = NightTemperature.funnel(rows, session: session)
        XCTAssertNil(funnel.candidateCelsius)
        XCTAssertEqual(funnel.coveredThirds, 1)
    }

    func testWarmupAndElevatedMotionAreExcludedWhenQuietStillnessSuffices() throws {
        let session = overnightSession()
        var rows: [V18Sample] = []
        // First 15 minutes cold warm-up (30.2C) + higher-motion sleep segments (0.025g, 31.8C).
        rows.append(contentsOf: (0..<900).map { sample(session.startUnix + $0, motion: 0.005, temp: 30.2) })
        rows.append(contentsOf: (1000..<3000).map { sample(session.startUnix + $0, motion: 0.025, temp: 31.8) })
        // Quiet stillness (< 0.015g) across all three thirds at 34.4C.
        for offset in [4000, 12000, 20000] {
            rows.append(contentsOf: (0..<3000).map { sample(session.startUnix + offset + $0, motion: 0.005, temp: 34.4) })
        }
        let funnel = NightTemperature.funnel(rows, session: session)
        let celsius = try XCTUnwrap(funnel.candidateCelsius)
        XCTAssertEqual(celsius, 34.4, accuracy: 0.01)
        XCTAssertEqual(funnel.aggregationStrategy, "representative-median")
        XCTAssertEqual(funnel.thermalShadow?.postWarmupStillTrimmedC ?? .nan, 34.4, accuracy: 0.01)
        XCTAssertNotNil(funnel.thermalShadow)
    }

    func testDuplicateTemperatureRecordsAreDeduplicated() {
        let session = overnightSession()
        let partial = (0..<3600).map { sample(session.startUnix + $0 * 2, temp: 34.1) }
        let funnel = NightTemperature.funnel(partial + partial, session: session)
        XCTAssertEqual(funnel.uniqueSeconds, 3600)
        XCTAssertNil(funnel.candidateCelsius)
    }

    // MARK: - Baseline protection against partial overnight fixtures

    func testPartialEightHourNightDoesNotContaminatePersonalTemperatureBaseline() {
        let baseStart = 1_793_491_200 // 2026-11-01 00:00:00 UTC, matching the fixture's keys
        var days: [DayMetrics] = []
        // 7 representative nights at 34.0C (75% overnight coverage).
        for idx in 0..<7 {
            let s = baseStart + idx * 86_400
            let e = s + 28_799
            days.append(DayMetrics(
                dateKey: String(format: "2026-11-%02d", idx + 1),
                state: "sleep",
                restingHR: 60, lnRMSSD: log(45), hrvWindowSeconds: 1800,
                sleepHours: 8, sleepStartUnix: s, sleepEndUnix: e,
                strain: nil, steps: nil, sleepDurationReliable: true,
                respiratoryRate: 18.0, sleepPerformancePct: nil,
                restingHRWindowSeconds: 1800, respiratoryWindows: 50,
                skinTemperatureC: 34.0, skinTemperatureSeconds: 20_000,
                skinTemperatureSource: NightTemperature.source, oxygenCandidatePct: 97
            ))
        }
        // 1 unrepresentative partial 8h night (600s << 25% of 8h) with extreme skew (31.0C).
        let ps = baseStart + 7 * 86_400
        days.append(DayMetrics(
            dateKey: "2026-11-08",
            state: "sleep",
            restingHR: 60, lnRMSSD: log(45), hrvWindowSeconds: 600,
            sleepHours: 8, sleepStartUnix: ps, sleepEndUnix: ps + 28_799,
            strain: nil, steps: nil, sleepDurationReliable: true,
            respiratoryRate: 18.0, sleepPerformancePct: nil,
            restingHRWindowSeconds: 600, respiratoryWindows: 10,
            skinTemperatureC: 31.0, skinTemperatureSeconds: 600,
            skinTemperatureSource: NightTemperature.source, oxygenCandidatePct: 97
        ))
        // Current night (34.4C, full coverage): deviation must compare against 34.0C (+0.4C), not 33.625C.
        let cs = baseStart + 8 * 86_400
        let ce = cs + 28_800
        let current = DayMetrics(
            dateKey: "2026-11-09",
            state: "sleep",
            restingHR: 60, lnRMSSD: log(45), hrvWindowSeconds: 1800,
            sleepHours: 8, sleepStartUnix: cs, sleepEndUnix: ce - 1,
            strain: nil, steps: nil, sleepDurationReliable: true,
            respiratoryRate: 18.0, sleepPerformancePct: nil,
            restingHRWindowSeconds: 1800, respiratoryWindows: 50,
            skinTemperatureC: 34.4, skinTemperatureSeconds: 20_000,
            skinTemperatureSource: NightTemperature.source, oxygenCandidatePct: 97
        )
        days.append(current)
        let session = overnightSession(start: cs, hours: 8)
        let monitor = HealthMonitor.make(days: days, session: session)
        XCTAssertEqual(monitor[.temperature].value ?? .nan, 0.4, accuracy: 0.01)
        XCTAssertEqual(monitor[.temperature].baselineDays, 7)
    }

    // MARK: - Respiration wall-clock alignment, gaps, ectopics, harmonics, cache invalidation

    func testIntermittentEmptySecondsAlignOnWallClock() throws {
        let phase = 2.0 * .pi * (16.0 / 60.0)
        var bySecond = [[Int]](repeating: [], count: 720)
        var t = 0.4
        while t < 720.0 {
            let rr = Int((1050.0 + 90.0 * sin(phase * t)).rounded())
            bySecond[Int(t)].append(rr)
            t += Double(rr) / 1000.0
        }
        XCTAssertGreaterThan(bySecond.filter(\.isEmpty).count, 20)
        let rows = (0..<720).map { idx in
            sample(1_000 + idx, hr: 57, rr: bySecond[idx])
        }
        let result = Respiration.estimate(rows)
        let bpm = try XCTUnwrap(result.breathsPerMinute)
        XCTAssertEqual(bpm, 16.0, accuracy: 0.7)
    }

    func testEctopicBeatsAndOutOfBandSlowSignalAreRejected() {
        let phaseSlow = 2.0 * .pi * (5.0 / 60.0)
        let slowRows = (0..<900).map { idx in
            sample(2_000 + idx, rr: [Int((1000.0 + 80.0 * sin(phaseSlow * Double(idx))).rounded())])
        }
        XCTAssertNil(Respiration.estimate(slowRows).breathsPerMinute)

        let phase16 = 2.0 * .pi * (16.0 / 60.0)
        let ectopicRows = (0..<480).map { idx -> V18Sample in
            let base = Int((1000.0 + 70.0 * sin(phase16 * Double(idx))).rounded())
            return sample(4_000 + idx, rr: [idx % 8 == 0 ? Int(Double(base) * 1.45) : base])
        }
        XCTAssertNil(Respiration.estimate(ectopicRows).breathsPerMinute)
    }

    func testSecondHarmonicPrefersFundamentalRate() throws {
        let f1 = 2.0 * .pi * (12.0 / 60.0)
        let f2 = 2.0 * .pi * (24.0 / 60.0)
        let rows = (0..<720).map { idx in
            let ms = Int((1000.0 + 80.0 * sin(f1 * Double(idx)) + 85.0 * sin(f2 * Double(idx))).rounded())
            return sample(6_000 + idx, rr: [ms])
        }
        let result = Respiration.estimate(rows)
        let bpm = try XCTUnwrap(result.breathsPerMinute)
        XCTAssertEqual(bpm, 12.0, accuracy: 0.7)
    }

    func testDayContextRecipeInvalidationPreservesDailyKeyPrefix() {
        XCTAssertEqual(DailyAnalysis.respirationRecipe, 7)
        XCTAssertEqual(DailyAnalysis.temperaturePersistenceRecipe, 2)
        XCTAssertTrue(HistoryAnalysisCache.dailyKey("2026-12-12").hasPrefix("day-accuracy-v3:"))
    }
}

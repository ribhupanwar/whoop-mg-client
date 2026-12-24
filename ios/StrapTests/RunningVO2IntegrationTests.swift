import XCTest
@testable import Strap

final class RunningVO2IntegrationTests: XCTestCase {

    // MARK: - Helpers

    private func makeSteadyRun(
        id: UUID = UUID(),
        startUnix: Int = 1_795_000_000,
        movingSeconds: Int = 1500,
        wallClockSeconds: Int? = nil,
        distanceMeters: Double = 5000,
        splitSeconds: [Int] = [300, 298, 302, 299, 301],
        fixCount: Int = 60,
        accuracyMeters: Double = 8.0,
        altitudes: [Double]? = nil,
        verticalAccuracyMeters: Double? = 6.0,
        watchMetrics: GPSRunRecord.WatchMetrics? = nil,
        vo2Observation: RunningVO2Observation? = nil
    ) -> GPSRunRecord {
        let wall = wallClockSeconds ?? movingSeconds
        let step = Double(movingSeconds) / Double(max(1, fixCount - 1))
        let route: [GPSRunPoint] = (0..<fixCount).map { i in
            let alt: Double?
            if let altitudes, i < altitudes.count {
                alt = altitudes[i]
            } else if altitudes == nil {
                alt = 100.0 + Double(i) * 0.1 // +5.9 m over 5 km (~0.0012 grade)
            } else {
                alt = nil
            }
            return GPSRunPoint(
                latitude: 28.5 + Double(i) * 0.0007,
                longitude: 77.2,
                unix: Double(startUnix) + Double(i) * step,
                accuracyMeters: accuracyMeters,
                altitudeMeters: alt,
                verticalAccuracyMeters: alt != nil ? verticalAccuracyMeters : nil
            )
        }
        return GPSRunRecord(
            id: id,
            startedAt: Date(timeIntervalSince1970: TimeInterval(startUnix)),
            endedAt: Date(timeIntervalSince1970: TimeInterval(startUnix + wall)),
            movingSeconds: movingSeconds,
            distanceMeters: distanceMeters,
            splitSeconds: splitSeconds,
            route: route,
            watchMetrics: watchMetrics,
            vo2Observation: vo2Observation
        )
    }

    private func makeBandHR(startUnix: Int, durationSeconds: Int, bpm: Int, warmupBPM: Int? = nil) -> [(unix: Int, bpm: Int)] {
        (0..<durationSeconds).map { offset in
            let hr = (warmupBPM != nil && offset < 120) ? warmupBPM! : bpm
            return (unix: startUnix + offset, bpm: hr)
        }
    }

    // MARK: - Qualification & Scientific Parity

    func testSteadyRunWithBandHRMatchesHrvRunningVO2Estimate() throws {
        let start = 1_795_000_000
        let run = makeSteadyRun(startUnix: start, movingSeconds: 1500, distanceMeters: 5000)
        // Warm-up ramp (130 bpm for 120s) followed by steady 160 bpm.
        let bandHR = makeBandHR(startUnix: start, durationSeconds: 1500, bpm: 160, warmupBPM: 130)

        let eval = RunningVO2Evaluator.evaluate(
            run: run,
            bandHeartRates: bandHR,
            restingHR: 55,
            maxHR: 190,
            nowUnix: start + 1600
        )

        XCTAssertNil(eval.rejectionReason)
        let obs = try XCTUnwrap(eval.observation)
        XCTAssertEqual(obs.runID, run.id)
        XCTAssertEqual(obs.method, RunningVO2Evaluator.methodID)
        XCTAssertEqual(obs.hrSource, .bandV18)
        XCTAssertEqual(obs.meanHeartRate, 160.0, accuracy: 0.01)
        XCTAssertEqual(obs.hrSampleCount, 1500)
        XCTAssertEqual(obs.hrCoverageFraction, 1.0, accuracy: 0.001)

        let expected = try XCTUnwrap(Hrv.runningVO2Estimate(
            speedMetersPerSecond: 5000.0 / 1500.0,
            meanHR: 160.0,
            restingHR: 55.0,
            maxHR: 190.0,
            durationSeconds: 1500,
            grade: obs.netGrade
        ))
        XCTAssertEqual(obs.value, expected, accuracy: 0.0001)
    }

    func testWatchMeanHRQualifiesWhenBandHRAbsentButSingleLastHRIsRejected() throws {
        let start = 1_795_000_000
        let watchQualified = GPSRunRecord.WatchMetrics(
            lastHeartRate: 164,
            activeEnergyKcal: 360,
            savedToAppleHealth: true,
            cadenceSpm: 174,
            qualifiedStrain: 12.1,
            meanHeartRate: 158,
            heartRateSampleCount: 280,
            heartRateCoverageSeconds: 1420
        )
        let run = makeSteadyRun(startUnix: start, watchMetrics: watchQualified)
        let eval = RunningVO2Evaluator.evaluate(run: run, bandHeartRates: [], restingHR: 54, maxHR: 190)
        let obs = try XCTUnwrap(eval.observation)
        XCTAssertEqual(obs.hrSource, .watchMeanHR)
        XCTAssertEqual(obs.meanHeartRate, 158.0, accuracy: 0.01)

        // Single lastHeartRate without meanHeartRate/coverage must NEVER produce an estimate.
        let watchLastOnly = GPSRunRecord.WatchMetrics(
            lastHeartRate: 164,
            activeEnergyKcal: 360,
            savedToAppleHealth: true
        )
        let lastOnlyRun = makeSteadyRun(startUnix: start, watchMetrics: watchLastOnly)
        let rejected = RunningVO2Evaluator.evaluate(run: lastOnlyRun, bandHeartRates: [], restingHR: 54, maxHR: 190)
        XCTAssertNil(rejected.observation)
        XCTAssertEqual(rejected.rejectionReason, .missingHeartRate)
    }

    // MARK: - Strict Quality Gates

    func testRejectsMissingElevationAndSteepOrHillyRoutes() {
        let start = 1_795_000_000
        let bandHR = makeBandHR(startUnix: start, durationSeconds: 1500, bpm: 160)

        // Missing elevation
        let noElevRun = makeSteadyRun(startUnix: start, altitudes: [])
        let noElev = RunningVO2Evaluator.evaluate(run: noElevRun, bandHeartRates: bandHR, restingHR: 55, maxHR: 190)
        XCTAssertNil(noElev.observation)
        XCTAssertEqual(noElev.rejectionReason, .missingElevation)

        // Steep net grade (+200 m over 5000 m = +4.0% > 2%)
        let steepAlts = (0..<60).map { 100.0 + Double($0) * (200.0 / 59.0) }
        let steepRun = makeSteadyRun(startUnix: start, altitudes: steepAlts)
        let steep = RunningVO2Evaluator.evaluate(run: steepRun, bandHeartRates: bandHR, restingHR: 55, maxHR: 190)
        XCTAssertNil(steep.observation)
        XCTAssertEqual(steep.rejectionReason, .steepNetGrade)

        // Hilly out-and-back (0% net grade, but +150m up then -150m down = 300m / 5000m = 6% > 4%)
        let hillyAlts = (0..<60).map { i -> Double in
            let half = 30
            return i < half ? 100.0 + Double(i) * 5.0 : 250.0 - Double(i - half) * 5.0
        }
        let hillyRun = makeSteadyRun(startUnix: start, altitudes: hillyAlts)
        let hilly = RunningVO2Evaluator.evaluate(run: hillyRun, bandHeartRates: bandHR, restingHR: 55, maxHR: 190)
        XCTAssertNil(hilly.observation)
        XCTAssertEqual(hilly.rejectionReason, .hillyTerrain)
    }

    func testRejectsNonSteadyPacePausesShortDurationPoorGPSAndLowHRCoverage() {
        let start = 1_795_000_000
        let bandHR = makeBandHR(startUnix: start, durationSeconds: 1500, bpm: 160)

        // Interval splits (high CV)
        let intervalRun = makeSteadyRun(startUnix: start, splitSeconds: [210, 420, 220, 410, 240])
        XCTAssertEqual(
            RunningVO2Evaluator.evaluate(run: intervalRun, bandHeartRates: bandHR, restingHR: 55, maxHR: 190).rejectionReason,
            .nonSteadyPace
        )

        // Excessive pauses (moving 1500s out of 2400s wall-clock = 62.5% < 85%)
        let pausedRun = makeSteadyRun(startUnix: start, movingSeconds: 1500, wallClockSeconds: 2400)
        XCTAssertEqual(
            RunningVO2Evaluator.evaluate(run: pausedRun, bandHeartRates: bandHR, restingHR: 55, maxHR: 190).rejectionReason,
            .nonSteadyPauses
        )

        // Short duration (< 360s)
        let shortRun = makeSteadyRun(startUnix: start, movingSeconds: 300, distanceMeters: 1100)
        XCTAssertEqual(
            RunningVO2Evaluator.evaluate(run: shortRun, bandHeartRates: bandHR, restingHR: 55, maxHR: 190).rejectionReason,
            .insufficientDuration
        )

        // Poor GPS horizontal accuracy (median 40m > 25m)
        let noisyGPSRun = makeSteadyRun(startUnix: start, accuracyMeters: 40.0)
        XCTAssertEqual(
            RunningVO2Evaluator.evaluate(run: noisyGPSRun, bandHeartRates: bandHR, restingHR: 55, maxHR: 190).rejectionReason,
            .poorGPSAccuracy
        )

        // Insufficient HR coverage (only 500s of 1500s = 33% < 75%)
        let sparseHR = makeBandHR(startUnix: start, durationSeconds: 500, bpm: 160)
        let goodRun = makeSteadyRun(startUnix: start)
        XCTAssertEqual(
            RunningVO2Evaluator.evaluate(run: goodRun, bandHeartRates: sparseHR, restingHR: 55, maxHR: 190).rejectionReason,
            .insufficientHRCoverage
        )

        // Missing physiological anchors
        XCTAssertEqual(
            RunningVO2Evaluator.evaluate(run: goodRun, bandHeartRates: bandHR, restingHR: nil, maxHR: 190).rejectionReason,
            .missingPhysiologicalAnchors
        )
    }

    // MARK: - 30-Day Trend, Persistence & Healthspan Integration

    func testEvidenceMustBeDistinctAndInsideTheRun() {
        let start = 1_795_000_000
        let run = makeSteadyRun(startUnix: start)
        let hr = makeBandHR(startUnix: start, durationSeconds: 1500, bpm: 160)
        func evaluate(_ run: GPSRunRecord, _ samples: [(unix: Int, bpm: Int)]) -> RunningVO2Observation? {
            RunningVO2Evaluator.evaluate(run: run, bandHeartRates: samples, restingHR: 55,
                                         maxHR: 190, nowUnix: start + 1600).observation
        }
        XCTAssertNil(evaluate(run, Array(repeating: hr[0], count: 1500)))
        XCTAssertNil(evaluate(run, hr + makeBandHR(startUnix: start, durationSeconds: 500, bpm: 154)))
        XCTAssertNil(evaluate(run, Array(hr.prefix(1124)) + [(start + 1500, 160)]))
        XCTAssertEqual(evaluate(run, hr + hr)?.hrSampleCount, 1500)
        func withRoute(_ fixes: [GPSRunPoint]) -> GPSRunRecord {
            GPSRunRecord(id: run.id, startedAt: run.startedAt, endedAt: run.endedAt,
                         movingSeconds: run.movingSeconds, distanceMeters: run.distanceMeters,
                         splitSeconds: run.splitSeconds, route: fixes)
        }
        XCTAssertNil(evaluate(withRoute(makeSteadyRun(startUnix: start + 2000).route), hr))
        let pair = makeSteadyRun(fixCount: 2).route
        XCTAssertNil(evaluate(withRoute(Array(repeating: pair, count: 6).flatMap { $0 }), hr))
        XCTAssertNil(evaluate(makeSteadyRun(wallClockSeconds: 1400), hr))
        XCTAssertNil(RunningVO2Evaluator.evaluate(run: run, bandHeartRates: hr, restingHR: 55,
                                                  maxHR: 190, nowUnix: start + 1499).observation)
    }

    func testPersistedEvidenceMustMatchTheRunAndCurrentMethod() throws {
        let start = 1_795_000_000
        let now = start + 1600
        var run = makeSteadyRun(startUnix: start)
        let samples = makeBandHR(startUnix: start, durationSeconds: 1500, bpm: 160)
        let obs = try XCTUnwrap(RunningVO2Evaluator.evaluate(run: run, bandHeartRates: samples,
            restingHR: 55, maxHR: 190, nowUnix: now).observation)
        run.vo2Observation = obs
        XCTAssertEqual(RunningVO2Evaluator.qualifiedObservations(from: [run, run], nowUnix: now), [obs])
        var other = run
        other.id = UUID()
        XCTAssertTrue(RunningVO2Evaluator.qualifiedObservations(from: [other], nowUnix: now).isEmpty)
        let data = try JSONEncoder().encode(obs)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["method"] = "acsm_hrr_steady_run_v1"
        run.vo2Observation = try JSONDecoder().decode(RunningVO2Observation.self,
            from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(RunningVO2Evaluator.qualifiedObservations(from: [run], nowUnix: now).isEmpty)
    }

    func testRunningVO2TrendRequiresThreeDistinctDaysIn30DayWindow() throws {
        let now = 1_795_500_000
        func makeObs(daysAgo: Int, value: Double) -> RunningVO2Observation {
            RunningVO2Observation(
                runID: UUID(),
                unix: now - daysAgo * 86_400,
                value: value,
                method: RunningVO2Evaluator.methodID,
                hrSource: .bandV18,
                speedMetersPerSecond: 3.33,
                meanHeartRate: 160,
                restingHeartRate: 55,
                maxHeartRate: 190,
                reserveFraction: 0.778,
                durationSeconds: 1500,
                distanceMeters: 5000,
                netGrade: 0.001,
                meanAbsoluteGrade: 0.002,
                hrSampleCount: 1500,
                hrCoverageFraction: 1.0,
                splitPaceCV: 0.01,
                evaluatedAtUnix: now
            )
        }

        // Only 2 distinct days -> nil
        XCTAssertNil(RunningVO2Evaluator.trend(from: [makeObs(daysAgo: 1, value: 52), makeObs(daysAgo: 5, value: 54)], nowUnix: now))

        // 3 distinct days (plus 1 stale run from 45 days ago ignored) -> median of [52, 54, 56] = 54.0
        let obs = [
            makeObs(daysAgo: 1, value: 52.0),
            makeObs(daysAgo: 6, value: 56.0),
            makeObs(daysAgo: 12, value: 54.0),
            makeObs(daysAgo: 45, value: 30.0)
        ]
        let trend = try XCTUnwrap(RunningVO2Evaluator.trend(from: obs, nowUnix: now))
        XCTAssertEqual(trend.value, 54.0, accuracy: 0.001)
        XCTAssertEqual(trend.qualifiedRuns, 3)
        XCTAssertEqual(trend.distinctDays, 3)
        let contaminated = obs + [obs[0], makeObs(daysAgo: 0, value: 999)]
        XCTAssertEqual(RunningVO2Evaluator.trend(from: contaminated, nowUnix: now), trend)
    }

    func testGPSRunHistoryPersistsElevationWatchHRAndVO2ObservationBackwardCompatibly() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let suite = "gps-vo2-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let start = 1_795_000_000
        let bandHR = makeBandHR(startUnix: start, durationSeconds: 1500, bpm: 160)
        var run = makeSteadyRun(startUnix: start)
        let obs = try XCTUnwrap(RunningVO2Evaluator.evaluate(run: run, bandHeartRates: bandHR, restingHR: 55, maxHR: 190).observation)
        run.vo2Observation = obs

        let history = GPSRunHistory(defaults: defaults, directory: root)
        XCTAssertTrue(history.save(run))

        let reloaded = GPSRunHistory(defaults: defaults, directory: root).all()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first?.vo2Observation, obs)
        XCTAssertEqual(reloaded.first?.route.first?.altitudeMeters, 100.0)
        XCTAssertEqual(reloaded.first?.route.first?.verticalAccuracyMeters, 6.0)

        // Legacy GPSRunPoint JSON without altitude fields decodes cleanly with nil.
        let legacyPointJSON = #"{"latitude":28.5,"longitude":77.2,"unix":1000,"accuracyMeters":8}"#.data(using: .utf8)!
        let decodedPoint = try JSONDecoder().decode(GPSRunPoint.self, from: legacyPointJSON)
        XCTAssertNil(decodedPoint.altitudeMeters)
        XCTAssertNil(decodedPoint.verticalAccuracyMeters)
    }

    func testMetricTimelineAndHealthspanInsightsConsumeQualifiedRunningVO2() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let dayDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 8)))
        let obs = RunningVO2Observation(
            runID: UUID(),
            unix: Int(dayDate.timeIntervalSince1970),
            value: 55.4,
            method: RunningVO2Evaluator.methodID,
            hrSource: .bandV18,
            speedMetersPerSecond: 3.5,
            meanHeartRate: 160,
            restingHeartRate: 55,
            maxHeartRate: 190,
            reserveFraction: 0.778,
            durationSeconds: 1500,
            distanceMeters: 5250,
            netGrade: 0.0,
            meanAbsoluteGrade: 0.003,
            hrSampleCount: 1500,
            hrCoverageFraction: 1.0,
            splitPaceCV: 0.01,
            evaluatedAtUnix: Int(dayDate.timeIntervalSince1970)
        )

        let days = MetricTimeline.make(
            days: [],
            live: [],
            manual: [],
            caloriesByDay: [:],
            ending: dayDate,
            count: 7,
            sleepNeedHours: 8,
            maxHR: 190,
            runningVO2Observations: [obs],
            calendar: calendar
        )
        XCTAssertEqual(days.last?.value(.vo2) ?? 0, 55.4, accuracy: 0.001)

        let cache = MetricTimelineMemoizer()
        func cached(_ runs: [RunningVO2Observation]) -> Double? {
            cache.timeline(days: [], live: [], manual: [], caloriesByDay: [:], ending: dayDate,
                           count: 7, sleepNeedHours: 8, maxHR: 190, runningVO2Observations: runs,
                           calendar: calendar).last?.value(.vo2)
        }
        XCTAssertNil(cached([]))
        XCTAssertEqual(cached([obs]), 55.4)
        XCTAssertNil(cached([]))

        let insights = HealthspanInsights(days: days, leanMass: nil, runningVO2Observations: [obs], calendar: calendar)
        let vo2Reading = try XCTUnwrap(insights.fitness.first { $0.id == "VO₂ max estimate" })
        XCTAssertEqual(vo2Reading.value ?? 0, 55.4, accuracy: 0.001)
        XCTAssertEqual(vo2Reading.observed, 1)
        XCTAssertTrue(vo2Reading.source.contains("ACSM + HRR"))
    }
}

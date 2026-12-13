import XCTest
@testable import Strap

final class WorkoutAndComparisonFeaturesTests: XCTestCase {

    func testAutoPauseAndAutoResumeHysteresisAndManualOverride() {
        var monitor = WorkoutAutoPauseMonitor()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Running movement stays active
        XCTAssertEqual(monitor.observe(speedMPS: 3.2, distanceDeltaMeters: 15, at: t0, enabled: true, isRecording: true, isPaused: false), .none)
        // Stationary begins at t0+10
        XCTAssertEqual(monitor.observe(speedMPS: 0.1, distanceDeltaMeters: 0.2, at: t0.addingTimeInterval(10), enabled: true, isRecording: true, isPaused: false), .none)
        // Stationary for >= 10s triggers autoPause
        XCTAssertEqual(monitor.observe(speedMPS: 0.1, distanceDeltaMeters: 0.1, at: t0.addingTimeInterval(21), enabled: true, isRecording: true, isPaused: false), .autoPause)
        XCTAssertTrue(monitor.autoPaused)

        // Moving again resumes when autoPaused
        XCTAssertEqual(monitor.observe(speedMPS: 2.5, distanceDeltaMeters: 8.0, at: t0.addingTimeInterval(26), enabled: true, isRecording: false, isPaused: true), .autoResume)
        XCTAssertFalse(monitor.autoPaused)

        // Manual pause must NEVER auto-resume automatically
        monitor.markManualPause()
        XCTAssertEqual(monitor.observe(speedMPS: 3.5, distanceDeltaMeters: 20, at: t0.addingTimeInterval(35), enabled: true, isRecording: false, isPaused: true), .none)
    }

    func testAutoPauseDoesNotCountUnobservedTimeOrStaleCallbacks() {
        var monitor = WorkoutAutoPauseMonitor()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func observe(_ offset: Double, speed: Double? = 0.1,
                     delta: Double = 0.1, paused: Bool = false) -> WorkoutAutoPauseMonitor.Action {
            monitor.observe(speedMPS: speed, distanceDeltaMeters: delta,
                            at: start.addingTimeInterval(offset), enabled: true,
                            isRecording: !paused, isPaused: paused)
        }

        XCTAssertEqual(observe(0), .none)
        // The missing minute is not evidence that the runner stood still.
        XCTAssertEqual(observe(60), .none)
        XCTAssertFalse(monitor.autoPaused)
        XCTAssertEqual(monitor.stationarySince, start.addingTimeInterval(60))
        XCTAssertEqual(observe(59, speed: 3.0, delta: 20), .none)
        XCTAssertEqual(observe(60, speed: 3.0, delta: 20), .none)
        XCTAssertEqual(monitor.stationarySince, start.addingTimeInterval(60))
        XCTAssertEqual(observe(70), .autoPause)
        // A large displacement across an outage is not evidence of current
        // movement. A new measured moving speed can resume the workout.
        XCTAssertEqual(observe(100, speed: nil, delta: 100, paused: true), .none)
        XCTAssertTrue(monitor.autoPaused)
        XCTAssertEqual(observe(105, speed: 2.0, delta: 5, paused: true), .autoResume)
        XCTAssertFalse(monitor.autoPaused)
    }

    func testStructuredIntervalPlanProgressionAndGhostPacing() throws {
        let plan = WorkoutIntervalPlan(warmupSeconds: 60, workSeconds: 120, restSeconds: 30, repeats: 2, cooldownSeconds: 60)
        XCTAssertEqual(plan.evaluate(elapsedSeconds: 15).phase, .warmup)
        XCTAssertEqual(plan.evaluate(elapsedSeconds: 15).remainingSeconds, 45)

        let w1 = plan.evaluate(elapsedSeconds: 90)
        XCTAssertEqual(w1.phase, .work)
        XCTAssertEqual(w1.round, 1)

        let r1 = plan.evaluate(elapsedSeconds: 190)
        XCTAssertEqual(r1.phase, .rest)
        XCTAssertEqual(r1.round, 1)

        let w2 = plan.evaluate(elapsedSeconds: 220)
        XCTAssertEqual(w2.phase, .work)
        XCTAssertEqual(w2.round, 2)

        let cd = plan.evaluate(elapsedSeconds: 340)
        XCTAssertEqual(cd.phase, .cooldown)
        XCTAssertEqual(plan.evaluate(elapsedSeconds: 450).phase, .complete)

        // Ghost target: 5:00/km (300 s/km) at 150s -> expected 500 m; actual 540 m => +40 m ahead
        let ghost = try XCTUnwrap(GhostRunEvaluation.evaluate(targetPaceSecondsPerKm: 300, elapsedSeconds: 150, actualDistanceMeters: 540))
        XCTAssertEqual(ghost.leadMeters, 40.0, accuracy: 1e-6)
        XCTAssertTrue(ghost.text.contains("ahead"))
    }

    func testVoiceCueEngineAndManualLapRecording() {
        var spoken: [String] = []
        let engine = WorkoutVoiceCueEngine { spoken.append($0) }
        engine.announce("Kilometer 1", enabled: false)
        XCTAssertTrue(spoken.isEmpty)
        engine.announce(WorkoutVoiceCueEngine.formatSplitAnnouncement(kilometer: 1, splitSeconds: 295, avgHR: 152), enabled: true)
        XCTAssertEqual(spoken.count, 1)
        XCTAssertTrue(spoken[0].contains("4 minutes 55 seconds"))
        XCTAssertTrue(spoken[0].contains("Heart rate 152"))
    }

    func testMetricComparisonPearsonRAndTwoDayDeltas() throws {
        let r = try XCTUnwrap(MetricComparisonStats.pearsonR([50, 52, 54, 56], [80, 70, 60, 50]))
        XCTAssertEqual(r, -1.0, accuracy: 1e-10)
        XCTAssertNil(MetricComparisonStats.pearsonR([1, 2], [2, 4]))

        let cal = Calendar(identifier: .gregorian)
        let d1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 10))!
        let d2 = cal.date(from: DateComponents(year: 2026, month: 12, day: 11))!
        let dm1 = DayMetrics(
            dateKey: "2026-12-10", state: "sleep", restingHR: 54, lnRMSSD: log(60.0),
            hrvWindowSeconds: 600, sleepHours: 7.5, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 11.0, steps: 8000, sleepDurationReliable: true, sleepPerformancePct: 85
        )
        let dm2 = DayMetrics(
            dateKey: "2026-12-11", state: "sleep", restingHR: 51, lnRMSSD: log(72.0),
            hrvWindowSeconds: 600, sleepHours: 8.2, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 14.2, steps: 11500, sleepDurationReliable: true, sleepPerformancePct: 92
        )
        let dayA = MetricDay(date: d1, key: "2026-12-10", recorded: dm1, recovery: 70, zones: nil, calories: 2200, strength: nil)
        let dayB = MetricDay(date: d2, key: "2026-12-11", recorded: dm2, recovery: 85, zones: nil, calories: 2550, strength: nil)

        let deltas = MetricComparisonStats.compareDays(dayA, dayB)
        let hrvDelta = try XCTUnwrap(deltas.first(where: { $0.metric == .hrv })?.delta)
        XCTAssertEqual(hrvDelta, 12.0, accuracy: 1e-6)
        let rhrDelta = try XCTUnwrap(deltas.first(where: { $0.metric == .rhr })?.delta)
        XCTAssertEqual(rhrDelta, -3.0, accuracy: 1e-6)
        let stepsDelta = try XCTUnwrap(deltas.first(where: { $0.metric == .steps })?.delta)
        XCTAssertEqual(stepsDelta, 3500.0, accuracy: 1e-6)
    }
}

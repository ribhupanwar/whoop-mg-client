import XCTest
@testable import Strap

final class FitnessAgeModelTests: XCTestCase {
    func testReferenceInputsMapToChronologicalAge() {
        XCTAssertEqual(FitnessAgeModel.calculate(
            age: 35, sex: .male, restingHR: 65, activityIndex: 5
        )!, 35, accuracy: 1e-8)
        XCTAssertEqual(FitnessAgeModel.calculate(
            age: 40, sex: .female, restingHR: 65, activityIndex: 5
        )!, 40, accuracy: 1e-8)
    }

    func testLowerRHRAndMoreActivityLeadToYoungerFitnessComparison() {
        let baseline = FitnessAgeModel.calculate(
            age: 40, sex: .male, restingHR: 65, activityIndex: 5
        )!
        let improved = FitnessAgeModel.calculate(
            age: 40, sex: .male, restingHR: 53, activityIndex: 8
        )!
        XCTAssertLessThan(improved, baseline)
    }

    func testCannotInferFromUnspecifiedSexOrInvalidInputs() {
        XCTAssertNil(FitnessAgeModel.calculate(age: 40, sex: .unspecified,
                                              restingHR: 55, activityIndex: 5))
        XCTAssertNil(FitnessAgeModel.calculate(age: 40, sex: .male,
                                              restingHR: -5, activityIndex: 5))
        XCTAssertNil(FitnessAgeModel.calculate(age: 40, sex: .female,
                                              restingHR: 55, activityIndex: .nan))
    }

    func testActivityBucketsStayInRange() {
        XCTAssertEqual(FitnessAgeModel.activityIndex(
            activeDays: 0, averageMinutes: 0, highIntensityFraction: 0
        ), 0)
        XCTAssertEqual(FitnessAgeModel.activityIndex(
            activeDays: 7, averageMinutes: 70, highIntensityFraction: 0.7
        ), 15)
        XCTAssertNil(FitnessAgeModel.activityIndex(
            activeDays: 7, averageMinutes: 70, highIntensityFraction: 1.4
        ))
    }

    private func recordedDays() -> [DayMetrics] {
        ["2026-11-08", "2026-11-09", "2026-11-10", "2026-11-11"].map {
            DayMetrics(dateKey: $0, state: "sleep", restingHR: 54,
                       lnRMSSD: 4.0, hrvWindowSeconds: 120,
                       sleepHours: 7.5, sleepStartUnix: nil,
                       sleepEndUnix: nil, strain: 10, steps: 9000,
                       restingHRWindowSeconds: 300,
                       stepValidSeconds: 16 * 3600,
                       stepMaxGapSeconds: 600,
                       stepCoverageSource: StepCounter.sourceIdentifier)
        }
    }

    private func referenceDate() -> Date {
        Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 11, hour: 12
        ))!
    }

    private func runningSession() -> ActivitySession {
        let start = Int(Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 10, hour: 7
        ))!.timeIntervalSince1970)
        return ActivitySession(startUnix: start,
                               endUnix: start + 1800,
                               kind: "run", steps: 4500,
                               meanHR: 150, walkTicks: 0, runTicks: 1800)
    }

    func testBaselineCoverageUsesSameRollingWindowAsFitnessEstimate() {
        let date = Calendar.current.date(byAdding: .day, value: 4, to: referenceDate())!
        let coverage = FitnessAgeModel.baselineCoverage(days: recordedDays(), asOf: date)
        XCTAssertEqual(coverage.restingNights, 3)
        XCTAssertEqual(coverage.stepDays, 3)
    }

    func testValidMeasuredWeekProducesFiniteFitnessAge() {
        let result = FitnessAgeModel.snapshot(
            age: 35, sex: .male, ageConfirmed: true,
            days: recordedDays(), detected: [runningSession()],
            live: [], asOf: referenceDate()
        )
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.restingNights, 4)
        XCTAssertEqual(result?.capturedDays, 4)
        XCTAssertEqual(result?.exerciseDays, 1)
        XCTAssertTrue(result!.years.isFinite)
    }

    func testDefaultUnconfirmedAgeIsNeverUsed() {
        XCTAssertNil(FitnessAgeModel.snapshot(
            age: 30, sex: .male, ageConfirmed: false,
            days: recordedDays(), detected: [runningSession()],
            live: [], asOf: referenceDate()
        ))
    }

    func testMissingWorkoutAndSparseSyncReturnNoNumber() {
        XCTAssertNil(FitnessAgeModel.snapshot(
            age: 35, sex: .male, ageConfirmed: true,
            days: recordedDays(), detected: [],
            live: [], asOf: referenceDate()
        ))
        XCTAssertNil(FitnessAgeModel.snapshot(
            age: 35, sex: .male, ageConfirmed: true,
            days: Array(recordedDays().prefix(3)),
            detected: [runningSession()], live: [],
            asOf: referenceDate()
        ))
    }

    func testBlockersDoNotReplaceThePublicationGate() {
        let today = referenceDate()
        let calendar = Calendar.current
        let cutoff = Int(calendar.date(byAdding: .day, value: -6,
            to: calendar.startOfDay(for: today))!.timeIntervalSince1970)
        func session(start: Int = 0, duration: Int = 600, heartRate: Double? = 140) -> ActivitySession {
            ActivitySession(startUnix: cutoff + start, endUnix: cutoff + start + duration - 1,
                kind: "run", steps: 1000, meanHR: heartRate, walkTicks: 0, runTicks: duration)
        }
        func evaluate(days: [DayMetrics], detected: [ActivitySession],
                      age: Int = 35, confirmed: Bool = true, sex: Sex = .male, date: Date? = nil)
            -> FitnessAgeModel.Evaluation {
            let end = date ?? today
            let result = FitnessAgeModel.evaluate(age: age, sex: sex, ageConfirmed: confirmed,
                days: days, detected: detected, live: [], asOf: end)
            XCTAssertEqual(result.snapshot, FitnessAgeModel.snapshot(age: age, sex: sex,
                ageConfirmed: confirmed, days: days, detected: detected, live: [], asOf: end))
            return result
        }

        let days = recordedDays()
        let firstThree = Array(days.prefix(3))
        func fourth(state: String = "sleep", steps: Int?, rhrWindow: Int? = 300) -> DayMetrics {
            DayMetrics(dateKey: days[3].dateKey, state: state, restingHR: 54,
                lnRMSSD: 4, hrvWindowSeconds: 120, sleepHours: 7.5,
                sleepStartUnix: nil, sleepEndUnix: nil, strain: 10, steps: steps,
                restingHRWindowSeconds: rhrWindow)
        }
        XCTAssertEqual(evaluate(days: days, detected: [session()], confirmed: false), .blocked(.missingProfile))
        XCTAssertEqual(evaluate(days: days, detected: [session()], sex: .unspecified), .blocked(.missingProfile))
        XCTAssertEqual(evaluate(days: days, detected: [session()], age: 19), .blocked(.unsupportedAge))
        XCTAssertEqual(evaluate(days: firstThree + [fourth(steps: nil)], detected: [session()]),
                       .blocked(.insufficientCoverage(restingNights: 4, stepDays: 3)))
        XCTAssertEqual(evaluate(days: firstThree + [fourth(state: "awake", steps: 0)], detected: [session()]),
                       .blocked(.insufficientCoverage(restingNights: 3, stepDays: 4)))
        XCTAssertNotNil(evaluate(days: firstThree + [fourth(steps: 0)], detected: [session()]).snapshot)
        XCTAssertEqual(evaluate(days: days, detected: [session(duration: 599)]), .blocked(.missingWorkout))
        XCTAssertEqual(evaluate(days: days, detected: [session(heartRate: nil)]), .blocked(.missingWorkout))
        XCTAssertEqual(evaluate(days: days, detected: [session(start: -1)]), .blocked(.missingWorkout))
        XCTAssertNotNil(evaluate(days: days, detected: [session(start: 0)]).snapshot)
        let previousWeek = calendar.date(byAdding: .day, value: -7, to: today)!
        XCTAssertEqual(evaluate(days: days, detected: [session()], date: previousWeek),
                       .blocked(.insufficientCoverage(restingNights: 0, stepDays: 0)))
    }

    func testMalformedWorkoutCannotUnlockFitnessAgeOrMaskValidLiveEvidence() {
        let run = runningSession()
        func detected(_ hr: Double) -> ActivitySession {
            ActivitySession(startUnix: run.startUnix, endUnix: run.endUnix, kind: "run",
                            steps: 4500, meanHR: hr, walkTicks: 0, runTicks: 1800)
        }
        func live(_ hr: Double, zones: [Int] = []) -> LiveActivityRecord {
            LiveActivityRecord(dateKey: "2026-11-10", startedUnix: run.startUnix, endedUnix: run.endUnix,
                               meanHR: hr, maxHR: 165, beats: 1800, hrv: .empty, zoneSeconds: zones)
        }
        func evaluate(_ history: [ActivitySession], _ sessions: [LiveActivityRecord]) -> FitnessAgeModel.Evaluation {
            FitnessAgeModel.evaluate(age: 35, sex: .male, ageConfirmed: true, days: recordedDays(),
                                     detected: history, live: sessions, asOf: referenceDate())
        }
        for bad in [Double.nan, .infinity, 0, -1, 221] {
            XCTAssertEqual(evaluate([detected(bad)], []), .blocked(.unusableWorkoutData))
            XCTAssertEqual(evaluate([], [live(bad)]), .blocked(.unusableWorkoutData))
            XCTAssertEqual(evaluate([detected(bad)], [live(165)]), evaluate([], [live(165)]))
        }
        for zones in [[0, 0, 0, -1, 10], [0, 0, 0, 950, 950], [0, 0, 0, Int.max, Int.max]] {
            XCTAssertEqual(evaluate([], [live(150, zones: zones)]), .blocked(.unusableWorkoutData))
        }
        XCTAssertNotNil(evaluate([], [live(150, zones: [0, 0, 0, 900, 900])]).snapshot)
    }

    func testSameSessionFromLiveAndHistoryIsCountedOnce() {
        let run = runningSession()
        let live = LiveActivityRecord(
            dateKey: "2026-11-10",
            startedUnix: run.startUnix, endedUnix: run.endUnix,
            meanHR: 150, maxHR: 165, beats: 1800,
            hrv: .empty, zoneSeconds: [0, 0, 300, 700, 800]
        )
        let result = FitnessAgeModel.snapshot(
            age: 35, sex: .male, ageConfirmed: true,
            days: recordedDays(), detected: [run],
            live: [live], asOf: referenceDate()
        )
        let alone = FitnessAgeModel.snapshot(
            age: 35, sex: .male, ageConfirmed: true,
            days: recordedDays(), detected: [run],
            live: [], asOf: referenceDate()
        )
        XCTAssertEqual(result?.physicalActivityIndex,
                       alone?.physicalActivityIndex)
    }

    func testUnqualifiedRestingWindowIsRejectedMatchingDailyMetricPresentation() {
        // Four sleep days with numeric RHR 54, hrvWindowSeconds 120, and no dedicated
        // restingHRWindowSeconds: DailyMetricPresentation.qualifiedRHR rejects them,
        // and FitnessAgeModel must agree rather than admitting unqualified RHR.
        let unqualified = ["2026-11-08", "2026-11-09", "2026-11-10", "2026-11-11"].map {
            DayMetrics(dateKey: $0, state: "sleep", restingHR: 54,
                       lnRMSSD: 4.0, hrvWindowSeconds: 120,
                       sleepHours: 7.5, sleepStartUnix: nil,
                       sleepEndUnix: nil, strain: 10, steps: 9000,
                       stepValidSeconds: 16 * 3600, stepMaxGapSeconds: 600)
        }
        XCTAssertTrue(unqualified.allSatisfy { DailyMetricPresentation.qualifiedRHR($0) == nil })
        let breakdown = FitnessAgeModel.coverageBreakdown(days: unqualified, asOf: referenceDate())
        XCTAssertEqual(breakdown.restingNights, 0)
        XCTAssertEqual(breakdown.unqualifiedRestingNights, 4)
        XCTAssertEqual(breakdown.stepDays, 4)
        XCTAssertEqual(breakdown.completeStepDays, 4)
        XCTAssertEqual(
            FitnessAgeModel.evaluate(age: 35, sex: .male, ageConfirmed: true,
                                     days: unqualified, detected: [runningSession()],
                                     live: [], asOf: referenceDate()),
            .blocked(.insufficientCoverage(restingNights: 0, stepDays: 4))
        )
    }

    func testProvenPartialZeroStepDaysAreExcludedWhileLegacyUnknownAndCompleteRowsRemainAdmitted() {
        let partialZeroDays = ["2026-11-08", "2026-11-09", "2026-11-10", "2026-11-11"].map {
            DayMetrics(dateKey: $0, state: "sleep", restingHR: 54,
                       lnRMSSD: 4.0, hrvWindowSeconds: 300,
                       sleepHours: 7.5, sleepStartUnix: nil,
                       sleepEndUnix: nil, strain: 10, steps: 0,
                       restingHRWindowSeconds: 300,
                       stepValidSeconds: 1800,
                       stepMaxGapSeconds: 0,
                       stepCoverageSource: StepCounter.sourceIdentifier)
        }
        XCTAssertTrue(partialZeroDays.allSatisfy { $0.stepCoverageClassification == .partial })
        let partialBreakdown = FitnessAgeModel.coverageBreakdown(days: partialZeroDays, asOf: referenceDate())
        XCTAssertEqual(partialBreakdown.restingNights, 4)
        XCTAssertEqual(partialBreakdown.stepDays, 0)
        XCTAssertEqual(partialBreakdown.partialStepDays, 4)
        XCTAssertEqual(
            FitnessAgeModel.evaluate(age: 35, sex: .male, ageConfirmed: true,
                                     days: partialZeroDays, detected: [runningSession()],
                                     live: [], asOf: referenceDate()),
            .blocked(.insufficientCoverage(restingNights: 4, stepDays: 0))
        )

        // Mix: 2 legacy rows (hrvWindowSeconds: 300, restingHRWindowSeconds: nil, unknown step coverage),
        // 2 modern complete rows, 1 proven partial zero-step day, 1 unavailable step day in window.
        let mixed = [
            DayMetrics(dateKey: "2026-11-05", state: "sleep", restingHR: 54, lnRMSSD: 4.0,
                       hrvWindowSeconds: 300, sleepHours: 7.5, sleepStartUnix: nil, sleepEndUnix: nil,
                       strain: nil, steps: 4200),
            DayMetrics(dateKey: "2026-11-06", state: "sleep", restingHR: 54, lnRMSSD: 4.0,
                       hrvWindowSeconds: 300, sleepHours: 7.5, sleepStartUnix: nil, sleepEndUnix: nil,
                       strain: nil, steps: 0),
            DayMetrics(dateKey: "2026-11-07", state: "sleep", restingHR: 54, lnRMSSD: 120,
                       hrvWindowSeconds: 120, sleepHours: 7.5, sleepStartUnix: nil, sleepEndUnix: nil,
                       strain: nil, steps: 0, restingHRWindowSeconds: 300,
                       stepValidSeconds: 900, stepMaxGapSeconds: 0),
            DayMetrics(dateKey: "2026-11-08", state: "sleep", restingHR: 54, lnRMSSD: 120,
                       hrvWindowSeconds: 120, sleepHours: 7.5, sleepStartUnix: nil, sleepEndUnix: nil,
                       strain: nil, steps: nil, restingHRWindowSeconds: 300),
            DayMetrics(dateKey: "2026-11-09", state: "sleep", restingHR: 54, lnRMSSD: 120,
                       hrvWindowSeconds: 120, sleepHours: 7.5, sleepStartUnix: nil, sleepEndUnix: nil,
                       strain: nil, steps: 9500, restingHRWindowSeconds: 300,
                       stepValidSeconds: 16 * 3600, stepMaxGapSeconds: 600),
            DayMetrics(dateKey: "2026-11-10", state: "sleep", restingHR: 54, lnRMSSD: 120,
                       hrvWindowSeconds: 120, sleepHours: 7.5, sleepStartUnix: nil, sleepEndUnix: nil,
                       strain: nil, steps: 8800, restingHRWindowSeconds: 300,
                       stepValidSeconds: 15 * 3600, stepMaxGapSeconds: 300)
        ]
        let mixedBreakdown = FitnessAgeModel.coverageBreakdown(days: mixed, asOf: referenceDate())
        XCTAssertEqual(mixedBreakdown.restingNights, 6)
        XCTAssertEqual(mixedBreakdown.dedicatedWindowRestingNights, 4)
        XCTAssertEqual(mixedBreakdown.legacyWindowRestingNights, 2)
        XCTAssertEqual(mixedBreakdown.stepDays, 4)
        XCTAssertEqual(mixedBreakdown.completeStepDays, 2)
        XCTAssertEqual(mixedBreakdown.legacyUnknownStepDays, 2)
        XCTAssertEqual(mixedBreakdown.partialStepDays, 1)
        XCTAssertEqual(mixedBreakdown.unavailableStepDays, 1)
        XCTAssertNotNil(
            FitnessAgeModel.evaluate(age: 35, sex: .male, ageConfirmed: true,
                                     days: mixed, detected: [runningSession()],
                                     live: [], asOf: referenceDate()).snapshot
        )
    }

    func testDayMetricsWithStrainPreservesStepCoverageMetadata() {
        let base = DayMetrics(
            dateKey: "2026-11-11", state: "sleep", restingHR: 54, lnRMSSD: 4.0,
            hrvWindowSeconds: 300, sleepHours: 7.5, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 8.0, steps: 9000, restingHRWindowSeconds: 300,
            stepValidSeconds: 16 * 3600, stepMaxGapSeconds: 600,
            stepCoverageSource: StepCounter.sourceIdentifier
        )
        let updated = base.withStrain(12.5)
        XCTAssertEqual(updated.strain, 12.5)
        XCTAssertEqual(updated.stepValidSeconds, 16 * 3600)
        XCTAssertEqual(updated.stepMaxGapSeconds, 600)
        XCTAssertEqual(updated.stepCoverageSource, StepCounter.sourceIdentifier)
        XCTAssertEqual(updated.stepCoverageClassification, .complete)
    }
}

final class HealthspanInputCoverageTests: XCTestCase {
    func testMissingMetricsAreNotInterpretedAsZero() {
        let coverage = HealthspanInputCoverage(observations: [:], asOf: Date())
        XCTAssertEqual(coverage.missingContributors.count, 9)
        XCTAssertTrue(coverage.missing(.steps, minimumDays: 7, windowDays: 30))
    }

    func testNinePublishedContributorsAreDistinct() {
        XCTAssertEqual(Set(HealthspanContributor.allCases).count, 9)
    }

    func testValidObservationIsPresentButDoesNotImplySixMonthCoverage() {
        let now = Date()
        let sample = HealthspanObservation(value: 9000, observedDays: 7,
                                            firstObserved: now.addingTimeInterval(-6 * 86400),
                                            lastObserved: now)
        let coverage = HealthspanInputCoverage(observations: [.steps: sample], asOf: now)
        XCTAssertTrue(coverage.availableContributors.contains(.steps))
        XCTAssertTrue(coverage.missing(.steps, minimumDays: 30, windowDays: 180))
        XCTAssertFalse(coverage.missing(.steps, minimumDays: 7, windowDays: 30))
    }
    func testLongHistoryRetainsGuaranteedRecentCoverage() {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 12))!
        let first = calendar.date(byAdding: .day, value: -39, to: now)!
        let observation = HealthspanObservation(value: 9000, observedDays: 40,
                                                 firstObserved: first, lastObserved: now)
        let coverage = HealthspanInputCoverage(observations: [.steps: observation], asOf: now)
        XCTAssertFalse(coverage.missing(.steps, minimumDays: 30, windowDays: 30, calendar: calendar))
    }

    func testSparseLongHistoryDoesNotInventWindowCoverage() {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 12))!
        let first = calendar.date(byAdding: .day, value: -39, to: now)!
        let observation = HealthspanObservation(value: 9000, observedDays: 30,
                                                 firstObserved: first, lastObserved: now)
        let coverage = HealthspanInputCoverage(observations: [.steps: observation], asOf: now)
        XCTAssertTrue(coverage.missing(.steps, minimumDays: 30, windowDays: 30, calendar: calendar))
    }

    func testHistoryStartingBeforeWindowWithoutEnoughRecentDaysStaysMissing() {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 12))!
        let first = calendar.date(byAdding: .day, value: -90, to: now)!
        let observation = HealthspanObservation(value: 9000, observedDays: 20,
                                                firstObserved: first, lastObserved: now)
        let coverage = HealthspanInputCoverage(observations: [.steps: observation], asOf: now)
        XCTAssertTrue(coverage.missing(.steps, minimumDays: 7, windowDays: 30, calendar: calendar))
    }

    func testImpossibleObservedDayCountIsNotAcceptedAsRecentCoverage() {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 12))!
        let first = calendar.date(byAdding: .day, value: -9, to: now)!
        let observation = HealthspanObservation(value: 9000, observedDays: 40,
                                                 firstObserved: first, lastObserved: now)
        let coverage = HealthspanInputCoverage(observations: [.steps: observation], asOf: now)
        XCTAssertTrue(coverage.missing(.steps, minimumDays: 7, windowDays: 30, calendar: calendar))
    }

    func testCoverageAtRollingWindowBoundaryIsInclusive() {
        let calendar = Calendar(identifier: .gregorian)
        let asOf = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 12))!
        let start = calendar.date(byAdding: .day, value: -29,
                                  to: calendar.startOfDay(for: asOf))!
        let observation = HealthspanObservation(value: 8000, observedDays: 30,
                                                 firstObserved: start, lastObserved: asOf)
        let coverage = HealthspanInputCoverage(observations: [.steps: observation], asOf: asOf)
        XCTAssertFalse(coverage.missing(.steps, minimumDays: 30, windowDays: 30, calendar: calendar))
    }

    func testSparseHistoryAcrossWindowBoundaryIsNotOvercounted() {
        let calendar = Calendar(identifier: .gregorian)
        let asOf = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 12))!
        let first = calendar.date(byAdding: .day, value: -30,
                                  to: calendar.startOfDay(for: asOf))!
        let observation = HealthspanObservation(value: 8000, observedDays: 30,
                                                 firstObserved: first, lastObserved: asOf)
        let coverage = HealthspanInputCoverage(observations: [.steps: observation], asOf: asOf)
        // One date lies outside the inclusive 30-day window; 30 observed
        // days over 31 dates cannot prove that all 30 were recent.
        XCTAssertTrue(coverage.missing(.steps, minimumDays: 30, windowDays: 30, calendar: calendar))
        XCTAssertFalse(coverage.missing(.steps, minimumDays: 29, windowDays: 30, calendar: calendar))
    }

    func testStaleObservationCannotPassRecentWindow() {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 12))!
        let first = calendar.date(byAdding: .day, value: -70, to: now)!
        let last = calendar.date(byAdding: .day, value: -40, to: now)!
        let observation = HealthspanObservation(value: 9000, observedDays: 31,
                                                 firstObserved: first, lastObserved: last)
        let coverage = HealthspanInputCoverage(observations: [.steps: observation], asOf: now)
        XCTAssertTrue(coverage.missing(.steps, minimumDays: 7, windowDays: 30, calendar: calendar))
    }

}


final class RRBeatDurationAuditTests: XCTestCase {
    func testRepeatedSecondDoesNotDoubleCountBeatDuration() {
        let result = HistoryCoverage.beatDurationAudit([
            (second: 100, intervalsMS: [800]),
            (second: 100, intervalsMS: [800, 810]),
            (second: 101, intervalsMS: [790])
        ])
        XCTAssertEqual(result.uniqueSeconds, 2)
        XCTAssertEqual(result.totalRRDurationMS, 2_400)
        XCTAssertFalse(result.exceedsObservedSpan)
    }

    func testImplausibleDurationOverflowIsFlaggedButNotDiscarded() {
        let result = HistoryCoverage.beatDurationAudit([
            (second: 100, intervalsMS: [1_500, 1_500, 1_500, 1_500]),
            (second: 101, intervalsMS: [1_500, 1_500, 1_500, 1_500])
        ])
        XCTAssertTrue(result.exceedsObservedSpan)
        XCTAssertEqual(result.totalRRDurationMS, 12_000)
    }

    func testNonpositiveRRIntervalsAreDiagnosedWithoutDiscardingHistory() {
        let result = HistoryCoverage.beatDurationAudit([
            (second: 100, intervalsMS: [800, 0, -5]),
            (second: 101, intervalsMS: [790])
        ])
        XCTAssertEqual(result.invalidIntervals, 2)
        XCTAssertEqual(result.totalRRDurationMS, 1_590)
    }

    func testEmptyAndNormalRRWindowsAreSafe() {
        let emptyRecords: [(second: Int, intervalsMS: [Int])] = []
        XCTAssertFalse(HistoryCoverage.beatDurationAudit(emptyRecords).exceedsObservedSpan)
        XCTAssertFalse(HistoryCoverage.beatDurationAudit([
            (second: 100, intervalsMS: [900]),
            (second: 101, intervalsMS: [900])
        ]).exceedsObservedSpan)
    }
}

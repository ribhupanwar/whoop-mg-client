import XCTest
@testable import Strap

final class SleepRepairAndCardiacShadowTests: XCTestCase {

    private func makeSleepDay(
        dateKey: String,
        hours: Double,
        reliable: Bool?,
        start: Int,
        end: Int
    ) -> DayMetrics {
        DayMetrics(
            dateKey: dateKey,
            state: "sleep",
            restingHR: 64.0,
            lnRMSSD: log(46.0),
            hrvWindowSeconds: 600,
            sleepHours: hours,
            sleepStartUnix: start,
            sleepEndUnix: end,
            strain: 6.0,
            steps: 5000,
            sleepDurationReliable: reliable,
            respiratoryRate: 18.8
        )
    }

    // MARK: - Priority 1: Sleep Repair & Truncation Guards

    func testIncompleteZeroHourFreshRecordCannotOverwriteReliableNight() {
        let prev = makeSleepDay(dateKey: "2026-12-04", hours: 6.4, reliable: true, start: 1000, end: 26_000)
        let brokenFresh = makeSleepDay(dateKey: "2026-12-04", hours: 0.0, reliable: false, start: 1000, end: 26_000)

        XCTAssertFalse(DailyAnalysis.replacesSleep(
            previous: prev, fresh: brokenFresh,
            coverageStart: 0, coverageEnd: 30_000,
            upgradeReconcile: true
        ))
    }

    func testCompleteArchiveCoveredNightRepairsZeroHourAndTruncatedFragments() {
        // 2026-12-04 pattern: previously saved 0h unreliable record repaired by complete 6.2h night
        let brokenZero = makeSleepDay(dateKey: "2026-12-04", hours: 0.0, reliable: false, start: 1000, end: 26_000)
        let completeFresh = makeSleepDay(dateKey: "2026-12-04", hours: 6.2, reliable: true, start: 1000, end: 26_000)
        XCTAssertTrue(DailyAnalysis.replacesSleep(
            previous: brokenZero, fresh: completeFresh,
            coverageStart: 1000, coverageEnd: 26_000
        ))

        // 2026-12-03 pattern: previously saved 1.27h tail repaired by complete 7.58h night
        let truncatedTail = makeSleepDay(dateKey: "2026-12-03", hours: 1.27, reliable: true, start: 22_000, end: 27_200)
        let fullNight = makeSleepDay(dateKey: "2026-12-03", hours: 7.58, reliable: true, start: 1000, end: 28_000)
        XCTAssertTrue(DailyAnalysis.replacesSleep(
            previous: truncatedTail, fresh: fullNight,
            coverageStart: 500, coverageEnd: 29_000
        ))
    }

    func testUpgradeReconcileRollingWindowCannotReplaceFullNightWithShortEveningFragment() {
        // 2026-11-28 pattern: rolling window starts at noon (50_000) and only sees
        // a 1.16h evening fragment (80_000..84_200), NOT the morning overnight sleep (1000..28_000).
        let fullMorningNight = makeSleepDay(dateKey: "2026-11-28", hours: 7.34, reliable: true, start: 1000, end: 28_000)
        let eveningFragment = makeSleepDay(dateKey: "2026-11-28", hours: 1.16, reliable: true, start: 80_000, end: 84_200)

        XCTAssertFalse(DailyAnalysis.replacesSleep(
            previous: fullMorningNight, fresh: eveningFragment,
            coverageStart: 50_000, coverageEnd: 90_000,
            upgradeReconcile: true
        ))
    }

    func testUncoveredLegacyNightIsNotReplacedByShortFragment() {
        let fragment = makeSleepDay(dateKey: "2026-11-28", hours: 1.16, reliable: true, start: 80_000, end: 84_200)
        for reliable in [Bool?.none, Optional(false)] {
            let saved = makeSleepDay(dateKey: "2026-11-28", hours: 7.34, reliable: reliable, start: 1000, end: 28_000)
            for upgrade in [false, true] {
                XCTAssertFalse(DailyAnalysis.replacesSleep(
                    previous: saved, fresh: fragment,
                    coverageStart: 50_000, coverageEnd: 90_000, upgradeReconcile: upgrade))
            }
        }
    }

    func testManualEditedSleepIsNeverOverwrittenByAutomaticRepair() {
        let manualShort = makeSleepDay(dateKey: "2026-12-03", hours: 1.27, reliable: true, start: 22_000, end: 27_200)
        let autoFull = makeSleepDay(dateKey: "2026-12-03", hours: 7.58, reliable: true, start: 1000, end: 28_000)

        XCTAssertFalse(DailyAnalysis.replacesSleep(
            previous: manualShort, fresh: autoFull,
            coverageStart: 0, coverageEnd: 30_000,
            isEdited: false, previousIsEdited: true, upgradeReconcile: true
        ))
    }

    // MARK: - Priority 4 & 5: Shadow Baevsky SI, HRR-60/120, CTL/ATL/TSB

    func testBaevskyStressIndexMatchesAnalyticalFormulaAndRejectsInsufficientBeats() throws {
        // 80 beats: 40 at 900 ms (bin 18 -> mode 0.925 s), 20 at 850 ms, 20 at 950 ms -> MxDMn = 0.10 s, AMo = 50%
        let rr = Array(repeating: 900.0, count: 40) + Array(repeating: 850.0, count: 20) + Array(repeating: 950.0, count: 20)
        let res = try XCTUnwrap(CardiacTrainingShadow.baevskyStressIndex(rrIntervalsMS: rr))
        // SI = 50 / (2 * 0.925 * 0.10) = 270.27
        XCTAssertEqual(res.stressIndex, 270.27, accuracy: 0.05)
        XCTAssertEqual(res.sqrtStressIndex, sqrt(270.27), accuracy: 0.05)
        XCTAssertEqual(res.cleanBeats, 80)

        // Fewer than 60 beats -> nil
        XCTAssertNil(CardiacTrainingShadow.baevskyStressIndex(rrIntervalsMS: Array(repeating: 900.0, count: 50)))
    }

    func testPostWorkoutHeartRateRecoveryRequiresDenseCoverage() throws {
        let endUnix = 1_796_700_000
        let dense: [(unix: Int, bpm: Int)] = (1...125).map { offset in
            let bpm = offset <= 60 ? max(130, 170 - (offset * 40) / 60) : max(110, 130 - ((offset - 60) * 20) / 60)
            return (unix: endUnix + offset, bpm: bpm)
        }
        let hrr = try XCTUnwrap(CardiacTrainingShadow.heartRateRecovery(peakHR: 170, postWorkoutHR: dense, workoutEndUnix: endUnix))
        XCTAssertEqual(hrr.hrr60BPM, 40.0, accuracy: 2.0)
        XCTAssertEqual(hrr.hrr120BPM ?? 0, 60.0, accuracy: 2.0)

        // Sparse coverage (only 20s in first minute) -> nil
        let sparse = Array(dense.prefix(20))
        XCTAssertNil(CardiacTrainingShadow.heartRateRecovery(peakHR: 170, postWorkoutHR: sparse, workoutEndUnix: endUnix))
    }

    func testTrainingLoadRequiresSevenObservedDaysAndTracksFitnessFatigueForm() {
        let short = (1...6).map { (String(format: "2026-12-%02d", $0), Optional(10.0)) }
        XCTAssertTrue(CardiacTrainingShadow.trainingLoad(dailyLoads: short).isEmpty)

        let loads = (1...14).map { (String(format: "2026-12-%02d", $0), Optional(12.0)) }
        let series = CardiacTrainingShadow.trainingLoad(dailyLoads: loads)
        XCTAssertEqual(series.count, 14)
        // Constant positive load from 0: ATL (7d) rises faster than CTL (42d) -> negative TSB (fatigue)
        XCTAssertGreaterThan(series.last!.atl, series.last!.ctl)
        XCTAssertLessThan(series.last!.tsb, 0.0)
    }
}

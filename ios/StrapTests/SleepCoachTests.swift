import XCTest
@testable import Strap

final class SleepCoachTests: XCTestCase {

    // MARK: Need

    func testNeedByIntentWithoutDebt() {
        let easy = SleepCoach.recommendation(baseNeedHours: 8, intent: .easy, debtHours: nil, wakeMinutes: 420)
        let hard = SleepCoach.recommendation(baseNeedHours: 8, intent: .hard, debtHours: nil, wakeMinutes: 420)
        let rest = SleepCoach.recommendation(baseNeedHours: 8, intent: .rest, debtHours: nil, wakeMinutes: 420)

        XCTAssertEqual(easy.needHours, 8.0, accuracy: 0.0001)
        XCTAssertEqual(hard.needHours, 8.0, accuracy: 0.0001)
        XCTAssertEqual(rest.needHours, 8.0, accuracy: 0.0001)
        XCTAssertNil(easy.debtHours)
    }

    func testTimeInBedUsesValidatedEfficiencyAndKeepsWakeTime() {
        let wake = 7 * 60
        let baseline = SleepCoach.recommendation(baseNeedHours: 8, intent: .easy, debtHours: nil, wakeMinutes: wake)
        XCTAssertEqual(baseline.timeInBedHours, 8)
        XCTAssertEqual(baseline.bedtimeMinutes, 23 * 60)
        XCTAssertNil(baseline.measuredEfficiency)

        let rec = SleepCoach.recommendation(baseNeedHours: 8, intent: .easy, debtHours: nil,
                                            wakeMinutes: wake, measuredEfficiency: 0.85)
        XCTAssertEqual(rec.timeInBedHours, 8.0 / 0.85, accuracy: 0.000001)
        XCTAssertEqual(CoachFormat.duration(rec.timeInBedHours), "9:25")
        XCTAssertEqual(rec.bedtimeMinutes, 21 * 60 + 35)
        XCTAssertEqual(rec.wakeMinutes, wake)
        XCTAssertEqual((rec.bedtimeMinutes + Int((rec.timeInBedHours * 60).rounded())) % 1440, wake)
    }

    func testBedtimeWrapsPastMidnight() {
        let rec = SleepCoach.recommendation(baseNeedHours: 8, intent: .easy, debtHours: nil, wakeMinutes: 30)
        XCTAssertEqual(rec.bedtimeMinutes, 16 * 60 + 30)
    }

    func testBedtimeCanFallAfterMidnight() {
        let rec = SleepCoach.recommendation(baseNeedHours: 7.5, intent: .easy, debtHours: nil, wakeMinutes: 8 * 60)
        XCTAssertEqual(rec.bedtimeMinutes, 30)
    }

    func testScheduledWakeUsesElapsedHoursAcrossDaylightSaving() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let wake = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 7))!
        let rec = SleepCoach.recommendation(baseNeedHours: 8, intent: .easy, debtHours: nil,
                                            wakeMinutes: 420, scheduledWake: wake, calendar: calendar)
        XCTAssertEqual(rec.wakeMinutes, 420)
        XCTAssertEqual(rec.bedtimeMinutes, 22 * 60)
    }

    func testEfficiencyNeedsThreeDistinctNights() {
        let nights = (1...3).map { day in
            RecordedNight(dateKey: "2026-11-0\(day)", neededHours: 8, actualHours: 7,
                          efficiency: [0.8, 0.85, 0.9][day - 1])
        }
        XCTAssertNil(SleepCoach.efficiency(nights: [nights[0], nights[0], nights[1]]))
        XCTAssertEqual(SleepCoach.efficiency(nights: nights), 0.85)
    }

    func testOldFutureAndRemovedNightsDoNotCountTowardDebt() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 21))!
        let nights = ["2026-11-01", "2026-11-19", "2026-11-20", "2026-11-21", "2026-11-22"].map {
            RecordedNight(dateKey: $0, neededHours: 8, actualHours: 7)
        }
        let recent = SleepCoach.recentNights(nights, ending: now, calendar: calendar)
        XCTAssertEqual(recent.map(\.dateKey), ["2026-11-19", "2026-11-20", "2026-11-21"])
        XCTAssertEqual(SleepCoach.sleepDebt(nights: recent), 3)
        XCTAssertNil(SleepCoach.sleepDebt(nights: Array(recent.dropLast())))
    }

    func testPendingManualCorrectionExcludesOldBounds() {
        let corrections = ["1800000000": [1_800_000_060, 1_800_028_800]]
        XCTAssertFalse(SleepCoach.matchesSavedCorrection(start: 1_800_000_000, end: 1_800_028_799,
                                                          corrections: corrections))
        XCTAssertTrue(SleepCoach.matchesSavedCorrection(start: 1_800_000_060, end: 1_800_028_799,
                                                         corrections: corrections))
    }

    // MARK: Debt

    func testScoredNightUsesPriorQualifiedNightsAndExcludesItsOwnDeficit() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let wake = calendar.date(from: DateComponents(year: 2026, month: 11, day: 22))!
        let prior = (19...21).map { day in
            RecordedNight(dateKey: "2026-11-\(day)", neededHours: 8, actualHours: 8)
        }
        let target = RecordedNight(dateKey: "2026-11-22", neededHours: 8, actualHours: 5.570555555555556)
        let noDebt = SleepCoach.scoredNightNeed(baseNeedHours: 8, priorNights: prior + [target],
                                               wakeDate: wake, calendar: calendar)
        XCTAssertEqual(noDebt.totalHours, 8)
        let shorter = prior.map { RecordedNight(dateKey: $0.dateKey, neededHours: 8, actualHours: 7.5) }
        let withDebt = SleepCoach.scoredNightNeed(baseNeedHours: 8, priorNights: shorter + [target],
                                                 wakeDate: wake, calendar: calendar)
        XCTAssertEqual(withDebt.appliedDebtHours, 1.5)
        XCTAssertEqual(withDebt.totalHours, 9.5)
    }

    func testCompletedNightCarriesDebtForwardAndSurplusRepaysItOnce() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        let nights = [
            RecordedNight(dateKey: "2026-11-18", neededHours: 8, actualHours: 8),
            RecordedNight(dateKey: "2026-11-19", neededHours: 8, actualHours: 8),
            RecordedNight(dateKey: "2026-11-20", neededHours: 8, actualHours: 7),
            RecordedNight(dateKey: "2026-11-21", neededHours: 8, actualHours: 9)
        ]
        func debtBefore(_ day: Int) -> Double {
            let wake = calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: 1))!
            return SleepCoach.scoredNightNeed(baseNeedHours: 8, priorNights: nights + nights,
                                             wakeDate: wake, calendar: calendar).appliedDebtHours
        }
        XCTAssertEqual(debtBefore(20), 0)
        XCTAssertEqual(debtBefore(21), 1)
        XCTAssertEqual(debtBefore(22), 0)
    }

    func testPlannerHistoryKeepsCorrectedLocalNightAndExcludesOverlappingImports() {
        let start = 1_795_288_513
        let end = 1_795_309_557
        let correctedStart = start + 1_800
        let correction = [String(start): [correctedStart, end]]
        func night(_ start: Int, hours: Double) -> DayMetrics {
            DayMetrics(dateKey: "2026-11-22", state: "sleep", restingHR: nil, lnRMSSD: nil,
                hrvWindowSeconds: 0, sleepHours: hours, sleepStartUnix: start, sleepEndUnix: end - 1,
                strain: nil, steps: nil, sleepDurationReliable: true)
        }
        let stale = night(start, hours: 5.5)
        let corrected = night(correctedStart, hours: 5)
        let overlappingImport = WhoopImportedDay(dateKey: "2026-11-21", sleepHours: 5.5,
            onsetUnix: start, wakeUnix: end, timeInBedMinutes: 351)
        let imports = [overlappingImport.dateKey: overlappingImport]
        XCTAssertTrue(SleepCoach.recordedNights(days: [stale], sessions: [], imported: imports,
                                                baselineHours: 8, corrections: correction).isEmpty)
        let resolved = SleepCoach.recordedNights(days: [corrected, stale, corrected], sessions: [],
                                                imported: imports, baselineHours: 8, corrections: correction)
        XCTAssertEqual(resolved, [RecordedNight(dateKey: "2026-11-22", neededHours: 8, actualHours: 5)])
    }

    func testNovember22ScoreComponentsUsingExportedDurations() throws {
        let start = 1_795_288_513
        let end = 1_795_309_557
        let staging = SleepStaging(segments: [.init(startUnix: start, endUnix: end, stage: .light)],
            deepMinutes: 56.5, lightMinutes: 192.73333333333332, remMinutes: 85,
            wakeMinutes: 16.5, epochs: 702, hrCoverage: 0.999952480517012, reason: nil)
        let session = SleepSession(version: 6, sourceStartUnix: start, startUnix: start, endUnix: end,
            staging: staging, heartRate: [], movementBouts: 0, isEdited: false)
        // Five aligned nights and one outlier reproduce the exported consistency component.
        let aligned = (1...5).map { day in
            let offset = day * 86_400
            return NightSpan(startUnix: start - offset, endUnix: end - offset)
        }
        let nights = aligned + [NightSpan(startUnix: start + 10_800, endUnix: end + 10_800)]
        // Preserve exact historical legacy-composite anchors; SP-C2 is tested separately.
        let old = try XCTUnwrap(SleepReport.analyze(samples: [], session: session, needHours: 8,
            nights: nights, sleepBaseline: nil, useSPC2: false))
        XCTAssertEqual(old.hoursVsNeededPct, 69.63194444444444, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(old.performancePct), 82.74250520954332, accuracy: 0.000001)
        let target = SleepCoach.sleepNeed(baseNeedHours: 8, debtHours: 2)
        let revised = try XCTUnwrap(SleepReport.analyze(samples: [], session: session,
            needHours: target.totalHours, nights: nights, sleepBaseline: nil,
            sleepNeedBreakdown: target, useSPC2: false))
        XCTAssertEqual(revised.hoursVsNeededPct, 55.705555555555556, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(revised.performancePct), 78.10037557991369, accuracy: 0.000001)
        XCTAssertEqual(revised.sleepNeedBreakdown, target)
    }

    func testDebtUnknownWithNoNights() {
        XCTAssertNil(SleepCoach.sleepDebt(nights: []))
        let rec = SleepCoach.recommendation(baseNeedHours: 8, intent: .easy, debtHours: nil, wakeMinutes: 420)
        XCTAssertEqual(rec.needHours, 8.0, accuracy: 0.0001)
        XCTAssertNil(rec.debtHours)
    }

    func testDebtRunningBalance() {
        let nights = [
            RecordedNight(dateKey: "2026-11-07", neededHours: 8, actualHours: 7.5),
            RecordedNight(dateKey: "2026-11-08", neededHours: 8, actualHours: 7.5)
        ]
        XCTAssertNil(SleepCoach.sleepDebt(nights: nights))
        let baseline = RecordedNight(dateKey: "2026-11-06", neededHours: 8, actualHours: 8)
        XCTAssertEqual(SleepCoach.sleepDebt(nights: [baseline] + nights) ?? -1, 1.0, accuracy: 0.0001)
    }

    func testDebtFlooredAtZero() {
        // A surplus night cannot bank credit below zero.
        let baseline = RecordedNight(dateKey: "2026-11-06", neededHours: 8, actualHours: 8)
        let before = RecordedNight(dateKey: "2026-11-05", neededHours: 8, actualHours: 8)
        let surplusOnly = [before, baseline, RecordedNight(dateKey: "2026-11-07", neededHours: 8, actualHours: 10)]
        XCTAssertEqual(SleepCoach.sleepDebt(nights: surplusOnly) ?? -1, 0.0, accuracy: 0.0001)

        // Surplus first is floored to 0, then the deficit adds fully.
        let mixed = [
            RecordedNight(dateKey: "2026-11-07", neededHours: 8, actualHours: 10),
            RecordedNight(dateKey: "2026-11-08", neededHours: 8, actualHours: 6)
        ]
        XCTAssertEqual(SleepCoach.sleepDebt(nights: [baseline] + mixed) ?? -1, 2.0, accuracy: 0.0001)

        // A longer night repays existing debt but never below zero.
        let repaid = [
            RecordedNight(dateKey: "2026-11-07", neededHours: 8, actualHours: 6),
            RecordedNight(dateKey: "2026-11-08", neededHours: 8, actualHours: 12)
        ]
        XCTAssertEqual(SleepCoach.sleepDebt(nights: [baseline] + repaid) ?? -1, 0.0, accuracy: 0.0001)
    }

    func testDebtWindowIsFourteenNights() {
        let nights = (1...15).map { day in
            RecordedNight(
                dateKey: String(format: "2026-01-%02d", day),
                neededHours: 8,
                actualHours: 7
            )
        }
        // 15 nights of 1 h shortfall, but only the last 14 count.
        XCTAssertEqual(SleepCoach.sleepDebt(nights: nights) ?? -1, 14.0, accuracy: 0.0001)
    }

    func testDebtCapAtTwoHours() {
        let rec = SleepCoach.recommendation(baseNeedHours: 8, intent: .easy, debtHours: 5.0, wakeMinutes: 420)
        // need = 8 + 0 + min(5, 2) = 10 — a bad week cannot demand an impossible bedtime.
        XCTAssertEqual(rec.needHours, 10.0, accuracy: 0.0001)
        XCTAssertEqual(rec.baselineHours, 8)
        XCTAssertEqual(rec.appliedDebtHours, 2)
        XCTAssertEqual(rec.debtHours ?? -1, 5.0, accuracy: 0.0001)
    }

    func testNightsAreSortedChronologically() {
        let shuffled = [
            RecordedNight(dateKey: "2026-11-06", neededHours: 8, actualHours: 8),
            RecordedNight(dateKey: "2026-11-08", neededHours: 8, actualHours: 6),
            RecordedNight(dateKey: "2026-11-07", neededHours: 8, actualHours: 10)
        ]
        // Chronological: surplus floored to 0, then +2 → 2 (not 0).
        XCTAssertEqual(SleepCoach.sleepDebt(nights: shuffled) ?? -1, 2.0, accuracy: 0.0001)
    }

    // MARK: Demo coach numbers (mockup parity)

    func testDemoCoachNumbers() {
        let debt = SleepCoach.sleepDebt(nights: SampleData.nights)
        let rec = SleepCoach.recommendation(
            baseNeedHours: 8,
            intent: .easy,
            debtHours: debt,
            wakeMinutes: SampleData.demoWakeMinutes
        )
        XCTAssertEqual(rec.needHours, 9.0, accuracy: 0.0001)
        XCTAssertEqual(rec.timeInBedHours, 9.0, accuracy: 0.0001)
        XCTAssertEqual(CoachFormat.clock(rec.bedtimeMinutes), "21:30")
        XCTAssertEqual(CoachFormat.duration(rec.needHours), "9:00")
        XCTAssertEqual(CoachFormat.duration(rec.timeInBedHours), "9:00")
    }

    // MARK: Formatting

    func testClockWraps() {
        XCTAssertEqual(CoachFormat.clock(1282), "21:22")
        XCTAssertEqual(CoachFormat.clock(-158), "21:22")
        XCTAssertEqual(CoachFormat.clock(0), "00:00")
        XCTAssertEqual(CoachFormat.clock(1440), "00:00")
    }

    func testDurationRoundsToMinute() {
        XCTAssertEqual(CoachFormat.duration(10.25), "10:15")
        XCTAssertEqual(CoachFormat.duration(8.0 / 0.90 + 0.25), "9:08")
        XCTAssertEqual(CoachFormat.duration(5.0 + 49.0 / 60.0), "5:49")
    }

    // MARK: - Strain-Dependent Sleep Need

    func testStrainAdditionalHours() {
        XCTAssertEqual(SleepCoach.strainAdditionalHours(dayStrain: 0), 0.0)
        XCTAssertEqual(SleepCoach.strainAdditionalHours(dayStrain: -5), 0.0)
        XCTAssertEqual(SleepCoach.strainAdditionalHours(dayStrain: 10.5), 0.375, accuracy: 0.0001)
        XCTAssertEqual(SleepCoach.strainAdditionalHours(dayStrain: 21.0), 0.75, accuracy: 0.0001)
        XCTAssertEqual(SleepCoach.strainAdditionalHours(dayStrain: 25.0), 0.75, accuracy: 0.0001)
    }

    func testSleepNeedWithDayStrain() {
        let need = SleepCoach.sleepNeed(baseNeedHours: 8.0, debtHours: 0.5, dayStrain: 14.0)
        XCTAssertEqual(need.baselineHours, 8.0)
        XCTAssertEqual(need.appliedDebtHours, 0.5)
        XCTAssertEqual(need.additionalHours, 0.5, accuracy: 0.0001)
        XCTAssertEqual(need.totalHours, 9.0, accuracy: 0.0001)
    }

    // MARK: - Experimental Stress-Aware Sleep Score

    func testExperimentalFourFactorScoreRejectsMissingInputsAndRespondsToStress() throws {
        let low = try XCTUnwrap(SleepReport.experimentalPerformance(
            sufficiency: 80, consistency: 70, efficiency: 90, highStress: 0))
        let high = try XCTUnwrap(SleepReport.experimentalPerformance(
            sufficiency: 80, consistency: 70, efficiency: 90, highStress: 40))
        XCTAssertEqual(low, 84.7214, accuracy: 0.0001)
        XCTAssertEqual(low - high, 17.304, accuracy: 0.0001)
        XCTAssertNil(SleepReport.experimentalPerformance(
            sufficiency: 80, consistency: 70, efficiency: 90, highStress: nil))
        XCTAssertNil(SleepReport.experimentalPerformance(
            sufficiency: 80, consistency: nil, efficiency: 90, highStress: 0))
        XCTAssertNil(SleepReport.experimentalPerformance(
            sufficiency: .nan, consistency: 70, efficiency: 90, highStress: 0))
        XCTAssertNil(SleepReport.experimentalPerformance(
            sufficiency: 80, consistency: 70, efficiency: 90, highStress: 101))
        XCTAssertEqual(SleepReport.experimentalPerformance(
            sufficiency: 100, consistency: 100, efficiency: 100, highStress: 0), 100)
        XCTAssertEqual(SleepReport.experimentalPerformance(
            sufficiency: 0, consistency: 0, efficiency: 0, highStress: 100), 0)
    }

    // MARK: - Live Sleep Plan Integration (Strain, Naps, Midnight, DST, Late Data)

    @MainActor
    func testAppStoreSleepPlanHandlesMissingStrainAndPreviewModeWithoutFabricating() {
        let suite = "strap.sleepplan.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = AppStore(defaults: defaults)
        store.settings.designPreview = false
        store.settings.sleepNeedHours = 8.0
        store.settings.wakeTimeMinutes = 7 * 60
        let liveEmpty = store.sleepPlan(nextWake: nil)
        XCTAssertEqual(liveEmpty.needHours, 8.0 + SleepCoach.strainAdditionalHours(dayStrain: store.currentLocalStrain() ?? 0), accuracy: 0.0001)
        if store.currentLocalStrain() == nil {
            XCTAssertEqual(liveEmpty.additionalHours, 0, accuracy: 0.0001)
        }

        store.settings.designPreview = true
        let preview = store.sleepPlan(nextWake: nil)
        XCTAssertEqual(preview.needHours, 9.0, accuracy: 0.0001)
        XCTAssertEqual(preview.additionalHours, 0, accuracy: 0.0001)
    }

    func testLivePlanWiresQualifiedTodayStrainAndLeavesMissingOrImportedStrainUnapplied() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 21)))
        let todayKey = JournalStore.dayKey(for: now, calendar: cal)
        let priorDays = (7...9).map { d in
            DayMetrics(dateKey: String(format: "2026-11-%02d", d),
                       state: "sleep", restingHR: 56, lnRMSSD: log(55),
                       hrvWindowSeconds: 300, sleepHours: 8.0,
                       sleepStartUnix: nil, sleepEndUnix: nil,
                       strain: 6.0, steps: 7000, sleepDurationReliable: true,
                       restingHRWindowSeconds: 300)
        }
        var imported = WhoopImportedDay(dateKey: todayKey)
        imported.strain = 20.0

        // Missing local strain must keep additionalHours == 0 (never fabricated or borrowed from WHOOP CSV).
        let missingStrain = SleepCoach.livePlan(
            baseNeedHours: 8.0, intent: .easy, days: priorDays, sessions: [],
            imported: [todayKey: imported], liveDayStrain: nil, liveDayStrainDateKey: todayKey,
            wakeMinutes: 420, now: now, calendar: cal
        )
        XCTAssertEqual(missingStrain.additionalHours, 0, accuracy: 0.0001)
        XCTAssertEqual(missingStrain.needHours, 8.0, accuracy: 0.0001)

        // Two independently qualified today strains produce distinct sleep targets & bedtimes.
        let lowToday = DayMetrics(dateKey: todayKey, state: "awake", restingHR: nil, lnRMSSD: nil,
                                  hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
                                  strain: 7.0, steps: 5000)
        let lowPlan = SleepCoach.livePlan(
            baseNeedHours: 8.0, intent: .easy, days: priorDays + [lowToday], sessions: [],
            liveDayStrain: nil, liveDayStrainDateKey: todayKey,
            wakeMinutes: 420, now: now, calendar: cal
        )
        XCTAssertEqual(lowPlan.additionalHours, 0.25, accuracy: 0.0001)
        XCTAssertEqual(lowPlan.needHours, 8.25, accuracy: 0.0001)

        let highToday = DayMetrics(dateKey: todayKey, state: "awake", restingHR: nil, lnRMSSD: nil,
                                   hrvWindowSeconds: 0, sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil,
                                   strain: 21.0, steps: 14000)
        let highPlan = SleepCoach.livePlan(
            baseNeedHours: 8.0, intent: .easy, days: priorDays + [highToday], sessions: [],
            liveDayStrain: nil, liveDayStrainDateKey: todayKey,
            wakeMinutes: 420, now: now, calendar: cal
        )
        XCTAssertEqual(highPlan.additionalHours, 0.75, accuracy: 0.0001)
        XCTAssertEqual(highPlan.needHours, 8.75, accuracy: 0.0001)
        XCTAssertLessThan(highPlan.bedtimeMinutes, lowPlan.bedtimeMinutes)

        // Live strain arriving later on the same day updates the target even before `days` archives it.
        let liveUpdated = SleepCoach.livePlan(
            baseNeedHours: 8.0, intent: .easy, days: priorDays, sessions: [],
            liveDayStrain: 14.0, liveDayStrainDateKey: todayKey,
            wakeMinutes: 420, now: now, calendar: cal
        )
        XCTAssertEqual(liveUpdated.additionalHours, 0.5, accuracy: 0.0001)
        XCTAssertEqual(liveUpdated.needHours, 8.5, accuracy: 0.0001)
    }

    func testLivePlanRespectsPhysiologicalDayMidnightNapsDSTAndCorrections() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 0, minute: 15)))
        let scheduledWake = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 7, minute: 0)))
        let yesterdayKey = "2026-10-31"
        let todayKey = "2026-11-01"

        // 3 recent short nights -> 3 * 1h = 3h debt (capped at 2h before nap credit).
        func priorNights(includeBounds: Bool) throws -> [DayMetrics] {
            try (29...31).map { dayNum in
                let wake = try XCTUnwrap(cal.date(from: DateComponents(
                    year: 2026, month: 10, day: dayNum, hour: 6, minute: 30
                )))
                let end = Int(wake.timeIntervalSince1970)
                return DayMetrics(dateKey: JournalStore.dayKey(for: wake, calendar: cal), state: "sleep",
                                  restingHR: 56, lnRMSSD: log(55), hrvWindowSeconds: 300,
                                  sleepHours: 7.0,
                                  sleepStartUnix: includeBounds ? end - 7 * 3600 : nil,
                                  sleepEndUnix: includeBounds ? end - 1 : nil,
                                  strain: 18.0, steps: 8000, sleepDurationReliable: true,
                                  restingHRWindowSeconds: 300)
            }
        }
        let prior = try priorNights(includeBounds: true)
        let recorded = SleepCoach.recordedNights(days: prior, sessions: [], imported: [:],
                                                 baselineHours: 8.0, corrections: [:], calendar: cal)
        XCTAssertEqual(recorded.map(\.dateKey), ["2026-10-29", "2026-10-30", yesterdayKey])
        XCTAssertEqual(SleepCoach.sleepDebt(nights: recorded), 3.0)

        // Reliable duration alone cannot qualify unbounded local nights for debt.
        let unbounded = SleepCoach.livePlan(
            baseNeedHours: 8.0, intent: .easy, days: try priorNights(includeBounds: false), sessions: [],
            liveDayStrain: nil, liveDayStrainDateKey: todayKey,
            wakeMinutes: 420, scheduledWake: scheduledWake, now: now, calendar: cal
        )
        XCTAssertNil(unbounded.debtHours)
        XCTAssertEqual(unbounded.needHours, 8.0, accuracy: 0.0001)
        XCTAssertEqual(CoachFormat.clock(unbounded.bedtimeMinutes), "00:00")
        // Yesterday's live strain key is stale at 00:15 after midnight -> must NOT leak into today.
        let staleStrainPlan = SleepCoach.livePlan(
            baseNeedHours: 8.0, intent: .easy, days: prior, sessions: [],
            liveDayStrain: 21.0, liveDayStrainDateKey: yesterdayKey,
            wakeMinutes: 420, scheduledWake: scheduledWake, now: now, calendar: cal
        )
        XCTAssertEqual(staleStrainPlan.additionalHours, 0, accuracy: 0.0001)
        // America/New_York 2026-11-01 falls back at 02:00 (25h civil day): 10h before 07:00 EDT->EST is 22:00!
        XCTAssertEqual(staleStrainPlan.needHours, 10.0, accuracy: 0.0001)
        XCTAssertEqual(CoachFormat.clock(staleStrainPlan.bedtimeMinutes), "22:00")

        // Today's qualified strain + unrepresented afternoon nap (no double-counting when represented).
        let evening = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 21, minute: 0)))
        let napStart = Int(try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 13, minute: 0))).timeIntervalSince1970)
        let napEnd = napStart + 3600
        let napStaging = SleepStaging(
            segments: [SleepStageSegment(startUnix: napStart, endUnix: napEnd, stage: .light)],
            deepMinutes: 0, lightMinutes: 60, remMinutes: 0, wakeMinutes: 0,
            epochs: 120, hrCoverage: 1, reason: nil
        )
        let nap = SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: napStart,
                               startUnix: napStart, endUnix: napEnd, staging: napStaging,
                               heartRate: [], movementBouts: 0, isEdited: false,
                               sourceEndUnix: napEnd, bandSleepConfirmed: true,
                               timezoneIdentifier: "America/New_York")
        XCTAssertEqual(nap.classification, .nap)
        XCTAssertEqual(nap.asleepHours ?? 0, 1.0, accuracy: 0.0001)

        let unrepresented = SleepCoach.livePlan(
            baseNeedHours: 8.0, intent: .easy, days: prior, sessions: [nap, nap],
            liveDayStrain: 14.0, liveDayStrainDateKey: todayKey,
            wakeMinutes: 420, scheduledWake: nil, now: evening, calendar: cal
        )
        // 3h debt - 1h deduplicated nap = 2h applied debt + 0.5h strain -> 10.5h need.
        XCTAssertEqual(unrepresented.debtHours ?? -1, 2.0, accuracy: 0.0001)
        XCTAssertEqual(unrepresented.additionalHours, 0.5, accuracy: 0.0001)

        // When a correction key invalidates the nap's stored window, stale nap must not credit debt.
        let corrections = SleepCorrectionStore.saving(
            [napStart, napEnd - 900], for: nap.sourcePeriod, overrides: [:]
        )
        XCTAssertEqual(corrections[String(nap.sourcePeriod.startUnix)], [napStart, napEnd - 900])
        let invalidated = SleepCoach.livePlan(
            baseNeedHours: 8.0, intent: .easy, days: prior, sessions: [nap],
            corrections: corrections,
            liveDayStrain: 14.0, liveDayStrainDateKey: todayKey,
            wakeMinutes: 420, scheduledWake: nil, now: evening, calendar: cal
        )
        XCTAssertEqual(invalidated.debtHours ?? -1, 3.0, accuracy: 0.0001)

        // When today already appears in `days`, `sleepHours` already reflects the nap -> never credit twice.
        let todayRepresented = DayMetrics(dateKey: todayKey, state: "sleep", restingHR: 56, lnRMSSD: log(55),
                                          hrvWindowSeconds: 300, sleepHours: 8.0,
                                          sleepStartUnix: napStart - 10 * 3600, sleepEndUnix: napStart - 2 * 3600 - 1,
                                          strain: 14.0, steps: 8000, sleepDurationReliable: true,
                                          restingHRWindowSeconds: 300)
        let represented = SleepCoach.livePlan(
            baseNeedHours: 8.0, intent: .easy, days: prior + [todayRepresented], sessions: [nap],
            liveDayStrain: 14.0, liveDayStrainDateKey: todayKey,
            wakeMinutes: 420, scheduledWake: nil, now: evening, calendar: cal
        )
        XCTAssertEqual(represented.debtHours ?? -1, 3.0, accuracy: 0.0001)
    }
}
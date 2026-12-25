import XCTest
@testable import Strap

/// Uses a unique UserDefaults suite per test so the real journal is never touched.
final class JournalStoreTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var store: JournalStore!

    override func setUp() {
        super.setUp()
        suiteName = "strap.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        store = JournalStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        store = nil
        suiteName = nil
        super.tearDown()
    }

    func testQuestionVisibilityPreservesAnswers() {
        var entry = JournalEntry(dateKey: "2026-11-09")
        entry.setAnswer(.alcohol, true)
        store.save(entry)
        let hidden = JournalQuestionPreferences.setting(.alcohol, visible: false, in: "")
        XCTAssertFalse(JournalQuestionPreferences.visible(excluding: hidden).contains(.alcohol))
        XCTAssertEqual(store.entry(forDayKey: entry.dateKey)?.answer(.alcohol), true)
        XCTAssertEqual(JournalQuestionPreferences.setting(.alcohol, visible: true, in: hidden), "")
        XCTAssertEqual(JournalQuestionPreferences.visible(excluding: "").count, JournalQuestion.allCases.count)
    }

    func testSaveAndReadBack() {
        var entry = JournalEntry(dateKey: "2026-11-09")
        entry.setAnswer(.alcohol, true)
        entry.setAnswer(.lateCaffeine, true)
        entry.mood = .good
        entry.soreness = .mild
        entry.notes = "Race tomorrow."
        store.save(entry)

        let loaded = store.entry(forDayKey: "2026-11-09")
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded, entry)
        XCTAssertEqual(loaded?.yesCount, 2)
        XCTAssertEqual(loaded?.mood, .good)
        XCTAssertEqual(loaded?.soreness, .mild)
        XCTAssertEqual(loaded?.notes, "Race tomorrow.")
    }

    func testSavingAgainUpdatesTheSameDay() {
        var entry = JournalEntry(dateKey: "2026-11-09")
        entry.setAnswer(.travel, true)
        entry.mood = .okay
        store.save(entry)

        var updated = entry
        updated.setAnswer(.travel, false)
        updated.setAnswer(.illnessFeel, true)
        updated.mood = .low
        updated.notes = "Updated later that day."
        store.save(updated)

        XCTAssertEqual(store.allEntries().count, 1, "One entry per day — saving again must update, not duplicate")
        let loaded = store.entry(forDayKey: "2026-11-09")
        XCTAssertEqual(loaded, updated)
        XCTAssertEqual(loaded?.answer(.travel), false)
        XCTAssertEqual(loaded?.answer(.illnessFeel), true)
        XCTAssertEqual(loaded?.mood, .low)
    }

    func testDifferentDaysAreSeparateEntries() {
        store.save(JournalEntry(dateKey: "2026-11-08"))
        var second = JournalEntry(dateKey: "2026-11-09")
        second.setAnswer(.lateMeal, true)
        store.save(second)

        XCTAssertEqual(store.allEntries().count, 2)
        XCTAssertEqual(store.entry(forDayKey: "2026-11-08")?.yesCount, 0)
        XCTAssertEqual(store.entry(forDayKey: "2026-11-09")?.yesCount, 1)
        XCTAssertNil(store.entry(forDayKey: "2026-11-10"))
    }

    func testUnansweredQuestionsDefaultToNo() {
        let entry = JournalEntry(dateKey: "2026-11-09")
        for question in JournalQuestion.allCases {
            XCTAssertFalse(entry.answer(question), "\(question.label) must default to No")
        }
        XCTAssertEqual(entry.yesCount, 0)
        XCTAssertNil(entry.mood)
        XCTAssertEqual(entry.soreness, .none)
        XCTAssertEqual(JournalQuestion.allCases.count, 7)
    }

    func testPersistenceAcrossStoreInstances() {
        var entry = JournalEntry(dateKey: "2026-11-09")
        entry.mood = .great
        store.save(entry)

        let reloaded = JournalStore(defaults: defaults)
        XCTAssertEqual(reloaded.entry(forDayKey: "2026-11-09"), entry)
    }

    func testDayKeyFormat() {
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 11
        parts.day = 9
        parts.hour = 23
        parts.minute = 59
        guard let date = Calendar.current.date(from: parts) else {
            return XCTFail("Could not build test date")
        }
        XCTAssertEqual(JournalStore.dayKey(for: date), "2026-11-09")
        XCTAssertEqual(store.entry(on: date)?.dateKey, nil)
    }

    func testEntryOnDateRoundTrip() {
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 11
        parts.day = 9
        parts.hour = 8
        guard let date = Calendar.current.date(from: parts) else {
            return XCTFail("Could not build test date")
        }
        let entry = JournalEntry(dateKey: JournalStore.dayKey(for: date))
        store.save(entry)
        XCTAssertEqual(store.entry(on: date), entry)
    }

    func testSleepLifecyclePersistsAndDoesNotRepeatJournal() {
        let persistence = SleepLifecyclePersistence(defaults: defaults)
        var state = persistence.load()
        XCTAssertEqual(state.phase, .idle)
        state.confirm(sessionID: "night-1", startUnix: 1000)
        state.confirm(sessionID: "night-2", startUnix: 1200)
        XCTAssertEqual(state.sessionID, "night-1")
        state.end(sessionID: "night-2", at: 2000)
        XCTAssertEqual(state.phase, .detected)
        state.end(sessionID: "night-1", at: 2000)
        state.end(sessionID: "night-1", at: 3000)
        XCTAssertEqual(state.endedAtUnix, 2000)
        state.finishProcessing(sessionID: "night-1", hasJournalQuestions: true)
        persistence.save(state)
        var restored = persistence.load()
        XCTAssertEqual(restored.phase, .journalPending)
        restored.acknowledgeJournal(sessionID: "night-1")
        restored.acknowledgeJournal(sessionID: "night-1")
        XCTAssertEqual(restored.phase, .completed)
        XCTAssertTrue(restored.journalPresented)
        persistence.save(restored)
        XCTAssertEqual(persistence.load(), restored)
    }

    func testProvisionalWakeSurvivesRelaunchAndRejoinsTheSameNight() {
        let persistence = SleepLifecyclePersistence(defaults: defaults)
        var state = SleepLifecycleSnapshot()
        state.confirm(sessionID: "100-4300", startUnix: 100)
        state.observeProvisionalWake(sessionID: "100-4300")
        persistence.save(state)
        state = persistence.load()
        XCTAssertEqual(state.phase, .provisionalWake)
        XCTAssertNil(state.endedAtUnix)

        let resumed = SleepPeriod(startUnix: 90, endUnix: 5499, quietFraction: 0.9,
                                  meanHR: 60, wakeEvents: 1)
        XCTAssertTrue(state.reconcileDetectedWindow(resumed, id: "90-5500"))
        state.resume(sessionID: "90-5500")
        XCTAssertEqual(state.phase, .detected)
        state.observeProvisionalWake(sessionID: "90-5500")
        state.end(sessionID: "90-5500", at: 5500)
        state.finishProcessing(sessionID: "90-5500", hasJournalQuestions: true)
        XCTAssertEqual(state.phase, .journalPending)
        XCTAssertEqual(state.endedAtUnix, 5500)
    }

    func testExplicitEndCompletesUnderTheSavedWindowIdentity() {
        var state = SleepLifecycleSnapshot()
        state.confirm(sessionID: "100-4300", startUnix: 100)
        state.end(sessionID: "100-4300", at: 4350, resultingSessionID: "100-4350")
        XCTAssertEqual(state.phase, .processing)
        state.finishProcessing(sessionID: "100-4300", hasJournalQuestions: true)
        XCTAssertEqual(state.phase, .processing)
        state.finishProcessing(sessionID: "100-4350", hasJournalQuestions: true)
        XCTAssertEqual(state.phase, .journalPending)
        XCTAssertEqual(state.endedAtUnix, 4350)
    }

    func testSleepLifecycleRejectsCompletedSessionReplayAndOverlappingHistory() {
        let persistence = SleepLifecyclePersistence(defaults: defaults)
        var state = persistence.load()
        state.confirm(sessionID: "night-1", startUnix: 1000)
        state.end(sessionID: "night-1", at: 2000)
        state.finishProcessing(sessionID: "night-1", hasJournalQuestions: false)
        persistence.save(state)
        state = persistence.load()
        let completed = state
        state.confirm(sessionID: "night-1", startUnix: 1000)
        XCTAssertEqual(state, completed)
        state.confirm(sessionID: "reindexed-night", startUnix: 1500)
        XCTAssertEqual(state, completed)
        state.confirm(sessionID: "night-2", startUnix: 3000)
        XCTAssertEqual(state.phase, .detected)
        XCTAssertEqual(state.sessionID, "night-2")
    }

    func testSleepLifecycleRejectsUnconfirmedAndInvalidTransitions() {
        var state = SleepLifecycleSnapshot()
        state.end(sessionID: "unknown", at: 2000)
        XCTAssertEqual(state.phase, .idle)
        state.confirm(sessionID: "", startUnix: 1000)
        XCTAssertEqual(state.phase, .idle)
        state.confirm(sessionID: "night", startUnix: 1000)
        state.end(sessionID: "night", at: 1000)
        XCTAssertEqual(state.phase, .detected)
        state.finishProcessing(sessionID: "night", hasJournalQuestions: true)
        XCTAssertEqual(state.phase, .detected)
        state.end(sessionID: "night", at: 1500)
        state.finishProcessing(sessionID: "night", hasJournalQuestions: false)
        XCTAssertEqual(state.phase, .completed)
    }

    func testAppStoreInitializesSleepLifecycleAndAcknowledgesJournal() {
        let persistence = SleepLifecyclePersistence(defaults: defaults)
        var state = persistence.load()
        state.confirm(sessionID: "active-night", startUnix: 5000)
        state.end(sessionID: "active-night", at: 6000)
        state.finishProcessing(sessionID: "active-night", hasJournalQuestions: true)
        persistence.save(state)

        let store = AppStore(defaults: defaults)
        XCTAssertEqual(store.sleepLifecycle.phase, .journalPending)
        XCTAssertEqual(store.sleepLifecycle.sessionID, "active-night")

        store.acknowledgeSleepJournal()
        XCTAssertEqual(store.sleepLifecycle.phase, .completed)
        XCTAssertTrue(store.sleepLifecycle.journalPresented)
    }

    func testJournalBehaviorComparisonUsesRolling90DayNextDayRecoveryWithoutWeakeningCohorts() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let asOf = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12)))

        // Build seven baseline days (-21..-15) plus 15 outcome nights (-14..0) ending on asOf.
        var days: [DayMetrics] = []
        var entries: [JournalEntry] = []
        for offset in stride(from: 21, through: 0, by: -1) {
            let d = utc.date(byAdding: .day, value: -offset, to: asOf)!
            let key = JournalStore.dayKey(for: d, calendar: utc)
            let isYesOutcome = offset < 5
            let rhr = isYesOutcome ? 64.0 : 54.0
            let hrv = isYesOutcome ? 35.0 : 75.0
            let sleepH = isYesOutcome ? 6.0 : 8.5
            days.append(DayMetrics(
                dateKey: key, state: "sleep", restingHR: rhr, lnRMSSD: log(hrv),
                hrvWindowSeconds: 300, sleepHours: sleepH, sleepStartUnix: nil, sleepEndUnix: nil,
                strain: nil, steps: 7000, sleepDurationReliable: true,
                sleepPerformancePct: isYesOutcome ? 75 : 95,
                restingHRWindowSeconds: 300
            ))
        }

        // Day -15..-6: 10 "No" journal answers whose next-day outcomes (-14..-5) have higher Recovery.
        // Day -5..-1: 5 "Yes" journal answers whose next-day outcomes (-4..0) have lower Recovery.
        // Day 0 ("asOf"): future outcome (Day +1) must be excluded cleanly.
        for offset in 1...15 {
            let d = utc.date(byAdding: .day, value: -offset, to: asOf)!
            let key = JournalStore.dayKey(for: d, calendar: utc)
            var entry = JournalEntry(dateKey: key)
            entry.setAnswer(.alcohol, offset <= 5)
            entries.append(entry)
        }
        var unanswered = JournalEntry(dateKey: JournalStore.dayKey(for: utc.date(byAdding: .day, value: -16, to: asOf)!, calendar: utc))
        unanswered.notes = "Not answered"
        entries.append(unanswered)
        var staleOld = JournalEntry(dateKey: JournalStore.dayKey(for: utc.date(byAdding: .day, value: -95, to: asOf)!, calendar: utc))
        staleOld.setAnswer(.alcohol, true)
        entries.append(staleOld)
        var sameDayAsOf = JournalEntry(dateKey: JournalStore.dayKey(for: asOf, calendar: utc))
        sameDayAsOf.setAnswer(.alcohol, true)
        entries.append(sameDayAsOf)

        let recovery = try XCTUnwrap(JournalBehaviorComparison.make(
            question: .alcohol, entries: entries, days: days, metric: .recovery,
            sleepNeedHours: 8.0, windowDays: 90, asOf: asOf, calendar: utc
        ))
        XCTAssertEqual(recovery.yesCount, 5)
        XCTAssertEqual(recovery.noCount, 10) // offsets 6..15 -> next day is 5..14 (all valid)
        XCTAssertEqual(recovery.excludedMissingOutcomeCount, 0)
        XCTAssertLessThan(recovery.yesMean, recovery.noMean)
        XCTAssertLessThan(recovery.delta, 0)

        // The earliest outcome must have seven preceding paired baseline days.
        // Removing the first warmup day leaves only six before that outcome:
        // exclude it rather than fabricate a recovery, while 5+9 remains eligible.
        let firstBaselineKey = JournalStore.dayKey(for: utc.date(byAdding: .day, value: -21, to: asOf)!, calendar: utc)
        let sixBaseline = try XCTUnwrap(JournalBehaviorComparison.make(
            question: .alcohol, entries: entries,
            days: days.filter { $0.dateKey != firstBaselineKey }, metric: .recovery,
            sleepNeedHours: 8.0, windowDays: 90, asOf: asOf, calendar: utc
        ))
        XCTAssertEqual(sixBaseline.yesCount, 5)
        XCTAssertEqual(sixBaseline.noCount, 9)
        XCTAssertEqual(sixBaseline.excludedMissingOutcomeCount, 1)

        // Cohort guard: removing one Yes day drops yesCount to 4 -> must return nil.
        let pruned = entries.filter { $0.dateKey != JournalStore.dayKey(for: utc.date(byAdding: .day, value: -1, to: asOf)!, calendar: utc) }
        XCTAssertNil(JournalBehaviorComparison.make(
            question: .alcohol, entries: pruned, days: days, metric: .recovery,
            sleepNeedHours: 8.0, windowDays: 90, asOf: asOf, calendar: utc
        ))

        // Missing/unreliable next-day outcome on a NO day is excluded without imputing 0 and increments count.
        let missingNoOutcomeDay = JournalStore.dayKey(for: utc.date(byAdding: .day, value: -10, to: asOf)!, calendar: utc)
        let partialBrokenDays = days.map { d -> DayMetrics in
            guard d.dateKey == missingNoOutcomeDay else { return d }
            var copy = d
            copy.sleepDurationReliable = false
            return copy
        }
        let withExcluded = try XCTUnwrap(JournalBehaviorComparison.make(
            question: .alcohol, entries: entries, days: partialBrokenDays, metric: .recovery,
            sleepNeedHours: 8.0, windowDays: 90, asOf: asOf, calendar: utc
        ))
        XCTAssertEqual(withExcluded.yesCount, 5)
        XCTAssertEqual(withExcluded.noCount, 9)
        XCTAssertEqual(withExcluded.excludedMissingOutcomeCount, 1)

        // Unqualified next-day outcome on one of 5 Yes days drops cohort below 5 -> returns nil.
        let dropDay = JournalStore.dayKey(for: asOf, calendar: utc)
        let brokenDays = days.map { d -> DayMetrics in
            guard d.dateKey == dropDay else { return d }
            var copy = d
            copy.sleepDurationReliable = false
            return copy
        }
        XCTAssertNil(JournalBehaviorComparison.make(
            question: .alcohol, entries: entries, days: brokenDays, metric: .recovery,
            sleepNeedHours: 8.0, windowDays: 90, asOf: asOf, calendar: utc
        ))
    }

}
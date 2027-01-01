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
extension JournalStoreTests {
    private var journalArchiveKey: String { "strap.journal.entries.v1" }

    // These two regression controls also compile against the old API. The old
    // implementation interprets both inputs as empty and writes over them.
    func testMalformedJournalSaveDoesNotOverwriteOriginalBytes() {
        let original = Data("{not valid journal JSON".utf8)
        defaults.set(original, forKey: journalArchiveKey)
        store.save(JournalEntry(dateKey: "2026-12-30"))
        XCTAssertEqual(defaults.data(forKey: journalArchiveKey), original)
    }

    func testWrongTypeJournalSaveDoesNotOverwriteOriginalValue() {
        let original = "not a journal archive"
        defaults.set(original, forKey: journalArchiveKey)
        store.save(JournalEntry(dateKey: "2026-12-30"))
        XCTAssertEqual(defaults.object(forKey: journalArchiveKey) as? String, original)
    }

    func testMissingAndExplicitEmptyArchiveAreWritableAndVerified() throws {
        let emptyArchives: [Data?] = [nil, Data("{}".utf8)]
        for empty in emptyArchives {
            if let empty { defaults.set(empty, forKey: journalArchiveKey) }
            else { defaults.removeObject(forKey: journalArchiveKey) }
            XCTAssertEqual(defaults.data(forKey: journalArchiveKey), empty)
            XCTAssertTrue(try store.snapshot().get().isEmpty)
            XCTAssertEqual(defaults.data(forKey: journalArchiveKey), empty)
            let entry = JournalEntry(dateKey: "2026-12-30")
            XCTAssertEqual(try store.save(entry, expecting: .unchanged(nil)).get(), [entry.dateKey: entry])
            let savedData = try XCTUnwrap(defaults.data(forKey: journalArchiveKey))
            XCTAssertEqual(try JSONDecoder().decode([String: JournalEntry].self, from: savedData), [entry.dateKey: entry])
            XCTAssertEqual(try JournalStore(defaults: defaults).snapshot().get(), [entry.dateKey: entry])
        }
    }

    func testInvalidDraftDayRefusesWithoutChangingAnExistingArchive() throws {
        let entry = JournalEntry(dateKey: "2026-12-29")
        _ = try store.save(entry).get()
        let original = try XCTUnwrap(defaults.data(forKey: journalArchiveKey))
        for key in ["", "2026-2-3", "non-date"] {
            assertJournalFailure(store.save(JournalEntry(dateKey: key)), .invalidEntry)
            XCTAssertEqual(defaults.data(forKey: journalArchiveKey), original)
        }
    }

    func testReadFailureAndWrongTypeAreNotReportedAsEmptySnapshots() {
        defaults.set(Data([0xff, 0x00, 0x01]), forKey: journalArchiveKey)
        assertJournalFailure(store.snapshot(), .unreadableArchive)
        assertJournalFailure(store.save(JournalEntry(dateKey: "2026-12-30")), .unreadableArchive)
        XCTAssertEqual(defaults.data(forKey: journalArchiveKey), Data([0xff, 0x00, 0x01]))
        defaults.set(7, forKey: journalArchiveKey)
        assertJournalFailure(store.snapshot(), .wrongStoredType)
        assertJournalFailure(store.save(JournalEntry(dateKey: "2026-12-30")), .wrongStoredType)
        XCTAssertEqual(defaults.object(forKey: journalArchiveKey) as? Int, 7)
    }

    func testMismatchedAndDuplicateEmbeddedDayIdentitiesRefuseWrite() throws {
        let entry = JournalEntry(dateKey: "2026-12-29")
        for archive in [
            ["2026-12-28": entry],
            ["2026-12-28": entry, "2026-12-29": entry]
        ] {
            let original = try JSONEncoder().encode(archive)
            defaults.set(original, forKey: journalArchiveKey)
            assertJournalFailure(store.snapshot(), .unreadableArchive)
            assertJournalFailure(store.save(JournalEntry(dateKey: "2026-12-30")), .unreadableArchive)
            XCTAssertEqual(defaults.data(forKey: journalArchiveKey), original)
        }
    }

    func testDuplicateJSONKeysEvenEscapedAndUnknownFieldsAreNotDiscarded() throws {
        let entry = JournalEntry(dateKey: "2026-12-29")
        let encoded = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        let unknownField = String(encoded.dropLast()) + #","futureField":42}"#
        let duplicateNote = String(encoded.dropLast()) + #","n\u006ftes":"another value"}"#
        for raw in [
            "{\"2026-12-29\":\(encoded),\"2026-12-29\":\(encoded)}",
            "{\"2026-12-29\":\(encoded),\"2026-12-\\u00329\":\(encoded)}",
            "{\"2026-12-29\":\(duplicateNote)}",
            "{\"2026-12-29\":\(unknownField)}"
        ] {
            let original = Data(raw.utf8)
            defaults.set(original, forKey: journalArchiveKey)
            assertJournalFailure(store.snapshot(), .unreadableArchive)
            assertJournalFailure(store.save(JournalEntry(dateKey: "2026-12-30")), .unreadableArchive)
            XCTAssertEqual(defaults.data(forKey: journalArchiveKey), original)
        }
    }

    func testSameDayEditAndUnrelatedNewDayPreserveEveryOtherEntry() throws {
        var older = JournalEntry(dateKey: "2026-12-28")
        older.notes = "Keep this prior entry."
        let initial = JournalEntry(dateKey: "2026-12-29")
        let incoming = JournalEntry(dateKey: "2026-12-30")
        _ = try store.save(older).get()
        _ = try store.save(initial).get()
        _ = try store.save(incoming).get()
        var changed = initial
        changed.setAnswer(.lateMeal, true)
        changed.notes = "Explicit same-day edit."
        let expected = [older.dateKey: older, changed.dateKey: changed, incoming.dateKey: incoming]
        XCTAssertEqual(try store.save(changed, expecting: .unchanged(initial)).get(), expected)
        XCTAssertEqual(try store.snapshot().get(), expected)
    }

    func testStaleSameDayDraftRefusesToOverwriteAnotherSavedEdit() throws {
        let initial = JournalEntry(dateKey: "2026-12-29")
        _ = try store.save(initial).get()
        var anotherEdit = initial
        anotherEdit.notes = "A later saved edit."
        _ = try store.save(anotherEdit).get()
        let original = try XCTUnwrap(defaults.data(forKey: journalArchiveKey))
        var staleDraft = initial
        staleDraft.notes = "An older draft."
        assertJournalFailure(store.save(staleDraft, expecting: .unchanged(initial)), .archiveChanged)
        XCTAssertEqual(defaults.data(forKey: journalArchiveKey), original)
        XCTAssertEqual(try store.snapshot().get(), [anotherEdit.dateKey: anotherEdit])
    }

    func testOpeningAndAbandoningDraftPerformNoWrites() throws {
        let entry = JournalEntry(dateKey: "2026-12-29")
        let original = try JSONEncoder().encode([entry.dateKey: entry])
        var writeCount = 0
        let injected = JournalStore(readValue: { original }, writeValue: { _ in writeCount += 1 })
        var draft = try XCTUnwrap(injected.snapshot().get()[entry.dateKey])
        draft.notes = "This edit was never saved."
        XCTAssertEqual(writeCount, 0)
        XCTAssertEqual(try injected.snapshot().get(), [entry.dateKey: entry])
        XCTAssertNotEqual(draft, entry)
    }

    func testReadbackFailureDoesNotReportSuccessfulSave() throws {
        let entry = JournalEntry(dateKey: "2026-12-29")
        let original = try JSONEncoder().encode([entry.dateKey: entry])
        var retained = original
        var writeCount = 0
        let failedWrite = JournalStore(readValue: { retained }, writeValue: { _ in writeCount += 1 })
        assertJournalFailure(failedWrite.save(JournalEntry(dateKey: "2026-12-30")), .verificationFailed)
        XCTAssertEqual(writeCount, 1)
        XCTAssertEqual(retained, original)
        XCTAssertEqual(try failedWrite.snapshot().get(), [entry.dateKey: entry])

        let replacement = Data("changed externally".utf8)
        let substituted = JournalStore(readValue: { retained }, writeValue: { _ in
            retained = replacement
            writeCount += 1
        })
        assertJournalFailure(substituted.save(JournalEntry(dateKey: "2026-12-30")), .verificationFailed)
        XCTAssertEqual(writeCount, 2, "No automatic retry or rollback overwrites an unknown current value.")
        XCTAssertEqual(retained, replacement)
    }

    func testArchiveChangedAfterReadRefusesBeforeWriting() throws {
        let originalEntry = JournalEntry(dateKey: "2026-12-29")
        let original = try JSONEncoder().encode([originalEntry.dateKey: originalEntry])
        var changed = originalEntry
        changed.notes = "Saved by another writer."
        let later = try JSONEncoder().encode([changed.dateKey: changed])
        var readCount = 0
        var writeCount = 0
        let injected = JournalStore(readValue: {
            readCount += 1
            return readCount == 1 ? original : later
        }, writeValue: { _ in writeCount += 1 })
        assertJournalFailure(injected.save(JournalEntry(dateKey: "2026-12-30")), .archiveChanged)
        XCTAssertEqual(writeCount, 0)
        XCTAssertEqual(try injected.snapshot().get(), [changed.dateKey: changed])
    }

    func testAppStorePublishesOnlyVerifiedJournalSaveAndDoesNotReplaceLastGoodProjection() throws {
        let application = AppStore(defaults: defaults)
        let first = JournalEntry(dateKey: "2026-12-29")
        _ = try application.saveJournal(first).get()
        let lastGood = application.journalEntries
        XCTAssertEqual(lastGood, [first.dateKey: first])
        let corrupt = Data("{malformed".utf8)
        defaults.set(corrupt, forKey: journalArchiveKey)
        assertJournalFailure(application.saveJournal(JournalEntry(dateKey: "2026-12-30")), .unreadableArchive)
        XCTAssertEqual(application.journalEntries, lastGood)
        XCTAssertEqual(defaults.data(forKey: journalArchiveKey), corrupt)
        assertJournalFailure(application.refreshJournal(), .unreadableArchive)
        XCTAssertEqual(application.journalEntries, lastGood)
    }

    func testAppStoreInitializationWithDuplicateEmbeddedDayDoesNotTrapOrWrite() throws {
        let entry = JournalEntry(dateKey: "2026-12-29")
        let original = try JSONEncoder().encode(["2026-12-28": entry, entry.dateKey: entry])
        defaults.set(original, forKey: journalArchiveKey)
        let application = AppStore(defaults: defaults)
        XCTAssertTrue(application.journalEntries.isEmpty)
        XCTAssertEqual(application.journalPersistenceError, .unreadableArchive)
        XCTAssertEqual(defaults.data(forKey: journalArchiveKey), original)
    }

    private func assertJournalFailure<T>(_ result: Result<T, JournalStore.Failure>,
                                         _ expected: JournalStore.Failure,
                                         file: StaticString = #filePath, line: UInt = #line) {
        switch result {
        case .success: XCTFail("Unreadable or unverified journal was reported as success.", file: file, line: line)
        case .failure(let error): XCTAssertEqual(error, expected, file: file, line: line)
        }
    }
}

import Dispatch

extension JournalStoreTests {
    /// The two stores have independent locks in a broken implementation, but
    /// share the same persisted bytes. Pause writer one inside actual writeValue;
    /// writer two must not even begin its read until writer one's verification
    /// returns. The semaphores expose the exact formerly lossy interleaving.
    func testTwoStoreInstancesSerializeReadWriteAndVerificationForDistinctDays() throws {
        let initial = JournalEntry(dateKey: "2026-12-28")
        let backing = try JSONEncoder().encode([initial.dateKey: initial])
        let fixture = ConcurrentJournalFixture(backing)
        let firstInsideWrite = DispatchSemaphore(value: 0)
        let releaseFirstWrite = DispatchSemaphore(value: 0)
        let secondAttemptStarted = DispatchSemaphore(value: 0)
        let secondReadStarted = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "strap.tests.journal.concurrent", attributes: .concurrent)

        group.enter()
        queue.async {
            defer { group.leave() }
            let writer = JournalStore(readValue: { fixture.read() }, writeValue: { data in
                firstInsideWrite.signal()
                if releaseFirstWrite.wait(timeout: .now() + 10) != .success {
                    fixture.recordTimeout()
                }
                fixture.write(data)
            })
            let entry = JournalEntry(dateKey: "2026-12-29")
            fixture.record(writer.save(entry, expecting: .unchanged(nil)), for: entry.dateKey)
        }
        guard firstInsideWrite.wait(timeout: .now() + 5) == .success else {
            releaseFirstWrite.signal()
            _ = group.wait(timeout: .now() + 10)
            return XCTFail("First writer never entered its controlled write.")
        }
        group.enter()
        queue.async {
            defer { group.leave() }
            let writer = JournalStore(readValue: {
                secondReadStarted.signal()
                return fixture.read()
            }, writeValue: { fixture.write($0) })
            secondAttemptStarted.signal()
            let entry = JournalEntry(dateKey: "2026-12-30")
            fixture.record(writer.save(entry, expecting: .unchanged(nil)), for: entry.dateKey)
        }
        let secondBegan = secondAttemptStarted.wait(timeout: .now() + 5)
        XCTAssertEqual(secondBegan, .success, "Second writer must actually attempt its save.")
        XCTAssertEqual(secondReadStarted.wait(timeout: .now() + 1.0), .timedOut,
                       "The second instance must not read shared bytes while writer one's transaction is paused.")
        releaseFirstWrite.signal()
        guard group.wait(timeout: .now() + 10) == .success else {
            return XCTFail("Serialized journal writers did not finish.")
        }
        XCTAssertFalse(fixture.didTimeOut)
        let one = try XCTUnwrap(fixture.result(for: "2026-12-29")).get()
        let two = try XCTUnwrap(fixture.result(for: "2026-12-30")).get()
        XCTAssertEqual(Set(one.keys), Set(["2026-12-28", "2026-12-29"]))
        XCTAssertEqual(Set(two.keys), Set(["2026-12-28", "2026-12-29", "2026-12-30"]))
        let reloaded = JournalStore(readValue: { fixture.read() }, writeValue: { fixture.write($0) })
        XCTAssertEqual(try reloaded.snapshot().get(), two)
        XCTAssertEqual(two["2026-12-28"], initial)
    }

    func testUnsupportedArrayAndDeepNestingRefuseWithoutOverwritingArchive() throws {
        let day = JournalEntry(dateKey: "2026-12-29")
        let row = String(decoding: try JSONEncoder().encode(day), as: UTF8.self)
        let arrayField = String(row.dropLast()) + #","futureField":[true,false]}"#
        let deepField = String(row.dropLast()) + #","futureField":"# +
            String(repeating: #"{"n":"#, count: 10_000) + "true" +
            String(repeating: "}", count: 10_000) + "}"
        for raw in [
            "{\"2026-12-29\":\(arrayField)}",
            "{\"2026-12-29\":\(deepField)}",
            "{\"2026-12-29\":[\(row)]}"
        ] {
            let original = Data(raw.utf8)
            defaults.set(original, forKey: journalArchiveKey)
            assertJournalFailure(store.snapshot(), .unreadableArchive)
            assertJournalFailure(store.save(JournalEntry(dateKey: "2026-12-30")), .unreadableArchive)
            XCTAssertEqual(defaults.data(forKey: journalArchiveKey), original)
        }
    }

    func testThreeObjectLevelsAndLongNotesContainingStructuralCharactersRoundTrip() throws {
        var day = JournalEntry(dateKey: "2026-12-29")
        day.setAnswer(.lateCaffeine, true)
        day.answers["unknown but preserved self-report key"] = false
        day.notes = String(repeating: #"A note with [ ], { }, "quotes", a colon: and \ slash."#, count: 4_096)
        let first = try store.save(day).get()
        XCTAssertEqual(first[day.dateKey]?.notes, day.notes)
        XCTAssertEqual(try store.snapshot().get(), [day.dateKey: day])
        let persisted = try XCTUnwrap(defaults.data(forKey: journalArchiveKey))
        XCTAssertEqual(try JSONDecoder().decode([String: JournalEntry].self, from: persisted), [day.dateKey: day])
    }

    /// Shared synthetic backing value and receipts; never uses UserDefaults.standard.
    private final class ConcurrentJournalFixture: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: Data
        private var receipts: [String: Result<[String: JournalEntry], JournalStore.Failure>] = [:]
        private var timedOut = false

        init(_ bytes: Data) { self.bytes = bytes }
        func read() -> Any? {
            lock.lock()
            defer { lock.unlock() }
            return bytes
        }
        func write(_ data: Data) {
            lock.lock()
            defer { lock.unlock() }
            bytes = data
        }
        func record(_ result: Result<[String: JournalEntry], JournalStore.Failure>, for key: String) {
            lock.lock()
            defer { lock.unlock() }
            receipts[key] = result
        }
        func result(for key: String) -> Result<[String: JournalEntry], JournalStore.Failure>? {
            lock.lock()
            defer { lock.unlock() }
            return receipts[key]
        }
        func recordTimeout() {
            lock.lock()
            defer { lock.unlock() }
            timedOut = true
        }
        var didTimeOut: Bool {
            lock.lock()
            defer { lock.unlock() }
            return timedOut
        }
    }
}

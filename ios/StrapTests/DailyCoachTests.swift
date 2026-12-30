import XCTest
@testable import Strap

final class DailyCoachTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "UTC")!
        return value
    }
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12))!
    }
    private var today: String { JournalStore.dayKey(for: now, calendar: calendar) }
    private var wake: Int { Int(now.timeIntervalSince1970) - 4 * 3600 }
    private var start: Int { wake - 8 * 3600 }
    private let identity = DailyCoach.Source(deviceID: "synthetic-band", archiveRevision: 3, sleepGeneration: 4)

    private func session(start: Int? = nil, end: Int? = nil, sourceStart: Int? = nil,
                         hours: Double = 7, wakeHours: Double = 1,
                         version: Int = SleepSession.algorithmVersion, zone: String? = "UTC",
                         edited: Bool = false, bandConfirmed: Bool = true) -> SleepSession {
        let s = start ?? self.start
        let e = end ?? wake
        let stage = SleepStaging(segments: [.init(startUnix: s, endUnix: e, stage: .light)],
            deepMinutes: 0, lightMinutes: hours * 60, remMinutes: 0, wakeMinutes: wakeHours * 60,
            epochs: 960, hrCoverage: 1, reason: nil)
        return SleepSession(version: version, sourceStartUnix: sourceStart ?? s,
            startUnix: s, endUnix: e, staging: stage, heartRate: [],
            movementBouts: 0, isEdited: edited, bandSleepConfirmed: bandConfirmed, timezoneIdentifier: zone)
    }

    private func day(for session: SleepSession, key: String? = nil, duration: Double = 7,
                     reliable: Bool? = true, hrvSeconds: Int = 300, last: Int? = nil) -> DayMetrics {
        .init(dateKey: key ?? today, state: "sleep", restingHR: 55, lnRMSSD: log(42),
            hrvWindowSeconds: hrvSeconds, sleepHours: duration, sleepStartUnix: session.startUnix,
            sleepEndUnix: last ?? (session.endUnix - 1), strain: nil, steps: nil,
            sleepDurationReliable: reliable)
    }

    private func night(session s: SleepSession? = nil, row: DayMetrics? = nil, score: Double? = 72,
                       confirmed: Bool = true, pending: Bool = false, sessionID: String? = nil,
                       archiveRevision: Int = 3, observedAt: Date? = nil, latestRow: DayMetrics? = nil,
                       date: String? = nil) -> DailyCoach.NightEvidence {
        let s = s ?? session()
        let d = row ?? day(for: s)
        let dateKey = date ?? today
        return .init(session: s, publicationReady: confirmed, vitals: .init(dateKey: dateKey,
            sleepSessionID: sessionID ?? s.lifecycleID, archiveRevision: archiveRevision,
            measuredAt: observedAt ?? Date(timeIntervalSince1970: Double(s.endUnix - 1)), day: d, pending: pending),
            latest: .init(dateKey: dateKey, pending: pending, recoveryScore: score, sleepPerformance: 80, day: latestRow ?? d))
    }

    private func archive(runtime: Bool = true, verified: String? = "synthetic-band",
                         current: DailyCoach.Source? = nil, publication: DailyCoach.Source? = nil,
                         omitPublication: Bool = false, day: String? = nil, synced: Date? = nil,
                         published: Date? = nil, tail: Int? = nil, pending: Bool = false) -> DailyCoach.ArchiveEvidence {
        let sync = synced ?? now.addingTimeInterval(-60)
        return .init(runtimeReceiptCurrent: runtime, verifiedAssociationID: verified,
                     current: current ?? identity, published: omitPublication ? nil : publication ?? identity,
                     publishedDay: day ?? today, syncedAt: sync, publishedSyncAt: published ?? sync,
                     archivedThroughUnix: tail ?? Int(sync.timeIntervalSince1970) - 30, pending: pending)
    }

    private func build(_ archive: DailyCoach.ArchiveEvidence? = nil, night: DailyCoach.NightEvidence? = nil,
                       activity: [ActivitySession] = [], manual: [ManualActivity] = [],
                       journal: JournalEntry? = nil, goal: Double = 8,
                       nutrition: DailyCoach.NutritionInput = .notConnected) -> DailyCoach.Brief {
        DailyCoach.build(now: now, calendar: calendar, archive: archive ?? self.archive(),
            night: night ?? self.night(), activity: activity, manual: manual, journal: journal,
            sleepGoalHours: goal, nutrition: nutrition)
    }

    private func item(_ brief: DailyCoach.Brief, _ topic: DailyCoach.Item.Topic) -> DailyCoach.Item {
        brief.items.first { $0.topic == topic }!
    }

    private func assertWithheld(_ brief: DailyCoach.Brief, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(item(brief, .sleep).source, "Current night unavailable", file: file, line: line)
        XCTAssertEqual(item(brief, .recovery).source, "Current Recovery unavailable", file: file, line: line)
        XCTAssertFalse(brief.headline.contains("usual plan"), file: file, line: line)
    }

    func testCurrentExactSnapshotUsesExistingTierAndSavedSleepGoal() {
        let result = build()
        XCTAssertTrue(item(result, .sleep).detail.contains("7:00"))
        XCTAssertTrue(item(result, .sleep).detail.contains("8:00"))
        XCTAssertTrue(item(result, .sleep).detail.contains("below"))
        XCTAssertTrue(item(result, .recovery).detail.contains("Higher Recovery"))
        XCTAssertTrue(result.headline.contains("saved STRAP estimates"))
        XCTAssertTrue(result.headline.contains("band origin unverified"))
        XCTAssertFalse(result.headline.contains("usual plan"))
        XCTAssertTrue(item(result, .sleep).detail.contains("does not prove which band"))
        XCTAssertTrue(result.savedArchiveWindow?.contains("11:58 today") == true)
        XCTAssertTrue(result.savedArchiveWindow?.contains("not live") == true)
        XCTAssertFalse(item(build(goal: 7), .sleep).detail.contains("below"))
        XCTAssertFalse(item(build(goal: .nan), .sleep).detail.contains("goal"))
        XCTAssertFalse(item(build(goal: 20), .sleep).detail.contains("goal"))
        XCTAssertTrue(item(build(night: night(score: 66)), .recovery).detail.contains("Middle Recovery"))
        XCTAssertTrue(item(build(night: night(score: 33)), .recovery).detail.contains("Lower Recovery"))
        XCTAssertTrue(item(build(night: night(score: 0)), .recovery).detail.contains("Lower Recovery"))
        XCTAssertTrue(item(build(night: night(score: 100)), .recovery).detail.contains("Higher Recovery"))
        for invalid in [Double.nan, .infinity, -1, 101] {
            XCTAssertEqual(item(build(night: night(score: invalid)), .recovery).source, "Current Recovery unavailable")
        }
    }

    func testArchiveAssociationNeverAuthorizesSensorGuidanceOrConfirmsEditedSleep() {
        let neutral = build(night: night(score: nil)).headline
        // Even a valid current association and exact saved receipt do not
        // authenticate the origin of the global raw history rows.
        for score: Double in [0, 33, 50, 66, 72, 100] {
            let brief = build(night: night(score: score))
            XCTAssertEqual(brief.headline, neutral)
            XCTAssertTrue(item(brief, .recovery).detail.contains("No sensor-driven activity recommendation"))
            XCTAssertTrue(item(brief, .recovery).detail.contains("does not prove which band"))
            XCTAssertFalse(item(brief, .recovery).detail.contains("usual planned activity"))
            XCTAssertFalse(item(brief, .recovery).detail.contains("lighter activity"))
        }
        let edited = build(night: night(session: session(edited: true, bandConfirmed: false)))
        XCTAssertTrue(item(edited, .sleep).source.contains("User-edited sleep window"))
        XCTAssertTrue(item(edited, .recovery).source.contains("User-edited sleep window"))
        XCTAssertFalse(item(edited, .sleep).source.contains("Confirmed"))
        XCTAssertEqual(edited.headline, neutral)
        let unknownZone = build(night: night(session: session(zone: nil)))
        XCTAssertTrue(item(unknownZone, .sleep).source.contains("recorded zone unknown"))
        XCTAssertTrue(item(unknownZone, .sleep).detail.contains("current local calendar"))
        XCTAssertFalse(item(unknownZone, .sleep).detail.contains("below"))
        XCTAssertTrue(item(unknownZone, .recovery).detail.contains("unverified local-calendar fallback"))
        XCTAssertEqual(unknownZone.headline, neutral)
        XCTAssertTrue(build(journal: .init(dateKey: today, answers: ["illnessFeel": true])).headline.contains("journal"))
    }

    func testSameDayAndRuntimeReceiptAreBothRequired() {
        let bad: [DailyCoach.ArchiveEvidence] = [
            archive(runtime: false), archive(verified: nil), archive(verified: ""),
            archive(verified: "other-band"),
            archive(current: .init(deviceID: "other-band", archiveRevision: 3, sleepGeneration: 4)),
            archive(publication: .init(deviceID: nil, archiveRevision: 3, sleepGeneration: 4)),
            archive(publication: .init(deviceID: "synthetic-band", archiveRevision: 2, sleepGeneration: 4)),
            archive(publication: .init(deviceID: "synthetic-band", archiveRevision: 3, sleepGeneration: 5)),
            archive(omitPublication: true), archive(day: "2026-12-27"),
            archive(synced: now.addingTimeInterval(-86_400)), archive(synced: now.addingTimeInterval(1)),
            archive(published: now.addingTimeInterval(-61)),
            archive(tail: wake - 86_400), archive(tail: Int(now.timeIntervalSince1970)),
            archive(tail: -1), archive(pending: true)
        ]
        for rejected in bad {
            XCTAssertFalse(DailyCoach.qualifiesArchive(rejected, now: now, calendar: calendar))
            assertWithheld(build(rejected))
            XCTAssertTrue(item(build(rejected), .activity).detail.contains("unavailable"))
            XCTAssertNil(build(rejected).savedArchiveWindow)
        }
        XCTAssertTrue(DailyCoach.qualifiesArchive(archive(), now: now, calendar: calendar))
    }

    func testNightRequiresExactConfirmedCompleteAndCurrentBounds() {
        let base = session()
        let rejected = [
            night(confirmed: false), night(pending: true), night(sessionID: "other-session"),
            night(archiveRevision: 2), night(observedAt: now), night(date: "2026-12-27"),
            night(row: day(for: base, reliable: nil)), night(row: day(for: base, duration: 6.5)),
            night(row: day(for: base, last: wake)), night(latestRow: day(for: base, duration: 7.5)),
            night(session: session(hours: 6)), night(session: session(hours: -1, wakeHours: 9)),
            night(session: session(hours: .nan)), night(session: session(sourceStart: 0)),
            night(session: session(start: Int.min, end: wake)),
            night(session: session(version: SleepSession.algorithmVersion - 1)),
            night(session: session(zone: "invalid-zone")),
            night(session: session(start: wake, end: wake + 4 * 3600, hours: 3, wakeHours: 1))
        ]
        for invalid in rejected { assertWithheld(build(night: invalid)) }
        let noRR = build(night: night(row: day(for: base, hrvSeconds: 299)))
        XCTAssertTrue(item(noRR, .sleep).detail.contains("7:00"))
        XCTAssertEqual(item(noRR, .recovery).source, "Current Recovery unavailable")
        let zero = session(hours: 0, wakeHours: 8)
        XCTAssertEqual(item(build(night: night(session: zero, row: day(for: zero, duration: 0))), .recovery).source,
                       "Current Recovery unavailable")
        let held = build(night: night(row: day(for: base), pending: true))
        assertWithheld(held)
    }

    func testExplicitJournalConcernTakesPriorityNotAbsence() {
        let concerned = JournalEntry(dateKey: today, answers: ["illnessFeel": true])
        let high = build(journal: concerned)
        XCTAssertTrue(high.headline.contains("journal"))
        XCTAssertTrue(item(high, .recovery).detail.contains("takes priority"))
        XCTAssertFalse(item(high, .recovery).detail.contains("usual planned"))
        let sore = JournalEntry(dateKey: today, soreness: .moderate)
        XCTAssertTrue(build(journal: sore).headline.contains("journal"))
        let old = JournalEntry(dateKey: "2026-12-27", answers: ["illnessFeel": true])
        XCTAssertFalse(build(journal: old).headline.contains("journal"))
        XCTAssertTrue(item(build(), .journal).detail.contains("not evidence"))
        XCTAssertTrue(build(archive(runtime: false), journal: sore).headline.contains("journal"))
    }

    func testActivityDoesNotMergeManualCountsOrInferInactivity() {
        func a(_ s: Int, _ e: Int) -> ActivitySession {
            .init(startUnix: s, endUnix: e, kind: "synthetic", steps: 0, meanHR: nil, walkTicks: 0, runTicks: 0)
        }
        let work = [a(wake, wake + 100), a(wake + 50, wake + 200), a(wake + 130, wake + 150),
                    a(wake + 300, wake + 400), a(wake + 300, wake + 400),
                    a(wake - 86_400, wake - 86_300), a(Int.min, Int.max),
                    a(wake + 500, wake + 400), a(wake + 16_000, wake + 16_100)]
        let reported = ManualActivity(dateKey: today, kind: .walk, name: "manual", minutes: 10)
        let old = ManualActivity(dateKey: "2026-12-27", kind: .run, name: "old", minutes: 30)
        let empty = ManualActivity(dateKey: today, kind: .walk, name: "empty", minutes: 0)
        let result = build(activity: work, manual: [reported, reported, old, empty])
        let output = item(result, .activity).detail
        XCTAssertTrue(output.contains("2 saved archive-detected activity intervals"))
        XCTAssertTrue(output.contains("1 manual entry"))
        XCTAssertTrue(output.contains("may overlap"))
        XCTAssertTrue(item(build(), .activity).detail.contains("does not mean no activity"))
        XCTAssertTrue(item(build(archive(runtime: false), activity: work, manual: [reported]), .activity).detail.contains("1 manual entry"))
        XCTAssertFalse(item(build(archive(runtime: false), activity: work), .activity).detail.contains("2 saved archive-detected activity intervals"))
    }

    func testNutritionIsUnconnectedOrExplicitlyBoundToKnownDiaryEntries() {
        XCTAssertTrue(item(build(), .nutrition).detail.contains("not connected"))
        XCTAssertTrue(item(build(nutrition: .unavailable), .nutrition).detail.contains("not zero intake"))
        func food(date: String? = nil, observed: Date? = nil, entries: Int = 3,
                  calories: Double? = 420, kc: Int = 2, protein: Double? = 0, pc: Int = 1) -> DailyCoach.NutritionInput {
            .userConfirmedDiary(.init(dateKey: date ?? today, observedAt: observed ?? now,
                entries: entries, energyKcal: .init(known: calories, knownEntries: kc),
                proteinGrams: .init(known: protein, knownEntries: pc)))
        }
        let totals = item(build(nutrition: food()), .nutrition)
        XCTAssertTrue(totals.detail.contains("420 kcal (2/3 entries)"))
        XCTAssertTrue(totals.detail.contains("0 g protein (1/3 entries)"))
        XCTAssertTrue(totals.detail.contains("not full-day intake or targets"))
        XCTAssertTrue(item(build(nutrition: food(protein: nil, pc: 0)), .nutrition).detail.contains("g protein unrecorded"))
        XCTAssertTrue(item(build(nutrition: food(protein: 0.0001)), .nutrition).detail.contains("<0.01"))
        XCTAssertTrue(item(build(nutrition: food(entries: 0, calories: nil, kc: 0, protein: nil, pc: 0)), .nutrition).detail.contains("does not mean zero intake"))
        for bad in [food(date: "2026-12-27"), food(observed: now.addingTimeInterval(-86_400)),
                    food(observed: now.addingTimeInterval(1)), food(entries: -1), food(calories: .nan),
                    food(calories: -.infinity), food(calories: -1), food(kc: 4), food(kc: -1),
                    food(calories: nil, kc: 2), food(calories: 0, kc: 0), food(protein: nil, pc: 1)] {
            XCTAssertTrue(item(build(nutrition: bad), .nutrition).detail.contains("could not be verified"))
        }
        XCTAssertTrue(DailyCoach.preview.isPreview)
        XCTAssertTrue(DailyCoach.preview.items.isEmpty)
    }
}

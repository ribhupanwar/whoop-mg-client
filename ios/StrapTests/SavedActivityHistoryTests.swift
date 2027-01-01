import XCTest
@testable import Strap

final class SavedActivityHistoryTests: XCTestCase {
    private func calendar(_ name: String = "UTC") -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: name)!
        // Deliberately test a locale with Sunday-start weeks: the archive
        // presentation promises Monday starts, independent of this setting.
        cal.firstWeekday = 1
        return cal
    }

    private func date(_ cal: Calendar, _ year: Int, _ month: Int, _ day: Int,
                      _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        cal.date(from: DateComponents(year: year, month: month, day: day,
                                      hour: hour, minute: minute, second: second))!
    }

    private func workout(_ start: Date, id: UUID = UUID(), kind: String = ActivityKind.run.rawValue,
                         label: String = "Run", phase: WorkoutPhase = .saved) -> WorkoutSession {
        var session = WorkoutSession(id: id, activityKind: kind, activityLabel: label, startedAt: start)
        session.endedAt = start.addingTimeInterval(1_800)
        session.phase = phase
        session.metrics = WorkoutMetrics(elapsedSeconds: 1_800, distanceMeters: 4_321,
                                         averageHeartRate: 140, maximumHeartRate: 159,
                                         calories: 320, activityStrain: 8.1)
        session.route = [WorkoutRoutePoint(latitude: 28.5, longitude: 77.2,
                                          unix: start.timeIntervalSince1970,
                                          accuracyMeters: 8, heartRate: 140)]
        return session
    }

    private func live(_ start: Date, id: UUID = UUID()) -> LiveActivityRecord {
        let epoch = Int(start.timeIntervalSince1970)
        return LiveActivityRecord(id: id, dateKey: "2026-01-01", startedUnix: epoch,
                                  endedUnix: epoch + 900, meanHR: 120, maxHR: 150,
                                  beats: 180, hrv: .empty, zoneSeconds: [0, 900, 0, 0, 0])
    }

    private func rows(_ weeks: [SavedActivityHistory.Week]) -> [SavedActivityHistory.Entry] {
        weeks.flatMap(\.entries)
    }

    func testAllTimeDefaultKeepsCompleteRecordsFromBothArchivesWithoutReclassifying() {
        let cal = calendar()
        let now = date(cal, 2026, 12, 30)
        let sameID = UUID()
        let old = workout(date(cal, 2024, 12, 1))
        let saved = workout(date(cal, 2026, 12, 23), id: sameID)
        let measured = live(saved.startedAt, id: sameID)
        let future = workout(date(cal, 2027, 1, 1), kind: "legacy_future", label: "Legacy saved sport")
        let unsaved = workout(now, phase: .recording)
        let discarded = workout(now, phase: .discarded)
        let entries = SavedActivityHistory.entries(workouts: [old, saved, future, unsaved, discarded],
                                                   live: [measured])
        let result = rows(SavedActivityHistory.weeks(entries: entries, now: now, calendar: cal))
        XCTAssertEqual(result.count, 4)
        XCTAssertTrue(result.contains(.workout(old)))
        XCTAssertTrue(result.contains(.workout(saved)))
        XCTAssertTrue(result.contains(.workout(future)), "All time must not silently hide a retained record")
        XCTAssertTrue(result.contains(.live(measured)), "Measured live data must not become a workout")
        XCTAssertFalse(result.contains(.workout(unsaved)))
        XCTAssertFalse(result.contains(.workout(discarded)))
        XCTAssertEqual(Set(result.map(\.id)).count, 4, "Independent archives can have the same UUID")
    }

    func testCalendarPeriodBoundsIncludeLocalMidnightAndExcludeNextDay() {
        let cal = calendar("Asia/Kolkata")
        let now = date(cal, 2026, 12, 30, 12)
        let beforeMonth = workout(date(cal, 2026, 11, 30, 23, 59, 59))
        let monthStart = workout(date(cal, 2026, 12, 1))
        let today = live(date(cal, 2026, 12, 30, 19))
        let tomorrow = workout(date(cal, 2026, 12, 31))
        let beforeYear = workout(date(cal, 2025, 12, 29, 23, 59, 59))
        let yearStart = workout(date(cal, 2025, 12, 30))
        let entries = SavedActivityHistory.entries(
            workouts: [beforeMonth, monthStart, tomorrow, beforeYear, yearStart], live: [today])
        let month = rows(SavedActivityHistory.weeks(entries: entries, period: .last30Days, now: now, calendar: cal))
        XCTAssertEqual(month, [.live(today), .workout(monthStart)])
        let year = rows(SavedActivityHistory.weeks(entries: entries, period: .last12Months, now: now, calendar: cal))
        XCTAssertEqual(year, [.live(today), .workout(monthStart), .workout(beforeMonth), .workout(yearStart)])
        XCTAssertEqual(rows(SavedActivityHistory.weeks(entries: entries, now: now, calendar: cal)).count, 6)
    }

    func testTypeFilterUsesStoredIdentityAndDoesNotLoseRowsAcrossPeriods() {
        let cal = calendar()
        let now = date(cal, 2026, 12, 30)
        let run = workout(date(cal, 2026, 12, 29))
        let cycle = workout(date(cal, 2026, 12, 29), kind: ActivityKind.cycling.rawValue, label: "Bike")
        let older = workout(date(cal, 2026, 10, 1), kind: "legacyCustom", label: "My saved sport")
        let measured = live(date(cal, 2026, 12, 29), id: cycle.id)
        let original = SavedActivityHistory.entries(workouts: [run, cycle, older], live: [measured])
        let allBefore = SavedActivityHistory.weeks(entries: original, now: now, calendar: cal)
        let types = SavedActivityHistory.availableTypes(in: original)
        XCTAssertEqual(Set(types), [.all, .workout(run.activityKind), .workout(cycle.activityKind),
                                   .workout(older.activityKind), .live])
        XCTAssertEqual(SavedActivityHistory.title(for: .workout(older.activityKind),
                                                  labels: SavedActivityHistory.typeLabels(in: original)), "My saved sport")
        XCTAssertEqual(rows(SavedActivityHistory.weeks(entries: original, type: .live, now: now, calendar: cal)),
                       [.live(measured)])
        XCTAssertEqual(rows(SavedActivityHistory.weeks(entries: original, type: .workout(cycle.activityKind),
                                                     now: now, calendar: cal)), [.workout(cycle)])
        XCTAssertTrue(SavedActivityHistory.weeks(entries: original, period: .last30Days,
                                                 type: .workout(older.activityKind), now: now, calendar: cal).isEmpty)
        XCTAssertTrue(types.contains(.workout(older.activityKind)), "Period changes must not remove a selected type")
        XCTAssertEqual(rows(SavedActivityHistory.weeks(entries: original, type: .workout(older.activityKind),
                                                      now: now, calendar: cal)), [.workout(older)])
        XCTAssertEqual(SavedActivityHistory.weeks(entries: original, now: now, calendar: cal), allBefore)
        XCTAssertEqual(original, [.workout(run), .workout(cycle), .workout(older), .live(measured)])
    }

    func testWeekGroupsByLocalMondayAcrossYearBoundaryAndTimeZones() {
        let india = calendar("Asia/Kolkata")
        let utc = calendar()
        let monday = workout(date(india, 2027, 1, 4))
        let sunday = live(date(india, 2027, 1, 3, 23, 59, 59))
        let sameWeekDecember = workout(date(india, 2026, 12, 31))
        let previousYear = workout(date(india, 2025, 12, 29))
        let entries = SavedActivityHistory.entries(workouts: [sameWeekDecember, previousYear, monday], live: [sunday])
        let now = date(india, 2027, 1, 5)
        let weeks = SavedActivityHistory.weeks(entries: entries, now: now, calendar: india)
        XCTAssertEqual(weeks.map(\.start), [date(india, 2027, 1, 4), date(india, 2026, 12, 28), date(india, 2025, 12, 29)])
        XCTAssertEqual(weeks.map(\.lastDay), [date(india, 2027, 1, 10), date(india, 2027, 1, 3), date(india, 2026, 1, 4)])
        XCTAssertEqual(weeks[0].entries, [.workout(monday)])
        XCTAssertEqual(weeks[1].entries, [.live(sunday), .workout(sameWeekDecember)])
        let utcWeeks = SavedActivityHistory.weeks(entries: entries, now: now, calendar: utc)
        XCTAssertEqual(utcWeeks.first?.start, date(utc, 2026, 12, 28))
        XCTAssertEqual(utcWeeks.first?.entries, [.workout(monday), .live(sunday), .workout(sameWeekDecember)])
        XCTAssertEqual(Set(rows(utcWeeks).map(\.id)), Set(rows(weeks).map(\.id)))
    }

    func testDSTWeeksAndThirtyCalendarDayWindow() {
        let cal = calendar("America/New_York")
        let now = date(cal, 2026, 3, 9, 12)
        let justBefore = workout(date(cal, 2026, 2, 7, 23, 59, 59))
        let boundary = workout(date(cal, 2026, 2, 8))
        let sunday = live(date(cal, 2026, 3, 8, 23, 59, 59))
        let monday = workout(date(cal, 2026, 3, 9))
        let entries = SavedActivityHistory.entries(workouts: [justBefore, boundary, monday], live: [sunday])
        let weeks = SavedActivityHistory.weeks(entries: entries, period: .last30Days, now: now, calendar: cal)
        XCTAssertEqual(rows(weeks), [.workout(monday), .live(sunday), .workout(boundary)])
        XCTAssertEqual(weeks[0].start, date(cal, 2026, 3, 9))
        XCTAssertEqual(weeks[1].start, date(cal, 2026, 3, 2))
        XCTAssertEqual(weeks[0].start!.timeIntervalSince(weeks[1].start!), 167 * 3_600, accuracy: 0.1)
    }

    func testTieOrderingAndEmptyResultsAreDeterministic() {
        let cal = calendar()
        let start = date(cal, 2026, 12, 30, 18)
        let sharedID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let run = workout(start, id: sharedID)
        let measured = live(start, id: sharedID)
        let left = SavedActivityHistory.entries(workouts: [run], live: [measured])
        let right = Array(left.reversed())
        XCTAssertEqual(SavedActivityHistory.weeks(entries: left, now: start, calendar: cal),
                       SavedActivityHistory.weeks(entries: right, now: start, calendar: cal))
        XCTAssertEqual(rows(SavedActivityHistory.weeks(entries: left, now: start, calendar: cal)),
                       [.live(measured), .workout(run)])
        XCTAssertTrue(SavedActivityHistory.weeks(entries: [], now: start, calendar: cal).isEmpty)
        XCTAssertEqual(SavedActivityHistory.availableTypes(in: []), [.all])
    }
}

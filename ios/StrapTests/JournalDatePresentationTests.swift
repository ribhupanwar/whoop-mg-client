import XCTest
@testable import Strap

final class JournalDatePresentationTests: XCTestCase {
    private let english = Locale(identifier: "en_US_POSIX")

    func testOpenDraftKeepsItsDayAfterMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let openedAt = try XCTUnwrap(calendar.date(from:
            DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 59)))
        let rerenderedAt = try XCTUnwrap(calendar.date(byAdding: .minute, value: 2, to: openedAt))
        let draftKey = JournalStore.dayKey(for: openedAt, calendar: calendar)
        XCTAssertNotEqual(draftKey, JournalStore.dayKey(for: rerenderedAt, calendar: calendar))
        XCTAssertEqual(JournalDatePresentation.title(for: draftKey, calendar: calendar, locale: english),
                       "Monday 7 December")
    }

    func testCivilDateDoesNotShiftAcrossTimeZonesOrDST() throws {
        for zone in ["America/New_York", "Asia/Kolkata", "Pacific/Kiritimati"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            XCTAssertEqual(JournalDatePresentation.title(for: "2026-03-08", calendar: calendar, locale: english),
                           "Sunday 8 March", zone)
            XCTAssertEqual(JournalDatePresentation.title(for: "2026-11-01", calendar: calendar, locale: english),
                           "Sunday 1 November", zone)
        }
    }

    func testInvalidAndNoncanonicalKeysStayUnavailable() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        for key in ["", "2026-02-29", "2026-13-01", "2026-2-03", "2026-12-07 trailing"] {
            XCTAssertNil(JournalDatePresentation.title(for: key, calendar: calendar, locale: english), key)
        }
        XCTAssertEqual(JournalDatePresentation.title(for: "2024-02-29", calendar: calendar, locale: english),
                       "Thursday 29 February")
    }
}

extension JournalDatePresentationTests {
    func testRecentDayLinksCarryDistinctCivilKeysAcrossDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (day, expected) in [
            (DateComponents(year: 2026, month: 3, day: 8, hour: 12),
                ["2026-03-02", "2026-03-03", "2026-03-04", "2026-03-05", "2026-03-06", "2026-03-07", "2026-03-08"]),
            (DateComponents(year: 2026, month: 11, day: 1, hour: 12),
                ["2026-10-26", "2026-10-27", "2026-10-28", "2026-10-29", "2026-10-30", "2026-10-31", "2026-11-01"])
        ] {
            let date = try XCTUnwrap(calendar.date(from: day))
            let links = JournalDatePresentation.recentDays(through: date, calendar: calendar)
            XCTAssertEqual(links.map(\.key), expected)
            XCTAssertEqual(links.map(\.id), expected, "The actual route identity is each civil key.")
            XCTAssertEqual(Set(links.map { Route.journalDay($0.key) }).count, 7)
            XCTAssertNotEqual(Route.journalDay(expected.last!), Route.journal)
        }
    }

    func testExplicitSelectedCivilDayDoesNotBecomeTodayAfterMidnightOrZoneChange() throws {
        var ist = Calendar(identifier: .gregorian)
        ist.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let opened = try XCTUnwrap(ist.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 23, minute: 59)))
        let later = try XCTUnwrap(ist.date(byAdding: .minute, value: 2, to: opened))
        let selected = "2026-12-28"
        XCTAssertEqual(JournalDatePresentation.editorDayKey(selectedDayKey: selected, openedAt: opened, calendar: ist), selected)
        XCTAssertEqual(JournalDatePresentation.editorDayKey(selectedDayKey: selected, openedAt: later, calendar: ist), selected)
        XCTAssertEqual(JournalDatePresentation.editorDayKey(selectedDayKey: nil, openedAt: opened, calendar: ist), "2026-12-30")
        XCTAssertEqual(JournalDatePresentation.editorDayKey(selectedDayKey: nil, openedAt: later, calendar: ist), "2026-12-31")
        var anotherZone = ist
        anotherZone.timeZone = try XCTUnwrap(TimeZone(identifier: "Pacific/Kiritimati"))
        XCTAssertEqual(JournalDatePresentation.editorDayKey(selectedDayKey: selected, openedAt: later, calendar: anotherZone), selected)
    }

    func testInvalidExplicitRouteNeverFallsBackToToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12)))
        for invalid in ["", "2026-02-29", "2026-13-03", "2026-2-03", "wrong"] {
            XCTAssertNil(JournalDatePresentation.editorDayKey(selectedDayKey: invalid, openedAt: now, calendar: calendar), invalid)
        }
        XCTAssertEqual(JournalDatePresentation.editorDayKey(selectedDayKey: nil, openedAt: now, calendar: calendar), "2026-12-30")
    }

    func testHistoricalDraftEditsOnlyItsExplicitCivilDay() throws {
        let suite = "strap.tests.journal.civil-day.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let archive = JournalStore(defaults: defaults)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let opened = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12)))
        let today = JournalEntry(dateKey: "2026-12-30")
        let past = JournalEntry(dateKey: "2026-12-28")
        _ = try archive.save(today).get()
        _ = try archive.save(past).get()
        let routeKey = try XCTUnwrap(JournalDatePresentation.editorDayKey(selectedDayKey: past.dateKey, openedAt: opened, calendar: calendar))
        let original = try XCTUnwrap(archive.snapshot().get()[routeKey])
        var changed = original
        changed.notes = "Historical day only."
        let verified = try archive.save(changed, expecting: .unchanged(original)).get()
        XCTAssertEqual(verified, [past.dateKey: changed, today.dateKey: today])
        XCTAssertEqual(try archive.snapshot().get()[today.dateKey], today)
    }
}

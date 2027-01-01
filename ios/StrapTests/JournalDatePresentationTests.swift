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

import XCTest
@testable import Strap

final class DashboardHistoryMemoizerTests: XCTestCase {
    private func day(_ key: String, restingHR: Double = 60) -> DayMetrics {
        DayMetrics(dateKey: key, state: "fixture", restingHR: restingHR, lnRMSSD: 4,
            hrvWindowSeconds: 300, sleepHours: 7, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 8, steps: 1000, sleepDurationReliable: true)
    }

    func testWindowPreservesRecordedDaysAndKeepsTodaySupplementOutOfArchive() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 16)))
        let archive = ["2025-01-01", "2026-12-03", "2026-12-09", "2026-12-10", "2026-12-15", "2026-12-17"].map { day($0) }
        let window = DashboardHistoryWindow(archive: archive, todaySupplement: day("2026-12-16"),
            window: 7, now: now, calendar: calendar)
        XCTAssertEqual(window.recent.map(\.dateKey), ["2026-12-10", "2026-12-15", "2026-12-16"])
        XCTAssertEqual(window.currentWeek, window.recent)
        XCTAssertEqual(window.precedingWeek.map(\.dateKey), ["2026-12-03", "2026-12-09"])
        XCTAssertNil(window.archiveByKey["2026-12-16"])
        XCTAssertNil(window.archiveByKey["2026-12-17"])
        XCTAssertEqual(window.archiveByKey.count, 2)
    }

    func testHistoryAndMissingRecoveryMemoizationInvalidateOnEveryExactInputChange() throws {
        let memo = DashboardHistoryMemoizer()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let calendar = Calendar(identifier: .gregorian)
        let initial = DashboardHistoryMemoizer.Revision(local: 1, imported: 1)
        let second = DashboardHistoryMemoizer.Revision(local: 2, imported: 1)
        let first = day("2026-12-14")
        let newer = day("2026-12-14", restingHR: 53)
        XCTAssertEqual(memo.days(revision: initial, local: [first], imported: [:]), [first])
        XCTAssertEqual(memo.days(revision: second, local: [newer], imported: [:]), [newer])
        var evaluations = 0
        func compute() -> Double? { evaluations += 1; return nil }
        for _ in 0..<5 {
            XCTAssertNil(memo.recovery(revision: initial, sleepNeedHours: 8, calendar: calendar,
                date: date, compute: compute))
        }
        XCTAssertEqual(evaluations, 1)
        XCTAssertNil(memo.recovery(revision: second, sleepNeedHours: 8, calendar: calendar,
            date: date, compute: compute))
        XCTAssertNil(memo.recovery(revision: second, sleepNeedHours: 9, calendar: calendar,
            date: date, compute: compute))
        let imported = DashboardHistoryMemoizer.Revision(local: 2, imported: 2)
        XCTAssertNil(memo.recovery(revision: imported, sleepNeedHours: 9, calendar: calendar,
            date: date, compute: compute))
        XCTAssertEqual(evaluations, 4)
    }
}

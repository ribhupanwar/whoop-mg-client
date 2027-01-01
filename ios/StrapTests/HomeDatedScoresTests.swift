import XCTest
@testable import Strap

final class HomeDatedScoresTests: XCTestCase {
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 0)!
        return result
    }

    private func date(_ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day))!
    }

    private func record(_ day: Int, sleep: Double? = 81, strain: Double? = 6.2,
                        hrv: Double? = nil, rhr: Double? = nil) -> DayMetrics {
        DayMetrics(dateKey: JournalStore.dayKey(for: date(day), calendar: calendar),
            state: "sleep", restingHR: rhr, lnRMSSD: hrv.map(log), hrvWindowSeconds: 600,
            sleepHours: 7.2, sleepStartUnix: nil, sleepEndUnix: nil, strain: strain,
            steps: nil, sleepDurationReliable: true, sleepPerformancePct: sleep)
    }

    private func snapshot(_ day: Int, records: [DayMetrics]) -> HomeDatedScores {
        HomeDatedScores.make(HomeDatedScoreInput(date: date(day), days: records,
            sleepNeedHours: 8, calendar: calendar, previewToday: nil))
    }

    func testPastDateUsesItsOwnScoresWithoutLatestDayFallback() {
        let result = snapshot(7, records: [record(7, sleep: 64, strain: 3.4),
                                         record(8, sleep: 92, strain: 14.8)])
        XCTAssertEqual(result.dateKey, "2026-11-07")
        XCTAssertEqual(result.sleepPercent, 64)
        XCTAssertEqual(result.strain, 3.4)
        XCTAssertNil(result.recovery)
    }

    func testAbsentSelectedDayDoesNotBorrowTodayOrAnAdjacentNight() {
        let result = snapshot(7, records: [record(6), record(8)])
        XCTAssertNil(result.sleepPercent)
        XCTAssertNil(result.recovery)
        XCTAssertNil(result.strain)
    }

    func testExistingMetricQualificationPreservesZeroAndRejectsInvalidValues() {
        let zero = snapshot(7, records: [record(7, sleep: 0, strain: 0)])
        XCTAssertEqual(zero.sleepPercent, 0)
        XCTAssertEqual(zero.strain, 0)
        for invalid in [Double.nan, .infinity, -1, 101] {
            let result = snapshot(7, records: [record(7, sleep: invalid, strain: invalid)])
            XCTAssertNil(result.sleepPercent)
            XCTAssertNil(result.strain)
        }
    }

    func testRecoveryIsExactlyTheExistingDatedAssessment() throws {
        let records = (1...10).map { day in
            record(day, hrv: 42 + Double(day % 4) * 6, rhr: 59 + Double(day % 3))
        }
        let selected = try XCTUnwrap(records.last)
        let expected = DatedRecovery.evaluate(day: selected, priorDays: records,
            date: date(10), sleepNeedHours: 8, calendar: calendar).result.score
        XCTAssertNotNil(expected)
        XCTAssertEqual(snapshot(10, records: records).recovery, expected)
        // The view selection does not replace the metric engine or use a different baseline.
    }

    func testSnapshotRejectsMismatchedDatedPoint() {
        let point = MetricDay(date: date(8), key: "2026-11-08", recorded: record(8),
            recovery: 70, zones: nil, calories: nil, strength: nil)
        let result = HomeDatedScores(day: point, dateKey: "2026-11-07")
        XCTAssertNil(result.sleepPercent)
        XCTAssertNil(result.recovery)
        XCTAssertNil(result.strain)
    }

    func testAnchoredPreviewRetainsTheSameValuesAndMissingDayAcrossWindows() throws {
        let today = date(10)
        let week = MetricPreviewTimeline.make(ending: today, count: 7,
            referenceToday: today, calendar: calendar)
        let gap = try XCTUnwrap(week.first { $0.recorded == nil })
        let result = HomeDatedScores.make(HomeDatedScoreInput(date: gap.date, days: [],
            sleepNeedHours: 8, calendar: calendar, previewToday: today))
        XCTAssertEqual(result.dateKey, gap.key)
        XCTAssertNil(result.sleepPercent)
        XCTAssertNil(result.recovery)
        XCTAssertNil(result.strain)
        let gapInTrend = try XCTUnwrap(MetricPreviewTimeline.make(ending: gap.date, count: 30,
            referenceToday: today, calendar: calendar).last)
        XCTAssertEqual(gapInTrend.key, gap.key)
        XCTAssertNil(gapInTrend.value(.sleepPerformance))
        XCTAssertNil(gapInTrend.value(.recovery))
        XCTAssertNil(gapInTrend.value(.strain))

        let recorded = try XCTUnwrap(week.first { $0.recorded != nil })
        let detail = try XCTUnwrap(MetricPreviewTimeline.make(ending: recorded.date, count: 37,
            referenceToday: today, calendar: calendar).last)
        for metric in [DetailMetric.sleepPerformance, .recovery, .strain] {
            XCTAssertEqual(detail.value(metric), recorded.value(metric),
                           "A selected preview date must not become a new sample 'today'")
        }
    }
}

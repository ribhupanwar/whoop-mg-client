import XCTest
@testable import Strap

final class HealthspanInsightsTests: XCTestCase {
    func testLeanMassIncludesWholeSeventhCalendarDayAndExcludesFutureAndOlderDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        func date(_ day: Int, _ hour: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour)))
        }
        let now = try date(22, 10)
        let seventhDay = ProfileBodyMeasurement(kilograms: 48, date: try date(16, 9), source: "Test")
        XCTAssertEqual(HealthspanInsights.recentLeanMass(seventhDay, endingOn: calendar.startOfDay(for: now), now: now, calendar: calendar), seventhDay)
        let previousDay = ProfileBodyMeasurement(kilograms: 48, date: try date(15, 23), source: "Test")
        XCTAssertNil(HealthspanInsights.recentLeanMass(previousDay, endingOn: calendar.startOfDay(for: now), now: now, calendar: calendar))
        let today = ProfileBodyMeasurement(kilograms: 48, date: try date(22, 9), source: "Test")
        XCTAssertEqual(HealthspanInsights.recentLeanMass(today, endingOn: calendar.startOfDay(for: now),
                                                        now: now, calendar: calendar), today)
        let future = ProfileBodyMeasurement(kilograms: 48, date: try date(22, 12), source: "Test")
        XCTAssertNil(HealthspanInsights.recentLeanMass(future, endingOn: calendar.startOfDay(for: now), now: now, calendar: calendar))
    }

    func testHistoricalWindowIncludesLateSamplesOnDaylightSavingDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        func date(_ day: Int, _ hour: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour)))
        }
        let end = try date(1, 0)
        let now = try date(2, 12)
        let last = ProfileBodyMeasurement(kilograms: 48, date: try date(1, 23), source: "Test")
        let next = ProfileBodyMeasurement(kilograms: 48, date: try date(2, 0), source: "Test")
        XCTAssertEqual(HealthspanInsights.recentLeanMass(last, endingOn: end, now: now, calendar: calendar), last)
        XCTAssertNil(HealthspanInsights.recentLeanMass(next, endingOn: end, now: now, calendar: calendar))
    }

    func testScreenshotAgeReplayUsesOnlySupportedImpacts() throws {
        let activity = try XCTUnwrap(FitnessAgeModel.activityIndex(activeDays: 2, averageMinutes: 23, highIntensityFraction: 0))
        let impact = try XCTUnwrap(FitnessAgeModel.impact(age: 38, sex: .male, restingHR: 65, activityIndex: activity))
        XCTAssertEqual(impact.restingHeartRate, 0)
        XCTAssertEqual(impact.activity, 3.527432432432432, accuracy: 0.00001)
        XCTAssertEqual(FitnessAgeModel.calculate(age: 38, sex: .male, restingHR: 65, activityIndex: activity) ?? 0,
                       41.52743243243243, accuracy: 0.00001)
    }

    func testObservedWeeklyTotalsLeaveMissingMetricsUnscored() {
        let first = MetricDay(date: Date(timeIntervalSince1970: 10), key: "prior", recorded: nil,
            recovery: nil, zones: [60, 0, 0, 0, 0], calories: nil, strength: 30)
        let recent = MetricDay(date: Date(timeIntervalSince1970: 20), key: "recent", recorded: nil,
            recovery: nil, zones: [60, 120, 0, 60, 0], calories: nil, strength: nil)
        let gap = MetricDay(date: Date(timeIntervalSince1970: 30), key: "gap", recorded: nil,
            recovery: nil, zones: nil, calories: nil, strength: nil)
        let insights = HealthspanInsights(days: [first, recent] + Array(repeating: gap, count: 6))
        XCTAssertEqual(insights.activity[0].value, 3)
        XCTAssertEqual(insights.activity[0].prior, 1)
        XCTAssertEqual(insights.activity[0].observed, 1)
        XCTAssertNil(insights.activity[2].value)
        XCTAssertEqual(insights.activity[2].prior, 30)
        XCTAssertNil(insights.sleep[1].value)
        XCTAssertNil(insights.fitness.last?.value)
    }

    func testLongitudinalComparisonSeparatesObservedZeroMissingAndOutOfWindowData() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let anchor = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        let now = try XCTUnwrap(calendar.date(byAdding: .hour, value: 22, to: anchor))
        let ranges = try XCTUnwrap(HealthspanInsights.comparisonRanges(endingOn: anchor, calendar: calendar))
        func point(_ date: Date, zones: [Double]?, strength: Double? = nil) -> MetricDay {
            MetricDay(date: date, key: JournalStore.dayKey(for: date, calendar: calendar),
                recorded: nil, recovery: nil, zones: zones, calories: nil, strength: strength)
        }
        func offset(_ day: Int, from date: Date = anchor) throws -> Date {
            try XCTUnwrap(calendar.date(byAdding: .day, value: day, to: date))
        }
        let days = [
            point(try offset(-1, from: ranges.reference.lowerBound), zones: [6000, 0, 0, 0, 0]),
            point(ranges.reference.lowerBound, zones: [120, 0, 0, 0, 0], strength: 20),
            point(try offset(-30), zones: [180, 0, 0, 0, 0]),
            point(try offset(-29), zones: [0, 0, 0, 0, 0]),
            point(try offset(-1), zones: nil),
            point(anchor, zones: [240, 0, 0, 0, 0]),
            point(ranges.reference.upperBound, zones: [6000, 0, 0, 0, 0]),
        ]
        let comparison = try XCTUnwrap(HealthspanInsights.comparison(days: days, endingOn: anchor,
             now: now, leanMass: nil, runningVO2Observations: [], calendar: calendar))
        XCTAssertEqual(comparison.referenceDays, 184)
        XCTAssertEqual(comparison.insights.sleep.count + comparison.insights.activity.count + comparison.insights.fitness.count, 9)
        let low = comparison.insights.activity[0]
        XCTAssertEqual(low.value, 2)
        XCTAssertEqual(low.prior, 2.25)
        XCTAssertEqual(low.observed, 2)
        XCTAssertEqual(low.referenceObserved, 4)
        XCTAssertEqual(low.unit, "min / observed day")
        XCTAssertNil(comparison.insights.activity[2].value)
        XCTAssertEqual(comparison.insights.activity[2].prior, 20)
        XCTAssertNil(HealthspanInsights.comparison(days: days + [days[5]], endingOn: anchor,
             now: now, leanMass: nil, runningVO2Observations: [], calendar: calendar))
    }

    func testLongitudinalLeanMassIsOneDatedReadingNotTwoWindowAverages() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let anchor = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21)))
        let now = anchor.addingTimeInterval(3600)
        func compare(_ sample: ProfileBodyMeasurement?) throws -> HealthspanInsights.Reading {
            try XCTUnwrap(HealthspanInsights.comparison(days: [], endingOn: anchor, now: now,
                leanMass: sample, runningVO2Observations: [], calendar: calendar)?.insights.fitness.last)
        }
        let recent = ProfileBodyMeasurement(kilograms: 50, date: anchor, source: "Test")
        let future = ProfileBodyMeasurement(kilograms: 51, date: now.addingTimeInterval(60), source: "Test")
        XCTAssertEqual(try compare(recent).value, 50)
        XCTAssertEqual(try compare(recent).observed, 1)
        XCTAssertNil(try compare(recent).prior)
        XCTAssertNil(try compare(future).value)
        XCTAssertNil(try compare(ProfileBodyMeasurement(kilograms: .infinity, date: anchor, source: "Test")).value)
    }
}

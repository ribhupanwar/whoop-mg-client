import Foundation

/// Presentation snapshot for a selected historical Home day. Uses exactly the
/// existing dated metric pipeline; it never edits days, imports or live scores.
struct HomeDatedScores: Equatable {
    let dateKey: String
    let sleepPercent: Int?
    let recovery: Double?
    let strain: Double?

    init(day: MetricDay?, dateKey: String) {
        self.dateKey = dateKey
        let matching = day.flatMap { $0.key == dateKey ? $0 : nil }
        sleepPercent = matching?.value(.sleepPerformance).map { Int($0.rounded()) }
        recovery = matching?.value(.recovery)
        strain = matching?.value(.strain)
    }

    static func make(_ input: HomeDatedScoreInput) -> HomeDatedScores {
        let key = JournalStore.dayKey(for: input.date, calendar: input.calendar)
        let day: MetricDay?
        if let previewToday = input.previewToday {
            day = MetricPreviewTimeline.make(ending: input.date, count: 1,
                referenceToday: previewToday, calendar: input.calendar).first
        } else {
            day = MetricTimeline.make(days: input.days, live: [], manual: [], caloriesByDay: [:],
                ending: input.date, count: 1, sleepNeedHours: input.sleepNeedHours,
                calendar: input.calendar).first
        }
        return HomeDatedScores(day: day, dateKey: key)
    }
}

/// Equatable inputs make the one-day snapshot update only when date or saved
/// inputs change. Pull progress and live HR updates do not rescore history.
struct HomeDatedScoreInput: Equatable {
    let date: Date
    let days: [DayMetrics]
    let sleepNeedHours: Double
    let calendar: Calendar
    let previewToday: Date?
}

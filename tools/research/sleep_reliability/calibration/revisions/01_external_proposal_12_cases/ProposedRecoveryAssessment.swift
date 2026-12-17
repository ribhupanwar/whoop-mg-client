// Proposed integration only. This file does not modify the app checkout.
import Foundation

extension DailyAnalysis {
    static func recoveryAssessment(
        for session: SleepSession, in days: [DayMetrics], immediateDay: DayMetrics? = nil,
        sleepNeedHours: Double, calendar: Calendar = .current
    ) -> DatedRecovery {
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        let recordedCalendar = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
        let selected = recoveryDay(for: session, in: days, calendar: calendar)
            ?? recoveryDay(for: session, in: immediateDay.map { [$0] } ?? [], calendar: calendar)
        let recordedKey = JournalStore.dayKey(for: wake, calendar: recordedCalendar)
        // recoveryDay allows a legacy current-calendar key only for exact bounds.
        let scoreCalendar = selected?.dateKey == recordedKey ? recordedCalendar : calendar
        // A timezone alias of this physical night cannot supply its own baseline.
        let prior = days.filter {
            !($0.sleepStartUnix == session.startUnix && $0.sleepEndUnix == session.endUnix - 1)
        }
        return DatedRecovery.evaluate(day: selected, priorDays: prior, date: wake,
            sleepNeedHours: sleepNeedHours, calendar: scoreCalendar)
    }
}

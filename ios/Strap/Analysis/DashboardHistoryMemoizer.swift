import Foundation

/// A display-only cache. It never writes imported values over local history,
/// and historical Recovery is recomputed whenever any exact input changes.
final class DashboardHistoryMemoizer {
    struct Revision: Equatable {
        let local: UInt64
        let imported: UInt64
    }
    private struct RecoveryContext: Equatable {
        let revision: Revision
        let sleepNeedHours: Double
        let calendar: Calendar
    }
    private struct Score { let value: Double? }
    private var revision: Revision?
    private var union: [DayMetrics] = []
    private var recoveryContext: RecoveryContext?
    private var scores: [Date: Score] = [:]

    func days(revision: Revision, local: [DayMetrics], imported: [String: WhoopImportedDay]) -> [DayMetrics] {
        if self.revision == revision { return union }
        var result = Dictionary(local.map { ($0.dateKey, $0) }, uniquingKeysWith: { _, last in last })
        for (key, overlay) in imported { result[key] = overlay.fillingDisplayGaps(in: result[key]) }
        union = result.values.sorted { $0.dateKey < $1.dateKey }
        self.revision = revision
        return union
    }

    func recovery(revision: Revision, sleepNeedHours: Double, calendar: Calendar,
                  date: Date, compute: () -> Double?) -> Double? {
        let context = RecoveryContext(revision: revision, sleepNeedHours: sleepNeedHours, calendar: calendar)
        if recoveryContext != context {
            recoveryContext = context
            scores.removeAll(keepingCapacity: true)
        }
        if let score = scores[date] { return score.value }
        let value = compute()
        if scores.count >= 180 { scores.removeAll(keepingCapacity: true) }
        scores[date] = Score(value: value)
        return value
    }
}

/// Created only while the dashboard is rendered. Select all required windows
/// in one traversal; a chart never rebuilds the full historical union.
struct DashboardHistoryWindow {
    let recent: [DayMetrics]
    let currentWeek: [DayMetrics]
    let precedingWeek: [DayMetrics]
    let archiveByKey: [String: DayMetrics]

    init(archive: [DayMetrics], todaySupplement: DayMetrics?, window: Int,
         now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        let end = formatter.string(from: today)
        func key(days: Int) -> String {
            calendar.date(byAdding: .day, value: days, to: today)
                .map { formatter.string(from: $0) } ?? end
        }
        let trendStart = key(days: -(max(1, window) - 1))
        let weekStart = key(days: -6)
        let previousStart = key(days: -13)
        let previousEnd = key(days: -7)
        let earliest = min(trendStart, previousStart)
        var recent: [DayMetrics] = [], current: [DayMetrics] = [], preceding: [DayMetrics] = []
        var byKey: [String: DayMetrics] = [:]
        // Sorted archive input: binary-search the first day of the largest
        // requested window so years of older records are never copied.
        var lower = 0, upper = archive.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if archive[mid].dateKey < earliest { lower = mid + 1 } else { upper = mid }
        }
        func append(_ day: DayMetrics) {
            if day.dateKey >= trendStart && day.dateKey <= end { recent.append(day) }
            if day.dateKey >= weekStart && day.dateKey <= end { current.append(day) }
            if day.dateKey >= previousStart && day.dateKey <= previousEnd { preceding.append(day) }
        }
        for index in lower..<archive.count {
            let day = archive[index]
            if day.dateKey > end { break }
            if day.dateKey >= trendStart { byKey[day.dateKey] = day }
            append(day)
        }
        if byKey[end] == nil, let todaySupplement, todaySupplement.dateKey == end { append(todaySupplement) }
        self.recent = recent
        currentWeek = current
        precedingWeek = preceding
        archiveByKey = byKey
    }
}

import Foundation

/// Read-only presentation of the existing saved workout and measured live-session
/// archives. Filtering never merges, rewrites, deletes or reclassifies a record.
enum SavedActivityHistory {
    enum Period: String, CaseIterable, Hashable, Identifiable {
        case all = "All time"
        case last30Days = "Last 30 days"
        case last12Months = "Last 12 months"
        var id: String { rawValue }
    }

    enum ActivityType: Hashable {
        case all
        case workout(String)
        case live
    }

    enum Entry: Identifiable, Equatable {
        case workout(WorkoutSession)
        case live(LiveActivityRecord)

        /// An identical UUID in two independent archives is not a duplicate.
        var id: String {
            switch self {
            case .workout(let session): "workout-" + session.id.uuidString
            case .live(let session): "live-" + session.id.uuidString
            }
        }

        var type: ActivityType {
            switch self {
            case .workout(let session): .workout(session.activityKind)
            case .live: .live
            }
        }

        var startDate: Date? {
            let date: Date
            switch self {
            case .workout(let session): date = session.startedAt
            case .live(let session): date = Date(timeIntervalSince1970: Double(session.startedUnix))
            }
            return date.timeIntervalSinceReferenceDate.isFinite ? date : nil
        }
    }

    struct Week: Identifiable, Equatable {
        let start: Date?
        let lastDay: Date?
        let entries: [Entry]
        var id: Date? { start }
    }

    static func entries(workouts: [WorkoutSession], live: [LiveActivityRecord]) -> [Entry] {
        workouts.filter { $0.phase == .saved }.map(Entry.workout) + live.map(Entry.live)
    }

    /// The menu is based on all sources, rather than the selected period,
    /// so changing the date filter never silently resets the chosen activity.
    static func availableTypes(in entries: [Entry]) -> [ActivityType] {
        let distinct = Set(entries.map(\.type))
        let labels = typeLabels(in: entries)
        let workouts = distinct.compactMap { type -> (String, String)? in
            guard case .workout(let raw) = type else { return nil }
            return (raw, labels[raw] ?? raw)
        }.sorted { lhs, rhs in
            let left = lhs.1.lowercased()
            let right = rhs.1.lowercased()
            return left == right ? lhs.0 < rhs.0 : left < right
        }.map { ActivityType.workout($0.0) }
        return [.all] + workouts + (distinct.contains(.live) ? [.live] : [])
    }

    /// Labels for persisted unknown activity kinds use the existing saved label,
    /// not a guessed sport. Filtering is by the underlying raw kind.
    static func typeLabels(in entries: [Entry]) -> [String: String] {
        var labels: [String: String] = [:]
        for entry in entries {
            guard case .workout(let session) = entry else { continue }
            let raw = session.activityKind
            if let known = ActivityKind(rawValue: raw) {
                labels[raw] = known.label
            } else {
                let label = session.activityLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty, labels[raw].map({ label < $0 }) ?? true {
                    labels[raw] = label
                }
            }
        }
        return labels
    }

    static func title(for type: ActivityType, labels: [String: String]) -> String {
        switch type {
        case .all: "All activities"
        case .live: "Live heart-rate sessions"
        case .workout(let raw):
            labels[raw] ?? ActivityKind(rawValue: raw)?.label ?? (raw.isEmpty ? "Other recorded activity" : raw)
        }
    }

    /// Calendar days, not fixed seconds, keep the period aligned to local
    /// midnight during daylight-saving transitions. The last day is included.
    private static func dateBounds(period: Period, now: Date, calendar: Calendar) -> (Date, Date)? {
        guard period != .all, now.timeIntervalSinceReferenceDate.isFinite else { return nil }
        let today = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
        let start: Date?
        switch period {
        case .all: return nil
        case .last30Days: start = calendar.date(byAdding: .day, value: -29, to: today)
        case .last12Months: start = calendar.date(byAdding: .month, value: -12, to: today)
        }
        guard let start else { return nil }
        return (start, end)
    }

    /// Monday-start weeks in the user's local calendar. The week identity is
    /// its actual start date, not a week number that could collide across years.
    static func weeks(
        entries: [Entry], period: Period = .all, type: ActivityType = .all,
        now: Date = Date(), calendar: Calendar = .current
    ) -> [Week] {
        var weekCalendar = calendar
        weekCalendar.firstWeekday = 2
        weekCalendar.minimumDaysInFirstWeek = 4
        let bounds = dateBounds(period: period, now: now, calendar: weekCalendar)
        let filtered = entries.filter { entry in
            guard type == .all || entry.type == type else { return false }
            if period == .all { return true }
            guard let (start, end) = bounds, let date = entry.startDate else { return false }
            return date >= start && date < end
        }
        let ordered = filtered.sorted { lhs, rhs in
            switch (lhs.startDate, rhs.startDate) {
            case (let left?, let right?) where left != right: return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.id < rhs.id
            }
        }
        let groups = Dictionary(grouping: ordered) { entry -> Date? in
            guard let date = entry.startDate else { return nil }
            return weekCalendar.dateInterval(of: .weekOfYear, for: date)?.start
        }
        return groups.map { start, entries in
            Week(start: start,
                 lastDay: start.flatMap { weekCalendar.date(byAdding: .day, value: 6, to: $0) },
                 entries: entries)
        }.sorted { lhs, rhs in
            switch (lhs.start, rhs.start) {
            case (let left?, let right?): left > right
            case (_?, nil): true
            default: false
            }
        }
    }
}

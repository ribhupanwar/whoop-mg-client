import Foundation

/// Bounded LRU memoizer for `MetricTimeline.make(...)` so SwiftUI `body` passes with
/// unchanged inputs avoid recomputing DatedRecovery across 30–180 calendar days per frame.
/// Every input that affects the rendered `[MetricDay]` (including day key, calendar timezone,
/// live/manual activities, calories, sleep need, max HR, and imported overlays) is part of the
/// equality key, so any data mutation invalidates synchronously with zero stale cache hits.
final class MetricTimelineMemoizer {
    static let shared = MetricTimelineMemoizer()

    struct QueryKey: Equatable {
        let days: [DayMetrics]
        let live: [LiveActivityRecord]
        let manual: [ManualActivity]
        let caloriesByDay: [String: Double]
        let endingDayKey: String
        let timezoneIdentifier: String
        let count: Int
        let sleepNeedHours: Double
        let maxHR: Double?
        let imported: [String: WhoopImportedDay]
    }

    private struct CacheEntry {
        let key: QueryKey
        let result: [MetricDay]
        var lastAccessTick: UInt64
    }

    private let lock = NSLock()
    private var entries: [CacheEntry] = []
    private let maxEntries: Int
    private var accessCounter: UInt64 = 0

    init(maxEntries: Int = 12) {
        self.maxEntries = max(2, maxEntries)
    }

    func timeline(days: [DayMetrics],
                  live: [LiveActivityRecord],
                  manual: [ManualActivity],
                  caloriesByDay: [String: Double],
                  ending: Date,
                  count: Int = 37,
                  sleepNeedHours: Double,
                  maxHR: Double? = nil,
                  imported: [String: WhoopImportedDay] = [:],
                  calendar: Calendar = .current) -> [MetricDay] {
        let end = calendar.startOfDay(for: ending)
        let endingDayKey = JournalStore.dayKey(for: end, calendar: calendar)
        let key = QueryKey(
            days: days,
            live: live,
            manual: manual,
            caloriesByDay: caloriesByDay,
            endingDayKey: endingDayKey,
            timezoneIdentifier: calendar.timeZone.identifier,
            count: count,
            sleepNeedHours: sleepNeedHours,
            maxHR: maxHR,
            imported: imported
        )

        lock.lock()
        if let index = entries.firstIndex(where: { $0.key == key }) {
            accessCounter &+= 1
            entries[index].lastAccessTick = accessCounter
            let cached = entries[index].result
            lock.unlock()
            PerformanceProfiler.recordTimelineLookup(hit: true)
            return cached
        }
        lock.unlock()

        PerformanceProfiler.recordTimelineLookup(hit: false)
        let computed = MetricTimeline.make(
            days: days,
            live: live,
            manual: manual,
            caloriesByDay: caloriesByDay,
            ending: end,
            count: count,
            sleepNeedHours: sleepNeedHours,
            maxHR: maxHR,
            imported: imported,
            calendar: calendar
        )

        lock.lock()
        if let existing = entries.firstIndex(where: { $0.key == key }) {
            accessCounter &+= 1
            entries[existing].lastAccessTick = accessCounter
        } else {
            accessCounter &+= 1
            entries.append(CacheEntry(key: key, result: computed, lastAccessTick: accessCounter))
            if entries.count > maxEntries,
               let oldest = entries.indices.min(by: { entries[$0].lastAccessTick < entries[$1].lastAccessTick }) {
                entries.remove(at: oldest)
            }
        }
        lock.unlock()
        return computed
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}

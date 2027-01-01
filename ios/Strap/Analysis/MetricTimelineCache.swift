import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Bounded LRU memoizer for `MetricTimeline.make(...)`. Keep only one exact
/// dataset generation, shared across window queries, so previous day/activity
/// arrays are not pinned in RAM after every change. Full value equality remains
/// the invalidation key: no approximate hashes, truncation or stale cache hits.
final class MetricTimelineMemoizer {
    static let shared = MetricTimelineMemoizer()

    private struct Inputs: Equatable {
        let days: [DayMetrics]
        let live: [LiveActivityRecord]
        let manual: [ManualActivity]
        let caloriesByDay: [String: Double]
        let imported: [String: WhoopImportedDay]
        let runningVO2: [RunningVO2Observation]
    }

    private struct QueryKey: Equatable {
        let endingDayKey: String
        let calendar: Calendar
        let count: Int
        let sleepNeedHours: Double
        let maxHR: Double?
    }

    private struct CacheEntry {
        let key: QueryKey
        let result: [MetricDay]
        var lastAccessTick: UInt64
    }

    private let lock = NSLock()
    private var inputs: Inputs?
    private var entries: [CacheEntry] = []
    private let maxEntries: Int
    private var accessCounter: UInt64 = 0
    private var generation: UInt64 = 0
    private var memoryWarningObserver: NSObjectProtocol?

    init(maxEntries: Int = 12) {
        self.maxEntries = max(2, maxEntries)
        #if canImport(UIKit)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: nil
        ) { [weak self] _ in self?.clear() }
        #endif
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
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
                  runningVO2Observations: [RunningVO2Observation] = [],
                  calendar: Calendar = .current) -> [MetricDay] {
        let end = calendar.startOfDay(for: ending)
        let endingDayKey = JournalStore.dayKey(for: end, calendar: calendar)
        let incoming = Inputs(days: days, live: live, manual: manual,
                              caloriesByDay: caloriesByDay, imported: imported,
                              runningVO2: runningVO2Observations)
        let key = QueryKey(endingDayKey: endingDayKey, calendar: calendar,
                           count: count, sleepNeedHours: sleepNeedHours, maxHR: maxHR)

        lock.lock()
        if inputs != incoming {
            generation &+= 1
            entries.removeAll(keepingCapacity: false)
            inputs = incoming
        }
        let capturedGeneration = generation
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
            runningVO2Observations: runningVO2Observations,
            calendar: calendar
        )

        lock.lock()
        defer { lock.unlock() }
        // A calculation that finishes after invalidation still returns its own
        // correct result, but must not resurrect the old dataset in the cache.
        guard generation == capturedGeneration else { return computed }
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
        return computed
    }

    func clear() {
        lock.lock()
        generation &+= 1
        entries.removeAll(keepingCapacity: false)
        inputs = nil
        lock.unlock()
    }
}

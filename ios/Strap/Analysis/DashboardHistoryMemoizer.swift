import Foundation

/// A display-only cache. It never writes imported values over local history.
///
/// Invalidation is incremental but exact. Between two revisions the memoizer
/// diffs the inputs by day key, patches only the changed days of the merged
/// history, and discards only the cached Recovery scores that can depend on a
/// changed day. A Recovery score for date D reads days with key < D (baseline),
/// the day keyed D, and the imported value keyed D (`DatedRecovery.evaluate`),
/// so a change at key X can affect only dates with key >= X. Any change the
/// memoizer cannot attribute to specific days (settings, calendar, an imported
/// revision it has not diffed, a first build) clears everything, as before.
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
    /// Days changed between `base` and `current`. `dirtyFrom` is the earliest
    /// changed key, or nil when nothing changed. A missing log means "unknown".
    private struct DirtyLog {
        let base: Revision
        var current: Revision
        var dirtyFrom: String?
    }
    private struct Score { let value: Double? }
    /// Above this many changed days a full rebuild is cheaper than patching.
    static let patchLimit = 64

    private var revision: Revision?
    private var union: [DayMetrics] = []
    private var lastLocal: [String: DayMetrics] = [:]
    private var lastImported: [String: WhoopImportedDay] = [:]
    /// Recovery reads every local day, including repeated keys, so a day-keyed
    /// diff cannot attribute a change among duplicates. While duplicates exist
    /// (now or in the previous revision) every cached score is discarded.
    private var lastHadDuplicateKeys = false
    private var dirtyLog: DirtyLog?
    private var recoveryContext: RecoveryContext?
    private var scores: [String: Score] = [:]

    /// Instrumentation for tests and profiling.
    private(set) var fullRebuilds = 0
    private(set) var incrementalUpdates = 0
    private(set) var lastChangedKeys: Set<String> = []

    static func merged(key: String, local: DayMetrics?, imported: WhoopImportedDay?) -> DayMetrics? {
        guard let imported else { return local }
        return imported.fillingDisplayGaps(in: local)
    }

    /// Reference implementation. The incremental path must equal this exactly.
    static func fullUnion(local: [String: DayMetrics], imported: [String: WhoopImportedDay]) -> [DayMetrics] {
        var result = local
        for (key, overlay) in imported { result[key] = overlay.fillingDisplayGaps(in: result[key]) }
        return result.values.sorted { $0.dateKey < $1.dateKey }
    }

    func days(revision: Revision, local: [DayMetrics], imported: [String: WhoopImportedDay]) -> [DayMetrics] {
        if self.revision == revision { return union }
        let newLocal = Dictionary(local.map { ($0.dateKey, $0) }, uniquingKeysWith: { _, last in last })
        let previous = self.revision
        let hasDuplicateKeys = newLocal.count != local.count
        var changed = Set<String>()
        if previous != nil {
            for (key, value) in newLocal where lastLocal[key] != value { changed.insert(key) }
            for key in lastLocal.keys where newLocal[key] == nil { changed.insert(key) }
            for (key, value) in imported where lastImported[key] != value { changed.insert(key) }
            for key in lastImported.keys where imported[key] == nil { changed.insert(key) }
        }
        if let previous, changed.count <= Self.patchLimit {
            for key in changed {
                let value = Self.merged(key: key, local: newLocal[key], imported: imported[key])
                var lower = 0, upper = union.count
                while lower < upper {
                    let mid = lower + (upper - lower) / 2
                    if union[mid].dateKey < key { lower = mid + 1 } else { upper = mid }
                }
                let present = lower < union.count && union[lower].dateKey == key
                switch (present, value) {
                case (true, let value?): union[lower] = value
                case (true, nil): union.remove(at: lower)
                case (false, let value?): union.insert(value, at: lower)
                case (false, nil): break
                }
            }
            incrementalUpdates += 1
            note(from: previous, to: revision,
                 dirtyFrom: (hasDuplicateKeys || lastHadDuplicateKeys) ? "" : changed.min())
        } else {
            union = Self.fullUnion(local: newLocal, imported: imported)
            fullRebuilds += 1
            if let previous {
                note(from: previous, to: revision,
                     dirtyFrom: (hasDuplicateKeys || lastHadDuplicateKeys) ? "" : changed.min())
            } else { dirtyLog = nil }
        }
        lastChangedKeys = changed
        lastHadDuplicateKeys = hasDuplicateKeys
        lastLocal = newLocal
        lastImported = imported
        self.revision = revision
        return union
    }

    private func note(from previous: Revision, to current: Revision, dirtyFrom: String?) {
        if var log = dirtyLog, log.current == previous {
            log.current = current
            log.dirtyFrom = [log.dirtyFrom, dirtyFrom].compactMap { $0 }.min()
            dirtyLog = log
        } else {
            dirtyLog = DirtyLog(base: previous, current: current, dirtyFrom: dirtyFrom)
        }
    }

    func recovery(revision: Revision, sleepNeedHours: Double, calendar: Calendar,
                  date: Date, compute: () -> Double?) -> Double? {
        let context = RecoveryContext(revision: revision, sleepNeedHours: sleepNeedHours, calendar: calendar)
        if recoveryContext != context {
            if let old = recoveryContext, old.sleepNeedHours == sleepNeedHours, old.calendar == calendar,
               let log = dirtyLog, log.base == old.revision, log.current == revision {
                // Only the diffed days changed; an unchanged revision bump keeps every score.
                if let from = log.dirtyFrom { scores = scores.filter { $0.key < from } }
            } else {
                scores.removeAll(keepingCapacity: true)
            }
            // Scores are now valid for `revision`; later diffs start from here.
            dirtyLog = DirtyLog(base: revision, current: revision, dirtyFrom: nil)
            recoveryContext = context
        }
        let key = JournalStore.dayKey(for: date, calendar: calendar)
        if let score = scores[key] { return score.value }
        let value = compute()
        if scores.count >= 180 { scores.removeAll(keepingCapacity: true) }
        scores[key] = Score(value: value)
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

import Foundation

/// Sorted, bounded in-memory copy of the analysis window (HyperSync V5).
///
/// Pure value type with no I/O. The database stays the source of truth and
/// `HistoricalRecordSelection` stays the only rule for which packet wins a
/// second: this type only applies rows the database reports as inserted or
/// upgraded, then trims seconds that have left the window.
struct IncrementalHistoryWindow {
    let windowSeconds: Int
    private(set) var samples: [V18Sample] = []
    private(set) var isHydrated = false

    init(windowSeconds: Int = 72 * 3600) {
        self.windowSeconds = max(0, windowSeconds)
    }

    /// Replace the window with rows that are already sorted by `unix`.
    mutating func reset(with rows: [V18Sample]) {
        samples = rows
        isHydrated = true
    }

    mutating func invalidate() {
        samples = []
        isHydrated = false
    }

    /// Applies changed rows read from the database, then trims to the window
    /// that ends at `newest`. Returns false when the result cannot be trusted
    /// (not hydrated, or the newest stored second is missing here); the caller
    /// must then fall back to a full read.
    @discardableResult
    mutating func apply(newest: Int, rows: [V18Sample]) -> Bool {
        guard isHydrated else { return false }
        var latest: [Int: V18Sample] = [:]
        for row in rows { latest[row.unix] = row }
        for unix in latest.keys.sorted() {
            if let row = latest[unix] { upsert(row) }
        }
        trim(newest: newest)
        return samples.last?.unix == newest
    }

    private mutating func upsert(_ row: V18Sample) {
        guard let last = samples.last, row.unix <= last.unix else {
            samples.append(row)
            return
        }
        let index = lowerBound(row.unix)
        if index < samples.count, samples[index].unix == row.unix {
            samples[index] = row
        } else {
            samples.insert(row, at: index)
        }
    }

    private mutating func trim(newest: Int) {
        let (start, overflow) = newest.subtractingReportingOverflow(windowSeconds)
        let lower = overflow ? Int.min : start
        let drop = lowerBound(lower)
        if drop > 0 { samples.removeFirst(drop) }
    }

    /// First index whose `unix` is >= the argument.
    private func lowerBound(_ unix: Int) -> Int {
        var low = 0
        var high = samples.count
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].unix < unix { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

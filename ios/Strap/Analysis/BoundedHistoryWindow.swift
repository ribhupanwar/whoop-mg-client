import Foundation

/// Bounded, idempotent, incremental history window (HyperSync V4 reference).
///
/// Pure value type: no I/O, no BLE, no SQLite. Callers pass only rows that were
/// just committed, so per-checkpoint work scales with the new rows, not with the
/// retained history.
///
/// Duplicate handling mirrors the archive: a row for an existing second replaces
/// the stored row only when `prefers(candidate, stored)` is true, the same rule
/// HistoryDatabase applies with HistoricalRecordSelection. It is not last-write-wins.
///
/// Not wired into BandLink in this change. See the PR description.
struct BoundedHistoryWindow<Element> {
    let windowSeconds: Int
    private let unixOf: (Element) -> Int
    private let prefers: (_ candidate: Element, _ stored: Element) -> Bool
    private var rows: [Int: Element] = [:]
    private(set) var newest: Int?

    init(windowSeconds: Int,
         unix: @escaping (Element) -> Int,
         prefers: @escaping (_ candidate: Element, _ stored: Element) -> Bool) {
        self.windowSeconds = max(0, windowSeconds)
        self.unixOf = unix
        self.prefers = prefers
    }

    /// Merge committed rows. Returns the number of seconds stored or replaced.
    @discardableResult
    mutating func apply(_ incoming: [Element]) -> Int {
        var changed = 0
        for row in incoming {
            let key = unixOf(row)
            if let stored = rows[key], !prefers(row, stored) { continue }
            rows[key] = row
            changed += 1
            newest = max(newest ?? key, key)
        }
        evict()
        return changed
    }

    /// Rows in ascending unix order.
    func snapshot() -> [Element] {
        rows.keys.sorted().compactMap { rows[$0] }
    }

    var count: Int { rows.count }

    private mutating func evict() {
        guard let newest else { return }
        let floor = newest - windowSeconds
        let stale = rows.keys.filter { $0 < floor }
        for key in stale {
            rows.removeValue(forKey: key)
        }
    }
}

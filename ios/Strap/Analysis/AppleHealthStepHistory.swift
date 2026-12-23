import Foundation

/// Compact, persisted daily step totals aggregated from imported Apple Health
/// `HKQuantityTypeIdentifierStepCount` records (`AppleHealthImport`).
///
/// Separate from `DailyStepLedger` (which intentionally retains only 2 days of
/// 1 Hz on-band V18 counter observations in `UserDefaults`). This ledger stores
/// only one lightweight daily record per local calendar date (up to 366 days),
/// deduplicates overlapping Apple Watch / iPhone / third-party intervals so
/// steps are never double-counted, and never adds onto a band-recorded total.
actor AppleHealthStepHistory {
    static let defaultKey = "strap.steps.appleHealthDaily.v1"
    static let stepCountIdentifier = "HKQuantityTypeIdentifierStepCount"
    static let defaultMaxDays = 366
    static let maxSingleSampleSteps = 50_000.0

    struct DailyRecord: Codable, Equatable {
        let dateKey: String
        let steps: Int
        let sourceCount: Int
        let sampleCount: Int
        let skippedOverlaps: Int
        let provenance: String
    }

    private struct Store: Codable {
        let version: Int
        let lastImportedCount: Int
        let lastImportedEndUnix: Double
        let calendarTimeZoneID: String
        let days: [String: DailyRecord]
    }

    private let defaults: UserDefaults
    private let key: String
    private var store: Store?

    init(defaults: UserDefaults = .standard, key: String = AppleHealthStepHistory.defaultKey) {
        self.defaults = defaults
        self.key = key
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(Store.self, from: data),
           decoded.version == 1 {
            store = decoded
        } else {
            store = nil
        }
    }

    /// Incrementally refresh the compact daily cache from `AppleHealthImport`.
    /// Preserves previously backfilled historical days across relaunches and
    /// partial re-imports; never fabricates missing days.
    func syncAndLoad(calendar: Calendar = .current, maxDays: Int = AppleHealthStepHistory.defaultMaxDays) -> [String: Int] {
        let records = (try? AppleHealthImport.load(defaults: defaults)) ?? []
        return sync(records: records, calendar: calendar, maxDays: maxDays)
    }

    func sync(records: [AppleHealthImport.Record], calendar: Calendar = .current,
              maxDays: Int = AppleHealthStepHistory.defaultMaxDays) -> [String: Int] {
        let stepRecords = records.filter { $0.type == Self.stepCountIdentifier }
        let watermark = stepRecords.reduce(0.0) { max($0, $1.endUnix) }
        let tzID = calendar.timeZone.identifier

        if let existing = store,
           existing.calendarTimeZoneID == tzID,
           existing.lastImportedCount == stepRecords.count,
           abs(existing.lastImportedEndUnix - watermark) < 1e-6 {
            return existing.days.mapValues(\.steps)
        }

        let aggregated = Self.aggregateDailySteps(records: stepRecords, calendar: calendar, maxDays: maxDays)
        var merged = (store?.calendarTimeZoneID == tzID) ? (store?.days ?? [:]) : [:]
        for (dateKey, record) in aggregated {
            merged[dateKey] = record
        }
        if merged.count > maxDays {
            let keepKeys = Set(merged.keys.sorted().suffix(maxDays))
            merged = merged.filter { keepKeys.contains($0.key) }
        }
        let next = Store(version: 1, lastImportedCount: stepRecords.count,
                         lastImportedEndUnix: watermark, calendarTimeZoneID: tzID, days: merged)
        store = next
        if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: key)
        }
        return merged.mapValues(\.steps)
    }

    /// Pure deterministic aggregator with interval-overlap-aware source precedence.
    ///
    /// Rules:
    /// 1. Filter to valid, finite, positive `HKQuantityTypeIdentifierStepCount`
    ///    records (`<= 50,000` steps per sample, `endUnix >= startUnix`).
    /// 2. Bucket by sample timezone when valid, else `calendar.timeZone`.
    /// 3. If a day has any first-party HealthKit bundle (`com.apple.health.*`),
    ///    exclude third-party app exports (e.g., `com.whoop.*`) on that day so
    ///    external copies cannot double-count Watch/iPhone steps.
    /// 4. Order remaining sources by descending daily step sum (deterministic
    ///    tie-break on `sourceBundle`) and accept each interval only if it does
    ///    not overlap an already-accepted interval from a higher-precedence source.
    static func aggregateDailySteps(records: [AppleHealthImport.Record],
                                    calendar: Calendar = .current,
                                    maxDays: Int = defaultMaxDays) -> [String: DailyRecord] {
        struct SampleInterval {
            let start: Double
            let end: Double
            let value: Double
        }

        var byDaySource: [String: [String: [SampleInterval]]] = [:]
        for row in records {
            guard row.type == stepCountIdentifier,
                  row.startUnix.isFinite, row.endUnix.isFinite, row.endUnix >= row.startUnix,
                  let value = row.values["value"],
                  value.isFinite, value > 0, value <= maxSingleSampleSteps else { continue }
            var sampleCalendar = calendar
            if let tzName = row.timezone, let tz = TimeZone(identifier: tzName) {
                sampleCalendar.timeZone = tz
            }
            let dayKey = JournalStore.dayKey(for: Date(timeIntervalSince1970: row.startUnix), calendar: sampleCalendar)
            byDaySource[dayKey, default: [:]][row.sourceBundle, default: []]
                .append(SampleInterval(start: row.startUnix, end: row.endUnix, value: value))
        }

        var output: [String: DailyRecord] = [:]
        for dayKey in byDaySource.keys.sorted().suffix(max(1, maxDays)) {
            guard let sourceMap = byDaySource[dayKey] else { continue }
            let hasFirstParty = sourceMap.keys.contains { $0.hasPrefix("com.apple.health.") }
            let eligible = hasFirstParty
                ? sourceMap.filter { $0.key.hasPrefix("com.apple.health.") }
                : sourceMap

            let orderedSources = eligible.sorted { lhs, rhs in
                let ls = lhs.value.reduce(0.0) { $0 + $1.value }
                let rs = rhs.value.reduce(0.0) { $0 + $1.value }
                if abs(ls - rs) > 1e-6 { return ls > rs }
                return lhs.key < rhs.key
            }

            var acceptedIntervals: [(Double, Double)] = []
            var acceptedTotal = 0.0
            var sampleCount = 0
            var skippedOverlaps = 0
            var contributingSources = 0

            for (_, rawIntervals) in orderedSources {
                let sorted = rawIntervals.sorted { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
                var addedFromSource = 0
                var newAccepted: [(Double, Double)] = []
                for item in sorted {
                    let overlapsPrior: Bool = acceptedIntervals.contains { ea, eb in
                        if item.start == item.end || ea == eb {
                            return item.start == ea && item.end == eb
                        }
                        return item.start < eb && item.end > ea
                    }
                    if overlapsPrior {
                        skippedOverlaps += 1
                        continue
                    }
                    newAccepted.append((item.start, item.end))
                    acceptedTotal += item.value
                    sampleCount += 1
                    addedFromSource += 1
                }
                if addedFromSource > 0 {
                    contributingSources += 1
                    acceptedIntervals.append(contentsOf: newAccepted)
                }
            }

            guard sampleCount > 0 else { continue }
            output[dayKey] = DailyRecord(
                dateKey: dayKey,
                steps: Int(acceptedTotal.rounded()),
                sourceCount: contributingSources,
                sampleCount: sampleCount,
                skippedOverlaps: skippedOverlaps,
                provenance: "apple_health_deduplicated"
            )
        }
        return output
    }
}

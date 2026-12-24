import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Compact, persisted daily step totals aggregated from imported Apple Health
/// `HKQuantityTypeIdentifierStepCount` records (`AppleHealthImport`).
///
/// Separate from `DailyStepLedger` (which intentionally retains only 2 days of
/// 1 Hz on-band V18 counter observations in `UserDefaults`). This ledger stores
/// only one lightweight daily record per local calendar date (up to 366 days),
/// deduplicates overlapping Apple Watch / iPhone / third-party intervals so
/// steps are never double-counted, and uses deterministic content-aware caching
/// so corrections, deletions, and revised HealthKit records reconcile cleanly.
actor AppleHealthStepHistory {
    static let defaultKey = "strap.steps.appleHealthDaily.v1"
    static let stepCountIdentifier = "HKQuantityTypeIdentifierStepCount"
    static let defaultMaxDays = 366
    static let maxSingleSampleSteps = 50_000.0

    /// Policy for handling partial interval overlaps across lower-precedence sources.
    enum OverlapResolutionPolicy: String, Codable, Equatable {
        /// Conservative default: never assume uniform step distribution inside a sample;
        /// skip overlapping lower-precedence intervals entirely.
        case strictSkipOverlap = "strict_skip_overlap"
        /// Explicit opt-in: credit only the uncovered sub-interval fraction linearly.
        /// Records `hasEstimatedPartialOverlap = true` on the resulting `DailyRecord`.
        case proportionalUncovered = "proportional_uncovered"
    }

    enum DayStepCoverage: String, Codable, Equatable {
        case complete
        case partial
        case unknown
    }

    struct DailyRecord: Codable, Equatable {
        let dateKey: String
        let steps: Int
        let sourceCount: Int
        let sampleCount: Int
        let skippedOverlaps: Int
        let provenance: String
        var hasEstimatedPartialOverlap: Bool? = nil
    }

    private struct Store: Codable {
        let version: Int
        let contentDigest: String
        let policy: String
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
           decoded.version == 2 {
            store = decoded
        } else {
            store = nil
        }
    }

    /// Incrementally refresh the compact daily cache from `AppleHealthImport`.
    /// Preserves previously backfilled historical days across relaunches and
    /// partial re-imports unless `isFullSnapshot == true`, which reconciles
    /// deletions and downward revisions cleanly.
    func syncAndLoad(calendar: Calendar = .current,
                     maxDays: Int = AppleHealthStepHistory.defaultMaxDays,
                     policy: OverlapResolutionPolicy = .strictSkipOverlap,
                     isFullSnapshot: Bool = false) -> [String: Int] {
        let records = (try? AppleHealthImport.load(defaults: defaults)) ?? []
        return sync(records: records, calendar: calendar, maxDays: maxDays,
                    policy: policy, isFullSnapshot: isFullSnapshot)
    }

    func sync(records: [AppleHealthImport.Record],
              calendar: Calendar = .current,
              maxDays: Int = AppleHealthStepHistory.defaultMaxDays,
              policy: OverlapResolutionPolicy = .strictSkipOverlap,
              isFullSnapshot: Bool = false) -> [String: Int] {
        let stepRecords = records.filter { $0.type == Self.stepCountIdentifier }
        let tzID = calendar.timeZone.identifier
        let digest = Self.computeContentDigest(records: stepRecords, calendarTimeZoneID: tzID, policy: policy)

        // A partial import can retain fuller saved days even when its digest
        // matches a later authoritative snapshot. A full snapshot must reconcile
        // those days instead of reusing the incremental merge result.
        if !isFullSnapshot, let existing = store,
           existing.calendarTimeZoneID == tzID,
           existing.policy == policy.rawValue,
           existing.contentDigest == digest {
            return existing.days.mapValues(\.steps)
        }

        let aggregated = Self.aggregateDailySteps(
            records: stepRecords, calendar: calendar, maxDays: maxDays, policy: policy
        )
        var merged: [String: DailyRecord]
        if isFullSnapshot || store?.calendarTimeZoneID != tzID || store?.policy != policy.rawValue {
            // Full snapshot or policy/timezone change reconciles deletions and revised totals directly.
            merged = aggregated
        } else {
            merged = store?.days ?? [:]
            for (dateKey, record) in aggregated {
                if let existingDay = merged[dateKey],
                   existingDay.sampleCount > record.sampleCount,
                   existingDay.steps > record.steps {
                    // Partial incremental import must not overwrite a fuller cached historical day.
                    continue
                }
                merged[dateKey] = record
            }
        }
        if merged.count > maxDays {
            let keepKeys = Set(merged.keys.sorted().suffix(maxDays))
            merged = merged.filter { keepKeys.contains($0.key) }
        }
        let next = Store(version: 2, contentDigest: digest, policy: policy.rawValue,
                         calendarTimeZoneID: tzID, days: merged)
        store = next
        if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: key)
        }
        return merged.mapValues(\.steps)
    }

    /// Resolves daily steps cleanly without ever adding Apple Health onto band totals.
    /// - `.complete`: band steps are authoritative.
    /// - `.partial`: Apple Health replaces partial band steps ONLY when explicitly allowed
    ///   and Apple Health recorded strictly more steps (with explicit provenance).
    /// - `.unknown`: conservative behavior — backfill only when `bandSteps == nil`.
    static func resolveEffectiveSteps(
        bandSteps: Int?,
        bandCoverage: DayStepCoverage = .unknown,
        appleHealthBackfill: Int?,
        allowPartialBandReplacement: Bool = true
    ) -> (steps: Int?, provenance: String) {
        if let band = bandSteps, band >= 0 {
            switch bandCoverage {
            case .complete, .unknown:
                return (band, "band")
            case .partial:
                if allowPartialBandReplacement, let ah = appleHealthBackfill, ah > band {
                    return (ah, "apple_health_replaces_partial_band")
                }
                return (band, "band_partial")
            }
        }
        if let ah = appleHealthBackfill, ah >= 0 {
            return (ah, "apple_health_deduplicated")
        }
        return (nil, "unavailable")
    }

    /// Deterministic digest over sorted canonical step records (SHA-256 on Apple SDKs).
    static func computeContentDigest(
        records: [AppleHealthImport.Record],
        calendarTimeZoneID: String,
        policy: OverlapResolutionPolicy
    ) -> String {
        let canonicalRows = records.map { row -> String in
            let v = row.values["value"].map { String(format: "%.6f", $0) } ?? "nil"
            let tz = row.timezone ?? ""
            return "\(row.id)|\(row.sourceBundle)|\(row.startUnix)|\(row.endUnix)|\(tz)|\(v)"
        }.sorted()
        let payload = ([calendarTimeZoneID, policy.rawValue] + canonicalRows).joined(separator: "\n")
        #if canImport(CryptoKit)
        let hash = SHA256.hash(data: Data(payload.utf8))
        return hash.map { String(format: "%02x", $0) }.joined()
        #else
        // Pure-Swift deterministic FNV-1a 64-bit x2 fallback for non-Apple test builds.
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x84222325cbf29ce4
        for byte in payload.utf8 {
            h1 ^= UInt64(byte)
            h1 = h1 &* 0x100000001b3
            h2 ^= UInt64(byte) &+ 0x9e
            h2 = h2 &* 0x100000001b3
        }
        return String(format: "%016llx%016llx", h1, h2)
        #endif
    }

    /// Pure deterministic aggregator with interval-overlap-aware source precedence.
    static func aggregateDailySteps(records: [AppleHealthImport.Record],
                                    calendar: Calendar = .current,
                                    maxDays: Int = defaultMaxDays,
                                    policy: OverlapResolutionPolicy = .strictSkipOverlap) -> [String: DailyRecord] {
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
            var usedProportional = false

            for (_, rawIntervals) in orderedSources {
                let sorted = rawIntervals.sorted { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
                var addedFromSource = 0
                var newAccepted: [(Double, Double)] = []
                for item in sorted {
                    let duration = item.end - item.start
                    if duration <= 0 {
                        let dupZero = acceptedIntervals.contains { ea, eb in
                            item.start == ea && item.end == eb
                        }
                        if dupZero {
                            skippedOverlaps += 1
                            continue
                        }
                        newAccepted.append((item.start, item.end))
                        acceptedTotal += item.value
                        sampleCount += 1
                        addedFromSource += 1
                        continue
                    }

                    switch policy {
                    case .strictSkipOverlap:
                        let overlapsPrior = acceptedIntervals.contains { ea, eb in
                            if ea == eb { return item.start <= ea && ea <= item.end }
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

                    case .proportionalUncovered:
                        let uncovered = Self.subtractIntervals(start: item.start, end: item.end, covered: acceptedIntervals)
                        let uncoveredLen = uncovered.reduce(0.0) { $0 + ($1.1 - $1.0) }
                        if uncoveredLen <= 1e-6 {
                            skippedOverlaps += 1
                            continue
                        }
                        if uncoveredLen < duration - 1e-6 {
                            skippedOverlaps += 1
                            usedProportional = true
                        }
                        newAccepted.append(contentsOf: uncovered)
                        acceptedTotal += item.value * (uncoveredLen / duration)
                        sampleCount += 1
                        addedFromSource += 1
                    }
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
                provenance: usedProportional ? "apple_health_deduplicated_partial_est" : "apple_health_deduplicated",
                hasEstimatedPartialOverlap: usedProportional
            )
        }
        return output
    }

    /// Returns sorted disjoint sub-intervals of `[start, end)` not covered by `covered`.
    static func subtractIntervals(start: Double, end: Double, covered: [(Double, Double)]) -> [(Double, Double)] {
        guard end > start else { return [] }
        let hits = covered
            .compactMap { ea, eb -> (Double, Double)? in
                let lo = max(start, ea)
                let hi = min(end, eb)
                return hi > lo ? (lo, hi) : nil
            }
            .sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
        guard !hits.isEmpty else { return [(start, end)] }
        var out: [(Double, Double)] = []
        var cursor = start
        for (lo, hi) in hits {
            if lo > cursor + 1e-6 {
                out.append((cursor, lo))
            }
            if hi > cursor {
                cursor = hi
            }
        }
        if end > cursor + 1e-6 {
            out.append((cursor, end))
        }
        return out
    }
}

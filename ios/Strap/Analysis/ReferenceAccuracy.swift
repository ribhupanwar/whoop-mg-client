import Foundation

/// Reference-only source archive. Reuse the bounded ZIP parser and existing
/// source deduplication, but never import biometric rows into BandLink.
actor ReferenceAccuracyArchive {
    static let shared = ReferenceAccuracyArchive()
    typealias Sources = [String: [WhoopCSVImport.SupplementalRecord]]
    private let url: URL
    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("whoop-accuracy-reference-v1.json")
    }
    private func merge(_ a: Sources, _ b: Sources) throws -> Sources {
        var result = a
        for (category, records) in b {
            let prior = try result[category].map { try JSONEncoder().encode($0) }
            let merged = try WhoopCSVImport.mergeSupplemental(records, existing: prior)
            result[category] = try JSONDecoder().decode([WhoopCSVImport.SupplementalRecord].self, from: merged.data)
        }
        return result
    }
    func read() throws -> Sources {
        let existing = try WhoopCSVImport.loadSources()
        guard FileManager.default.fileExists(atPath: url.path) else { return existing }
        let saved = try JSONDecoder().decode(Sources.self, from: Data(contentsOf: url))
        return try merge(existing, saved)
    }
    func importFile(_ file: URL) throws -> Sources {
        let plan = try WhoopImportBatch.prepare(file)
        let result = try merge(read(), plan.sources)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(result).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return result
    }
}

enum ReferenceAccuracy {
    enum Metric: String, CaseIterable {
        case hrv = "HRV", rhr = "Resting HR", respiration = "Respiratory rate"
        case sleep = "Sleep duration", performance = "Sleep performance"
        var unit: String {
            switch self {
            case .hrv: return "ms"
            case .rhr: return "bpm"
            case .respiration: return "rpm"
            case .sleep: return "min"
            case .performance: return "pts"
            }
        }
    }
    struct Reference {
        let day: String
        let metric: Metric
        let value: Double
        let start: Int
        let end: Int
    }
    struct Pair: Identifiable {
        let reference: Reference
        let local: Double?
        var id: String { reference.day + ":" + reference.metric.rawValue }
        var delta: Double? { local.map { $0 - reference.value } }
    }
    struct Report {
        let pairs: [Pair]
        let ambiguousCount: Int
        func rows(_ metric: Metric) -> [Pair] { pairs.filter { $0.reference.metric == metric } }
        func mae(_ metric: Metric) -> Double? {
            let errors = rows(metric).compactMap(\.delta).map { abs($0) }
            return errors.isEmpty ? nil : errors.reduce(0, +) / Double(errors.count)
        }
    }

    /// Only individual source records with explicit night timestamps. Conflicting
    /// values or intervals for the same date/metric are excluded, not averaged.
    static func report(sources: ReferenceAccuracyArchive.Sources, local: [DayMetrics],
                       calendar: Calendar = .current, now: Date = Date()) -> Report {
        var candidates: [String: [Reference]] = [:]
        for category in ["physiological_cycles", "sleeps"] {
            for record in sources[category] ?? [] {
                // Reject known STRAP exports and explicit non-WHOOP sources.
                let labels = record.fields.filter { WhoopImportedHistory.normalized($0.key) == "source" }.map(\.value)
                guard labels.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "whoop" }) else { continue }
                for (_, ref) in WhoopImportedHistory.make([category: [record]]) {
                    guard let start = ref.onsetUnix, let end = ref.wakeUnix, start >= 0, end > start,
                          end - start <= 86400, Double(end) <= now.timeIntervalSince1970 else { continue }
                    let day = WhoopComparisonSnapshot.dayString(Date(timeIntervalSince1970: Double(end - 1)), calendar: calendar)
                    guard day == ref.dateKey else { continue }
                    let values: [(Metric, Double?)] = [
                        (.hrv, ref.hrvMS), (.rhr, ref.restingHR), (.respiration, ref.respiratoryRate),
                        (.sleep, ref.sleepHours.map { $0 * 60 }), (.performance, ref.performance)]
                    for (metric, value) in values {
                        guard let value, value.isFinite else { continue }
                        let row = Reference(day: day, metric: metric, value: value, start: start, end: end)
                        candidates[day + ":" + metric.rawValue, default: []].append(row)
                    }
                }
            }
        }
        let grouped = Dictionary(grouping: local.filter { $0.state == "sleep" }, by: \.dateKey)
        var ambiguous = 0
        var result: [Pair] = []
        for key in candidates.keys.sorted() {
            guard let records = candidates[key], let first = records.first else { continue }
            guard records.allSatisfy({ $0.value == first.value && $0.start == first.start && $0.end == first.end }) else {
                ambiguous += 1; continue
            }
            let days = grouped[first.day] ?? []
            let value = days.count == 1 ? qualified(days[0], reference: first) : nil
            result.append(Pair(reference: first, local: value))
        }
        return Report(pairs: result, ambiguousCount: ambiguous)
    }

    static func qualified(_ day: DayMetrics, reference: Reference) -> Double? {
        guard day.state == "sleep", let start = day.sleepStartUnix, let inclusiveEnd = day.sleepEndUnix,
              start >= 0, inclusiveEnd >= start, inclusiveEnd < Int.max,
              inclusiveEnd - start < 86400 else { return nil }
        let end = inclusiveEnd + 1
        let overlap = max(0, min(end, reference.end) - max(start, reference.start))
        let union = max(end, reference.end) - min(start, reference.start)
        guard union > 0, Double(overlap) / Double(union) >= 0.75 else { return nil }
        let value: Double?
        switch reference.metric {
        case .hrv: value = day.hrvWindowSeconds > 0 ? day.lnRMSSD.map { exp($0) } : nil
        case .rhr: value = (day.restingHRWindowSeconds ?? 0) > 0 ? day.restingHR : nil
        case .respiration: value = (day.respiratoryWindows ?? 0) > 0 ? day.respiratoryRate : nil
        case .sleep: value = day.reliableSleepHours.map { $0 * 60 }
        case .performance:
            value = day.reliableSleepHours != nil ? day.sleepPerformancePct : nil
        }
        guard let value, value.isFinite else { return nil }
        return value
    }
}

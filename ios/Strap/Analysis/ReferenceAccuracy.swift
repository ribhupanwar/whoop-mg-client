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


/// V3: bounded, deterministic retrospective personalization experiment.
/// It never writes a model to production, changes a DayMetrics value, or
/// claims clinical validity from an official WHOOP export.
enum PhysiologicalShadowLab {
    static let minimumTraining = 14
    static let validationCount = 14
    static let testCount = 14
    static let maximumNights = 120

    struct Observation: Equatable {
        let day: String
        let start: Int
        let end: Int
        let local: Double
        let reference: Double
    }

    struct Errors: Equatable {
        let mae: Double
        let worst: Double
        let bias: Double
    }

    struct Result: Equatable {
        let qualifiedCount: Int
        let trainingCount: Int
        let validationCount: Int
        let testCount: Int
        let trainingThrough: String?
        let validationThrough: String?
        let testThrough: String?
        let offset: Double?
        let validationBaseline: Errors?
        let validationCandidate: Errors?
        let testBaseline: Errors?
        let testCandidate: Errors?
        let status: Status
    }

    enum Status: String, Equatable {
        case insufficient = "Waiting for 42 qualified nights"
        case rejected = "Candidate rejected on validation nights"
        case testRegression = "Later test nights did not confirm improvement"
        case promising = "Retrospective improvement; prospective validation required"
    }

    // Engineering-only experiment caps, not WHOOP-derived calibration.
    static func offsetLimit(_ metric: ReferenceAccuracy.Metric) -> Double {
        switch metric {
        case .hrv: return 10
        case .rhr: return 5
        case .respiration: return 2
        case .sleep: return 30
        case .performance: return 5
        }
    }

    static func valid(_ value: Double, metric: ReferenceAccuracy.Metric) -> Bool {
        guard value.isFinite else { return false }
        switch metric {
        case .hrv, .rhr, .respiration: return value > 0 && value <= 1_000
        case .sleep: return value > 0 && value <= 1_440
        case .performance: return (0...100).contains(value)
        }
    }

    /// Reject contradictory duplicate nights and *both* members of an
    /// overlapping reference interval. No night may straddle a data split.
    static func normalized(_ observations: [Observation], metric: ReferenceAccuracy.Metric) -> [Observation] {
        let eligible = observations.filter {
            !$0.day.isEmpty && $0.start >= 0 && $0.end > $0.start
                && $0.end - $0.start <= 86_400
                && valid($0.local, metric: metric) && valid($0.reference, metric: metric)
        }
        let grouped = Dictionary(grouping: eligible, by: \.day)
        let ordered = grouped.values.compactMap { group -> Observation? in
            guard let first = group.first, group.allSatisfy({ $0 == first }) else { return nil }
            return first
        }.sorted {
            if $0.start == $1.start { return $0.day < $1.day }
            return $0.start < $1.start
        }
        var excluded = Set<Int>()
        for i in ordered.indices {
            for j in (i + 1)..<ordered.count {
                if ordered[j].start >= ordered[i].end { break }
                excluded.insert(i)
                excluded.insert(j)
            }
        }
        let nonoverlapping = ordered.enumerated().compactMap { index, row in
            excluded.contains(index) ? nil : row
        }
        return Array(nonoverlapping.suffix(maximumNights))
    }

    static func errors(_ rows: [Observation], offset: Double,
                       metric: ReferenceAccuracy.Metric) -> Errors? {
        guard !rows.isEmpty else { return nil }
        var absolute = 0.0, signed = 0.0, worst = 0.0
        for row in rows {
            let predicted = row.local + offset
            guard valid(predicted, metric: metric) else { return nil }
            let error = predicted - row.reference
            absolute += abs(error)
            signed += error
            worst = max(worst, abs(error))
        }
        return Errors(mae: absolute / Double(rows.count), worst: worst,
                      bias: signed / Double(rows.count))
    }

    private static func improves(_ candidate: Errors?, over baseline: Errors?) -> Bool {
        guard let candidate, let baseline, baseline.mae > 0 else { return false }
        return candidate.mae <= 0.97 * baseline.mae
            && candidate.worst <= 1.05 * baseline.worst
            && abs(candidate.bias) <= abs(baseline.bias) + 1e-9
    }

    static func evaluate(_ observations: [Observation], metric: ReferenceAccuracy.Metric) -> Result {
        let rows = normalized(observations, metric: metric)
        let required = minimumTraining + validationCount + testCount
        guard rows.count >= required else {
            return Result(qualifiedCount: rows.count, trainingCount: 0,
                          validationCount: 0, testCount: 0,
                          trainingThrough: nil, validationThrough: nil, testThrough: nil,
                          offset: nil, validationBaseline: nil, validationCandidate: nil,
                          testBaseline: nil, testCandidate: nil, status: .insufficient)
        }
        let train = Array(rows.dropLast(validationCount + testCount))
        let validation = Array(rows.dropLast(testCount).suffix(validationCount))
        let test = Array(rows.suffix(testCount))
        let residuals = train.map { $0.reference - $0.local }.sorted()
        let mid = residuals.count / 2
        let offset = residuals.count.isMultiple(of: 2)
            ? (residuals[mid - 1] + residuals[mid]) / 2 : residuals[mid]
        let baseline = errors(validation, offset: 0, metric: metric)
        let candidate = abs(offset) <= offsetLimit(metric)
            ? errors(validation, offset: offset, metric: metric) : nil
        // Later test values never influence fitting or the validation gate.
        let passed = improves(candidate, over: baseline)
        let laterBaseline = passed ? errors(test, offset: 0, metric: metric) : nil
        let laterCandidate = passed ? errors(test, offset: offset, metric: metric) : nil
        let status: Status = !passed ? .rejected
            : improves(laterCandidate, over: laterBaseline) ? .promising : .testRegression
        return Result(qualifiedCount: rows.count, trainingCount: train.count,
                      validationCount: validation.count, testCount: test.count,
                      trainingThrough: train.last?.day, validationThrough: validation.last?.day,
                      testThrough: test.last?.day, offset: offset,
                      validationBaseline: baseline, validationCandidate: candidate,
                      testBaseline: laterBaseline, testCandidate: laterCandidate, status: status)
    }

    static func evaluate(report: ReferenceAccuracy.Report, metric: ReferenceAccuracy.Metric) -> Result {
        evaluate(report.rows(metric).compactMap { pair in
            guard let local = pair.local else { return nil }
            return Observation(day: pair.reference.day, start: pair.reference.start,
                               end: pair.reference.end, local: local, reference: pair.reference.value)
        }, metric: metric)
    }
}

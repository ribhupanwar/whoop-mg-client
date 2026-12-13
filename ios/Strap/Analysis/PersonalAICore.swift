import Foundation

/// Native offline personal learner. V1 learns advisory sleep-boundary offsets
/// only from explicit, complete manual corrections. Never changes health scores,
/// sleep sessions, firmware, or sensor records.
enum PersonalAICore {
    static let minimumTraining = 14
    static let minimumHoldout = 14
    static let maximumOffset = 15 * 60
    static let maximumNights = 120

    struct Correction: Codable, Equatable {
        let day: String
        let sourceStart: Int
        let sourceEnd: Int
        let correctedStart: Int
        let correctedEnd: Int

        var startError: Double { Double(correctedStart) - Double(sourceStart) }
        var endError: Double { Double(correctedEnd) - Double(sourceEnd) }

        var valid: Bool {
            !day.isEmpty && sourceStart >= 0 && correctedStart >= 0
                && sourceEnd > sourceStart && correctedEnd > correctedStart
                && sourceEnd - sourceStart <= 86_400
                && correctedEnd - correctedStart <= 86_400
        }
    }

    struct Model: Codable, Equatable {
        let version: Int
        let startOffset: Int
        let endOffset: Int
        let training: [Correction]
        let lastValidationDay: String
    }

    struct Snapshot: Codable, Equatable {
        var schema = 1
        var scope = ""
        var evidence: [Correction] = []
        var model: Model?
        var modelVersion = 0
        var accepted = 0
        var rejected = 0
        var rollbacks = 0
        var rollbackThroughDay: String?
        var lastRun: Date?
        var trainingCount = 0
        var validationCount = 0
        var baselineMAE: Double?
        var candidateMAE: Double?
        var status = "Waiting for complete manual sleep corrections"
    }

    struct Errors {
        let start: Double
        let end: Double
        var mean: Double { (start + end) / 2 }
    }

    static func errors(_ rows: [Correction], start: Int, end: Int) -> Errors {
        guard !rows.isEmpty else { return Errors(start: 0, end: 0) }
        return Errors(
            start: rows.reduce(0.0) { $0 + abs($1.startError - Double(start)) } / Double(rows.count),
            end: rows.reduce(0.0) { $0 + abs($1.endError - Double(end)) } / Double(rows.count))
    }

    private static func median(_ values: [Double]) -> Double {
        let ordered = values.sorted()
        let middle = ordered.count / 2
        return ordered.count % 2 == 0 ? (ordered[middle - 1] + ordered[middle]) / 2 : ordered[middle]
    }

    /// Conflicting corrections for one local night are excluded rather than
    /// resolved by arrival order. Identical replays count only once.
    static func normalized(_ rows: [Correction]) -> [Correction] {
        let groups = Dictionary(grouping: rows.filter { $0.valid }, by: \.day)
        let unique = groups.compactMap { _, group -> Correction? in
            guard let first = group.first, group.allSatisfy({ $0 == first }) else { return nil }
            return first
        }.sorted { $0.day < $1.day }
        return Array(unique.suffix(maximumNights))
    }

    static func learn(previous: Snapshot, scope: String, corrections: [Correction],
                      now: Date, calendar: Calendar = .current) -> Snapshot {
        let rows = normalized(corrections)
        var next = previous.schema == 1 && previous.scope == scope ? previous : Snapshot()
        next.scope = scope
        if next.evidence == rows, let last = next.lastRun, calendar.isDate(last, inSameDayAs: now) {
            return next
        }
        next.lastRun = now
        // Replaying unchanged evidence tomorrow does not create another model.
        guard next.evidence != rows || previous.scope != scope || previous.lastRun == nil else { return next }
        next.evidence = rows
        next.trainingCount = max(0, rows.count - minimumHoldout)
        next.validationCount = min(rows.count, minimumHoldout)
        next.baselineMAE = nil
        next.candidateMAE = nil

        if let old = next.model {
            // A deleted, revised or no-longer-retained training correction
            // invalidates the trained artifact instead of silently keeping it.
            let trainingStillValid = old.training.allSatisfy { rows.contains($0) }
            let fresh = rows.filter { $0.day > old.lastValidationDay }
            let oldError = errors(fresh, start: old.startOffset, end: old.endOffset)
            let rawError = errors(fresh, start: 0, end: 0)
            if !trainingStillValid || (fresh.count >= 5 &&
                (oldError.start > rawError.start || oldError.end > rawError.end)) {
                next.model = nil
                next.rollbacks += 1
                next.rollbackThroughDay = rows.last?.day
                next.status = "Advisory model rolled back; waiting for fresh validation"
                return next
            }
            // Do not use previously seen validation dates to promote another
            // version. Wait for a completely fresh 14-night holdout.
            guard fresh.count >= minimumHoldout else {
                next.status = "Advisory model active; collecting fresh validation nights"
                return next
            }
        } else if let lastSeen = next.rollbackThroughDay,
                  rows.filter({ $0.day > lastSeen }).count < minimumHoldout {
            // This conservative gate will be lifted only by a new validation
            // epoch, not re-running the same failed dataset.
            next.status = "Baseline retained after rollback"
            return next
        }

        guard rows.count >= minimumTraining + minimumHoldout else {
            next.status = "Learning evidence: \(rows.count)/\(minimumTraining + minimumHoldout) corrected nights"
            return next
        }
        let train = Array(rows.dropLast(minimumHoldout))
        let test = Array(rows.suffix(minimumHoldout))
        let start = Int(median(train.map(\.startError)).rounded())
        let end = Int(median(train.map(\.endError)).rounded())
        let baseline = errors(test, start: 0, end: 0)
        let candidate = errors(test, start: start, end: end)
        next.baselineMAE = baseline.mean
        next.candidateMAE = candidate.mean

        let old = next.model.map { errors(test, start: $0.startOffset, end: $0.endOffset) }
        guard abs(start) <= maximumOffset, abs(end) <= maximumOffset,
              candidate.start <= baseline.start, candidate.end <= baseline.end,
              baseline.mean - candidate.mean >= 60,
              old.map({ candidate.start <= $0.start && candidate.end <= $0.end
                  && $0.mean - candidate.mean >= 30 }) ?? true,
              let last = test.last else {
            next.rejected += 1
            next.status = next.model == nil ? "Candidate rejected; baseline retained" : "Candidate rejected; prior advisory model retained"
            return next
        }
        next.rollbackThroughDay = nil
        next.modelVersion += 1
        next.model = Model(version: next.modelVersion, startOffset: start, endOffset: end,
                           training: train, lastValidationDay: last.day)
        next.accepted += 1
        next.status = "Validated advisory model active"
        return next
    }
}

actor PersonalAICoreStore {
    static let shared = PersonalAICoreStore()
    static let enabledKey = "strap.aiCore.localLearningEnabled"
    private let url: URL

    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("personal-ai-core-v1.json")
    }

    func read() throws -> PersonalAICore.Snapshot {
        guard FileManager.default.fileExists(atPath: url.path) else { return .init() }
        let result = try JSONDecoder().decode(PersonalAICore.Snapshot.self, from: Data(contentsOf: url))
        guard result.schema == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    func run(scope: String, corrections: [PersonalAICore.Correction], now: Date = Date()) throws -> PersonalAICore.Snapshot {
        let previous = try read()
        let next = PersonalAICore.learn(previous: previous, scope: scope, corrections: corrections, now: now)
        if next != previous {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return next
    }

    func reset() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

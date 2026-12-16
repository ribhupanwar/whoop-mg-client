import Foundation

struct LocalCoachMemory: Codable {
    static let capacity = 60

    struct Exchange: Codable, Identifiable, Equatable, Sendable {
        let id: UUID
        let date: Date
        let question: String
        let answer: String
        fileprivate let topics: Set<Topic>
        fileprivate let terms: Set<String>
    }

    // Fixed topic vocabulary keeps related questions together without
    // downloading a model or inferring new measurements.
    fileprivate enum Topic: String, Codable, CaseIterable, Sendable {
        case sleep, recovery, strain, activity, hrv, restingHeartRate

        var terms: Set<String> {
            switch self {
            case .sleep: return ["sleep", "slept", "sleeping", "nap", "naps", "bedtime", "insomnia", "neend", "sone"]
            case .recovery: return ["recovery", "recover", "recovered", "readiness", "fatigue", "tired", "thakan"]
            case .strain: return ["strain", "exertion", "intensity", "load", "overtraining"]
            case .activity: return ["workout", "workouts", "exercise", "activity", "training", "lift", "run", "running", "walk", "steps"]
            case .hrv: return ["hrv", "rmssd", "variability"]
            case .restingHeartRate: return ["rhr", "pulse", "bpm"]
            }
        }
    }

    private(set) var exchanges: [Exchange] = []

    mutating func record(question: String, answer: String, date: Date = Date()) {
        let question = String(decoding: question.utf8.prefix(640), as: UTF8.self)
        let answer = String(decoding: answer.utf8.prefix(1_800), as: UTF8.self)
        let terms = Self.terms(in: question)
        exchanges = Array(exchanges.suffix(Self.capacity - 1))
        exchanges.append(Exchange(id: UUID(), date: date, question: question, answer: answer,
                                  topics: Self.topics(from: terms), terms: terms))
    }

    mutating func remove(_ id: UUID) {
        exchanges.removeAll { $0.id == id }
    }

    func relevant(to question: String, excluding excluded: Set<String>) -> [Exchange] {
        let terms = Self.terms(in: question)
        let topics = Self.topics(from: terms)
        let scores: [(index: Int, exchange: Exchange, score: Int)] =
            exchanges.suffix(Self.capacity).reversed().enumerated().compactMap { index, exchange in
                guard !excluded.contains(exchange.question) else { return nil }
                let topical = topics.intersection(exchange.topics).count
                let lexical = terms.intersection(exchange.terms).count
                guard topical > 0 || lexical >= 2 else { return nil }
                return (index: index, exchange: exchange, score: topical * 4 + min(3, lexical))
            }
        return scores.sorted {
            $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score
        }.prefix(2).map(\.exchange)
    }

    private static func topics(from terms: Set<String>) -> Set<Topic> {
        Set(Topic.allCases.filter { !$0.terms.isDisjoint(with: terms) })
    }

    private static func terms(in text: String) -> Set<String> {
        let stop: Set<String> = ["about", "been", "could", "does", "have", "help", "just", "much", "please",
                                 "should", "tell", "that", "the", "this", "what", "when", "with", "would", "you", "your"]
        let words = String(decoding: text.utf8.prefix(1_024), as: UTF8.self)
            .lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return Set(words.lazy.filter { (3...32).contains($0.count) }.prefix(48).map(String.init))
            .subtracting(stop)
    }
}

actor LocalCoachMemoryStore {
    static let shared = LocalCoachMemoryStore(
        directory: URL.applicationSupportDirectory.appendingPathComponent("CoachMemory", isDirectory: true)
    )
    private static let maxFileSize = 512 * 1024
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("memory-v1.json") }

    init(directory: URL) {
        self.directory = directory
    }

    func read() throws -> LocalCoachMemory {
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: Self.maxFileSize + 1) ?? Data()
            guard data.count <= Self.maxFileSize else { throw CocoaError(.fileReadCorruptFile) }
            return try JSONDecoder().decode(LocalCoachMemory.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return LocalCoachMemory()
        }
    }

    func record(question: String, answer: String) throws {
        var memory = try read()
        memory.record(question: question, answer: answer)
        try write(memory)
    }

    func delete(_ id: UUID) throws {
        var memory = try read()
        memory.remove(id)
        if memory.exchanges.isEmpty { try reset() }
        else { try write(memory) }
    }

    func reset() throws {
        do { try FileManager.default.removeItem(at: file) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    private func write(_ memory: LocalCoachMemory) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var protectedDirectory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try protectedDirectory.setResourceValues(values)
        let data = try JSONEncoder().encode(memory)
        guard data.count <= Self.maxFileSize else { throw CocoaError(.fileWriteOutOfSpace) }
        try data.write(to: file, options: [.atomic, .completeFileProtection])
    }
}

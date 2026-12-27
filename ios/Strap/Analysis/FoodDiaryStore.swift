import Foundation

enum FoodDiaryError: Error, LocalizedError {
    case invalid, oversized, conflictingEntry, unsupportedVersion
    var errorDescription: String? {
        switch self {
        case .invalid: return "The food entry or diary is invalid. Existing entries were not changed."
        case .oversized: return "The diary exceeds its safe size limit. Export and retain your existing food diary first."
        case .conflictingEntry: return "The imported diary contains a different entry with the same ID. Existing entries were not changed."
        case .unsupportedVersion: return "This food diary version is not supported. Existing entries were not changed."
        }
    }
}

struct FoodDiaryArchive: Codable, Equatable, Sendable {
    static let byteLimit = 4 * 1024 * 1024
    static let entryLimit = 10_000
    let version: Int
    let entries: [FoodDiaryEntry]

    init(entries: [FoodDiaryEntry]) { self.version = 1; self.entries = entries }

    func validate() throws {
        guard version == 1 else { throw FoodDiaryError.unsupportedVersion }
        guard entries.count <= Self.entryLimit else { throw FoodDiaryError.oversized }
        guard entries.allSatisfy(\.isValid), Set(entries.map(\.id)).count == entries.count else {
            throw FoodDiaryError.invalid
        }
    }
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= byteLimit else { throw FoodDiaryError.oversized }
        let archive = try JSONDecoder().decode(Self.self, from: data)
        try archive.validate()
        return archive
    }
    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.byteLimit else { throw FoodDiaryError.oversized }
        return data
    }
    static func read(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // read(upToCount:) is allowed to return a short read: accumulate
        // until true EOF; never accept a truncated syntactically valid prefix.
        var result = Data()
        while let chunk = try handle.read(upToCount: min(64 * 1024, byteLimit + 1 - result.count)), !chunk.isEmpty {
            result.append(chunk)
            guard result.count <= byteLimit else { throw FoodDiaryError.oversized }
        }
        return result
    }
    func merging(_ incoming: FoodDiaryArchive) throws -> FoodDiaryArchive {
        try validate(); try incoming.validate()
        var byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        for entry in incoming.entries {
            if let current = byID[entry.id], current != entry { throw FoodDiaryError.conflictingEntry }
            byID[entry.id] = entry
        }
        let result = Self(entries: byID.values.sorted {
            $0.eatenAt == $1.eatenAt ? $0.id.uuidString < $1.id.uuidString : $0.eatenAt > $1.eatenAt
        })
        try result.validate()
        return result
    }
}

/// A separate, app-private file, deliberately excluded from support
/// diagnostics and shared sensor storage. One actor serializes all diary
/// mutations; malformed archives fail closed rather than silently reset.
actor FoodDiaryStore {
    static let shared = FoodDiaryStore()
    private let fileURL: URL
    private let privateLocation: Bool

    init(fileURL: URL? = nil) {
        privateLocation = fileURL == nil
        self.fileURL = fileURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StrapNutrition", isDirectory: true)
            .appendingPathComponent("diary-v1.json")
    }

    private func archive() throws -> FoodDiaryArchive {
        do {
            return try FoodDiaryArchive.decode(FoodDiaryArchive.read(fileURL))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError) {
            return FoodDiaryArchive(entries: [])
        }
    }

    private func write(_ archive: FoodDiaryArchive) throws {
        let data = try archive.encoded()
        var directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        if privateLocation {
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try directory.setResourceValues(resourceValues)
        }
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: fileURL, options: .atomic)
        #endif
    }

    func entries() throws -> [FoodDiaryEntry] {
        try archive().entries.sorted {
            $0.eatenAt == $1.eatenAt ? $0.id.uuidString < $1.id.uuidString : $0.eatenAt > $1.eatenAt
        }
    }
    func add(_ entry: FoodDiaryEntry) throws -> [FoodDiaryEntry] {
        let next = try archive().merging(.init(entries: [entry]))
        try write(next)
        return next.entries
    }
    func replace(original: FoodDiaryEntry, revised: FoodDiaryEntry) throws -> [FoodDiaryEntry] {
        let current = try archive()
        guard original.id == revised.id, revised.isValid,
              current.entries.first(where: { $0.id == original.id }) == original else {
            throw FoodDiaryError.conflictingEntry
        }
        let next = FoodDiaryArchive(entries: current.entries.map { $0.id == original.id ? revised : $0 })
        try write(next)
        return try entries()
    }
    func delete(original: FoodDiaryEntry) throws -> [FoodDiaryEntry] {
        let current = try archive()
        guard current.entries.first(where: { $0.id == original.id }) == original else {
            throw FoodDiaryError.conflictingEntry
        }
        let next = FoodDiaryArchive(entries: current.entries.filter { $0.id != original.id })
        try write(next)
        return try entries()
    }
    func exportData() throws -> Data { try archive().encoded() }
    func mergeImport(_ data: Data) throws -> [FoodDiaryEntry] {
        let incoming = try FoodDiaryArchive.decode(data)
        let next = try archive().merging(incoming)
        try write(next)
        return next.entries
    }
}

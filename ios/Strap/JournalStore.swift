import Foundation

/// UserDefaults-backed journal persistence. One entry per day; saving again
/// updates that day's entry. Tests inject a `suiteName`-based UserDefaults so
/// they never pollute the real journal.
final class JournalStore {
    enum Failure: LocalizedError, Equatable {
        case wrongStoredType
        case unreadableArchive
        case invalidEntry
        case archiveChanged
        case encodingFailed
        case verificationFailed

        var errorDescription: String? {
            switch self {
            case .wrongStoredType, .unreadableArchive:
                return "The saved journal could not be safely read. Nothing was written."
            case .invalidEntry:
                return "This journal entry has no valid day key. Nothing was written."
            case .archiveChanged:
                return "The journal changed since it was read. Nothing was written. Keep your draft before reopening the journal."
            case .encodingFailed:
                return "Could not prepare the journal for saving. Nothing was written."
            case .verificationFailed:
                return "The journal write could not be verified. Its save status is unknown."
            }
        }
    }

    enum SaveExpectation {
        case currentOrNew
        /// The editor may replace only the entry it actually loaded.
        case unchanged(JournalEntry?)
    }

    private struct LoadedArchive {
        let raw: Data?
        let entries: [String: JournalEntry]
    }

    private static let storageKey = "strap.journal.entries.v1"
    // Shared across store instances; private load() never acquires this lock.
    // It serializes process-local snapshot/read-modify-write/readback only.
    private static let transactionLock = NSLock()
    private static let entryFields: Set<String> = ["dateKey", "answers", "mood", "soreness", "notes"]
    private let readValue: () -> Any?
    private let writeValue: (Data) -> Void

    convenience init(defaults: UserDefaults = .standard) {
        self.init(readValue: { defaults.object(forKey: JournalStore.storageKey) },
                  writeValue: { defaults.set($0, forKey: JournalStore.storageKey) })
    }

    /// Synchronous persistence boundary. Tests can simulate no-op writes,
    /// substituted readbacks or an archive change without touching real data.
    init(readValue: @escaping () -> Any?, writeValue: @escaping (Data) -> Void) {
        self.readValue = readValue
        self.writeValue = writeValue
    }

    /// Local-calendar day key, yyyy-MM-dd.
    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func isDayKey(_ key: String) -> Bool {
        let bytes = Array(key.utf8)
        guard bytes.count == 10 else { return false }
        return bytes.enumerated().allSatisfy { index, byte in
            index == 4 || index == 7 ? byte == 45 : (48...57).contains(byte)
        }
    }

    /// Foundation's object and dictionary decoders can collapse duplicate JSON
    /// member names. A write would then discard an ambiguous old value. The
    /// Foundation decoders still perform full syntax and type validation below;
    /// this additional linear scan checks object-local key uniqueness, including
    /// escaped spellings of the same name, without treating braces in strings
    /// as structural tokens. The unchanged v1 grammar is root dictionary ->
    /// entry object -> answers dictionary only. Reject deeper objects and any
    /// arrays before allocating more scopes or invoking Foundation decoders.
    private final class ObjectKeys {
        var names: Set<String> = []
    }

    private static func hasUniqueObjectKeys(in data: Data) -> Bool {
        let bytes = Array(data)
        func whitespace(_ byte: UInt8) -> Bool { byte == 9 || byte == 10 || byte == 13 || byte == 32 }
        guard bytes.first(where: { !whitespace($0) }) == 123,
              bytes.last(where: { !whitespace($0) }) == 125 else { return false }
        let keyDecoder = JSONDecoder()
        var scopes: [ObjectKeys] = []
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case 123:
                guard scopes.count < 3 else { return false }
                scopes.append(ObjectKeys()) // {
            case 91, 93: return false // v1 has no arrays
            case 125:
                guard !scopes.isEmpty else { return false }
                scopes.removeLast()
            case 34:
                let start = index
                index += 1
                var closed = false
                while index < bytes.count {
                    if bytes[index] == 92 {
                        // Escaped quote or slash is part of the string.
                        index += 2
                    } else if bytes[index] == 34 {
                        index += 1
                        closed = true
                        break
                    } else {
                        index += 1
                    }
                }
                guard closed else { return false }
                var next = index
                while next < bytes.count, whitespace(bytes[next]) { next += 1 }
                if next < bytes.count, bytes[next] == 58 {
                    guard let frame = scopes.last,
                          let name = try? keyDecoder.decode(String.self, from: Data(bytes[start..<index])),
                          frame.names.insert(name).inserted else { return false }
                }
                continue
            default: break
            }
            index += 1
        }
        return scopes.isEmpty
    }

    private func load() -> Result<LoadedArchive, Failure> {
        // Absence is the sole implicit empty archive; wrong type is not absent.
        guard let stored = readValue() else {
            return .success(.init(raw: nil, entries: [:]))
        }
        guard let data = stored as? Data else { return .failure(.wrongStoredType) }
        guard Self.hasUniqueObjectKeys(in: data),
              let decoded = try? JSONDecoder().decode([String: JournalEntry].self, from: data),
              let object = try? JSONSerialization.jsonObject(with: data),
              let rows = object as? [String: Any],
              Set(rows.keys) == Set(decoded.keys) else { return .failure(.unreadableArchive) }
        // Do not discard unrecognized future fields or conflicting embedded
        // identities when rewriting the same v1 archive.
        for (key, entry) in decoded {
            guard Self.isDayKey(key), entry.dateKey == key,
                  let fields = rows[key] as? [String: Any],
                  Set(fields.keys).isSubset(of: Self.entryFields) else {
                return .failure(.unreadableArchive)
            }
        }
        return .success(.init(raw: data, entries: decoded))
    }

    func snapshot() -> Result<[String: JournalEntry], Failure> {
        Self.transactionLock.lock()
        defer { Self.transactionLock.unlock() }
        return load().map { $0.entries }
    }

    // Read-only compatibility helpers. A write must never use this fallback;
    // the editor and AppStore consume the typed snapshot result instead.
    func entry(forDayKey key: String) -> JournalEntry? {
        (try? snapshot().get())?[key]
    }

    func entry(on date: Date) -> JournalEntry? {
        entry(forDayKey: Self.dayKey(for: date))
    }

    func allEntries() -> [JournalEntry] {
        (try? snapshot().get()).map { Array($0.values) } ?? []
    }

    /// Inserts or replaces one day only after the existing archive was readable.
    /// Compare once more before writing and verify the exact immediate readback.
    /// Instances in this process share one transaction lock. UserDefaults has
    /// no cross-process CAS or fsync guarantee; this certifies immediate
    /// readback, not durable backup or an external writer's atomicity.
    @discardableResult
    func save(_ entry: JournalEntry,
              expecting expectation: SaveExpectation = .currentOrNew) -> Result<[String: JournalEntry], Failure> {
        guard Self.isDayKey(entry.dateKey) else { return .failure(.invalidEntry) }
        // Do not call snapshot() here: it also owns the shared transaction lock.
        Self.transactionLock.lock()
        defer { Self.transactionLock.unlock() }
        let archive: LoadedArchive
        switch load() {
        case .success(let loaded): archive = loaded
        case .failure(let error): return .failure(error)
        }
        if case .unchanged(let original) = expectation, archive.entries[entry.dateKey] != original {
            return .failure(.archiveChanged)
        }
        var entries = archive.entries
        entries[entry.dateKey] = entry
        guard let encoded = try? JSONEncoder().encode(entries) else { return .failure(.encodingFailed) }
        // A known change between the snapshot and write is a refusal, not a
        // retry using a stale draft or a repair of unknown bytes.
        let latest = readValue()
        if let original = archive.raw {
            guard let current = latest as? Data, current == original else { return .failure(.archiveChanged) }
        } else {
            guard latest == nil else { return .failure(.archiveChanged) }
        }
        writeValue(encoded)
        guard let actual = readValue() as? Data, actual == encoded else {
            // Do not restore stale bytes: the current value may be newer or
            // unreadable. The caller retains its draft and last good projection.
            return .failure(.verificationFailed)
        }
        return .success(entries)
    }
}

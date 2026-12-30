import Foundation

enum ManualCuffLogError: LocalizedError {
    case invalid, tooLarge, unsupportedVersion, conflictingID, privateStorageUnavailable

    var errorDescription: String? {
        switch self {
        case .invalid: return "The blood pressure record or private archive is invalid. Existing entries were not changed."
        case .tooLarge: return "The private blood pressure log has reached its safe size limit. Existing entries were not changed."
        case .unsupportedVersion: return "This blood pressure archive version is not supported. Existing entries were not changed."
        case .conflictingID: return "An imported entry conflicts with an existing reading ID. Nothing was merged."
        case .privateStorageUnavailable: return "Private storage is unavailable. Existing entries were not changed."
        }
    }
}

/// These are user-reported cuff readings, not STRAP measurements or estimates.
/// Strings retain the exact displayed decimal digits without rounding.
struct ManualCuffReading: Codable, Sendable, Identifiable, Equatable {
    enum SourceKind: String, Codable, Sendable { case userReportedCuff }

    let id: UUID
    let measuredUnixSeconds: Int64
    let enteredUnixSeconds: Int64
    let enteredUTCOffsetSeconds: Int
    let systolicMMHg: String
    let diastolicMMHg: String
    let unit: String
    let sourceLabel: String
    let sourceKind: SourceKind

    static let lastSupportedSecond: Int64 = 253_402_300_799 // end of year 9999, format bound only

    var measuredDate: Date { Date(timeIntervalSince1970: Double(measuredUnixSeconds)) }
    var enteredOffsetText: String {
        let magnitude = abs(enteredUTCOffsetSeconds)
        let sign = enteredUTCOffsetSeconds < 0 ? "-" : "+"
        if magnitude % 60 != 0 {
            return String(format: "UTC%@%02d:%02d:%02d", sign, magnitude / 3600, (magnitude % 3600) / 60, magnitude % 60)
        }
        return String(format: "UTC%@%02d:%02d", sign, magnitude / 3600, (magnitude % 3600) / 60)
    }

    /// Strict input syntax, not a clinical normal range. No classification or
    /// correction of unusual readings. The user confirms both actual entries.
    static func validMMHg(_ text: String) -> Bool {
        guard (1...12).contains(text.utf8.count) else { return false }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({
            !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
        }), let value = Double(text), value.isFinite, value > 0 else { return false }
        return true
    }

    static func normalizedMMHg(_ text: String, decimalSeparator: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Reject mixed separators rather than silently interpreting grouping.
        if decimalSeparator != ".", trimmed.contains(decimalSeparator), trimmed.contains(".") { return nil }
        let value = decimalSeparator == "." || decimalSeparator.isEmpty
            ? trimmed : trimmed.replacingOccurrences(of: decimalSeparator, with: ".")
        return validMMHg(value) ? value : nil
    }

    static func manual(systolic: String, diastolic: String, source: String,
                       measuredAt: Date, enteredAt: Date, enteredZone: TimeZone,
                       id: UUID = UUID()) throws -> Self {
        guard let measured = Int64(exactly: measuredAt.timeIntervalSince1970.rounded(.down)),
              let entered = Int64(exactly: enteredAt.timeIntervalSince1970.rounded(.down)),
              measuredAt <= enteredAt else { throw ManualCuffLogError.invalid }
        let reading = Self(id: id, measuredUnixSeconds: measured, enteredUnixSeconds: entered,
                           enteredUTCOffsetSeconds: enteredZone.secondsFromGMT(for: measuredAt),
                           systolicMMHg: systolic, diastolicMMHg: diastolic, unit: "mmHg",
                           sourceLabel: source.trimmingCharacters(in: .whitespacesAndNewlines),
                           sourceKind: .userReportedCuff)
        guard reading.isValid else { throw ManualCuffLogError.invalid }
        return reading
    }

    var isValid: Bool {
        (0...Self.lastSupportedSecond).contains(measuredUnixSeconds) &&
        (measuredUnixSeconds...Self.lastSupportedSecond).contains(enteredUnixSeconds) &&
        (-86_400...86_400).contains(enteredUTCOffsetSeconds) &&
        Self.validMMHg(systolicMMHg) && Self.validMMHg(diastolicMMHg) && unit == "mmHg" &&
        sourceKind == .userReportedCuff &&
        (1...120).contains(sourceLabel.utf8.count) &&
        sourceLabel == sourceLabel.trimmingCharacters(in: .whitespacesAndNewlines) &&
        sourceLabel.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.measuredUnixSeconds == rhs.measuredUnixSeconds &&
        lhs.enteredUnixSeconds == rhs.enteredUnixSeconds &&
        lhs.enteredUTCOffsetSeconds == rhs.enteredUTCOffsetSeconds &&
        lhs.systolicMMHg == rhs.systolicMMHg && lhs.diastolicMMHg == rhs.diastolicMMHg &&
        lhs.unit == rhs.unit && lhs.sourceKind == rhs.sourceKind &&
        lhs.sourceLabel.utf8.elementsEqual(rhs.sourceLabel.utf8)
    }
}

struct ManualCuffArchive: Codable, Sendable, Equatable {
    static let byteLimit = 4 * 1024 * 1024
    static let entryLimit = 10_000
    static let formatName = "strap.manual-cuff-bp"
    let format: String
    let version: Int
    let entries: [ManualCuffReading]

    init(entries: [ManualCuffReading]) {
        format = Self.formatName
        version = 1
        self.entries = entries.sorted(by: Self.newestFirst)
    }

    private static func newestFirst(_ a: ManualCuffReading, _ b: ManualCuffReading) -> Bool {
        a.measuredUnixSeconds == b.measuredUnixSeconds
            ? a.id.uuidString < b.id.uuidString : a.measuredUnixSeconds > b.measuredUnixSeconds
    }

    func validate() throws {
        guard format == Self.formatName else { throw ManualCuffLogError.invalid }
        guard version == 1 else { throw ManualCuffLogError.unsupportedVersion }
        guard entries.count <= Self.entryLimit else { throw ManualCuffLogError.tooLarge }
        guard entries.allSatisfy(\.isValid), Set(entries.map(\.id)).count == entries.count else {
            throw ManualCuffLogError.invalid
        }
    }

    static func decode(_ bytes: Data) throws -> Self {
        guard bytes.count <= byteLimit else { throw ManualCuffLogError.tooLarge }
        // Codable alone can ignore unknown fields and duplicate member names.
        // Check object membership and count before decoding typed records.
        try ManualCuffJSONShape.validate(bytes, maxEntries: entryLimit)
        let archive: Self
        do { archive = try JSONDecoder().decode(Self.self, from: bytes) }
        catch { throw ManualCuffLogError.invalid }
        try archive.validate()
        return Self(entries: archive.entries)
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(Self(entries: entries))
        guard bytes.count <= Self.byteLimit else { throw ManualCuffLogError.tooLarge }
        return bytes
    }

    static func read(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw ManualCuffLogError.invalid }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw ManualCuffLogError.invalid }
        if let size = attributes[.size] as? NSNumber, size.uint64Value > UInt64(byteLimit) {
            throw ManualCuffLogError.tooLarge
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var result = Data()
        while let chunk = try handle.read(upToCount: min(64 * 1024, byteLimit + 1 - result.count)), !chunk.isEmpty {
            result.append(chunk)
            guard result.count <= byteLimit else { throw ManualCuffLogError.tooLarge }
        }
        return result
    }

    func merging(_ incoming: Self) throws -> Self {
        try validate()
        try incoming.validate()
        var rows = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        for entry in incoming.entries {
            if let old = rows[entry.id] {
                guard old == entry else { throw ManualCuffLogError.conflictingID }
            } else {
                guard rows.count < Self.entryLimit else { throw ManualCuffLogError.tooLarge }
                rows[entry.id] = entry
            }
        }
        let next = Self(entries: Array(rows.values))
        try next.validate()
        return next
    }
}

/// A small depth/count/closed-key preflight for this flat versioned archive.
/// JSONDecoder still owns full JSON syntax and value-type validation.
private enum ManualCuffJSONShape {
    private struct Frame {
        let opening: UInt8
        var keys = Set<String>()
    }
    private static let rootKeys: Set<String> = ["format", "version", "entries"]
    private static let readingKeys: Set<String> = [
        "id", "measuredUnixSeconds", "enteredUnixSeconds", "enteredUTCOffsetSeconds",
        "systolicMMHg", "diastolicMMHg", "unit", "sourceLabel", "sourceKind"
    ]

    static func validate(_ input: Data, maxEntries: Int) throws {
        let bytes = Array(input)
        var frames: [Frame] = []
        var sawRoot = false
        var count = 0
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case 123: // {
                if frames.isEmpty {
                    guard !sawRoot else { throw ManualCuffLogError.invalid }
                    sawRoot = true
                } else {
                    guard frames.count == 2, frames[0].opening == 123, frames[1].opening == 91 else {
                        throw ManualCuffLogError.invalid
                    }
                    count += 1
                    guard count <= maxEntries else { throw ManualCuffLogError.tooLarge }
                }
                frames.append(Frame(opening: 123))
                index += 1
            case 91: // [
                guard frames.count == 1, frames[0].opening == 123 else { throw ManualCuffLogError.invalid }
                frames.append(Frame(opening: 91))
                index += 1
            case 125, 93: // closing object/array
                guard let frame = frames.last, frame.opening == (bytes[index] == 125 ? 123 : 91) else {
                    throw ManualCuffLogError.invalid
                }
                if frame.opening == 123 {
                    guard frame.keys == (frames.count == 1 ? rootKeys : readingKeys) else {
                        throw ManualCuffLogError.invalid
                    }
                }
                frames.removeLast()
                index += 1
            case 34: // JSON string; skip escaped quotes
                let start = index
                index += 1
                var closed = false
                while index < bytes.count {
                    if bytes[index] == 92 {
                        index += 2
                    } else if bytes[index] == 34 {
                        index += 1
                        closed = true
                        break
                    } else {
                        index += 1
                    }
                }
                guard closed else { throw ManualCuffLogError.invalid }
                var lookahead = index
                while lookahead < bytes.count && [UInt8(9), 10, 13, 32].contains(bytes[lookahead]) {
                    lookahead += 1
                }
                if lookahead < bytes.count, bytes[lookahead] == 58 {
                    guard let frame = frames.last, frame.opening == 123, index - start <= 128 else {
                        throw ManualCuffLogError.invalid
                    }
                    let rawKey = bytes[(start + 1)..<(index - 1)]
                    let key: String
                    if rawKey.contains(92) {
                        guard let decoded = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) else {
                            throw ManualCuffLogError.invalid
                        }
                        key = decoded
                    } else {
                        // Current schema keys are ASCII. Invalid UTF-8 cannot
                        // match one of them; avoid a decoder per ordinary key.
                        key = String(decoding: rawKey, as: UTF8.self)
                    }
                    guard (frames.count == 1 ? rootKeys : readingKeys).contains(key),
                          frames[frames.count - 1].keys.insert(key).inserted else {
                        throw ManualCuffLogError.invalid
                    }
                }
            default:
                index += 1
            }
        }
        guard sawRoot, frames.isEmpty else { throw ManualCuffLogError.invalid }
    }
}

actor ManualCuffLogStore {
    static let shared = ManualCuffLogStore()
    static let directoryName = "StrapBloodPressure"
    static let fileName = "manual-cuff-v1.json"

    struct BackupVerification: Sendable, Equatable {
        let selectedCount: Int
        let currentCount: Int
        let matchesExactly: Bool
    }

    private let fileURL: URL
    private let privateLocation: Bool

    init(fileURL: URL? = nil) {
        privateLocation = fileURL == nil
        self.fileURL = fileURL ?? URL.applicationSupportDirectory
            .appendingPathComponent(Self.directoryName, isDirectory: true)
            .appendingPathComponent(Self.fileName)
    }

    private func current() throws -> ManualCuffArchive {
        do {
            return try ManualCuffArchive.decode(ManualCuffArchive.read(fileURL))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            return ManualCuffArchive(entries: [])
        }
    }

    private func write(_ archive: ManualCuffArchive) throws {
        let bytes = try archive.encoded()
        var directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        if privateLocation {
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try directory.setResourceValues(resourceValues)
            guard try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
                throw ManualCuffLogError.privateStorageUnavailable
            }
        }
        try bytes.write(to: fileURL, options: [.atomic, .completeFileProtection])
        #else
        try bytes.write(to: fileURL, options: .atomic)
        #endif
    }

    func entries() throws -> [ManualCuffReading] { try current().entries }

    func add(_ entry: ManualCuffReading) throws -> [ManualCuffReading] {
        try mergeData(ManualCuffArchive(entries: [entry]))
    }

    private func mergeData(_ incoming: ManualCuffArchive) throws -> [ManualCuffReading] {
        let previous = try current()
        let next = try previous.merging(incoming)
        if previous != next { try write(next) }
        return next.entries
    }

    func exportData() throws -> Data { try current().encoded() }

    // Used by tests and chosen Files import. No delete/replace or auto-restore.
    func mergeBackup(_ bytes: Data) throws -> [ManualCuffReading] {
        try mergeData(ManualCuffArchive.decode(bytes))
    }

    func mergeBackup(from url: URL) throws -> [ManualCuffReading] {
        try mergeBackup(Self.readSelectedFile(url))
    }

    func verifyBackup(_ bytes: Data) throws -> BackupVerification {
        let selected = try ManualCuffArchive.decode(bytes)
        let saved = try current()
        return BackupVerification(selectedCount: selected.entries.count, currentCount: saved.entries.count,
                                  matchesExactly: selected == saved)
    }

    func verifyBackup(from url: URL) throws -> BackupVerification {
        try verifyBackup(Self.readSelectedFile(url))
    }

    private static func readSelectedFile(_ url: URL) throws -> Data {
        #if os(iOS)
        let gainedAccess = url.startAccessingSecurityScopedResource()
        defer { if gainedAccess { url.stopAccessingSecurityScopedResource() } }
        #endif
        return try ManualCuffArchive.read(url)
    }
}

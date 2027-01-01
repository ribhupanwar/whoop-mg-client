import Foundation

/// Versioned multipart classic-ZIP backup schema (`strap-multipart-backup-v1`),
/// matching `whoop/multipart_backup_archive.py`.
///
/// Splits backup inventories exceeding classic ZIP's 4 GiB physical size or
/// 65,534-entry ceilings into standard classic-ZIP parts (default 2 GiB /
/// 32,000 entries per part), preserving compatibility with Google Drive,
/// Dropbox, iCloud Drive, and every standard ZIP reader without ZIP64 quirks.
enum MultipartBackupArchive {
    static let formatVersion = "strap-multipart-backup-v1"
    static let manifestName = "multipart-manifest.json"
    static let defaultMaxPartBytes: Int64 = 2 * 1024 * 1024 * 1024
    static let defaultMaxPartEntries = 32_000

    struct EntryDigest: Codable, Equatable {
        let bytes: Int64
        let sha256: String
    }

    struct Part: Codable, Equatable {
        let partIndex: Int
        let filename: String
        let entryCount: Int
        let logicalBytes: Int64
        let partBytes: Int64
        let partSHA256: String
        let entries: [String: EntryDigest]

        enum CodingKeys: String, CodingKey {
            case partIndex = "part_index"
            case filename
            case entryCount = "entry_count"
            case logicalBytes = "logical_bytes"
            case partBytes = "part_bytes"
            case partSHA256 = "part_sha256"
            case entries
        }
    }

    struct Manifest: Codable, Equatable {
        let formatVersion: String
        let snapshotID: String
        let partCount: Int
        let totalEntries: Int
        let totalLogicalBytes: Int64
        let maxPartBytes: Int64
        let maxPartEntries: Int
        let parts: [Part]

        enum CodingKeys: String, CodingKey {
            case formatVersion = "format_version"
            case snapshotID = "snapshot_id"
            case partCount = "part_count"
            case totalEntries = "total_entries"
            case totalLogicalBytes = "total_logical_bytes"
            case maxPartBytes = "max_part_bytes"
            case maxPartEntries = "max_part_entries"
            case parts
        }
    }

    struct PlannedEntry: Equatable {
        let path: String
        let bytes: Int64
    }

    enum ArchiveError: Error, Equatable {
        case invalidLimits
        case unsafePath(String)
        case duplicatePath(String)
        case entryTooLarge(String)
        case unsupportedFormat
        case invalidManifest
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else {
            return false
        }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    /// Deterministically partitions `(path, bytes)` entries into classic-ZIP
    /// parts respecting both byte and entry-count limits (matching Python `plan_parts`).
    static func planParts(
        entries: [PlannedEntry],
        maxPartBytes: Int64 = defaultMaxPartBytes,
        maxPartEntries: Int = defaultMaxPartEntries
    ) throws -> [[PlannedEntry]] {
        guard maxPartBytes > 0, maxPartEntries > 0 else { throw ArchiveError.invalidLimits }
        var seen = Set<String>()
        var parts: [[PlannedEntry]] = []
        var current: [PlannedEntry] = []
        var currentBytes: Int64 = 0

        for entry in entries.sorted(by: { $0.path < $1.path }) {
            guard isSafeRelativePath(entry.path) else { throw ArchiveError.unsafePath(entry.path) }
            guard seen.insert(entry.path).inserted else { throw ArchiveError.duplicatePath(entry.path) }
            guard entry.bytes >= 0, entry.bytes <= maxPartBytes else { throw ArchiveError.entryTooLarge(entry.path) }
            if !current.isEmpty && (current.count >= maxPartEntries || currentBytes > maxPartBytes - entry.bytes) {
                parts.append(current)
                current = []
                currentBytes = 0
            }
            current.append(entry)
            currentBytes += entry.bytes
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    static func validateManifest(_ manifest: Manifest) throws {
        guard manifest.formatVersion == formatVersion else { throw ArchiveError.unsupportedFormat }
        guard manifest.partCount == manifest.parts.count,
              manifest.maxPartBytes > 0,
              manifest.maxPartEntries > 0 else {
            throw ArchiveError.invalidManifest
        }
        var seenEntries = Set<String>()
        var totalEntries = 0
        var totalLogical: Int64 = 0
        for part in manifest.parts {
            guard isSafeRelativePath(part.filename),
                  part.entryCount == part.entries.count,
                  part.entryCount <= manifest.maxPartEntries,
                  part.partSHA256.count == 64 else {
                throw ArchiveError.invalidManifest
            }
            for (path, digest) in part.entries {
                guard isSafeRelativePath(path) else { throw ArchiveError.unsafePath(path) }
                guard seenEntries.insert(path).inserted else { throw ArchiveError.duplicatePath(path) }
                guard digest.bytes >= 0, digest.sha256.count == 64 else { throw ArchiveError.invalidManifest }
                totalEntries += 1
                totalLogical += digest.bytes
            }
        }
        guard totalEntries == manifest.totalEntries, totalLogical == manifest.totalLogicalBytes else {
            throw ArchiveError.invalidManifest
        }
    }
}

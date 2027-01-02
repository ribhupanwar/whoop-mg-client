import Foundation
import CryptoKit
import ZIPFoundation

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
        case partOrderMismatch
        case duplicatePartFilename(String)
        case missingPart(String)
        case digestMismatch(String)
        case destinationExists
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
        var seenFilenames = Set<String>()
        var totalEntries = 0
        var totalLogical: Int64 = 0
        for (offset, part) in manifest.parts.enumerated() {
            let expectedIndex = offset + 1
            guard part.partIndex == expectedIndex else { throw ArchiveError.partOrderMismatch }
            guard isSafeRelativePath(part.filename) else { throw ArchiveError.unsafePath(part.filename) }
            guard seenFilenames.insert(part.filename).inserted else {
                throw ArchiveError.duplicatePartFilename(part.filename)
            }
            guard part.entryCount == part.entries.count,
                  part.entryCount <= manifest.maxPartEntries,
                  part.partBytes > 0,
                  part.partSHA256.count == 64 else {
                throw ArchiveError.invalidManifest
            }
            var partLogical: Int64 = 0
            for (path, digest) in part.entries {
                guard isSafeRelativePath(path) else { throw ArchiveError.unsafePath(path) }
                guard seenEntries.insert(path).inserted else { throw ArchiveError.duplicatePath(path) }
                guard digest.bytes >= 0, digest.sha256.count == 64 else { throw ArchiveError.invalidManifest }
                totalEntries += 1
                totalLogical += digest.bytes
                partLogical += digest.bytes
            }
            guard partLogical == part.logicalBytes else { throw ArchiveError.invalidManifest }
        }
        guard totalEntries == manifest.totalEntries, totalLogical == manifest.totalLogicalBytes else {
            throw ArchiveError.invalidManifest
        }
    }

    // MARK: - Packaging, Verification & Atomic Restore (ZIPFoundation)

    private static let streamBufferSize = 256 * 1024

    private static func sha256Hex(of url: URL, cancellation: Progress? = nil) throws -> (bytes: Int64, sha256: String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while let piece = try handle.read(upToCount: streamBufferSize), !piece.isEmpty {
            if cancellation?.isCancelled == true { throw CancellationError() }
            hasher.update(data: piece)
            total += Int64(piece.count)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, hex)
    }

    /// Packages `relativePaths` inside `sourceRoot` into verified classic-ZIP
    /// parts inside `outputDirectory` with atomic `multipart-manifest.json`.
    @discardableResult
    static func createArchive(
        sourceRoot: URL,
        relativePaths: [String],
        outputDirectory: URL,
        snapshotID: String,
        maxPartBytes: Int64 = defaultMaxPartBytes,
        maxPartEntries: Int = defaultMaxPartEntries,
        cancellation: Progress? = nil
    ) throws -> Manifest {
        let fm = FileManager.default
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        var plannedInputs: [PlannedEntry] = []
        for rel in relativePaths {
            if cancellation?.isCancelled == true { throw CancellationError() }
            let fileURL = sourceRoot.appendingPathComponent(rel)
            let attrs = try fm.attributesOfItem(atPath: fileURL.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
            plannedInputs.append(PlannedEntry(path: rel, bytes: size))
        }
        let parts = try planParts(entries: plannedInputs, maxPartBytes: maxPartBytes, maxPartEntries: maxPartEntries)
        var partMetas: [Part] = []
        var totalEntries = 0
        var totalLogical: Int64 = 0

        for (offset, partEntries) in parts.enumerated() {
            if cancellation?.isCancelled == true { throw CancellationError() }
            let partIndex = offset + 1
            let partName = String(format: "part_%04d.zip", partIndex)
            let partURL = outputDirectory.appendingPathComponent(partName)
            let tmpURL = partURL.appendingPathExtension("tmp")
            try? fm.removeItem(at: tmpURL)
            var entryDigests: [String: EntryDigest] = [:]
            var partLogical: Int64 = 0
            do {
                do {
                    let archive = try Archive(url: tmpURL, accessMode: .create)
                    for item in partEntries {
                        if cancellation?.isCancelled == true { throw CancellationError() }
                        let srcURL = sourceRoot.appendingPathComponent(item.path)
                        let digest = try sha256Hex(of: srcURL, cancellation: cancellation)
                        try archive.addEntry(with: item.path, relativeTo: sourceRoot, compressionMethod: .none, progress: cancellation)
                        entryDigests[item.path] = EntryDigest(bytes: digest.bytes, sha256: digest.sha256)
                        partLogical += digest.bytes
                    }
                }
                if fm.fileExists(atPath: partURL.path) { try fm.removeItem(at: partURL) }
                try fm.moveItem(at: tmpURL, to: partURL)
            } catch {
                try? fm.removeItem(at: tmpURL)
                throw error
            }
            let partDigest = try sha256Hex(of: partURL, cancellation: cancellation)
            partMetas.append(Part(
                partIndex: partIndex,
                filename: partName,
                entryCount: partEntries.count,
                logicalBytes: partLogical,
                partBytes: partDigest.bytes,
                partSHA256: partDigest.sha256,
                entries: entryDigests
            ))
            totalEntries += partEntries.count
            totalLogical += partLogical
        }

        let manifest = Manifest(
            formatVersion: formatVersion,
            snapshotID: snapshotID,
            partCount: partMetas.count,
            totalEntries: totalEntries,
            totalLogicalBytes: totalLogical,
            maxPartBytes: maxPartBytes,
            maxPartEntries: maxPartEntries,
            parts: partMetas
        )
        try validateManifest(manifest)
        let encoded = try JSONEncoder().encode(manifest)
        try encoded.write(to: outputDirectory.appendingPathComponent(manifestName), options: .atomic)
        return manifest
    }

    /// Validates manifest structure, part SHA-256 digests, and every entry's
    /// byte count & SHA-256 inside every classic-ZIP part in bounded memory.
    @discardableResult
    static func verifyArchive(at archiveDirectory: URL, cancellation: Progress? = nil) throws -> Manifest {
        let fm = FileManager.default
        let manifestURL = archiveDirectory.appendingPathComponent(manifestName)
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        try validateManifest(manifest)
        for part in manifest.parts {
            if cancellation?.isCancelled == true { throw CancellationError() }
            let partURL = archiveDirectory.appendingPathComponent(part.filename)
            guard fm.fileExists(atPath: partURL.path) else { throw ArchiveError.missingPart(part.filename) }
            let partDigest = try sha256Hex(of: partURL, cancellation: cancellation)
            guard partDigest.bytes == part.partBytes, partDigest.sha256 == part.partSHA256 else {
                throw ArchiveError.digestMismatch(part.filename)
            }
            let archive = try Archive(url: partURL, accessMode: .read)
            var remaining = part.entries
            for entry in archive {
                if cancellation?.isCancelled == true { throw CancellationError() }
                guard entry.type == .file, let expected = remaining.removeValue(forKey: entry.path) else {
                    throw ArchiveError.invalidManifest
                }
                var hasher = SHA256()
                var count: Int64 = 0
                _ = try archive.extract(entry) { chunk in
                    if cancellation?.isCancelled == true { throw CancellationError() }
                    hasher.update(data: chunk)
                    count += Int64(chunk.count)
                }
                let actualSHA = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                guard count == expected.bytes, actualSHA == expected.sha256 else {
                    throw ArchiveError.digestMismatch(entry.path)
                }
            }
            guard remaining.isEmpty else { throw ArchiveError.invalidManifest }
        }
        return manifest
    }

    /// Verifies and atomically restores all parts into `destination`.
    @discardableResult
    static func restoreArchive(
        from archiveDirectory: URL,
        to destination: URL,
        overwrite: Bool = false,
        cancellation: Progress? = nil
    ) throws -> Manifest {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) && !overwrite {
            throw ArchiveError.destinationExists
        }
        let manifest = try verifyArchive(at: archiveDirectory, cancellation: cancellation)
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(destination.lastPathComponent + ".restore.tmp", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            for part in manifest.parts {
                let archive = try Archive(url: archiveDirectory.appendingPathComponent(part.filename), accessMode: .read)
                for entry in archive {
                    if cancellation?.isCancelled == true { throw CancellationError() }
                    guard entry.type == .file, isSafeRelativePath(entry.path),
                          let expected = part.entries[entry.path] else {
                        throw ArchiveError.invalidManifest
                    }
                    let target = staging.appendingPathComponent(entry.path)
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard fm.createFile(atPath: target.path, contents: nil) else { throw ArchiveError.invalidManifest }
                    let handle = try FileHandle(forWritingTo: target)
                    defer { try? handle.close() }
                    var hasher = SHA256()
                    var count: Int64 = 0
                    _ = try archive.extract(entry) { chunk in
                        if cancellation?.isCancelled == true { throw CancellationError() }
                        try handle.write(contentsOf: chunk)
                        hasher.update(data: chunk)
                        count += Int64(chunk.count)
                    }
                    let actualSHA = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                    guard count == expected.bytes, actualSHA == expected.sha256 else {
                        throw ArchiveError.digestMismatch(entry.path)
                    }
                }
            }
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: staging, to: destination)
            return manifest
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }
}

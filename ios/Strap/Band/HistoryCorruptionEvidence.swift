import CryptoKit
import Darwin
import Foundation

/// Copy-only, verified evidence of a database and its write-ahead log.
///
/// Committed (and possibly band-acknowledged) rows can exist only in `-wal`, so
/// recovery keeps the pair. The originals are never modified. Any failure,
/// including disk full, throws so that recovery does not proceed.
enum HistoryCorruptionEvidence {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func quarantineDirectory(for databaseURL: URL) -> URL {
        databaseURL.deletingLastPathComponent().appendingPathComponent("quarantine", isDirectory: true)
    }

    /// The caller must ensure no writer is committing. A source that changes
    /// while it is copied is detected and rejected.
    static func preserve(databaseURL: URL) throws -> URL {
        let files = FileManager.default
        let wal = URL(fileURLWithPath: databaseURL.path + "-wal")
        var hasWAL = false
        if files.fileExists(atPath: wal.path) {
            hasWAL = try size(of: wal) > 0
        }
        let mainDigest = try digest(databaseURL)
        var walDigest: String?
        if hasWAL { walDigest = try digest(wal) }

        let directory = quarantineDirectory(for: databaseURL)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        // Content addressed: retries reuse a verified copy instead of adding one.
        let walName = walDigest.map { String($0.prefix(16)) } ?? "nowal"
        let destination = directory.appendingPathComponent(
            "evidence-\(mainDigest.prefix(16))-\(walName)-\(databaseURL.lastPathComponent)")
        let logDestination = URL(fileURLWithPath: destination.path + "-wal")
        let partial = URL(fileURLWithPath: destination.path + ".partial")

        if try matches(destination, digest: mainDigest) {
            if let walDigest {
                if try matches(logDestination, digest: walDigest) { return destination }
            } else {
                return destination
            }
        }

        // Only incomplete copies made by this function are removed.
        for stale in [destination, logDestination, partial] where files.fileExists(atPath: stale.path) {
            try files.removeItem(at: stale)
        }
        if let walDigest {
            try files.copyItem(at: wal, to: logDestination)
            guard try matches(logDestination, digest: walDigest), try digest(wal) == walDigest else {
                throw Failure(message: "Write-ahead log copy could not be verified")
            }
            try synchronize(logDestination)
        }
        try files.copyItem(at: databaseURL, to: partial)
        guard try matches(partial, digest: mainDigest), try digest(databaseURL) == mainDigest else {
            throw Failure(message: "Database copy could not be verified")
        }
        try synchronize(partial)
        // The final name appears last and marks a complete pair.
        try files.moveItem(at: partial, to: destination)
        try synchronize(directory)
        return destination
    }

    static func size(of url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func synchronize(_ url: URL) throws {
        let descriptor = Darwin.open(url.path, O_RDONLY)
        guard descriptor >= 0 else { throw Failure(message: "Cannot open \(url.lastPathComponent) to sync") }
        defer { _ = Darwin.close(descriptor) }
        guard fsync(descriptor) == 0 else { throw Failure(message: "Cannot sync \(url.lastPathComponent)") }
    }

    private static func matches(_ url: URL, digest expected: String) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return try digest(url) == expected
    }

    private static func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var reading = true
        while reading {
            try autoreleasepool {
                let block = try handle.read(upToCount: 1 << 20) ?? Data()
                if block.isEmpty { reading = false } else { hasher.update(data: block) }
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

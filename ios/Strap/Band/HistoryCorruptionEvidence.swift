import Foundation

/// Keeps the write-ahead log with a corrupt database before recovery.
///
/// `HistoryDatabase.recoverSafelyIfCorrupted` quarantines only the main file and
/// then removes `-wal`/`-shm`. Committed (and possibly band-acknowledged) rows
/// can exist only in the WAL, so copy the pair first. Copy only: the originals
/// are never modified. Any failure throws, so the caller does not start recovery.
enum HistoryCorruptionEvidence {
    /// Returns the preserved database copy, or nil when there is nothing extra to
    /// keep (healthy database, unconfirmed corruption, or no WAL content).
    @discardableResult
    static func preserveIfCorrupt(databaseURL: URL) throws -> URL? {
        let check = HistoryDatabase.quickCheckIntegrity(at: databaseURL)
        guard !check.ok, check.isCorruption else { return nil }
        return try preserveWALPair(databaseURL: databaseURL)
    }

    /// The caller must ensure no writer is committing while the pair is copied.
    @discardableResult
    static func preserveWALPair(databaseURL: URL) throws -> URL? {
        let files = FileManager.default
        let wal = URL(fileURLWithPath: databaseURL.path + "-wal")
        guard files.fileExists(atPath: databaseURL.path), files.fileExists(atPath: wal.path) else { return nil }
        guard try stamp(wal).size > 0 else { return nil }

        let directory = databaseURL.deletingLastPathComponent()
            .appendingPathComponent("quarantine", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        // Named from the source files, so retrying a failed recovery reuses the
        // same copy instead of filling the disk with duplicates.
        let main = try stamp(databaseURL)
        let log = try stamp(wal)
        let destination = directory.appendingPathComponent(
            "wal-pair-\(main.size)-\(main.modified)-\(log.size)-\(log.modified)-\(databaseURL.lastPathComponent)")
        if files.fileExists(atPath: destination.path) { return destination }

        let logDestination = URL(fileURLWithPath: destination.path + "-wal")
        let partial = URL(fileURLWithPath: destination.path + ".partial")
        // Only unfinished copies made by this function are ever removed.
        if files.fileExists(atPath: logDestination.path) { try files.removeItem(at: logDestination) }
        if files.fileExists(atPath: partial.path) { try files.removeItem(at: partial) }
        try files.copyItem(at: wal, to: logDestination)
        try files.copyItem(at: databaseURL, to: partial)
        // The final name appears last and marks a complete pair.
        try files.moveItem(at: partial, to: destination)
        return destination
    }

    private static func stamp(_ url: URL) throws -> (size: Int64, modified: Int64) {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return (size, Int64(modified * 1000))
    }
}

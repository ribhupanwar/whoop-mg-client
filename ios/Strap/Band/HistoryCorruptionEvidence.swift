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

    /// A recovery marker references existing content-addressed evidence names.
    /// Check each actual copied pair against those names before it may establish
    /// any active provenance. Older markers contain truncated digest IDs, not
    /// the full hash: this validates their existing identity without inventing
    /// a stronger historical authentication guarantee.
    static func verifyPreservedPair(at url: URL, evidenceName: String, databaseName: String) throws {
        let failed = HistoryCorruptionRecovery.AuthorityBlocked(
            reason: "History recovery cannot verify a required preserved database/WAL pair")
        let prefix = "evidence-"
        let suffix = "-" + databaseName
        guard evidenceName.hasPrefix(prefix), evidenceName.hasSuffix(suffix),
              evidenceName.count > prefix.count + suffix.count else { throw failed }
        let id = evidenceName.dropFirst(prefix.count).dropLast(suffix.count).split(separator: "-", omittingEmptySubsequences: false)
        func digestID(_ value: Substring) -> Bool {
            value.utf8.count == 16 && value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        }
        guard id.count == 2, digestID(id[0]), id[1] == "nowal" || digestID(id[1]) else { throw failed }
        let files = FileManager.default
        let wal = URL(fileURLWithPath: url.path + "-wal")
        try requireRegularIfPresent([url, wal], or: failed)
        guard files.fileExists(atPath: url.path),
              try digest(url).hasPrefix(id[0]) else { throw failed }
        let hasWAL = files.fileExists(atPath: wal.path)
        if id[1] == "nowal" {
            if hasWAL {
                guard try size(of: wal) == 0 else { throw failed }
            }
        } else {
            guard hasWAL, try size(of: wal) > 0,
                  try digest(wal).hasPrefix(id[1]) else { throw failed }
        }
    }

    /// Preserve abandoned construction bytes separately from authoritative
    /// original evidence. Unknown journals or an orphan sidecar are not an
    /// empty stage. The caller must keep the staged writer quiescent.
    static func preserveAbandonedStage(at url: URL) throws -> URL? {
        let failed = HistoryCorruptionRecovery.AuthorityBlocked(
            reason: "History recovery cannot verify an interrupted rebuild and its journals")
        let files = FileManager.default
        let wal = URL(fileURLWithPath: url.path + "-wal")
        let rollback = URL(fileURLWithPath: url.path + "-journal")
        let shm = URL(fileURLWithPath: url.path + "-shm")
        try requireRegularIfPresent([url, wal, rollback, shm], or: failed)
        if files.fileExists(atPath: rollback.path), try size(of: rollback) != 0 { throw failed }
        guard files.fileExists(atPath: url.path) else {
            for sidecar in [wal, rollback, shm] where files.fileExists(atPath: sidecar.path) {
                guard try size(of: sidecar) == 0 else { throw failed }
            }
            return nil
        }
        let retained = try preserve(databaseURL: url)
        try verifyAbandonedStage(at: url, retained: retained)
        // Persist a newly created quarantine directory entry before work
        // files can be removed, even when the original itself is absent.
        try synchronize(url.deletingLastPathComponent())
        return retained
    }

    /// Recheck all actual staged bytes before any cleanup. In particular a
    /// missing previously preserved WAL is not proof of identical content.
    static func verifyAbandonedStage(at url: URL, retained: URL) throws {
        let failed = HistoryCorruptionRecovery.AuthorityBlocked(
            reason: "History recovery cannot verify the unchanged interrupted rebuild")
        let files = FileManager.default
        let wal = URL(fileURLWithPath: url.path + "-wal")
        let rollback = URL(fileURLWithPath: url.path + "-journal")
        let shm = URL(fileURLWithPath: url.path + "-shm")
        let retainedWAL = URL(fileURLWithPath: retained.path + "-wal")
        try requireRegularIfPresent([url, wal, rollback, shm], or: failed)
        try verifyPreservedPair(at: retained, evidenceName: retained.lastPathComponent, databaseName: url.lastPathComponent)
        guard files.fileExists(atPath: url.path), try digest(url) == digest(retained) else { throw failed }
        func nonemptyDigest(_ path: URL) throws -> String? {
            guard files.fileExists(atPath: path.path), try size(of: path) > 0 else { return nil }
            return try digest(path)
        }
        guard try nonemptyDigest(wal) == nonemptyDigest(retainedWAL) else { throw failed }
        if files.fileExists(atPath: rollback.path), try size(of: rollback) != 0 { throw failed }
    }

    /// A sealed promotion candidate consists of one regular database file.
    /// No uncheckpointed committed data may be omitted from its full SHA-256.
    static func requireSealedDatabaseFiles(at url: URL) throws {
        let failed = HistoryCorruptionRecovery.AuthorityBlocked(
            reason: "History recovery cannot verify a sealed promotion database without a pending journal")
        let files = FileManager.default
        let wal = URL(fileURLWithPath: url.path + "-wal")
        let rollback = URL(fileURLWithPath: url.path + "-journal")
        let shm = URL(fileURLWithPath: url.path + "-shm")
        try requireRegularIfPresent([url, wal, rollback, shm], or: failed)
        guard files.fileExists(atPath: url.path) else { throw failed }
        for sidecar in [wal, rollback] where files.fileExists(atPath: sidecar.path) {
            guard try size(of: sidecar) == 0 else { throw failed }
        }
    }

    static func sealedDatabaseSHA256(at url: URL) throws -> String {
        try requireSealedDatabaseFiles(at: url)
        return try digest(url)
    }

    /// The writer must remain quiescent. A resumed pre-rename stage cannot
    /// discard live bytes that were never included in its verified evidence.
    /// Compare full main/WAL digests against the same named retained pair.
    /// A missing/empty live WAL is legitimate after interrupted sidecar removal.
    static func verifyLiveOriginalForPromotion(at url: URL, evidenceDirectory: URL, evidenceNames: [String]) throws {
        let failed = HistoryCorruptionRecovery.AuthorityBlocked(
            reason: "History recovery cannot verify the current original database and journal against retained evidence")
        do {
            let files = FileManager.default
            let wal = URL(fileURLWithPath: url.path + "-wal")
            let rollback = URL(fileURLWithPath: url.path + "-journal")
            let shm = URL(fileURLWithPath: url.path + "-shm")
            try requireRegularIfPresent([url, wal, rollback, shm], or: failed)
            if files.fileExists(atPath: rollback.path) {
                guard try size(of: rollback) == 0 else { throw failed }
            }
            var liveWALDigest: String?
            if files.fileExists(atPath: wal.path), try size(of: wal) > 0 {
                liveWALDigest = try digest(wal)
            }
            guard files.fileExists(atPath: url.path) else {
                // An orphan nonempty WAL is unexplained raw evidence.
                guard liveWALDigest == nil else { throw failed }
                return
            }
            let liveDigest = try digest(url)
            for name in evidenceNames where name.hasPrefix("evidence-\(liveDigest.prefix(16))-") {
                let prior = evidenceDirectory.appendingPathComponent(name)
                guard try digest(prior) == liveDigest else { continue }
                if let liveWALDigest {
                    let priorWAL = URL(fileURLWithPath: prior.path + "-wal")
                    guard files.fileExists(atPath: priorWAL.path), try digest(priorWAL) == liveWALDigest else { continue }
                }
                return
            }
            throw failed
        } catch {
            // A failed metadata/read/hash check is not verified original
            // authority. In particular a path replaced by a directory after
            // sealing cannot surface as an unrelated Cocoa file-read error.
            throw failed
        }
    }

    /// A genuine evidence-empty legacy V18-only stage may have no original,
    /// or a tiny destroyed original with no possible SQLite pages or journal.
    /// Preserve that tiny original before replacing it. A byte-identical
    /// copy with no journal is also harmless; never overwrite distinct
    /// unproved live data or an orphan WAL.
    static func verifyLegacyOriginalForPromotion(at url: URL, staged: URL) throws {
        let files = FileManager.default
        let wal = URL(fileURLWithPath: url.path + "-wal")
        let rollback = URL(fileURLWithPath: url.path + "-journal")
        let failed = HistoryCorruptionRecovery.AuthorityBlocked(
            reason: "An older recovery stage cannot verify the current original database and journal")
        let shm = URL(fileURLWithPath: url.path + "-shm")
        try requireRegularIfPresent([url, wal, rollback, shm], or: failed)
        for journal in [wal, rollback] where files.fileExists(atPath: journal.path) {
            guard try size(of: journal) == 0 else { throw failed }
        }
        guard files.fileExists(atPath: url.path) else { return }
        if try digest(url) == sealedDatabaseSHA256(at: staged) { return }
        guard try size(of: url) < 100 else { throw failed }
        let evidence = try preserve(databaseURL: url)
        try verifyPreservedPair(at: evidence, evidenceName: evidence.lastPathComponent, databaseName: url.lastPathComponent)
    }

    private static func requireRegularIfPresent(_ paths: [URL], or failure: Error) throws {
        for path in paths {
            // URL resource values can cache the old file kind on Apple
            // platforms. Recovery must check the actual path, without
            // following even a dangling symlink. Only ENOENT proves absence.
            var information = stat()
            let (status, errorCode) = path.path.withCString { name -> (Int32, Int32) in
                let result = Darwin.lstat(name, &information)
                return (result, errno)
            }
            if status != 0 {
                guard errorCode == ENOENT else { throw failure }
                continue
            }
            guard (information.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { throw failure }
        }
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

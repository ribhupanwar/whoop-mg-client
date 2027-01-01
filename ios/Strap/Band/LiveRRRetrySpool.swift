import CryptoKit
import Foundation

/// Fallback evidence for failed live RR commits. Owned by the serial archive
/// queue. Immutable, content-addressed files live under Documents/captures so
/// the existing backup/restore allowlist preserves them without a new format.
/// Do not delete settled segments automatically: the backup SQLite snapshot
/// and capture enumeration are not one cross-file atomic operation.
struct LiveRRRetrySpool {
    let directory: URL
    static let maximumRows = 256
    static let maximumBytes = 8 * 1024 * 1024

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Remove only batches whose complete file has been published and synced.
    /// If disk space or protection prevents writing, retain the remaining RAM
    /// records and throw. Partial progress is safe and retry is idempotent.
    @discardableResult
    func spill(_ pending: inout [String: LiveRRRecord]) throws -> Int {
        var count = 0
        while !pending.isEmpty {
            let batch = Array(pending.values.prefix(Self.maximumRows))
            try retain(batch)
            for row in batch { pending.removeValue(forKey: row.id) }
            count += batch.count
        }
        return count
    }

    @discardableResult
    func retain(_ rows: [LiveRRRecord]) throws -> URL {
        guard !rows.isEmpty, rows.count <= Self.maximumRows else {
            throw Failure(message: "Invalid RR retry segment size")
        }
        let fm = FileManager.default
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try autoreleasepool { try encoder.encode(rows.sorted { $0.id < $1.id }) }
        guard data.count <= Self.maximumBytes else {
            throw Failure(message: "RR retry segment exceeds byte limit; records remain pending")
        }
        let hash = Self.digest(data)
        let url = directory.appendingPathComponent("rr-" + hash + ".json")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) {
            guard try readSegment(url, expectedDigest: hash) == data else {
                throw Failure(message: "Existing RR retry evidence differs; not overwritten")
            }
        } else {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
        return url
    }

    /// Replay one segment at a time. A valid segment and its receipt commit
    /// together; original UUIDs make retry safe even if a receipt was lost
    /// during database recovery or backup restore. Retain damaged files and
    /// report them after attempting other valid segments.
    @discardableResult
    func replay(into database: HistoryDatabase) throws -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return 0 }
        var firstError: Error?
        guard let entries = fm.enumerator(at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants],
            errorHandler: { _, error in
                if firstError == nil { firstError = error }
                return true
            }) else { throw Failure(message: "Cannot enumerate RR retry evidence") }
        var inserted = 0
        for case let url as URL in entries {
            guard url.lastPathComponent.hasPrefix("rr-"), url.pathExtension == "json" else { continue }
            do {
                let hash = try Self.segmentDigest(url)
                if try database.hasLiveRRRetryReceipt(hash) { continue }
                let delta = try autoreleasepool {
                    let data = try readSegment(url, expectedDigest: hash)
                    let rows = try JSONDecoder().decode([LiveRRRecord].self, from: data)
                    guard !rows.isEmpty, rows.count <= Self.maximumRows,
                          Set(rows.map(\.id)).count == rows.count else {
                        throw Failure(message: "Invalid RR retry record inventory")
                    }
                    return try database.commitLiveRRRetrySegment(rows, digest: hash)
                }
                inserted += delta
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
        return inserted
    }

    private static func segmentDigest(_ url: URL) throws -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        let hash = String(stem.dropFirst(3))
        guard stem.hasPrefix("rr-"), hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw Failure(message: "Invalid RR retry evidence filename")
        }
        return hash
    }

    private func readSegment(_ url: URL, expectedDigest: String) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw Failure(message: "Unsupported RR retry evidence file")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard chunk.count <= Self.maximumBytes - data.count else {
                throw Failure(message: "RR retry evidence exceeds byte limit")
            }
            data.append(chunk)
        }
        guard Self.digest(data) == expectedDigest else {
            throw Failure(message: "RR retry evidence checksum mismatch")
        }
        return data
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

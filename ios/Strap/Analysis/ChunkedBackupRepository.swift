import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
import zlib

/// Incremental, content-addressed store for automatic local backups.
///
/// A snapshot is a manifest of files, each an ordered list of SHA-256 named
/// chunks. Only chunks not already stored are written, so every snapshot is
/// independently restorable while unchanged data is kept once. Modified or
/// deleted records need no separate tracking: each manifest describes the
/// complete state at its own point in time.
///
/// Memory use is bounded by a few chunk buffers plus the manifest, not by
/// dataset size. Publication is chunk files first, manifest last, each through
/// a `.partial` file and rename, so an interruption never exposes a snapshot
/// with missing data.
struct ChunkedBackupRepository {
    /// A multiple of every SQLite page size up to 64 KiB, so unchanged
    /// database pages deduplicate across snapshots.
    static let chunkSize = 256 * 1024
    static let defaultReserveBytes: Int64 = 512 * 1024 * 1024

    struct FileEntry: Codable, Equatable {
        let path: String
        let bytes: Int64
        let sha256: String
        let chunks: [String]
    }
    struct Snapshot: Codable {
        let version: Int
        let id: String
        let createdAt: Date
        let files: [FileEntry]
    }
    struct SourceFile {
        let path: String
        /// When present, the bytes read must match or nothing is published.
        let expectedSHA256: String?
    }
    struct Statistics: Equatable {
        var newChunks = 0
        var reusedChunks = 0
        var writtenBytes: Int64 = 0
    }
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    let root: URL
    var reserveBytes = ChunkedBackupRepository.defaultReserveBytes
    var availableBytes: (URL) -> Int64? = ChunkedBackupRepository.freeBytes

    private var chunksURL: URL { root.appendingPathComponent("chunks", isDirectory: true) }
    private var snapshotsURL: URL { root.appendingPathComponent("snapshots", isDirectory: true) }

    static func freeBytes(_ url: URL) -> Int64? {
        #if canImport(Darwin)
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map(Int64.init)
        #else
        let values = try? FileManager.default.attributesOfFileSystem(forPath: url.path)
        return (values?[.systemFreeSize] as? NSNumber)?.int64Value
        #endif
    }

    // MARK: - Commit

    /// Stores `files` (paths relative to `folder`) as one new snapshot.
    @discardableResult
    func commit(folder: URL, files: [SourceFile], now: Date = Date(),
                cancelled: () -> Bool = { false }) throws -> (snapshot: Snapshot, statistics: Statistics) {
        try locked {
            removePartials()
            var statistics = Statistics()
            var budget = try writeBudget()
            var seen = Set<String>()
            var paths = Set<String>()
            var entries: [FileEntry] = []
            for file in files {
                guard Self.isSafe(file.path), paths.insert(file.path).inserted else {
                    throw Failure(message: "Unsafe or duplicate backup path: " + file.path)
                }
                let input = try FileHandle(forReadingFrom: folder.appendingPathComponent(file.path))
                defer { try? input.close() }
                var whole = SHA256()
                var bytes: Int64 = 0
                var chunks: [String] = []
                var more = true
                while more {
                    if cancelled() { throw CancellationError() }
                    try autoreleasepool {
                        let data = try Self.readChunk(input)
                        more = data.count == Self.chunkSize
                        guard !data.isEmpty else { return }
                        whole.update(data: data)
                        bytes += Int64(data.count)
                        let name = Self.hex(SHA256.hash(data: data))
                        chunks.append(name)
                        // An existing chunk is trusted only after its content
                        // verifies; a damaged one is rewritten from the source.
                        if seen.contains(name) || (try? load(name)) != nil {
                            statistics.reusedChunks += 1
                        } else {
                            let written = try store(data, name: name, budget: budget)
                            budget -= written
                            statistics.newChunks += 1
                            statistics.writtenBytes += written
                        }
                        seen.insert(name)
                    }
                }
                let digest = Self.hex(whole.finalize())
                if let expected = file.expectedSHA256, expected != digest {
                    throw Failure(message: "Backup source changed during capture: " + file.path)
                }
                entries.append(FileEntry(path: file.path, bytes: bytes, sha256: digest, chunks: chunks))
            }
            // Make chunk renames durable before the manifest refers to them.
            for directory in Set(seen.map { chunkURL($0).deletingLastPathComponent() }) {
                Self.syncDirectory(directory)
            }
            Self.syncDirectory(chunksURL)
            let id = String(format: "%013.0f", now.timeIntervalSince1970 * 1000) + "-" + UUID().uuidString
            let snapshot = Snapshot(version: 1, id: id, createdAt: now, files: entries)
            let encoded = try JSONEncoder().encode(snapshot)
            guard Int64(encoded.count) <= budget else { throw Self.noSpace }
            try publish(encoded, to: snapshotURL(id))
            return (snapshot, statistics)
        }
    }

    // MARK: - Read

    /// Newest first. Throws if any manifest is unreadable.
    func snapshots() throws -> [Snapshot] {
        try manifestURLs().map(decode).sorted { $0.id > $1.id }
    }

    /// Published snapshot manifests, newest first, from file names only.
    func manifestFilesNewestFirst() -> [URL] {
        ((try? manifestURLs()) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Creation date of the newest published snapshot, from file names only.
    func newestDate() -> Date? {
        ((try? manifestURLs()) ?? []).compactMap(Self.date(of:)).max()
    }

    /// Discards a snapshot that failed post-publication verification.
    func remove(_ id: String) throws {
        try Self.validateID(id)
        try locked { try FileManager.default.removeItem(at: snapshotURL(id)) }
    }

    /// Streams every chunk of a snapshot and checks chunk and file digests.
    func verify(_ id: String) throws {
        try Self.validateID(id)
        try locked {
            let snapshot = try decode(snapshotURL(id))
            for file in snapshot.files { try assemble(file) { _ in } }
        }
    }

    /// Rebuilds the snapshot's file tree. `destination` must not exist; it
    /// appears only after every file has verified.
    func materialize(_ id: String, to destination: URL) throws {
        try Self.validateID(id)
        try locked {
            let fm = FileManager.default
            guard !fm.fileExists(atPath: destination.path) else {
                throw Failure(message: "Restore destination already exists.")
            }
            let snapshot = try decode(snapshotURL(id))
            let parent = destination.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            var total: Int64 = 0
            for file in snapshot.files {
                guard Self.isSafe(file.path), file.bytes >= 0, file.bytes <= Int64.max - total else {
                    throw Failure(message: "Unsafe backup manifest.")
                }
                total += file.bytes
            }
            guard let free = availableBytes(parent), free - reserveBytes >= total else { throw Self.noSpace }
            let staging = destination.appendingPathExtension("partial")
            if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            do {
                for file in snapshot.files {
                    let target = staging.appendingPathComponent(file.path)
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard fm.createFile(atPath: target.path, contents: nil) else {
                        throw Failure(message: "Cannot create restored file.")
                    }
                    let output = try FileHandle(forWritingTo: target)
                    defer { try? output.close() }
                    try assemble(file) { try output.write(contentsOf: $0) }
                    try output.synchronize()
                }
                try fm.moveItem(at: staging, to: destination)
            } catch {
                try? fm.removeItem(at: staging)
                throw error
            }
        }
    }

    // MARK: - Retention

    /// Removes snapshots older than `cutoff`, always keeping the newest, then
    /// deletes chunks no retained snapshot references. Any unreadable manifest
    /// aborts before anything is deleted.
    func prune(olderThan cutoff: Date) throws {
        try locked {
            let fm = FileManager.default
            // One manifest is decoded at a time to keep memory bounded.
            let all = try manifestURLs().sorted { $0.lastPathComponent > $1.lastPathComponent }
            guard !all.isEmpty else { return }
            var expired: [URL] = []
            var live = Set<String>()
            for (index, url) in all.enumerated() {
                try autoreleasepool {
                    let snapshot = try decode(url)
                    if index > 0, snapshot.createdAt < cutoff { expired.append(url) }
                    else { for file in snapshot.files { live.formUnion(file.chunks) } }
                }
            }
            for url in expired { try fm.removeItem(at: url) }
            guard let entries = fm.enumerator(at: chunksURL, includingPropertiesForKeys: nil) else { return }
            for case let url as URL in entries where url.lastPathComponent.count == 64 {
                if !live.contains(url.lastPathComponent) { try fm.removeItem(at: url) }
            }
        }
    }

    // MARK: - Internals

    private static var noSpace: Failure {
        Failure(message: "Not enough free storage for a backup. Existing backups are unchanged.")
    }

    private func writeBudget() throws -> Int64 {
        guard let free = availableBytes(root), free > reserveBytes else { throw Self.noSpace }
        return free - reserveBytes
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: snapshotsURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: chunksURL, withIntermediateDirectories: true)
        let descriptor = open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, mode_t(0o600))
        guard descriptor >= 0 else { throw Failure(message: "Cannot lock the backup store.") }
        defer { close(descriptor) }
        // The kernel releases this lock if the process dies.
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw Failure(message: "Another backup operation is running.")
        }
        return try body()
    }

    private func removePartials() {
        let fm = FileManager.default
        guard let entries = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in entries where url.pathExtension == "partial" {
            try? fm.removeItem(at: url)
        }
    }

    private static func date(of url: URL) -> Date? {
        Double(url.lastPathComponent.prefix(13)).map { Date(timeIntervalSince1970: $0 / 1000) }
    }

    private func chunkURL(_ name: String) -> URL {
        chunksURL.appendingPathComponent(String(name.prefix(2)), isDirectory: true).appendingPathComponent(name)
    }

    private static func validateID(_ id: String) throws {
        guard isSafe(id), !id.contains("/") else {
            throw Failure(message: "Unsafe backup snapshot identifier.")
        }
    }

    private func snapshotURL(_ id: String) -> URL { snapshotsURL.appendingPathComponent(id + ".json") }

    private func manifestURLs() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: snapshotsURL.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: snapshotsURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
    }

    private func decode(_ url: URL) throws -> Snapshot {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
        guard snapshot.version == 1, snapshot.id + ".json" == url.lastPathComponent,
              Self.isSafe(snapshot.id), !snapshot.id.contains("/"),
              Set(snapshot.files.map(\.path)).count == snapshot.files.count,
              snapshot.files.allSatisfy({ Self.isSafe($0.path) && $0.bytes >= 0 }) else {
            throw Failure(message: "Unsupported backup snapshot.")
        }
        return snapshot
    }

    private func publish(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = url.appendingPathExtension("partial")
        guard fm.createFile(atPath: partial.path, contents: nil) else { throw Self.noSpace }
        do {
            let output = try FileHandle(forWritingTo: partial)
            defer { try? output.close() }
            try output.write(contentsOf: data)
            try output.synchronize()
        } catch {
            try? fm.removeItem(at: partial)
            throw error
        }
        // POSIX rename replaces a damaged chunk atomically.
        guard rename(partial.path, url.path) == 0 else {
            try? fm.removeItem(at: partial)
            throw Failure(message: "Cannot publish backup data.")
        }
        Self.syncDirectory(url.deletingLastPathComponent())
    }

    /// Format: one codec byte (0 raw, 1 zlib) followed by the payload.
    private func store(_ data: Data, name: String, budget: Int64) throws -> Int64 {
        var length = compressBound(uLong(data.count))
        var packed = [UInt8](repeating: 0, count: Int(length) + 1)
        let status = data.withUnsafeBytes { source in
            packed.withUnsafeMutableBufferPointer { target in
                compress2(target.baseAddress! + 1, &length,
                          source.bindMemory(to: UInt8.self).baseAddress!, uLong(data.count), 1)
            }
        }
        let record: Data
        if status == Z_OK, Int(length) < data.count {
            packed[0] = 1
            record = Data(packed[0...Int(length)])
        } else {
            record = Data([0]) + data
        }
        guard Int64(record.count) <= budget else { throw Self.noSpace }
        try publish(record, to: chunkURL(name))
        return Int64(record.count)
    }

    private func load(_ name: String) throws -> Data {
        let damaged = Failure(message: "Backup data is missing or damaged.")
        guard name.count == 64, name.allSatisfy(\.isHexDigit) else { throw damaged }
        let input = try FileHandle(forReadingFrom: chunkURL(name))
        defer { try? input.close() }
        let record = try input.read(upToCount: Self.chunkSize + 2) ?? Data()
        guard record.count > 1, record.count <= Self.chunkSize + 1 else { throw damaged }
        let payload = Data(record.dropFirst())
        let data: Data
        switch record[record.startIndex] {
        case 0:
            data = payload
        case 1:
            var length = uLongf(Self.chunkSize)
            var output = [UInt8](repeating: 0, count: Self.chunkSize)
            let status = payload.withUnsafeBytes { source in
                uncompress(&output, &length, source.bindMemory(to: UInt8.self).baseAddress!, uLong(payload.count))
            }
            guard status == Z_OK else { throw damaged }
            data = Data(output[0..<Int(length)])
        default:
            throw damaged
        }
        guard Self.hex(SHA256.hash(data: data)) == name else { throw damaged }
        return data
    }

    private func assemble(_ file: FileEntry, write: (Data) throws -> Void) throws {
        var hash = SHA256()
        var bytes: Int64 = 0
        for name in file.chunks {
            try autoreleasepool {
                let data = try load(name)
                hash.update(data: data)
                bytes += Int64(data.count)
                try write(data)
            }
        }
        guard bytes == file.bytes, Self.hex(hash.finalize()) == file.sha256 else {
            throw Failure(message: "Backup checksum mismatch: " + file.path)
        }
    }

    private static func readChunk(_ handle: FileHandle) throws -> Data {
        var data = Data()
        while data.count < chunkSize {
            guard let part = try handle.read(upToCount: chunkSize - data.count), !part.isEmpty else { break }
            if data.isEmpty { data = part } else { data.append(part) }
        }
        return data
    }

    static func isSafe(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\")
            && path.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func hex<S: Sequence>(_ digest: S) -> String where S.Element == UInt8 {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: digest.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }

    private static func syncDirectory(_ url: URL) {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        close(descriptor)
    }
}

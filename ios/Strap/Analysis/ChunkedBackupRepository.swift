import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
import zlib
#if canImport(Darwin)
import Darwin
#else
import Glibc
@_silgen_name("renameat2")
private func strapBudgetRenameNoReplace(_ oldDirectory: Int32, _ oldName: UnsafePointer<CChar>,
                                       _ newDirectory: Int32, _ newName: UnsafePointer<CChar>,
                                       _ flags: UInt32) -> Int32
#endif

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
///
/// Without `keys` the store writes the original unencrypted format (version 1
/// manifests, SHA-256 chunk names) and every existing backup stays readable.
/// With `keys` new data is authenticated-encrypted (see `BackupCrypto`):
/// version 2 sealed manifests and HMAC chunk names. Both generations coexist
/// in one repository; chunks are content-addressed per generation.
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
    /// Exact repository manifest identity. By itself this is metadata, not
    /// proof that chunks currently exist or have verified. The scheduler
    /// records it only after actual full validation and read-back.
    struct SnapshotIdentity: Codable, Equatable {
        let id: String
        let version: Int
        let createdAt: Date
        let manifestBytes: Int64
        let manifestSHA256: String
        let keyID: String?

        var valid: Bool {
            ChunkedBackupRepository.isSafe(id) && !id.contains("/") && id.utf8.count <= 128
                && !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                && (version == 1 || version == 2)
                && createdAt.timeIntervalSince1970.isFinite && manifestBytes > 0
                && manifestSHA256.utf8.count == 64
                && manifestSHA256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
                && (version == 1 ? keyID == nil : keyID.map { !$0.isEmpty && $0.utf8.count <= 128 } == true)
        }
    }

    enum IdentityStatus: Equatable { case matches, missing, changed }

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
    /// Present when new snapshots must be encrypted and encrypted ones opened.
    var keys: BackupKeys?
    /// When true, unauthenticated version 1 manifests are refused.
    var requireAuthenticatedManifests = false
    /// Zlib compression level (1...9) for newly written chunks. Codec byte 1
    /// stays RFC 1950 zlib, so chunks written at level 6 remain readable by
    /// older readers that default to level 1.
    var compressionLevel: Int32 = 1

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
        // Fail closed: once encryption is enabled, never silently write plaintext.
        if keys == nil, FileManager.default.fileExists(atPath: BackupEncryptionManager.envelopeURL(root).path) {
            throw BackupKeyRequired()
        }
        return try locked {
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
                        let name = keys.map { BackupCrypto.chunkName(data, keys: $0) } ?? Self.hex(SHA256.hash(data: data))
                        chunks.append(name)
                        // An existing chunk is trusted only after its content
                        // verifies; a damaged one is rewritten from the source.
                        // Reuse never re-encrypts, so no nonce is ever repeated.
                        if seen.contains(name) || (try? load(name, requireEncrypted: keys != nil)) != nil {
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
            let snapshot = Snapshot(version: keys == nil ? 1 : 2, id: id, createdAt: now, files: entries)
            var encoded = try JSONEncoder().encode(snapshot)
            if let keys { encoded = try JSONEncoder().encode(BackupCrypto.sealManifest(encoded, id: id, keys: keys)) }
            guard Int64(encoded.count) <= budget else { throw Self.noSpace }
            try publish(encoded, to: snapshotURL(id))
            return (snapshot, statistics)
        }
    }

    // MARK: - Optional automatic-repository logical-byte budget

    /// Explicitly separate automatic-only opt-in route so existing
    /// uncapped commit (including trailing cancellation closures) and the
    /// manual/portable backup callers keep their original API and behavior.
    @discardableResult
    func commitCapped(folder: URL, files: [SourceFile], now: Date = Date(),
                      storageLimitBytes: Int64, cancelled: () -> Bool = { false },
                      budgetStillSelected: () -> Bool = { true }) throws -> (snapshot: Snapshot, statistics: Statistics) {
        if keys == nil, FileManager.default.fileExists(atPath: BackupEncryptionManager.envelopeURL(root).path) {
            throw BackupKeyRequired()
        }
        return try commitWithinStorageLimit(folder: folder, files: files, now: now,
            limit: storageLimitBytes, cancelled: cancelled, budgetStillSelected: budgetStillSelected)
    }

    enum StorageBudgetFailure: LocalizedError, Equatable {
        case limitReached(limit: Int64)
        case unavailable
        case occupiedUnverified
        case selectionChanged

        var errorDescription: String? {
            switch self {
            case .limitReached(let limit):
                return "Automatic local backup paused: a new generation cannot safely fit within the selected repository limit (" +
                    ByteCountFormatter.string(fromByteCount: limit, countStyle: .binary) +
                    "). Existing backups and history remain. Increase the limit or save a manual external backup."
            case .unavailable:
                return "Automatic local backup paused: repository size or new generation could not be safely bounded. Existing backups and history remain."
            case .occupiedUnverified:
                return "Automatic local backup paused: an existing unverified chunk or interrupted record would need replacement. The selected limit preserves those files. Create a verified manual external backup or review the local repository."
            case .selectionChanged:
                return "Automatic local backup paused: the storage limit changed during this attempt. It will be checked again on a later scheduled attempt."
            }
        }
    }

    /// Logical stored file bytes, not actual APFS allocation or iPhone app
    /// size. Count every regular member, including unknown files, interrupted
    /// records, and key/manifest metadata; never remove anything to fit a cap.
    static func storedLogicalBytes(at root: URL, maximumEntries: Int = 250_000,
                                  cancelled: () -> Bool = { false }) throws -> Int64 {
        let fm = FileManager.default
        do {
            let attributes = try fm.attributesOfItem(atPath: root.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw StorageBudgetFailure.unavailable }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            return 0
        } catch { throw StorageBudgetFailure.unavailable }
        let canonical = root.resolvingSymlinksInPath().standardizedFileURL
        let rootComponents = canonical.pathComponents
        var failed = false
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let entries = fm.enumerator(at: canonical, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, _ in failed = true; return false }) else { throw StorageBudgetFailure.unavailable }
        var count = 0
        var total: Int64 = 0
        for item in entries {
            if cancelled() { throw CancellationError() }
            guard count < maximumEntries, let url = item as? URL else { throw StorageBudgetFailure.unavailable }
            count += 1
            do {
                let values = try url.resourceValues(forKeys: keys)
                let path = url.standardizedFileURL.pathComponents
                guard path.count > rootComponents.count,
                      Array(path.prefix(rootComponents.count)) == rootComponents,
                      values.isSymbolicLink != true else { throw StorageBudgetFailure.unavailable }
                if values.isDirectory == true { continue }
                guard values.isRegularFile == true, let size = values.fileSize,
                      let bytes = Int64(exactly: size), bytes >= 0,
                      bytes <= Int64.max - total else { throw StorageBudgetFailure.unavailable }
                total += bytes
            } catch { throw StorageBudgetFailure.unavailable }
        }
        guard !failed else { throw StorageBudgetFailure.unavailable }
        return total
    }

    /// Early read-only check before taking the large private SQLite/capture
    /// snapshot. The complete actual admission repeats under the writer lock.
    func requireStorageHeadroom(limit: Int64, cancelled: () -> Bool = { false }) throws -> Int64 {
        guard limit > 0 else { throw StorageBudgetFailure.unavailable }
        let used = try Self.storedLogicalBytes(at: root, cancelled: cancelled)
        guard used < limit else { throw StorageBudgetFailure.limitReached(limit: limit) }
        return used
    }

    private static let maximumBudgetFiles = 100_000
    private static let maximumBudgetChunkReferences = 250_000
    private static let maximumBudgetManifestBytes = 64 * 1024 * 1024
    private static let maximumBudgetPathBytes = 2 * 1024 * 1024

    /// Bounded streaming plan over the private staged source; neither plan
    /// nor verification opens or changes the live history database.
    private func scanBudgetSources(folder: URL, files: [SourceFile], expected: [FileEntry]? = nil,
                                   cancelled: () -> Bool, budgetStillSelected: () -> Bool,
                                   visit: (Data, String) throws -> Void) throws -> [FileEntry] {
        guard files.count <= Self.maximumBudgetFiles, expected == nil || expected?.count == files.count else {
            throw StorageBudgetFailure.unavailable
        }
        var paths = Set<String>(), entries: [FileEntry] = []
        var references = 0, pathBytes = 0
        for (index, file) in files.enumerated() {
            if cancelled() { throw CancellationError() }
            guard budgetStillSelected() else { throw StorageBudgetFailure.selectionChanged }
            let pathLength = file.path.utf8.count
            guard pathLength <= 4096, pathLength <= Self.maximumBudgetPathBytes - pathBytes,
                  Self.isSafe(file.path), paths.insert(file.path).inserted,
                  expected == nil || expected?[index].path == file.path else {
                throw StorageBudgetFailure.unavailable
            }
            pathBytes += pathLength
            let input = try FileHandle(forReadingFrom: folder.appendingPathComponent(file.path))
            defer { try? input.close() }
            var whole = SHA256(), bytes: Int64 = 0
            var chunks: [String] = [], more = true
            while more {
                if cancelled() { throw CancellationError() }
                guard budgetStillSelected() else { throw StorageBudgetFailure.selectionChanged }
                try autoreleasepool {
                    let data = try Self.readChunk(input)
                    more = data.count == Self.chunkSize
                    guard !data.isEmpty else { return }
                    guard references < Self.maximumBudgetChunkReferences,
                          Int64(data.count) <= Int64.max - bytes else { throw StorageBudgetFailure.unavailable }
                    let name = keys.map { BackupCrypto.chunkName(data, keys: $0) } ?? Self.hex(SHA256.hash(data: data))
                    if let expected {
                        let planned = expected[index]
                        guard chunks.count < planned.chunks.count, planned.chunks[chunks.count] == name,
                              Int64(data.count) <= planned.bytes - bytes else { throw StorageBudgetFailure.unavailable }
                    }
                    references += 1; bytes += Int64(data.count)
                    whole.update(data: data); chunks.append(name)
                    try visit(data, name)
                }
            }
            let digest = Self.hex(whole.finalize())
            let entry = FileEntry(path: file.path, bytes: bytes, sha256: digest, chunks: chunks)
            guard file.expectedSHA256 == nil || file.expectedSHA256 == digest,
                  expected == nil || expected?[index] == entry else { throw StorageBudgetFailure.unavailable }
            entries.append(entry)
        }
        return entries
    }

    /// Plan all encoded new/repaired chunks and the actual sealed manifest
    /// before writing any payload. Occupied unverified members fail closed
    /// rather than being repaired or removed in this opt-in mode. Existing verified
    /// chunks and repeated identical chunks are credited only after load/name
    /// verification. The second pass checks the exact planned source again.
    private func commitWithinStorageLimit(folder: URL, files: [SourceFile], now: Date,
                                          limit: Int64, cancelled: () -> Bool,
                                          budgetStillSelected: () -> Bool) throws -> (snapshot: Snapshot, statistics: Statistics) {
        try locked {
            if cancelled() { throw CancellationError() }
            guard budgetStillSelected() else { throw StorageBudgetFailure.selectionChanged }
            let used = try requireStorageHeadroom(limit: limit, cancelled: cancelled)
            let headroom = limit - used
            var plannedNames = Set<String>(), newSizes: [String: Int64] = [:]
            var newBytes: Int64 = 0
            let entries = try scanBudgetSources(folder: folder, files: files, cancelled: cancelled,
                budgetStillSelected: budgetStillSelected) { data, name in
                    guard plannedNames.insert(name).inserted else { return }
                    if (try? load(name, requireEncrypted: keys != nil)) != nil { return }
                    // Unknown/damaged occupied members cannot be replaced by
                    // the capped (no-delete/no-overwrite) route.
                    try Self.requireAbsent(chunkURL(name))
                    try Self.requireAbsent(chunkURL(name).appendingPathExtension("partial"))
                    let packed = Int64(Self.pack(data).count)
                    // AES-GCM record layout is the exact existing codec byte,
                    // fixed nonce and tag overhead; do not encrypt twice.
                    let overhead = keys == nil ? 0 : Int64(BackupCrypto.maxEncryptedRecord - (Self.chunkSize + 1))
                    let (size, overflow) = packed.addingReportingOverflow(overhead)
                    guard !overflow, size > 0, size <= headroom - newBytes else {
                        throw StorageBudgetFailure.limitReached(limit: limit)
                    }
                    newSizes[name] = size; newBytes += size
                }
            guard now.timeIntervalSince1970.isFinite else { throw StorageBudgetFailure.unavailable }
            let id = String(format: "%013.0f", now.timeIntervalSince1970 * 1000) + "-" + UUID().uuidString
            let snapshot = Snapshot(version: keys == nil ? 1 : 2, id: id, createdAt: now, files: entries)
            var encoded = try JSONEncoder().encode(snapshot)
            if let keys { encoded = try JSONEncoder().encode(BackupCrypto.sealManifest(encoded, id: id, keys: keys)) }
            guard encoded.count <= Self.maximumBudgetManifestBytes else { throw StorageBudgetFailure.unavailable }
            let manifestBytes = Int64(encoded.count)
            try Self.requireAbsent(snapshotURL(id))
            try Self.requireAbsent(snapshotURL(id).appendingPathExtension("partial"))
            guard manifestBytes <= headroom - newBytes else { throw StorageBudgetFailure.limitReached(limit: limit) }
            // Include all existing members again after the planning pass; no
            // pruning, orphan sweep, or speculative credit to meet a limit.
            if cancelled() { throw CancellationError() }
            guard budgetStillSelected() else { throw StorageBudgetFailure.selectionChanged }
            let free = try writeBudget()
            // Capacity probing can take time. The final pre-write census
            // follows it, not the other way around.
            let current = try requireStorageHeadroom(limit: limit, cancelled: cancelled)
            guard newBytes <= limit - current, manifestBytes <= limit - current - newBytes else {
                throw StorageBudgetFailure.limitReached(limit: limit)
            }
            guard newBytes <= free, manifestBytes <= free - newBytes else { throw Self.noSpace }
            var remaining = min(limit - current, free) - manifestBytes
            var statistics = Statistics(), seen = Set<String>()
            _ = try scanBudgetSources(folder: folder, files: files, expected: entries, cancelled: cancelled,
                budgetStillSelected: budgetStillSelected) { data, name in
                    if seen.contains(name) || (try? load(name, requireEncrypted: keys != nil)) != nil {
                        statistics.reusedChunks += 1
                    } else {
                        guard let planned = newSizes[name] else { throw StorageBudgetFailure.unavailable }
                        var record = Self.pack(data)
                        if let keys { record = try BackupCrypto.sealChunk(record, name: name, keys: keys) }
                        let written = Int64(record.count)
                        guard written <= planned, written <= remaining else {
                            throw StorageBudgetFailure.limitReached(limit: limit)
                        }
                        if cancelled() { throw CancellationError() }
                        guard budgetStillSelected() else { throw StorageBudgetFailure.selectionChanged }
                        try publishBudgeted(record, to: chunkURL(name))
                        remaining -= written; statistics.newChunks += 1; statistics.writtenBytes += written
                    }
                    seen.insert(name)
                }
            for directory in Set(seen.map { chunkURL($0).deletingLastPathComponent() }) {
                Self.syncDirectory(directory)
            }
            Self.syncDirectory(chunksURL)
            if cancelled() { throw CancellationError() }
            guard budgetStillSelected() else { throw StorageBudgetFailure.selectionChanged }
            let finalBytes = try Self.storedLogicalBytes(at: root, cancelled: cancelled)
            guard finalBytes <= limit, manifestBytes <= limit - finalBytes else {
                throw StorageBudgetFailure.limitReached(limit: limit)
            }
            if cancelled() { throw CancellationError() }
            guard budgetStillSelected() else { throw StorageBudgetFailure.selectionChanged }
            try publishBudgeted(encoded, to: snapshotURL(id))
            return (snapshot, statistics)
        }
    }

    private static func requireAbsent(_ url: URL) throws {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            throw StorageBudgetFailure.occupiedUnverified
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            return
        } catch let failure as StorageBudgetFailure { throw failure }
        catch { throw StorageBudgetFailure.unavailable }
    }

    /// No old-partial sweep, overwrite, or fallback replacing rename. The
    /// existing uncapped repair route is unchanged. An occupied invalid
    /// chunk/partial or unsupported exclusive rename stops this attempt.
    private func publishBudgeted(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let partial = url.appendingPathExtension("partial")
        try Self.requireAbsent(url)
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { throw StorageBudgetFailure.unavailable }
        defer { close(directory) }
        // Exclusive descriptor-relative creation and publication use the
        // same opened parent. No path-based second open, old-partial
        // truncation, or replacement fallback.
        let descriptor = partial.lastPathComponent.withCString {
            openat(directory, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        }
        guard descriptor >= 0 else {
            if errno == EEXIST { throw StorageBudgetFailure.occupiedUnverified }
            throw StorageBudgetFailure.unavailable
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        let moved = partial.lastPathComponent.withCString { from in
            url.lastPathComponent.withCString { to in
                #if canImport(Darwin)
                return renameatx_np(directory, from, directory, to, UInt32(RENAME_EXCL))
                #else
                // Linux RENAME_NOREPLACE (1); no fallback on unsupported FS.
                return strapBudgetRenameNoReplace(directory, from, directory, to, 1)
                #endif
            }
        }
        guard moved == 0 else { throw StorageBudgetFailure.unavailable }
        // Match the existing best-effort directory sync policy, using the
        // same descriptor rather than resolving the parent again.
        _ = fsync(directory)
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

    /// Only for bounded scheduler recovery; unlike the UI's best-effort list,
    /// an unreadable directory is not treated as having no snapshots.
    func scheduleCandidatesNewestFirst() throws -> [URL] {
        try manifestURLs().sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Read the actual decoded date for an unknown recent candidate. Limit
    /// untrusted recovery metadata to the existing portable manifest ceiling;
    /// a larger unknown backup is preserved, not certified by its filename.
    func scheduleIdentity(_ id: String) throws -> SnapshotIdentity {
        try Self.validateID(id)
        let url = snapshotURL(id)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.int64Value > 0,
              size.int64Value <= 32 * 1024 * 1024 else {
            throw Failure(message: "Cannot verify automatic backup manifest metadata.")
        }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var raw = Data()
        while raw.count <= Int(size.int64Value) {
            guard let piece = try input.read(upToCount: min(Self.chunkSize, Int(size.int64Value) + 1 - raw.count)),
                  !piece.isEmpty else { break }
            raw.append(piece)
            if raw.count > Int(size.int64Value) { break }
        }
        guard raw.count == Int(size.int64Value) else {
            throw Failure(message: "Automatic backup manifest changed during verification.")
        }
        return try identity(decode(raw, at: url), raw: raw)
    }

    /// Checks only the exact previously verified manifest bytes, not the
    /// current availability of every chunk. Streaming this small manifest
    /// avoids a full archive read on every scene activation.
    func identityStatus(_ identity: SnapshotIdentity) throws -> IdentityStatus {
        guard identity.valid else { return .changed }
        try Self.validateID(identity.id)
        if identity.version == 2 {
            guard let keys else { throw BackupKeyRequired() }
            guard keys.keyID == identity.keyID else { return .changed }
        } else if requireAuthenticatedManifests { return .changed }
        let url = snapshotURL(identity.id)
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as NSError where Self.isMissing(error) { return .missing }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              size.int64Value == identity.manifestBytes else { return .changed }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while let piece = try input.read(upToCount: Self.chunkSize), !piece.isEmpty {
            guard Int64(piece.count) <= identity.manifestBytes - count else { return .changed }
            hash.update(data: piece)
            count += Int64(piece.count)
        }
        return count == identity.manifestBytes && Self.hex(hash.finalize()) == identity.manifestSHA256
            ? .matches : .changed
    }

    private func identity(_ snapshot: Snapshot, raw: Data) throws -> SnapshotIdentity {
        let result = SnapshotIdentity(id: snapshot.id, version: snapshot.version, createdAt: snapshot.createdAt,
            manifestBytes: Int64(raw.count), manifestSHA256: Self.hex(SHA256.hash(data: raw)),
            keyID: snapshot.version == 2 ? keys?.keyID : nil)
        guard result.valid else { throw Failure(message: "Invalid automatic backup verification identity.") }
        return result
    }

    /// Full repository read-back and its exact identity are one locked
    /// operation. The caller may persist the receipt only after staged
    /// STRAP validation succeeded. Never mint an identity from a filename.
    func verifyAndIdentify(_ id: String, cancelled: () -> Bool = { false }) throws -> SnapshotIdentity {
        try Self.validateID(id)
        return try locked {
            let url = snapshotURL(id)
            // This is a freshly committed private manifest; retain the
            // repository's existing supported manifest sizes.
            let raw = try Data(contentsOf: url)
            let snapshot = try decode(raw, at: url)
            let result = try identity(snapshot, raw: raw)
            try verifyContents(snapshot, cancelled: cancelled)
            guard try identityStatus(result) == .matches else {
                throw Failure(message: "Automatic backup manifest changed during verification.")
            }
            return result
        }
    }

    /// Discards a snapshot that failed post-publication verification.
    func remove(_ id: String) throws {
        try Self.validateID(id)
        try locked { try FileManager.default.removeItem(at: snapshotURL(id)) }
    }

    /// Streams every chunk of a snapshot and checks chunk and file digests.
    func verify(_ id: String, cancelled: () -> Bool = { false }) throws {
        try Self.validateID(id)
        try locked {
            let snapshot = try decode(snapshotURL(id))
            try verifyContents(snapshot, cancelled: cancelled)
        }
    }

    private func verifyContents(_ snapshot: Snapshot, cancelled: () -> Bool) throws {
        for file in snapshot.files { try assemble(file, requireEncrypted: snapshot.version == 2, cancelled: cancelled) { _ in } }
        if cancelled() { throw CancellationError() }
    }

    /// Rebuilds the snapshot's file tree. `destination` must not exist; it
    /// appears only after every file has verified.
    func materialize(_ id: String, to destination: URL, cancelled: () -> Bool = { false }) throws {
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
                    if cancelled() { throw CancellationError() }
                    let target = staging.appendingPathComponent(file.path)
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard fm.createFile(atPath: target.path, contents: nil) else {
                        throw Failure(message: "Cannot create restored file.")
                    }
                    let output = try FileHandle(forWritingTo: target)
                    defer { try? output.close() }
                    try assemble(file, requireEncrypted: snapshot.version == 2, cancelled: cancelled) { try output.write(contentsOf: $0) }
                    try output.synchronize()
                }
                if cancelled() { throw CancellationError() }
                try fm.moveItem(at: staging, to: destination)
            } catch {
                try? fm.removeItem(at: staging)
                throw error
            }
        }
    }

    // MARK: - Retention and cleanup

    /// Removes snapshots older than `cutoff`, always keeping the newest, then
    /// deletes chunks no retained snapshot references.
    ///
    /// Safety: every manifest is decoded (and, if sealed, authenticated) *before*
    /// anything is deleted. A manifest that cannot be read, including an
    /// encrypted one when the key is unavailable, aborts the whole operation, so
    /// a chunk is never removed on the strength of an incomplete live set.
    func prune(olderThan cutoff: Date) throws {
        try locked {
            let fm = FileManager.default
            removePartials()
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
            // Manifests go first: a crash afterwards leaves only orphan chunks,
            // which the next sweep removes. The reverse order could leave a
            // retained manifest pointing at deleted data.
            for url in expired { try fm.removeItem(at: url) }
            try removeOrphans(live: live)
        }
    }

    /// Removes interrupted-write artifacts (`.partial`) and chunks that no
    /// published snapshot references, e.g. from a backup that stopped before its
    /// manifest was published. Aborts untouched if any manifest cannot be read.
    func cleanup() throws {
        try locked {
            removePartials()
            var live = Set<String>()
            for url in try manifestURLs() {
                try autoreleasepool { for file in try decode(url).files { live.formUnion(file.chunks) } }
            }
            try removeOrphans(live: live)
        }
    }

    /// True when any published manifest is a sealed (version 2) manifest.
    func hasEncryptedSnapshots() -> Bool {
        ((try? manifestURLs()) ?? []).contains { (try? Self.header(of: $0)) == 2 }
    }

    private func removeOrphans(live: Set<String>) throws {
        let fm = FileManager.default
        guard let entries = fm.enumerator(at: chunksURL, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        var directories: [URL] = []
        for case let url as URL in entries {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            if values?.isRegularFile != true { directories.append(url); continue }
            let name = url.lastPathComponent
            // Only well-formed chunk files in their own fan-out folder are ours.
            guard Self.isChunkName(name), url.deletingLastPathComponent().lastPathComponent == String(name.prefix(2)),
                  !live.contains(name) else { continue }
            try fm.removeItem(at: url)
        }
        for directory in directories where directory != chunksURL {
            if ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? ["-"]).isEmpty { try? fm.removeItem(at: directory) }
        }
    }

    private static func isChunkName(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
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

    private static func isMissing(_ error: NSError) -> Bool {
        error.domain == NSCocoaErrorDomain
            && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)
    }

    private func manifestURLs() throws -> [URL] {
        // Unknown/denied is not an empty live set, especially for cleanup.
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: snapshotsURL.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw Failure(message: "Cannot read backup snapshot directory.")
            }
        } catch let error as NSError where Self.isMissing(error) { return [] }
        return try FileManager.default.contentsOfDirectory(at: snapshotsURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
    }

    private struct Header: Decodable { let version: Int }

    private static func header(of url: URL) throws -> Int {
        try JSONDecoder().decode(Header.self, from: Data(contentsOf: url)).version
    }

    private func decode(_ url: URL) throws -> Snapshot {
        try decode(Data(contentsOf: url), at: url)
    }

    private func decode(_ raw: Data, at url: URL) throws -> Snapshot {
        let snapshot: Snapshot
        let version = try JSONDecoder().decode(Header.self, from: raw).version
        switch version {
        case 1:
            guard !requireAuthenticatedManifests else {
                throw Failure(message: "Unauthenticated backup manifest refused.")
            }
            snapshot = try JSONDecoder().decode(Snapshot.self, from: raw)
        case 2:
            let envelope = try JSONDecoder().decode(BackupCrypto.SealedManifest.self, from: raw)
            guard envelope.version == 2, envelope.id + ".json" == url.lastPathComponent else {
                throw Failure(message: "Unsupported backup snapshot.")
            }
            guard let keys else { throw BackupKeyRequired() }
            snapshot = try JSONDecoder().decode(Snapshot.self, from: BackupCrypto.openManifest(envelope, keys: keys))
            guard snapshot.id == envelope.id else { throw Failure(message: "Backup manifest does not match its identity.") }
        default:
            throw Failure(message: "Unsupported backup snapshot.")
        }
        guard snapshot.version == version, snapshot.id + ".json" == url.lastPathComponent,
              Self.isSafe(snapshot.id), !snapshot.id.contains("/"),
              Set(snapshot.files.map(\.path)).count == snapshot.files.count,
              snapshot.files.allSatisfy({ Self.isSafe($0.path) && $0.bytes >= 0
                  && $0.chunks.allSatisfy(Self.isChunkName) }) else {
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

    /// Legacy record body: one codec byte (0 raw, 1 zlib) followed by the payload.
    private static func pack(_ data: Data, level: Int32 = 1) -> Data {
        let clampedLevel = max(1, min(9, level))
        var length = compressBound(uLong(data.count))
        var packed = [UInt8](repeating: 0, count: Int(length) + 1)
        let status = data.withUnsafeBytes { source in
            packed.withUnsafeMutableBufferPointer { target in
                compress2(target.baseAddress! + 1, &length,
                          source.bindMemory(to: UInt8.self).baseAddress!, uLong(data.count), clampedLevel)
            }
        }
        if status == Z_OK, Int(length) < data.count {
            packed[0] = 1
            return Data(packed[0...Int(length)])
        }
        return Data([0]) + data
    }

    private static func unpack(_ body: Data) throws -> Data {
        let damaged = Failure(message: "Backup data is missing or damaged.")
        guard body.count > 1, body.count <= chunkSize + 1 else { throw damaged }
        let payload = Data(body.dropFirst())
        switch body[body.startIndex] {
        case 0:
            return payload
        case 1:
            var length = uLongf(chunkSize)
            var output = [UInt8](repeating: 0, count: chunkSize)
            let status = payload.withUnsafeBytes { source in
                uncompress(&output, &length, source.bindMemory(to: UInt8.self).baseAddress!, uLong(payload.count))
            }
            guard status == Z_OK else { throw damaged }
            return Data(output[0..<Int(length)])
        default:
            throw damaged
        }
    }

    /// Verifies a plaintext chunk record (codec 0 raw or 1 zlib) in memory
    /// against its SHA-256 content-addressed name without touching disk.
    static func verifyPlainChunkRecord(_ record: Data, expectedName: String) throws {
        let damaged = Failure(message: "Backup data is missing or damaged.")
        guard isChunkName(expectedName),
              record.count > 1, record.count <= chunkSize + 1,
              record[record.startIndex] == 0 || record[record.startIndex] == 1 else {
            throw damaged
        }
        let data = try unpack(record)
        guard hex(SHA256.hash(data: data)) == expectedName else { throw damaged }
    }

    /// Compresses, then (when keys are set) encrypts with a fresh random nonce.
    private func store(_ data: Data, name: String, budget: Int64) throws -> Int64 {
        var record = Self.pack(data, level: compressionLevel)
        if let keys { record = try BackupCrypto.sealChunk(record, name: name, keys: keys) }
        guard Int64(record.count) <= budget else { throw Self.noSpace }
        try publish(record, to: chunkURL(name))
        return Int64(record.count)
    }

    /// Reads and verifies one chunk. Plain chunks must hash to their name;
    /// encrypted ones must authenticate and match their keyed name.
    private func load(_ name: String, requireEncrypted: Bool = false) throws -> Data {
        let damaged = Failure(message: "Backup data is missing or damaged.")
        guard Self.isChunkName(name) else { throw damaged }
        let input = try FileHandle(forReadingFrom: chunkURL(name))
        defer { try? input.close() }
        let record = try input.read(upToCount: BackupCrypto.maxEncryptedRecord + 1) ?? Data()
        guard record.count > 1, record.count <= BackupCrypto.maxEncryptedRecord else { throw damaged }
        switch record[record.startIndex] {
        case BackupCrypto.encryptedCodec:
            guard let keys else { throw BackupKeyRequired() }
            let data: Data
            do { data = try Self.unpack(BackupCrypto.openChunk(record, name: name, keys: keys)) }
            catch { throw damaged }
            guard BackupCrypto.chunkName(data, keys: keys) == name else { throw damaged }
            return data
        case 0, 1:
            // A sealed snapshot never accepts an unencrypted substitute.
            guard !requireEncrypted else { throw damaged }
            let data = try Self.unpack(record)
            guard Self.hex(SHA256.hash(data: data)) == name else { throw damaged }
            return data
        default:
            throw damaged
        }
    }

    private func assemble(_ file: FileEntry, requireEncrypted: Bool, cancelled: () -> Bool, write: (Data) throws -> Void) throws {
        var hash = SHA256()
        var bytes: Int64 = 0
        for name in file.chunks {
            if cancelled() { throw CancellationError() }
            try autoreleasepool {
                let data = try load(name, requireEncrypted: requireEncrypted)
                guard bytes <= file.bytes, Int64(data.count) <= file.bytes - bytes else {
                    throw Failure(message: "Backup exceeds declared logical file size.")
                }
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

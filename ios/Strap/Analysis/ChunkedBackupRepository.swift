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
    struct SnapshotIdentity: Codable, Equatable, Sendable {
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

    #if DEBUG
    // Deny-only test seam. Actual descriptor identity determines the pinned
    // parent boundary; no test value can manufacture a node or grant access.
    var denyReceiptScratchAscentAboveParentForTesting = false
    // Deny-only: never substitutes a successful protection observation.
    var denyDatedCopyProtectionForTesting = false
    var denyDatedFileProtectionForTesting = false
    // Dated output-only denial: the actual source capability must still
    // qualify. Never supplies or fabricates a successful protection result.
    var denyDatedArchiveProtectionForTesting = false
    var denyDatedArchiveFileProtectionForTesting = false
    var denyDatedArchiveMemoryForTesting = false
    // Synthetic derived archive fault only, after actual file rename.
    // Cannot affect a source capture/receipt or grant any proof.
    var alterDatedArchiveAfterRenameForTesting = false
    #endif
    private var denyReceiptScratchParentAscent: Bool {
        #if DEBUG
        return denyReceiptScratchAscentAboveParentForTesting
        #else
        return false
        #endif
    }

    private var denyDatedCopyProtection: Bool {
        #if DEBUG
        return denyDatedCopyProtectionForTesting
        #else
        return false
        #endif
    }

    private var denyDatedFileProtection: Bool {
        #if DEBUG
        return denyDatedFileProtectionForTesting
        #else
        return false
        #endif
    }

    private var denyDatedArchiveProtection:Bool {
        #if DEBUG
        return denyDatedArchiveProtectionForTesting
        #else
        return false
        #endif
    }
    private var denyDatedArchiveFileProtection:Bool {
        #if DEBUG
        return denyDatedArchiveFileProtectionForTesting
        #else
        return false
        #endif
    }

    private var alterDatedArchiveAfterRename:Bool {
        #if DEBUG
        return alterDatedArchiveAfterRenameForTesting
        #else
        return false
        #endif
    }

    private func requireDatedArchiveMemory()throws {
        #if DEBUG
        if denyDatedArchiveMemoryForTesting {
            // Deny-only, not a synthetic grant on a low-memory device.
            try PersistenceDiagnostics.requireMemoryHeadroom(0)
        }
        #endif
        try PersistenceDiagnostics.requireMemoryHeadroom(PersistenceDiagnostics.availableMemoryBytes())
    }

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

    /// Trusted cancellation state for the indivisible final read-back. Reads
    /// are plain locked Boolean loads, never caller-provided callbacks.
    final class ReceiptProofCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }

    /// Explicit prior receipt authority, not a request to restore or certify
    /// current capture ownership. Only an existing app-private scratch parent
    /// is supported. No source, provider, receipt, or production caller writes.
    /// Reserve one exclusive fd-relative scratch directory; callback-visible
    /// work ends before independently verifying and publishing its exact bytes.
    func materializeVerifiedReceipt(_ expected: SnapshotIdentity, to destination: URL,
                                    cancellation: ReceiptProofCancellation? = nil,
                                    cancelled: () -> Bool = { false }) throws {
        guard expected.valid, expected.manifestBytes <= 32 * 1024 * 1024,
              destination.isFileURL else { throw Self.receiptEvidenceFailure }
        try Self.validateID(expected.id)
        let trustedCancelled = { cancellation?.isCancelled == true }
        func stagingCancelled() -> Bool { trustedCancelled() || cancelled() }
        if stagingCancelled() { throw CancellationError() }
        try withExistingReceiptReadLock {
            // Acquire/pin parent and source directory BEFORE any admission
            // callback; reserve/copy only through the resulting descriptors.
            let scratch = try ReceiptScratch(destination: destination, repository: root,
                denyAboveParentForTesting: denyReceiptScratchParentAscent)
            let snapshot = try readReceiptBoundManifest(expected, cancelled: stagingCancelled)
            try Self.validateReceiptProofPaths(snapshot)
            try scratch.checkParentAndDestination()
            var total: Int64 = 0
            for file in snapshot.files {
                guard file.bytes >= 0, file.bytes <= Int64.max - total else { throw Self.receiptEvidenceFailure }
                total += file.bytes
            }
            guard let free = availableBytes(destination.deletingLastPathComponent()), reserveBytes >= 0,
                  free >= reserveBytes, free - reserveBytes >= total else { throw Self.noSpace }
            // availableBytes may invoke arbitrary test/client code. Recheck
            // the actual opened parent and source root BEFORE any mkdir/write.
            try scratch.checkParentAndDestination()
            defer { scratch.cleanupOwnedFailure() }
            try scratch.reserve()
            var identityFailure: Error?
            // Each potentially arbitrary staging poll is followed by identity
            // checks, never followed by a write redirected via a new pathname.
            func checkedStagingPoll() -> Bool {
                if stagingCancelled() { return true }
                do { try scratch.checkWhileStaging() }
                catch { identityFailure = error; return true }
                return false
            }
            do {
                for file in snapshot.files {
                    if checkedStagingPoll() { throw CancellationError() }
                    let output = try scratch.createFile(file.path)
                    defer { try? output.close() }
                    try assemble(file, requireEncrypted: snapshot.version == 2,
                        cancelled: checkedStagingPoll, strictReceiptSource: true) { data in
                        try output.write(contentsOf: data)
                    }
                    try output.synchronize()
                    try output.close()
                }
                // This is the LAST arbitrary caller poll. An injection here is
                // examined by final read-back, not after it.
                if checkedStagingPoll() { throw CancellationError() }
            } catch { throw identityFailure ?? error }
            try scratch.checkWhileStaging()
            _ = try readReceiptBoundManifest(expected, cancelled: trustedCancelled)
            let verified = try scratch.verifyPrivateCopy(snapshot, cancelled: trustedCancelled)
            _ = try readReceiptBoundManifest(expected, cancelled: trustedCancelled)
            // No caller callbacks from read-back through exclusive publication.
            if trustedCancelled() { throw CancellationError() }
            try scratch.publishVerified(snapshot: snapshot, verified: verified, cancelled: trustedCancelled)
        }
    }

    enum DatedCopyFailure: LocalizedError, Equatable {
        case invalidContext, protectionUnavailable, scopeUnavailable, insufficientSpace
        var errorDescription: String? {
            switch self {
            case .invalidContext: return "The recorded dated backup context is unavailable or changed."
            case .protectionUnavailable: return "Private dated copy protection could not be established. No dated copy was authorized."
            case .scopeUnavailable: return "The private dated copy scope changed or could not be closed."
            case .insufficientSpace: return "Not enough free storage for the private dated inspection. Existing data is unchanged."
            }
        }
    }

    // Never a runtime feature flag. The ordinary entry points always use
    // native metadata; the second case does not exist in device/release code.
    private enum DatedProtectionAuthority {
        case native
        #if DEBUG && targetEnvironment(simulator)
        case synthetic(SyntheticDatedFixtureScope)
        #endif

        func requireContext(support:URL,repository:URL)throws {
            switch self {
            case .native:return
            #if DEBUG && targetEnvironment(simulator)
            case let .synthetic(scope):try scope.requireScratchContext(support:support,repository:repository)
            #endif
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    /// A deliberately disposable, simulator-only filesystem capability. It
    /// owns a newly created fixture tree, not any caller-supplied root, and
    /// can model metadata observations for one synchronous test operation.
    /// It is NOT native Complete protection or backup-exclusion evidence.
    final class SyntheticDatedFixtureScope {
        private struct Identity: Hashable {
            let device:UInt64,inode:UInt64
            init(_ value:stat) {
                device=UInt64(truncatingIfNeeded:value.st_dev)
                inode=UInt64(truncatingIfNeeded:value.st_ino)
            }
            init(device:UInt64,inode:UInt64) {self.device=device;self.inode=inode}
        }
        private struct ModelNode:Hashable {let scopeID:String;let identity:Identity;let directory:Bool}
        let rootURL:URL,supportURL:URL,documentsURL:URL,repositoryURL:URL
        private let parentFD:Int32,rootFD:Int32,supportFD:Int32,documentsFD:Int32,dailyFD:Int32,repositoryFD:Int32
        private let rootID:Identity,supportID:Identity,documentsID:Identity,dailyID:Identity,repositoryID:Identity
        private let owner=pthread_self()
        private var started=false,active=false
        private var modeled=Set<ModelNode>()

        /// There is no configurable root, resume, path adoption or defaults
        /// access here. Every directory is exclusive and pinned before the
        /// test creates any synthetic source data.
        init()throws {
            let parent=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
            let p=open(parent.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
            guard p>=0 else {throw DatedCopyFailure.scopeUnavailable}
            var opened=[p],complete=false
            defer {if !complete {for fd in opened.reversed(){close(fd)}}}
            let name="strap-synthetic-dated-"+UUID().uuidString
            let (r,ri)=try Self.reserve(p,name);opened.append(r)
            let (s,si)=try Self.reserve(r,"support");opened.append(s)
            let (d,di)=try Self.reserve(r,"documents");opened.append(d)
            let (b,bi)=try Self.reserve(s,"daily-backups");opened.append(b)
            let (q,qi)=try Self.reserve(b,"repository");opened.append(q)
            let root=parent.appendingPathComponent(name,isDirectory:true)
            let support=root.appendingPathComponent("support",isDirectory:true)
            rootURL=root;supportURL=support
            documentsURL=root.appendingPathComponent("documents",isDirectory:true)
            repositoryURL=support.appendingPathComponent("daily-backups/repository",isDirectory:true)
            parentFD=p;rootFD=r;supportFD=s;documentsFD=d;dailyFD=b;repositoryFD=q
            rootID=ri;supportID=si;documentsID=di;dailyID=bi;repositoryID=qi
            // All properties and ownership are initialized before the check.
            // Deinit closes descriptors if this initial proof fails.
            complete=true
            try requireContext()
        }
        deinit {for fd in [repositoryFD,dailyFD,documentsFD,supportFD,rootFD,parentFD]{close(fd)}}

        private static func privateNode(_ value:stat,directory:Bool)->Bool {
            (value.st_mode & mode_t(S_IFMT))==mode_t(directory ? S_IFDIR:S_IFREG)
                && (value.st_mode & mode_t(0o777))==mode_t(directory ? 0o700:0o600)
                && value.st_uid==geteuid() && (directory || value.st_nlink==1)
        }
        private static func requireEmptyDirectory(_ fd:Int32)throws {
            // Separate open directory description, not dup/readdir on the
            // owned creator's shared offset.
            let enumerationFD=openat(fd,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
            guard enumerationFD>=0 else {throw DatedCopyFailure.scopeUnavailable}
            guard let stream=fdopendir(enumerationFD) else {close(enumerationFD);throw DatedCopyFailure.scopeUnavailable}
            defer {closedir(stream)}
            while true {
                errno=0
                guard let entry=readdir(stream) else {
                    guard errno==0 else {throw DatedCopyFailure.scopeUnavailable}
                    return
                }
                let name=withUnsafeBytes(of:&entry.pointee.d_name){Data($0.prefix(while:{$0 != 0}))}
                guard name==Data(".".utf8) || name==Data("..".utf8)
                else {throw DatedCopyFailure.scopeUnavailable}
            }
        }
        private static func reserve(_ parent:Int32,_ name:String)throws->(Int32,Identity) {
            guard name.withCString({mkdirat(parent,$0,mode_t(0o700))})==0
            else {throw DatedCopyFailure.scopeUnavailable}
            let fd=name.withCString{openat(parent,$0,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)}
            guard fd>=0 else {throw DatedCopyFailure.scopeUnavailable}
            var held=stat(),entry=stat()
            guard fstat(fd,&held)==0,privateNode(held,directory:true),
                  name.withCString({fstatat(parent,$0,&entry,AT_SYMLINK_NOFOLLOW)})==0,
                  privateNode(entry,directory:true),Identity(held)==Identity(entry) else {
                close(fd);throw DatedCopyFailure.scopeUnavailable
            }
            do {try requireEmptyDirectory(fd)}
            catch {close(fd);throw error}
            return (fd,Identity(held))
        }
        private static func match(_ parent:Int32,_ name:String,_ heldFD:Int32,_ expected:Identity,
                                  _ url:URL)throws {
            var held=stat(),entry=stat(),path=stat()
            guard fstat(heldFD,&held)==0,privateNode(held,directory:true),Identity(held)==expected,
                  name.withCString({fstatat(parent,$0,&entry,AT_SYMLINK_NOFOLLOW)})==0,
                  privateNode(entry,directory:true),Identity(entry)==expected,
                  lstat(url.path,&path)==0,privateNode(path,directory:true),Identity(path)==expected
            else {throw DatedCopyFailure.scopeUnavailable}
        }
        private func requireContext()throws {
            guard pthread_equal(owner,pthread_self()) != 0 else {throw DatedCopyFailure.scopeUnavailable}
            try Self.match(parentFD,rootURL.lastPathComponent,rootFD,rootID,rootURL)
            try Self.match(rootFD,"support",supportFD,supportID,supportURL)
            try Self.match(rootFD,"documents",documentsFD,documentsID,documentsURL)
            try Self.match(supportFD,"daily-backups",dailyFD,dailyID,repositoryURL.deletingLastPathComponent())
            try Self.match(dailyFD,"repository",repositoryFD,repositoryID,repositoryURL)
        }
        fileprivate func begin(repository:URL)throws {
            try requireContext()
            guard !started,!active,repository.standardizedFileURL.path==repositoryURL.path
            else {throw DatedCopyFailure.invalidContext}
            started=true;active=true
        }
        fileprivate func end(){active=false}
        fileprivate func requireScratchContext(support:URL,repository:URL)throws {
            try requireContext()
            guard active,support.standardizedFileURL.path==supportURL.path,
                  repository.standardizedFileURL.path==repositoryURL.path
            else {throw DatedCopyFailure.invalidContext}
        }
        /// Resolve only a real exact scratch descendant through the fixture's
        /// retained support FD. A lexical prefix is just a component filter.
        /// No symlink/real app path/other repository can qualify.
        private func observe(_ url:URL,expected:Identity,directory:Bool,creating:Bool)throws {
            try requireContext()
            guard active,url.isFileURL else {throw DatedCopyFailure.scopeUnavailable}
            let parts=url.standardizedFileURL.pathComponents,base=supportURL.pathComponents
            guard parts.count>base.count,parts.prefix(base.count).elementsEqual(base)
            else {throw DatedCopyFailure.scopeUnavailable}
            let relative=Array(parts.dropFirst(base.count)),first=relative[0]
            let prefix=".dated-receipt-scope-",suffix=".partial"
            let isCopy:Bool
            if first.hasPrefix(prefix),first.hasSuffix(suffix) {
                isCopy=UUID(uuidString:String(first.dropFirst(prefix.count).dropLast(suffix.count))) != nil
            } else {isCopy=false}
            guard isCopy || first=="dated-prior-export-pending-v1.partial"
                || (!creating && first=="dated-prior-export-pending-v1"),
                relative.count<=130,
                relative.allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/")})
            else {throw DatedCopyFailure.scopeUnavailable}
            var fd=dup(supportFD)
            guard fd>=0 else {throw DatedCopyFailure.scopeUnavailable}
            defer {close(fd)}
            for (index,name) in relative.enumerated() {
                let isDirectory=index<relative.count-1 || directory
                let next=name.withCString{openat(fd,$0,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|(isDirectory ? O_DIRECTORY:0))}
                guard next>=0 else {throw DatedCopyFailure.scopeUnavailable}
                close(fd);fd=next
                var observed=stat()
                guard fstat(fd,&observed)==0,Self.privateNode(observed,directory:isDirectory)
                else {throw DatedCopyFailure.scopeUnavailable}
            }
            var observed=stat(),path=stat()
            guard fstat(fd,&observed)==0,Identity(observed)==expected,
                  lstat(url.path,&path)==0,Self.privateNode(path,directory:directory),Identity(path)==expected
            else {throw DatedCopyFailure.scopeUnavailable}
            try requireContext()
        }
        fileprivate func modelCreator(_ url:URL,fd:Int32,scopeID:String,device:UInt64,inode:UInt64,directory:Bool)throws {
            try requireContext()
            guard active else {throw DatedCopyFailure.scopeUnavailable}
            let identity=Identity(device:device,inode:inode)
            var original=stat()
            guard fstat(fd,&original)==0,Self.privateNode(original,directory:directory),
                  Identity(original)==identity,directory || original.st_size==0
            else {throw DatedCopyFailure.scopeUnavailable}
            if directory {try Self.requireEmptyDirectory(fd)}
            try observe(url,expected:identity,directory:directory,creating:true)
            // Enrollment is only from the existing exclusive original creator
            // FD, never from an arbitrary path or a successful test boolean.
            guard modeled.insert(.init(scopeID:scopeID,identity:identity,directory:directory)).inserted
            else {throw DatedCopyFailure.scopeUnavailable}
        }
        fileprivate func verifyModeled(_ url:URL,scopeID:String,device:UInt64,inode:UInt64,directory:Bool)throws {
            try requireContext()
            guard active else {throw DatedCopyFailure.scopeUnavailable}
            let identity=Identity(device:device,inode:inode)
            guard modeled.contains(.init(scopeID:scopeID,identity:identity,directory:directory))
            else {throw DatedCopyFailure.protectionUnavailable}
            try observe(url,expected:identity,directory:directory,creating:false)
        }
        /// Disposable tests may remove only their exact generated root after
        /// SQLite readers and the synchronous operation have closed. Unknown
        /// substitutions are retained. No broad prefix cleanup.
        func dispose()throws {
            try requireContext()
            guard !active else {throw DatedCopyFailure.scopeUnavailable}
            try FileManager.default.removeItem(at:rootURL)
        }
    }

    /// Deliberately distinct results that cannot be supplied to the real
    /// dated artifact/Files/freshness route.
    struct SyntheticDatedCopyResult<Value:Sendable> {let observed:Value}
    struct SyntheticDatedArchiveResult {
        let archiveURL:URL
        let capturedAt:Date
        let sourceVerifiedAt:Date
        let archiveBytes:UInt64
        let sha256:String
    }
    #endif

    /// Synchronous, read-only source-copy view. References share one revoked
    /// lifetime; no URL, file descriptor, writable handle, or cleanup authority
    /// is exposed. A retained reference cannot read after the scoped callback.
    /// This is not Sendable and is additionally bound to its creator thread.
    final class DatedReceiptCopyLease {
        fileprivate typealias Reader = (String, (Data) throws -> Void) throws -> Void
        private let owner=pthread_self()
        private let entries: [FileEntry]
        private var reader: Reader?
        private var reading=false
        private var failed=false

        fileprivate init(entries: [FileEntry],reader: @escaping Reader) {
            self.entries=entries;self.reader=reader
        }

        private func requireOwner() throws {
            guard pthread_equal(owner,pthread_self()) != 0 else { throw DatedCopyFailure.scopeUnavailable }
        }

        func fileEntries() throws -> [FileEntry] {
            try requireOwner()
            guard reader != nil,!failed,!reading else {
                failed=true
                throw DatedCopyFailure.scopeUnavailable
            }
            return entries
        }

        /// Stream an exact verified file from its held scope, not a path
        /// acquired after the consumer callback. Memory is one chunk.
        func forEachVerifiedChunk(_ path: String,consume: (Data) throws -> Void) throws {
            try requireOwner()
            guard let reader,!reading,!failed else {
                failed=true
                throw DatedCopyFailure.scopeUnavailable
            }
            reading=true
            defer { reading=false }
            do {
                try withoutActuallyEscaping(consume) { body in
                    try reader(path) { bytes in
                        guard !self.failed else { throw DatedCopyFailure.scopeUnavailable }
                        try body(bytes)
                        guard !self.failed else { throw DatedCopyFailure.scopeUnavailable }
                    }
                }
            } catch {
                failed=true
                throw error
            }
        }

        fileprivate func finishConsumer() throws {
            try requireOwner()
            let usable=reader != nil && !reading && !failed
            reader=nil
            guard usable else { throw DatedCopyFailure.scopeUnavailable }
        }

        fileprivate func revoke() {
            // Only the synchronous creator calls this on scope exit.
            reader=nil
        }
    }

    /// Adapter for existing private SQLite/plist validators: the only
    /// overridden getter is our final internal locked-token observation.
    /// It never calls caller-provided Progress or any arbitrary code.
    private final class DatedTokenProgress:Progress,@unchecked Sendable {
        private let token:ReceiptProofCancellation
        init(_ token:ReceiptProofCancellation) {
            self.token=token
            super.init(parent:nil,userInfo:nil)
        }
        override var isCancelled:Bool {token.isCancelled}
    }

    /// Bounded Phase B1 source-copy lease only. No published copy or package.
    /// The receipt, source lock, actual descriptor identities, protection,
    /// complete file bytes and owned cleanup must all remain qualified.
    /// The production actor supplies the exact recorded receipt and key;
    /// currentReceipt is sampled only before the final no-callback proof.
    func withDatedReceiptCopy<Value: Sendable>(_ receipt: DailyLocalBackup.VerifiedReceipt,
        support: URL, cancellation: ReceiptProofCancellation, progress: Progress?,
        validateDatedSource:Bool=false,
        currentReceipt: () -> DailyLocalBackup.VerifiedReceipt?,
        consume: (DatedReceiptCopyLease) throws -> Value) throws -> Value {
        try withDatedReceiptCopyEngine(receipt,support:support,cancellation:cancellation,progress:progress,
            validateDatedSource:validateDatedSource,protection:.native,currentReceipt:currentReceipt,consume:consume)
    }

    #if DEBUG && targetEnvironment(simulator)
    func testWithSyntheticDatedReceiptCopy<Value:Sendable>(_ receipt:DailyLocalBackup.VerifiedReceipt,
        scope:SyntheticDatedFixtureScope,cancellation:ReceiptProofCancellation,progress:Progress?,
        validateDatedSource:Bool=false,currentReceipt:()->DailyLocalBackup.VerifiedReceipt?,
        consume:(DatedReceiptCopyLease)throws->Value)throws->SyntheticDatedCopyResult<Value> {
        try scope.begin(repository:root);defer {scope.end()}
        let result=try withDatedReceiptCopyEngine(receipt,support:scope.supportURL,cancellation:cancellation,
            progress:progress,validateDatedSource:validateDatedSource,protection:.synthetic(scope),
            currentReceipt:currentReceipt,consume:consume)
        return .init(observed:result)
    }
    #endif

    private func withDatedReceiptCopyEngine<Value:Sendable>(_ receipt:DailyLocalBackup.VerifiedReceipt,
        support:URL,cancellation:ReceiptProofCancellation,progress:Progress?,validateDatedSource:Bool,
        protection:DatedProtectionAuthority,currentReceipt:()->DailyLocalBackup.VerifiedReceipt?,
        consume:(DatedReceiptCopyLease)throws->Value)throws->Value {
        let expected=receipt.identity
        guard receipt.valid,expected.manifestBytes<=32*1024*1024,support.isFileURL,
              root.standardizedFileURL.path==support.appendingPathComponent("daily-backups/repository",
                isDirectory:true).standardizedFileURL.path,
              currentReceipt()==receipt else { throw DatedCopyFailure.invalidContext }
        try Self.validateID(expected.id)
        // Foundation Progress.isCancelled is an overridable external
        // observation. Only the locked token is terminal proof authority.
        // A production caller must bridge UI cancellation into this token.
        let trustedStopped={ cancellation.isCancelled }
        let observedStopped={
            if cancellation.isCancelled {return true}
            if progress?.isCancelled==true {cancellation.cancel()}
            return cancellation.isCancelled
        }
        if observedStopped(){throw CancellationError()}
        try protection.requireContext(support:support,repository:root)
        let destination=support.appendingPathComponent(".dated-receipt-scope-"+UUID().uuidString,isDirectory:true)
        return try withExistingReceiptReadLock {
            let scratch=try ReceiptScratch(destination:destination,repository:root,
                denyAboveParentForTesting:denyReceiptScratchParentAscent,
                protectDatedPlaintext:true,denyDatedProtectionForTesting:denyDatedCopyProtection,
                denyDatedFileProtectionForTesting:denyDatedFileProtection,datedProtection:protection)
            if validateDatedSource {try requireDatedArchiveMemory()}
            let snapshot=try readReceiptBoundManifest(expected,cancelled:observedStopped)
            // Bound the cumulative ancestor expansion before allocating the
            // existing normalized directory map. Source metadata only; no
            // plaintext reservation has yet been made.
            try Self.validateDatedPathBudget(snapshot,cancelled:observedStopped)
            try Self.validateReceiptProofPaths(snapshot,cancelled:observedStopped)
            // Explicit known full-backup roles. No packaging or transport.
            var hasManifest=false,hasHistory=false,hasPreferences=false
            let cap=Int64(StrapBackup.manualZIPMaxExpandedBytes)
            var total:Int64=0
            for file in snapshot.files {
                if observedStopped(){throw CancellationError()}
                guard file.path=="manifest.json" || StrapBackup.allowedPath(file.path),
                      file.bytes>=0,file.bytes<=cap-total,
                      file.sha256.utf8.count==64,
                      file.sha256.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}),
                      Int64(file.chunks.count)==file.bytes/Int64(Self.chunkSize)
                        + (file.bytes%Int64(Self.chunkSize)==0 ? 0:1)
                else { throw DatedCopyFailure.invalidContext }
                total+=file.bytes
                hasManifest = hasManifest || (file.path=="manifest.json" && file.bytes>0 && file.bytes<=32*1024*1024)
                hasHistory = hasHistory || (file.path=="history.sqlite" && file.bytes>=512)
                hasPreferences = hasPreferences || (file.path=="persisted-records.plist" && file.bytes>0)
            }
            guard hasManifest,hasHistory,hasPreferences else {throw DatedCopyFailure.invalidContext}
            func requireCapacity(remaining:Int64) throws {
                if validateDatedSource {try requireDatedArchiveMemory()}
                guard remaining>=0,reserveBytes>=0,
                      let free=availableBytes(support),free>=reserveBytes,
                      free-reserveBytes>=remaining else { throw DatedCopyFailure.insufficientSpace }
                if validateDatedSource {try requireDatedArchiveMemory()}
            }
            try requireCapacity(remaining:total)
            if observedStopped(){throw CancellationError()}
            try scratch.checkParentAndDestination()
            defer { scratch.cleanupOwnedFailure() }
            try scratch.reserve()
            var written:Int64=0,lastCapacity:Int64 = -16*1024*1024
            // Count files plus an upper bound on directories each can create,
            // including zero-byte entries. A single bounded path can account
            // for at most 128 entries between capacity checks.
            var entriesSinceCapacity=0
            var identityFailure:Error?
            func checkedPoll()->Bool {
                if observedStopped(){return true}
                do { try scratch.checkWhileStaging() }
                catch { identityFailure=error;return true }
                return false
            }
            do {
                for file in snapshot.files {
                    if checkedPoll(){throw CancellationError()}
                    let entryWork=file.path.split(separator:"/").count
                    if entriesSinceCapacity+entryWork>64 {
                        try requireCapacity(remaining:total-written)
                        if checkedPoll(){throw CancellationError()}
                        lastCapacity=written;entriesSinceCapacity=0
                    }
                    entriesSinceCapacity+=entryWork
                    let output=try scratch.createFile(file.path)
                    defer { try? output.close() }
                    try assemble(file,requireEncrypted:snapshot.version==2,cancelled:checkedPoll,
                        strictReceiptSource:true){ bytes in
                        if written-lastCapacity>=16*1024*1024 {
                            try requireCapacity(remaining:total-written)
                            if checkedPoll(){throw CancellationError()}
                            try scratch.requireDatedFileProtection(file.path)
                            lastCapacity=written;entriesSinceCapacity=0
                        }
                        if observedStopped(){throw CancellationError()}
                        try scratch.writeDatedFile(bytes,path:file.path,output:output)
                        written+=Int64(bytes.count)
                    }
                    // Seal the original output descriptor before closing it,
                    // never acquire the initial stamp from a later path.
                    try scratch.sealDatedFile(file.path,output:output,bytes:file.bytes)
                    try output.close()
                    try scratch.requireDatedFileProtection(file.path)
                }
                try requireCapacity(remaining:0)
                if checkedPoll(){throw CancellationError()}
            } catch { throw identityFailure ?? error }
            // Sample all external cancellation/receipt observations before
            // establishing the first exact copy proof and consumer entry.
            if observedStopped(){throw CancellationError()}
            guard written==total,currentReceipt()==receipt else {throw DatedCopyFailure.invalidContext}
            if trustedStopped(){throw CancellationError()}
            let before=try scratch.verifyPrivateCopy(snapshot,cancelled:trustedStopped)
            if validateDatedSource {
                try requireDatedArchiveMemory()
                try scratch.validateDatedWholeSource(snapshot,receipt:receipt,token:cancellation)
                try requireDatedArchiveMemory()
                // Existing path-based read-only validators may not introduce
                // a sidecar or change/re-enroll any original source-copy node.
                guard try scratch.verifyPrivateCopy(snapshot,cancelled:trustedStopped)==before
                else {throw DatedCopyFailure.scopeUnavailable}
            }
            _=try readReceiptBoundManifest(expected,cancelled:trustedStopped)
            let observed=try scratch.datedCopyObservation(snapshot,stamps:before,cancelled:trustedStopped)
            guard var lifetime=DatedExportIdentityContract.CopyLease(receipt:receipt,verifiedCopy:observed),
                  lifetime.enterConsumer(observed:observed,currentReceipt:receipt,cancelled:trustedStopped())
            else {throw DatedCopyFailure.scopeUnavailable}
            let lease=DatedReceiptCopyLease(entries:snapshot.files){ path,body in
                try scratch.consumeDatedVerifiedFile(path,snapshot:snapshot,stamps:before,
                    cancelled:observedStopped,consume:body)
            }
            defer { lease.revoke() }
            let value=try consume(lease)
            try lease.finishConsumer()
            // Last potentially arbitrary capacity, Progress and receipt
            // observations. Everything after these uses ONLY the locked
            // cancellation token, original descriptor/stamp proof and
            // actual receipt-bound source. No overridable getter after
            // full recheck, cleanup or final source manifest observation.
            try requireCapacity(remaining:0)
            if observedStopped(){throw CancellationError()}
            guard currentReceipt()==receipt else {throw DatedCopyFailure.invalidContext}
            if trustedStopped(){throw CancellationError()}
            try scratch.checkWhileStaging()
            let after=try scratch.verifyPrivateCopy(snapshot,cancelled:trustedStopped)
            guard before==after else {throw DatedCopyFailure.scopeUnavailable}
            _=try readReceiptBoundManifest(expected,cancelled:trustedStopped)
            let final=try scratch.datedCopyObservation(snapshot,stamps:after,cancelled:trustedStopped)
            guard lifetime.recheckAfterConsumer(observed:final,currentReceipt:receipt,cancelled:trustedStopped())
            else {throw DatedCopyFailure.scopeUnavailable}
            try scratch.removeOwnedInspectionFiles()
            _=try readReceiptBoundManifest(expected,cancelled:trustedStopped)
            if trustedStopped(){throw CancellationError()}
            guard lifetime.acceptCleanupObservation(support:observed.support,reservation:.absent,
                destination:.absent,currentReceipt:receipt,cancelled:trustedStopped())
            else {throw DatedCopyFailure.scopeUnavailable}
            return value
        }
    }

    // MARK: - Disconnected dated local archive backend (B2b)

    /// Dated private artifact, not a current backup receipt or restore
    /// authority. External provider/UI handoff remains deliberately absent.
    struct PreparedDatedArchive:Sendable {
        let operationID:UUID
        let archiveURL:URL
        let capturedAt:Date
        let sourceVerifiedAt:Date
        let archiveBytes:UInt64
        let sha256:String
        // Exact final descriptor observation for the separate local dated
        // preparation receipt. Never current freshness or deletion authority.
        let pendingReceipt:DatedArchiveHandoff.Receipt
    }

    private typealias DatedArchiveOrigin=DatedArchiveHandoff.Origin

    // The modeled metadata branch can prove archive logic, but must never
    // make a native handoff receipt, even as a temporary engine value.
    private enum DatedArchiveVerifiedObservation {
        case native(DatedExportIdentityContract.ArchiveObservation,DatedArchiveHandoff.Receipt)
        #if DEBUG && targetEnvironment(simulator)
        case synthetic(DatedExportIdentityContract.ArchiveObservation)
        #endif

        var archive:DatedExportIdentityContract.ArchiveObservation {
            switch self {
            case let .native(archive,_):return archive
            #if DEBUG && targetEnvironment(simulator)
            case let .synthetic(archive):return archive
            #endif
            }
        }
    }

    private enum DatedArchiveEngineResult {
        case native(PreparedDatedArchive)
        #if DEBUG && targetEnvironment(simulator)
        case synthetic(SyntheticDatedArchiveResult)
        #endif
    }

    private struct DatedArchivePlan {
        let sourceEntries:[FileEntry]
        let metadata:Data
        let zip:DatedPortableZIP32.Plan
    }

    /// B1's regular descriptor reads may use shorter slices than the store's
    /// exact segment boundaries. Reassemble deterministically with one
    /// bounded segment buffer and verify each whole logical file.
    private static func forEachDatedSegment(_ lease:DatedReceiptCopyLease,entry:FileEntry,
        token:ReceiptProofCancellation,consume:(Data)throws->Void)throws {
        var segment=Data(),hash=SHA256(),total:Int64=0
        segment.reserveCapacity(chunkSize)
        try lease.forEachVerifiedChunk(entry.path){ bytes in
            if token.isCancelled {throw CancellationError()}
            guard total<=entry.bytes,Int64(bytes.count)<=entry.bytes-total
            else {throw DatedCopyFailure.invalidContext}
            total+=Int64(bytes.count);hash.update(data:bytes)
            var offset=0
            while offset<bytes.count {
                if token.isCancelled {throw CancellationError()}
                let length=min(chunkSize-segment.count,bytes.count-offset)
                let lower=bytes.startIndex+offset
                segment.append(bytes.subdata(in:lower..<(lower+length)))
                offset+=length
                if segment.count==chunkSize {
                    try consume(segment);segment.removeAll(keepingCapacity:true)
                }
            }
        }
        if !segment.isEmpty {try consume(segment)}
        guard total==entry.bytes,hex(hash.finalize())==entry.sha256
        else {throw DatedCopyFailure.invalidContext}
        if token.isCancelled {throw CancellationError()}
    }

    /// First sequential pass. No chunk payload cache or derived repository.
    /// The second pass also compares literal repeated encoded bytes against
    /// the original earlier emitted archive member, not hash-only dedupe.
    private static func planDatedArchive(_ lease:DatedReceiptCopyLease,receipt:DailyLocalBackup.VerifiedReceipt,
        operationID:UUID,cancellation:DatedPortableZIP32.Cancellation,checkMemory:()throws->Void)throws->DatedArchivePlan {
        try checkMemory()
        let source=try lease.fileEntries()
        let maxMetadata=Int64(PortableChunkedBackup.maximumManifestBytes)
        var boundedMetadata:Int64=1024,referenceCount=0
        var files=[FileEntry](),members=[DatedPortableZIP32.Member](),unique=[String:DatedPortableZIP32.Member]()
        var segmentWork=0
        for (fileIndex,entry) in source.enumerated() {
            try cancellation.check()
            if fileIndex%64==0 {try checkMemory()}
            let segments=entry.bytes/Int64(chunkSize)+(entry.bytes%Int64(chunkSize)==0 ? 0:1)
            guard let count=Int(exactly:segments),count<=200_000-referenceCount else {throw DatedCopyFailure.invalidContext}
            // Conservative upper bound BEFORE retaining/encoding the
            // marker: fixed fields/JSON escapes and every SHA reference.
            let estimate=Int64(512)+Int64(entry.path.utf8.count)*6+Int64(count)*70
            guard estimate<=maxMetadata-boundedMetadata else {throw DatedCopyFailure.invalidContext}
            boundedMetadata+=estimate;referenceCount+=count
            var names=[String]();names.reserveCapacity(count)
            try forEachDatedSegment(lease,entry:entry,token:cancellation.token){ data in
                segmentWork+=1
                if segmentWork%64==0 {try checkMemory()}
                let name=hex(SHA256.hash(data:data))
                let encoded=try encodeDatedPortableRecord(data)
                let member=try DatedPortableZIP32.describeChunk(named:name,encoded:encoded,cancellation:cancellation)
                if let prior=unique[name] {
                    guard prior==member else {throw DatedCopyFailure.invalidContext}
                } else {
                    guard members.count<PortableChunkedBackup.maximumPhysicalEntries-1
                    else {throw DatedCopyFailure.invalidContext}
                    unique[name]=member;members.append(member)
                }
                names.append(name)
            }
            guard names.count==count else {throw DatedCopyFailure.invalidContext}
            files.append(.init(path:entry.path,bytes:entry.bytes,sha256:entry.sha256,chunks:names))
        }
        let snapshot=Snapshot(version:1,id:"dated-"+operationID.uuidString,
            createdAt:receipt.innerCreatedAt,files:files)
        try checkMemory()
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let metadata=try encoder.encode(snapshot)
        try checkMemory()
        let zip=try DatedPortableZIP32.makePlan(metadata:metadata,chunks:members,cancellation:cancellation)
        try checkMemory()
        return .init(sourceEntries:source,metadata:metadata,zip:zip)
    }

    /// Second sequential pass. One logical file read, one segment at a time;
    /// unique records are emitted in first-occurrence order. Repeated
    /// records compare literal encoded bytes on the already-held output FD.
    private static func emitDatedArchive(_ source:DatedReceiptCopyLease,plan:DatedArchivePlan,
        token:ReceiptProofCancellation,checkMemory:()throws->Void,next:DatedPortableZIP32.NextMember,
        append:DatedPortableZIP32.AppendMember,compare:DatedPortableZIP32.CompareMember)throws {
        try checkMemory()
        guard try next()==PortableChunkedBackup.marker else {throw DatedCopyFailure.invalidContext}
        try append(PortableChunkedBackup.marker,plan.metadata)
        var emitted=Set<String>(),segmentWork=0
        guard plan.sourceEntries.count==plan.zip.snapshot.files.count else {throw DatedCopyFailure.invalidContext}
        for (fileIndex,pair) in zip(plan.sourceEntries,plan.zip.snapshot.files).enumerated() {
            if fileIndex%64==0 {try checkMemory()}
            let (entry,planned)=pair
            guard entry.path==planned.path,entry.bytes==planned.bytes,entry.sha256==planned.sha256
            else {throw DatedCopyFailure.invalidContext}
            var index=0
            try forEachDatedSegment(source,entry:entry,token:token){ data in
                segmentWork+=1
                if segmentWork%64==0 {try checkMemory()}
                let name=hex(SHA256.hash(data:data))
                guard index<planned.chunks.count,planned.chunks[index]==name else {throw DatedCopyFailure.invalidContext}
                index+=1
                let encoded=try encodeDatedPortableRecord(data)
                let path="chunks/"+String(name.prefix(2))+"/"+name
                if emitted.insert(name).inserted {
                    guard try next()==path else {throw DatedCopyFailure.invalidContext}
                    try append(path,encoded)
                } else {
                    try compare(path,encoded)
                }
            }
            guard index==planned.chunks.count else {throw DatedCopyFailure.invalidContext}
        }
        guard try next()==nil else {throw DatedCopyFailure.invalidContext}
    }

    /// One dated-only, one-shot private archive preparation. The outer
    /// repository read lock stays held across source-copy cleanup and final
    /// output proof. A prior pending root/reservation is never adopted,
    /// overwritten, resumed, discarded or cleaned by this operation.
    func prepareDatedPriorArchive(_ receipt:DailyLocalBackup.VerifiedReceipt,support:URL,
        cancellation:ReceiptProofCancellation,progress:Progress?,
        currentReceipt:()->DailyLocalBackup.VerifiedReceipt?)throws->PreparedDatedArchive {
        let result=try prepareDatedPriorArchiveEngine(receipt,support:support,cancellation:cancellation,
            progress:progress,protection:.native,currentReceipt:currentReceipt)
        switch result {
        case let .native(prepared):return prepared
        #if DEBUG && targetEnvironment(simulator)
        case .synthetic:throw DatedCopyFailure.scopeUnavailable
        #endif
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    func testPrepareSyntheticDatedArchive(_ receipt:DailyLocalBackup.VerifiedReceipt,
        scope:SyntheticDatedFixtureScope,cancellation:ReceiptProofCancellation,progress:Progress?,
        currentReceipt:()->DailyLocalBackup.VerifiedReceipt?)throws->SyntheticDatedArchiveResult {
        try scope.begin(repository:root);defer {scope.end()}
        let result=try prepareDatedPriorArchiveEngine(receipt,support:scope.supportURL,cancellation:cancellation,
            progress:progress,protection:.synthetic(scope),currentReceipt:currentReceipt)
        guard case let .synthetic(prepared)=result else {throw DatedCopyFailure.scopeUnavailable}
        return prepared
    }
    #endif

    private func prepareDatedPriorArchiveEngine(_ receipt:DailyLocalBackup.VerifiedReceipt,support:URL,
        cancellation:ReceiptProofCancellation,progress:Progress?,protection:DatedProtectionAuthority,
        currentReceipt:()->DailyLocalBackup.VerifiedReceipt?)throws->DatedArchiveEngineResult {
        guard receipt.valid,reserveBytes>=0,currentReceipt()==receipt else {throw DatedCopyFailure.invalidContext}
        if cancellation.isCancelled {throw CancellationError()}
        try requireDatedArchiveMemory()
        try protection.requireContext(support:support,repository:root)
        let operationID=UUID()
        let destination=support.appendingPathComponent("dated-prior-export-pending-v1",isDirectory:true)
        let output=try ReceiptScratch(destination:destination,repository:root,
            denyAboveParentForTesting:denyReceiptScratchParentAscent,protectDatedPlaintext:true,
            denyDatedProtectionForTesting:denyDatedCopyProtection || denyDatedArchiveProtection,
            denyDatedFileProtectionForTesting:denyDatedFileProtection || denyDatedArchiveFileProtection,
            datedProtection:protection)
        try output.checkParentAndDestination()
        var creator:FileHandle?,portableID:String?,innerManifestSHA:String?
        defer {output.cleanupOwnedFailure();try? creator?.close()}
        let reserve=max(reserveBytes,Self.defaultReserveBytes)
        let excessReserve=reserve-Self.defaultReserveBytes
        let archiveCapacity:()->Int64?={
            guard let free=self.availableBytes(support),free>=excessReserve else {return nil}
            return free-excessReserve
        }
        let zipCancellation=DatedPortableZIP32.Cancellation(cancellation,progress:progress)
        return try withExistingReceiptReadLock { () throws -> DatedArchiveEngineResult in
            // B1 owns the source copy and all-file/private structural proof.
            // Its shared nested read lock is released only back into this
            // still-held outer shared lock. No live capture gate is bypassed.
            let proof=try withDatedReceiptCopyEngine(receipt,support:support,cancellation:cancellation,
                progress:progress,validateDatedSource:true,protection:protection,currentReceipt:currentReceipt){ source in
                let plan=try Self.planDatedArchive(source,receipt:receipt,operationID:operationID,cancellation:zipCancellation,
                    checkMemory:{try requireDatedArchiveMemory()})
                guard let manifest=plan.sourceEntries.first(where:{$0.path=="manifest.json"}),
                      let free=archiveCapacity(),free>=Self.defaultReserveBytes,
                      plan.zip.physicalBytes<=UInt64(free-Self.defaultReserveBytes)
                else {throw DatedCopyFailure.insufficientSpace}
                try zipCancellation.check()
                try requireDatedArchiveMemory()
                try output.checkParentAndDestination()
                try output.reserve()
                let owned=try output.createDatedArchiveCreator()
                creator=owned.handle;portableID=plan.zip.snapshot.id;innerManifestSHA=manifest.sha256
                let archive=try DatedPortableZIP32.buildAndVerifySequential(plan.zip,parentFD:owned.parentFD,
                    creator:owned.handle,expectedCreator:owned.stamp,cancellation:zipCancellation,
                    availableBytes:archiveCapacity,checkMemory:true,
                    willWrite:{try output.requireDatedArchiveWrite(owned.handle,stamp:$0)},
                    didWrite:{try output.trackDatedArchiveWrite(owned.handle,before:$0,after:$1)},
                    produce:{next,append,compare in
                        try Self.emitDatedArchive(source,plan:plan,token:cancellation,
                            checkMemory:{try requireDatedArchiveMemory()},next:next,append:append,compare:compare)
                    })
                try output.sealDatedArchiveCreator(owned.handle,proof:archive)
                return archive
            }
            // The source consumer is revoked and its exact original protected
            // scratch is fully removed. Only the separately retained output's
            // original creator FD and reservation remain.
            guard let creator,let portableID,let innerManifestSHA else {throw DatedCopyFailure.scopeUnavailable}
            try requireDatedArchiveMemory()
            let origin=DatedArchiveOrigin(version:1,operationID:operationID,sourceReceipt:receipt,
                portableSnapshotID:portableID,innerManifestSHA256:innerManifestSHA,
                archiveBytes:proof.archiveBytes,archiveSHA256:proof.sha256)
            let originEncoder=JSONEncoder();originEncoder.outputFormatting=[.sortedKeys]
            let originBytes=try originEncoder.encode(origin)
            guard originBytes.count>0,originBytes.count<=16*1024,
                  let free=archiveCapacity(),free>=Self.defaultReserveBytes,
                  Int64(originBytes.count)<=free-Self.defaultReserveBytes
            else {throw DatedCopyFailure.insufficientSpace}
            // Last arbitrary capacity, Progress and recorded-receipt
            // observations precede both final source and output proofs.
            if progress?.isCancelled==true {cancellation.cancel()}
            if cancellation.isCancelled {throw CancellationError()}
            guard currentReceipt()==receipt else {throw DatedCopyFailure.invalidContext}
            try protection.requireContext(support:support,repository:root)
            _=try readReceiptBoundManifest(receipt.identity,cancelled:{cancellation.isCancelled})
            if cancellation.isCancelled {throw CancellationError()}
            let renamed=try output.renameDatedArchive(creator,proof:proof,operationID:operationID,
                receipt:receipt,token:cancellation,alterAfterRenameForTesting:alterDatedArchiveAfterRename)
            var boundary=renamed.boundary
            try output.writeDatedOrigin(originBytes)
            try output.publishDatedArchive(proof:proof,originBytes:originBytes,token:cancellation)
            // The directory is now exclusively published in the private
            // dated-only pending root. If anything fails, do not delete or
            // bless an uncertain final artifact. Recheck the source and
            // original output FD after publication, never reopen a path.
            _=try readReceiptBoundManifest(receipt.identity,cancelled:{cancellation.isCancelled})
            let observed=try output.verifyPublishedDatedArchive(creator,proof:proof,stamp:renamed.stamp,
                origin:origin,originBytes:originBytes,token:cancellation)
            guard boundary.finishAfterCallbacks(observed.archive,currentReceipt:receipt,cancelled:cancellation.isCancelled) != nil
            else {throw DatedCopyFailure.scopeUnavailable}
            let archiveURL=destination.appendingPathComponent("archive.zip")
            switch observed {
            case let .native(_,pendingReceipt):
                guard case .native=protection else {throw DatedCopyFailure.scopeUnavailable}
                return .native(PreparedDatedArchive(operationID:operationID,archiveURL:archiveURL,
                    capturedAt:receipt.capturedAt,sourceVerifiedAt:receipt.verifiedAt,
                    archiveBytes:proof.archiveBytes,sha256:proof.sha256,pendingReceipt:pendingReceipt))
            #if DEBUG && targetEnvironment(simulator)
            case .synthetic:
                guard case .synthetic=protection else {throw DatedCopyFailure.scopeUnavailable}
                return .synthetic(SyntheticDatedArchiveResult(archiveURL:archiveURL,capturedAt:receipt.capturedAt,
                    sourceVerifiedAt:receipt.verifiedAt,archiveBytes:proof.archiveBytes,sha256:proof.sha256))
            #endif
            }
        }
    }

    /// Narrow explicitly requested prior evidence, not a restore or current
    /// full backup validation. No published output, only privately staged
    /// history.sqlite and streamed selected raw. Unrelated chunks not read.
    enum PriorCaptureEvidenceFailure: LocalizedError, Equatable {
        case unavailable, insufficientSpace
        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "Prior backup recovery evidence is unavailable or changed. Original data and backups are unchanged."
            case .insufficientSpace:
                return "Not enough free storage to check the prior history copy. Original data and backups are unchanged."
            }
        }
    }
    /// Fixed, redacted observation of the stage where this read stopped.
    /// A stage is not a root-cause verdict or authorization to repair.
    enum PriorEvidenceStage: String, CaseIterable, Equatable, Sendable {
        case receiptOrContext, repositoryUnavailable, keyOrEnvelope
        case outerManifest, selectedCaptureAbsent, innerManifestOrFileMap
        case scratchIO, scratchPin, scratchContainment, scratchDestination, scratchReservation, scratchCleanup
        case selectedFileReadOrIO, priorDatabase, priorRow
        case priorRecheck, unspecified

        var explanation: String {
            switch self {
            case .receiptOrContext:
                return "The recorded receipt or local inspection context could not be validated."
            case .repositoryUnavailable:
                return "The prior local repository could not be accessed or was busy."
            case .keyOrEnvelope:
                return "Existing local backup encryption evidence or its key could not be opened."
            case .outerManifest:
                return "The recorded prior snapshot manifest could not be read or matched to its receipt."
            case .selectedCaptureAbsent:
                return "The selected capture is not listed in the recorded prior snapshot."
            case .innerManifestOrFileMap:
                return "The prior snapshot's inner manifest or required file entries could not be verified."
            case .scratchIO:
                return "The temporary private inspection could not be prepared or cleaned up."
            case .scratchPin:
                return "The private inspection directory or repository could not be opened or re-identified."
            case .scratchContainment:
                return "The private inspection directory could not be proved safely outside the backup repository."
            case .scratchDestination:
                return "The temporary private inspection name could not be confirmed unused."
            case .scratchReservation:
                return "The private inspection directory could not be reserved or its ownership confirmed."
            case .scratchCleanup:
                return "Removal of the operation-owned temporary inspection could not be confirmed. No unowned cleanup was authorized."
            case .selectedFileReadOrIO:
                return "The selected prior history or capture data could not be read, verified, or staged. Storage or I/O may be involved."
            case .priorDatabase:
                return "The selected prior history database, schema, or metadata journal could not be verified."
            case .priorRow:
                return "The selected prior capture row is missing or does not establish the required completed ownership and byte checkpoint."
            case .priorRecheck:
                return "The prior receipt, manifest or staged evidence could not be rechecked."
            case .unspecified:
                return "The specific stage could not be determined."
            }
        }
    }

    struct PriorEvidenceDiagnostic: LocalizedError, Equatable, Sendable {
        let stage: PriorEvidenceStage
        var errorDescription: String? { stage.explanation }
    }

    static func priorEvidenceFailure(_ stage: PriorEvidenceStage, includeRedactedStage: Bool) -> Error {
        if includeRedactedStage { return PriorEvidenceDiagnostic(stage: stage) }
        return PriorCaptureEvidenceFailure.unavailable
    }

    /// Only a selected archived observation; no assertion of current live
    /// capture ownership, current whole-snapshot availability or restore.
    struct PriorCaptureEvidence: Sendable {
        let receipt: SnapshotIdentity
        let innerCreatedAt: Date
        let archived: HistoryDatabase.CaptureInventoryEntry
        let rawBytes: Int64
        let rawSHA256: String
        let stagedDatabaseBytes: Int64
    }
    /// Lower-level repository helper. The production entry is
    /// DailyLocalBackup.inspectRecordedPriorCaptureEvidence, which selects
    /// the existing persisted verified receipt. This method never mints one.
    func inspectPriorCaptureEvidence(_ receipt:DailyLocalBackup.VerifiedReceipt,
                                     captureName:String, scratchDestination:URL,
                                     cancellation:ReceiptProofCancellation?=nil,
                                     includeRedactedStage:Bool=false,
                                     cancelled:()->Bool={false})throws->PriorCaptureEvidence {
        var stage = PriorEvidenceStage.receiptOrContext
        do {
            return try inspectPriorCaptureEvidenceBound(receipt,captureName:captureName,
                scratchDestination:scratchDestination,cancellation:cancellation,cancelled:cancelled,
                reportPriorStages:includeRedactedStage,stage:&stage)
        } catch is CancellationError { throw CancellationError() }
        catch let detail as PriorEvidenceDiagnostic {
            throw Self.priorEvidenceFailure(detail.stage,includeRedactedStage:includeRedactedStage)
        }
        catch let failure as PriorCaptureEvidenceFailure {
            if failure == .insufficientSpace { throw failure }
            throw Self.priorEvidenceFailure(stage,includeRedactedStage:includeRedactedStage)
        }
        catch { throw Self.priorEvidenceFailure(stage,includeRedactedStage:includeRedactedStage) }
    }
    private func inspectPriorCaptureEvidenceBound(_ receipt:DailyLocalBackup.VerifiedReceipt,
                                      captureName:String,scratchDestination:URL,
                                      cancellation:ReceiptProofCancellation?,
                                      cancelled:()->Bool,reportPriorStages:Bool,
                                      stage:inout PriorEvidenceStage)throws->PriorCaptureEvidence {
        let expected=receipt.identity
        guard receipt.valid,expected.manifestBytes<=32*1024*1024,
              scratchDestination.isFileURL,
              captureName.range(of:"^capture-[0-9]{8}-[0-9]{6}-[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}\\.(jsonl|strapcap)$",options:.regularExpression)==captureName.startIndex..<captureName.endIndex else {throw Self.receiptEvidenceFailure}
        let trusted={cancellation?.isCancelled==true}
        func stop()->Bool {trusted() || cancelled()}
        if stop(){throw CancellationError()}
        stage = .repositoryUnavailable
        return try withExistingReceiptReadLock {
            stage = .scratchIO
            let scratch=try ReceiptScratch(destination:scratchDestination,repository:root,
                reportPriorStages:reportPriorStages,denyAboveParentForTesting:denyReceiptScratchParentAscent)
            stage = .outerManifest
            let snapshot=try readReceiptBoundManifest(expected,cancelled:stop)
            stage = .innerManifestOrFileMap
            guard snapshot.files.count<=100_000 else {throw Self.receiptEvidenceFailure}
            try Self.validateReceiptProofPaths(snapshot)
            // Existing full verification receipt is the history of full validation,
            // not a claim of present-day unrelated chunks. Require current map exact.
            var outer:[String:FileEntry]=[:]
            for entry in snapshot.files {
                guard entry.path.utf8.allSatisfy({(33...126).contains($0)}),
                      entry.sha256.utf8.count==64,
                      entry.sha256.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}),
                      entry.bytes>=0,
                      Int64(entry.chunks.count)==entry.bytes/Int64(Self.chunkSize)+(entry.bytes%Int64(Self.chunkSize)==0 ? 0:1),
                      outer.updateValue(entry,forKey:entry.path)==nil else {throw Self.receiptEvidenceFailure}
            }
            let path="captures/"+captureName
            guard let mf=outer["manifest.json"],mf.bytes>0,mf.bytes<=4*1024*1024,
                  let database=outer["history.sqlite"],database.bytes>=512 else {throw Self.receiptEvidenceFailure}
            stage = .selectedCaptureAbsent
            guard let raw=outer[path] else {throw Self.receiptEvidenceFailure}
            stage = .innerManifestOrFileMap
            guard raw.bytes>0 else {throw Self.receiptEvidenceFailure}
            var innerBytes=Data()
            try assemble(mf, requireEncrypted:snapshot.version==2,cancelled:stop,strictReceiptSource:true){innerBytes.append($0)}
            let decoder=JSONDecoder();decoder.dateDecodingStrategy = .iso8601
            let inner=try decoder.decode(PersistenceDiagnostics.Manifest.self,from:innerBytes)
            guard inner.formatVersion==1,inner.purpose=="strap-backup",inner.scopedDiagnostic==nil,
                  let summary=inner.database,summary.rows>=0,
                  inner.createdAt==receipt.innerCreatedAt,inner.files.count<=100_000 else {throw Self.receiptEvidenceFailure}
            // The live SQLite files are size-only observations, not copied
            // bytes or materialized proof. Older manifests may carry a digest
            // for these observations instead of the current typed marker.
            let observedLiveSQLitePaths = Set(["strap-history-v18.sqlite", BandMetricsStorage.filename]
                .flatMap { name in ["", "-wal", "-shm"].map { "source-inventory/" + name + $0 } })
            var seen=Set<String>()
            for item in inner.files {
                if stop(){throw CancellationError()}
                guard item.path.utf8.allSatisfy({(33...126).contains($0)}),Self.isSafe(item.path),
                      item.bytes>=0,seen.insert(item.path).inserted else {throw Self.receiptEvidenceFailure}
                // This is exact repository publication map used by DailyLocalBackup.
                // Preserve legacy digest-shaped observations. The current
                // marker is accepted only on the producer's exact six paths
                // and only when it does not identify an outer materialized file.
                if item.path.hasPrefix("source-inventory/") {
                    guard outer[item.path] == nil,
                          item.sha256.utf8.count == 64 ||
                          (observedLiveSQLitePaths.contains(item.path) &&
                           item.sha256 == PersistenceDiagnostics.unreadLiveFileDigest)
                    else { throw Self.receiptEvidenceFailure }
                    continue
                }
                guard item.sha256.utf8.count==64, StrapBackup.allowedPath(item.path), let e=outer[item.path],
                      let itemBytes=Int64(exactly:item.bytes), e.bytes==itemBytes,e.sha256==item.sha256 else {throw Self.receiptEvidenceFailure}
            }
            let materializedNames=Set(seen.filter{!$0.hasPrefix("source-inventory/")}).union(["manifest.json"])
            guard materializedNames==Set(outer.keys),seen.contains("history.sqlite"),seen.contains(path) else {throw Self.receiptEvidenceFailure}
            // Check only DB size with reserve. The selected capture is read but never staged.
            stage = .scratchIO
            try scratch.checkParentAndDestination()
            guard let free=availableBytes(scratchDestination.deletingLastPathComponent()),reserveBytes>=0,
                  free>=reserveBytes,free-reserveBytes>=database.bytes else {throw PriorCaptureEvidenceFailure.insufficientSpace}
            try scratch.checkParentAndDestination()
            defer {scratch.cleanupOwnedFailure()}
            try scratch.reserve()
            let partial=Snapshot(version:snapshot.version,id:snapshot.id,createdAt:snapshot.createdAt,files:[database])
            var error:Error?
            func checkedPoll()->Bool {
                if stop(){return true}
                do {try scratch.checkWhileStaging()}catch let e {error=e;return true}
                return false
            }
            do {
                stage = .selectedFileReadOrIO
                let output=try scratch.createFile(database.path)
                defer {try? output.close()}
                var written: Int64 = 0, lastCapacityCheck: Int64 = 0
                try assemble(database,requireEncrypted:snapshot.version==2,cancelled:checkedPoll,strictReceiptSource:true){ data in
                    if written==0 || written-lastCapacityCheck>=16*1024*1024 {
                        guard let free=availableBytes(scratchDestination.deletingLastPathComponent()),
                              free>=reserveBytes,free-reserveBytes>=database.bytes-written else {
                            throw PriorCaptureEvidenceFailure.insufficientSpace
                        }
                        // Capacity callback can be arbitrary only in staging.
                        try scratch.checkWhileStaging()
                        lastCapacityCheck=written
                    }
                    try output.write(contentsOf:data)
                    written+=Int64(data.count)
                }
                try output.synchronize();try output.close()
                // Actual selected raw is streamed to a hash sink; no copy/storage of raw.
                try assemble(raw,requireEncrypted:snapshot.version==2,cancelled:checkedPoll,strictReceiptSource:true){_ in}
                // Recheck the reserve before final verification. No further
                // allocation or arbitrary capacity callback after this.
                guard let free=availableBytes(scratchDestination.deletingLastPathComponent()),
                      free>=reserveBytes else { throw PriorCaptureEvidenceFailure.insufficientSpace }
                if checkedPoll(){throw CancellationError()}
            }catch let e{throw error ?? e}
            // Last arbitrary callback ran above. Receipt and staged exact hash/identity
            // verified again; actual SQLite structure and exact row read in owned scratch.
            stage = .priorRecheck
            try scratch.checkWhileStaging()
            _=try readReceiptBoundManifest(expected,cancelled:trusted)
            let before=try scratch.verifyPrivateCopy(partial,cancelled:trusted)
            let dbPath=try scratch.verifiedInspectionFilePath("history.sqlite")
            stage = .priorDatabase
            try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(dbPath,shouldCancel:trusted)
            if trusted() { throw CancellationError() }
            let observedRow=try HistoryDatabase.readVerifiedPriorCaptureRow(dbPath,filename:captureName,shouldCancel:trusted)
            stage = .priorRow
            guard let row=observedRow else { throw Self.receiptEvidenceFailure }
            if trusted() { throw CancellationError() }
            guard Data(row.filename.utf8)==Data(captureName.utf8),let source=row.source,
                  HistoryDatabase.isValidCaptureSource(source),
                  ["explicit_runtime","verified_registry"].contains(row.sourceConfidence),
                  row.status=="completed",row.v18Complete,row.revisionComplete,row.lastError==nil,
                  row.rejectedRecords==0,row.failedTransactions==0,row.unattributedRecords==0,row.conflictingPayloads==0,
                  row.fileSize==raw.bytes,row.retainedBytes==raw.bytes,row.byteOffset==raw.bytes,
                  row.decodedOffset==raw.bytes,row.committedOffset==raw.bytes,
                  row.prefixBytes==raw.bytes,row.prefixSha256==raw.sha256 else {throw Self.receiptEvidenceFailure}
            stage = .priorRecheck
            let after=try scratch.verifyPrivateCopy(partial,cancelled:trusted)
            guard before==after else {throw Self.receiptEvidenceFailure}
            // Re-stream exact selected raw after SQLite read; receipt still exact.
            try assemble(raw,requireEncrypted:snapshot.version==2,cancelled:trusted,strictReceiptSource:true){_ in}
            _=try readReceiptBoundManifest(expected,cancelled:trusted)
            try scratch.checkWhileStaging()
            if trusted(){throw CancellationError()}
            // Deliberately no publication. Defer only removes operation-owned scratch.
            // Explicit successful cleanup required before returning proof.
            stage = .scratchIO
            try scratch.removeOwnedInspectionFiles()
            if trusted(){throw CancellationError()}
            return PriorCaptureEvidence(receipt:expected,innerCreatedAt:inner.createdAt,archived:row,
                rawBytes:raw.bytes,rawSHA256:raw.sha256,stagedDatabaseBytes:database.bytes)
        }
    }
    /// Recheck only the exact prior manifest while it is cooperatively locked.
    /// This does not assert every chunk remains available or authorize restore.
    func requirePriorEvidenceManifest(_ receipt: DailyLocalBackup.VerifiedReceipt,
        cancellation: ReceiptProofCancellation) throws {
        guard receipt.valid,receipt.identity.manifestBytes<=32*1024*1024 else { throw Self.receiptEvidenceFailure }
        if cancellation.isCancelled { throw CancellationError() }
        try withExistingReceiptReadLock {
            let snapshot=try readReceiptBoundManifest(receipt.identity,cancelled:{cancellation.isCancelled})
            try Self.validateReceiptProofPaths(snapshot)
            if cancellation.isCancelled { throw CancellationError() }
        }
    }
    private static var receiptEvidenceFailure: Failure {
        Failure(message: "The prior automatic backup proof is unavailable or changed. Existing data is unchanged.")
    }

    private func withExistingReceiptReadLock<T>(_ body: () throws -> T) throws -> T {
        let lockURL = root.appendingPathComponent(".lock")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: lockURL.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { throw Self.receiptEvidenceFailure }
        let descriptor = open(lockURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw Self.receiptEvidenceFailure }
        defer { close(descriptor) }
        var information = stat()
        guard fstat(descriptor, &information) == 0,
              (information.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { throw Self.receiptEvidenceFailure }
        guard flock(descriptor, LOCK_SH | LOCK_NB) == 0 else {
            throw Failure(message: "Another backup operation is running.")
        }
        return try body()
    }

    private func readReceiptBoundManifest(_ expected: SnapshotIdentity,
                                          cancelled: () -> Bool) throws -> Snapshot {
        let url = snapshotURL(expected.id)
        guard (try FileManager.default.attributesOfItem(atPath: snapshotsURL.path)[.type]) as? FileAttributeType == .typeDirectory else {
            throw Self.receiptEvidenceFailure
        }
        let input = try Self.receiptRegularInput(url, expectedBytes: expected.manifestBytes)
        defer { try? input.close() }
        var raw = Data()
        while true {
            if cancelled() { throw CancellationError() }
            let remaining = expected.manifestBytes - Int64(raw.count)
            guard let piece = try input.read(upToCount: Int(min(Int64(Self.chunkSize), remaining + 1))),
                  !piece.isEmpty else { break }
            guard Int64(piece.count) <= remaining else { throw Self.receiptEvidenceFailure }
            raw.append(piece)
        }
        // Reject substituted bytes before decoding them or accessing chunks.
        guard Int64(raw.count) == expected.manifestBytes,
              Self.hex(SHA256.hash(data: raw)) == expected.manifestSHA256 else { throw Self.receiptEvidenceFailure }
        let snapshot = try decode(raw, at: url)
        guard try identity(snapshot, raw: raw) == expected else { throw Self.receiptEvidenceFailure }
        return snapshot
    }

    // Only the new receipt-bound copy uses these strict descriptor reads. A
    // FIFO or symbolic link must not redirect evidence reads to another file.
    private static func receiptRegularInput(_ url: URL, expectedBytes: Int64? = nil) throws -> FileHandle {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw receiptEvidenceFailure }
        var information = stat()
        guard fstat(descriptor, &information) == 0,
              (information.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              expectedBytes == nil || Int64(information.st_size) == expectedBytes else {
            close(descriptor)
            throw receiptEvidenceFailure
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// Refuse path aliases/parent-file clashes independent of host case/Unicode
    /// behavior before making a private proof copy.
    /// Upper bounds include repeated ancestor visits, not just unique paths.
    /// Compute each bounded prefix's exact normalized UTF-8 size before the
    /// existing validator can expand its dictionary. No I/O, no proof grant.
    static func validateDatedPathBudget(_ snapshot: Snapshot,cancelled: () -> Bool) throws {
        guard snapshot.files.count<=100_000 else {throw DatedCopyFailure.invalidContext}
        let maximumBytes=32*1024*1024,maximumAncestors=200_000
        var expandedBytes=0,ancestorVisits=0
        func account(_ path:String) throws {
            if cancelled(){throw CancellationError()}
            let bytes=path.utf8.count
            let normalized=path.precomposedStringWithCanonicalMapping.lowercased().utf8.count
            guard bytes<=maximumBytes-expandedBytes,
                  normalized<=maximumBytes-expandedBytes-bytes else {throw DatedCopyFailure.invalidContext}
            expandedBytes+=bytes+normalized
        }
        for file in snapshot.files {
            if cancelled(){throw CancellationError()}
            guard file.path.utf8.count<=4096 else {throw DatedCopyFailure.invalidContext}
            let parts=file.path.split(separator:"/")
            guard !parts.isEmpty,parts.count<=128 else {throw DatedCopyFailure.invalidContext}
            try account(file.path)
            for count in 1..<parts.count {
                guard ancestorVisits<maximumAncestors else {throw DatedCopyFailure.invalidContext}
                ancestorVisits+=1
                try account(parts.prefix(count).joined(separator:"/"))
            }
        }
    }

    private static func validateReceiptProofPaths(_ snapshot: Snapshot,cancelled: () -> Bool = {false}) throws {
        var normalized=[String]()
        for file in snapshot.files {
            if cancelled(){throw CancellationError()}
            normalized.append(file.path.precomposedStringWithCanonicalMapping.lowercased())
        }
        let all = Set(normalized)
        guard all.count == normalized.count else { throw receiptEvidenceFailure }
        var directories: [String: String] = [:]
        for file in snapshot.files {
            if cancelled(){throw CancellationError()}
            guard file.path.utf8.elementsEqual(file.path.precomposedStringWithCanonicalMapping.utf8),
                  !file.path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw receiptEvidenceFailure
            }
            let parts = file.path.split(separator: "/")
            guard parts.count <= 128, file.path.utf8.count <= 4096 else { throw receiptEvidenceFailure }
            for count in 1..<parts.count {
                if cancelled(){throw CancellationError()}
                let original = parts.prefix(count).joined(separator: "/")
                let normalized = original.precomposedStringWithCanonicalMapping.lowercased()
                guard !all.contains(normalized), directories[normalized] == nil || directories[normalized] == original else {
                    throw receiptEvidenceFailure
                }
                directories[normalized] = original
            }
        }
    }

    /// Exclusive private proof scratch. Parent, repository root, and scratch
    /// directory identities are pinned by descriptors. Relative operations
    /// cannot be redirected by swapping the caller's pathname. This is not a
    /// provider security scope or a live capture/source lease.
    private final class ReceiptScratch {
        struct Node: Equatable {
            let device: UInt64, inode: UInt64
            init(_ s: stat) {
                device = UInt64(truncatingIfNeeded: s.st_dev); inode = UInt64(truncatingIfNeeded: s.st_ino)
            }
        }
        struct FileStamp: Equatable {
            let node: Node
            let bytes: Int64, modifiedSeconds: Int64, modifiedNanos: Int64, changeSeconds: Int64, changeNanos: Int64
            init?(_ s: stat) {
                guard (s.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), s.st_nlink == 1,
                      let bytes = Int64(exactly: s.st_size), bytes >= 0 else { return nil }
                self.node = Node(s); self.bytes = bytes
                #if canImport(Darwin)
                modifiedSeconds = Int64(s.st_mtimespec.tv_sec); modifiedNanos = Int64(s.st_mtimespec.tv_nsec)
                changeSeconds = Int64(s.st_ctimespec.tv_sec); changeNanos = Int64(s.st_ctimespec.tv_nsec)
                #else
                modifiedSeconds = Int64(s.st_mtim.tv_sec); modifiedNanos = Int64(s.st_mtim.tv_nsec)
                changeSeconds = Int64(s.st_ctim.tv_sec); changeNanos = Int64(s.st_ctim.tv_nsec)
                #endif
            }
        }
        private let parentURL: URL, repositoryURL: URL
        private let destinationName: String, reservationName: String, stagingName: String
        private let parentFD: Int32, repositoryFD: Int32
        private let parentNode: Node, repositoryNode: Node
        private var reservationFD: Int32?, reservationNode: Node?
        private var stagingFD: Int32?
        private var directories: [String: Node] = [:]
        private var files: [String: Node] = [:]
        // Only the dated writer uses these original-FD stamps. A known
        // intermediate stamp may authorize failure cleanup, but only a
        // finished, sealed stamp may authorize reading/verification.
        private var datedOwnedStamps: [String: FileStamp] = [:]
        private var datedSealedFiles = Set<String>()
        private var published = false
        private let reportPriorStages: Bool
        private let denyAboveParentForTesting: Bool
        private let protectDatedPlaintext: Bool
        private let denyDatedProtectionForTesting: Bool
        private let denyDatedFileProtectionForTesting: Bool
        private let datedProtection:DatedProtectionAuthority

        private static var failure: Failure { ChunkedBackupRepository.receiptEvidenceFailure }

        private static func scratchFailure(_ stage: PriorEvidenceStage, report: Bool) -> Error {
            if report { return PriorEvidenceDiagnostic(stage: stage) }
            return failure
        }
        private func scratchFailure(_ stage: PriorEvidenceStage) -> Error {
            Self.scratchFailure(stage, report: reportPriorStages)
        }

        init(destination: URL, repository: URL, reportPriorStages: Bool = false,
             denyAboveParentForTesting: Bool = false,protectDatedPlaintext: Bool = false,
             denyDatedProtectionForTesting: Bool = false,
             denyDatedFileProtectionForTesting: Bool = false,datedProtection:DatedProtectionAuthority = .native) throws {
            self.reportPriorStages = reportPriorStages
            self.denyAboveParentForTesting = denyAboveParentForTesting
            self.protectDatedPlaintext=protectDatedPlaintext
            self.denyDatedProtectionForTesting=denyDatedProtectionForTesting
            self.denyDatedFileProtectionForTesting=denyDatedFileProtectionForTesting
            self.datedProtection=datedProtection
            parentURL = destination.deletingLastPathComponent()
            repositoryURL = repository
            destinationName = destination.lastPathComponent
            reservationName = destinationName + ".partial"
            stagingName = "proof-" + UUID().uuidString
            guard Self.safeComponent(destinationName), Self.safeComponent(reservationName) else {
                throw Self.scratchFailure(.scratchDestination, report: reportPriorStages)
            }
            let p = open(parentURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard p >= 0 else { throw Self.scratchFailure(.scratchPin, report: reportPriorStages) }
            let r = open(repositoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard r >= 0 else { close(p); throw Self.scratchFailure(.scratchPin, report: reportPriorStages) }
            guard let pn = Self.directoryNode(p), let rn = Self.directoryNode(r) else {
                close(p); close(r); throw Self.scratchFailure(.scratchPin, report: reportPriorStages)
            }
            parentFD = p; repositoryFD = r; parentNode = pn; repositoryNode = rn
            // All properties initialized. If verification throws Swift deinit
            // closes both descriptors; no new directory has been allocated.
            try checkParentAndDestination()
            try datedProtection.requireContext(support:parentURL,repository:repositoryURL)
        }

        deinit {
            if let stagingFD { close(stagingFD) }
            if let reservationFD { close(reservationFD) }
            close(parentFD); close(repositoryFD)
        }

        private static func safeComponent(_ name: String) -> Bool {
            !name.isEmpty && name.utf8.count <= 255 && name != "." && name != ".."
                && !name.contains("/") && !name.contains("\\")
                && !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        }

        private static func directoryNode(_ fd: Int32) -> Node? {
            var s = stat()
            guard fstat(fd, &s) == 0, (s.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { return nil }
            return Node(s)
        }

        private static func entryStat(_ fd: Int32, _ name: String) -> stat? {
            var s = stat()
            guard name.withCString({ fstatat(fd, $0, &s, AT_SYMLINK_NOFOLLOW) }) == 0 else { return nil }
            return s
        }

        private static func requireAbsent(_ fd: Int32, _ name: String) throws {
            if entryStat(fd, name) != nil || errno != ENOENT { throw failure }
        }

        private static func pathNode(_ url: URL) -> Node? {
            let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            return directoryNode(fd)
        }

        private func verifyParentPaths() throws {
            guard Self.pathNode(parentURL) == parentNode,
                  Self.pathNode(repositoryURL) == repositoryNode else { throw scratchFailure(.scratchPin) }
        }

        private func openAncestor(_ fd: Int32) -> Int32 {
            #if DEBUG
            if denyAboveParentForTesting, Self.directoryNode(fd) == parentNode {
                return -1
            }
            #endif
            return openat(fd, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        }

        /// Positive evidence only: an actual strict ancestor of the pinned
        /// repository is outside it. Stop at the pinned parent instead of
        /// opening an ancestor outside the app's private directory tree.
        /// A missing, denied, excessive or unrelated traversal proves nothing.
        private func provesStrictParentAncestor() -> Bool {
            guard parentNode != repositoryNode else { return false }
            var fd = dup(repositoryFD)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            for _ in 0..<256 {
                guard let here = Self.directoryNode(fd) else { return false }
                if here == parentNode { return true }
                let upper = openAncestor(fd)
                guard upper >= 0 else { return false }
                guard let parent = Self.directoryNode(upper) else { close(upper); return false }
                if here == parent || parent == repositoryNode { close(upper); return false }
                close(fd); fd = upper
            }
            return false
        }

        // A lexical relationship is only a work hint: do not walk an
        // unrelated repository unnecessarily. It cannot authorize success.
        private var mayBeStrictParentAncestor: Bool {
            let parent = parentURL.standardizedFileURL.pathComponents
            let repository = repositoryURL.standardizedFileURL.pathComponents
            return repository.count > parent.count && repository.prefix(parent.count).elementsEqual(parent)
        }

        // Check actual open-directory ancestry, not path spelling. Same-node
        // or descendant paths still fail. Unproved shortcuts defer to the
        // original complete parent-to-root proof, which never accepts denial.
        private func verifyParentOutsideRepository() throws {
            guard parentNode != repositoryNode else { throw scratchFailure(.scratchContainment) }
            if mayBeStrictParentAncestor {
                // Explicitly bind both current paths before and after a
                // positive proof. A failed final check cannot fall back.
                try verifyParentPaths()
                if provesStrictParentAncestor() {
                    try verifyParentPaths()
                    return
                }
            }
            var fd = dup(parentFD)
            guard fd >= 0 else { throw scratchFailure(.scratchContainment) }
            defer { close(fd) }
            for _ in 0..<256 {
                guard let here = Self.directoryNode(fd), here != repositoryNode else {
                    throw scratchFailure(.scratchContainment)
                }
                let upper = openAncestor(fd)
                guard upper >= 0 else { throw scratchFailure(.scratchContainment) }
                guard let parent = Self.directoryNode(upper) else {
                    close(upper); throw scratchFailure(.scratchContainment)
                }
                if here == parent { close(upper); return }
                close(fd); fd = upper
            }
            throw scratchFailure(.scratchContainment)
        }

        private func requireUnusedDestination(_ name: String) throws {
            do { try Self.requireAbsent(parentFD, name) }
            catch { throw scratchFailure(.scratchDestination) }
        }

        func checkParentAndDestination() throws {
            try verifyParentPaths()
            try verifyParentOutsideRepository()
            try requireUnusedDestination(destinationName)
            try requireUnusedDestination(reservationName)
        }

        private static func reserveDirectory(_ parent: Int32, _ name: String) throws -> (Int32, Node) {
            guard name.withCString({ mkdirat(parent, $0, mode_t(0o700)) }) == 0 else { throw failure }
            // Do not unlink an unproved replacement if acquisition fails.
            guard let observed = entryStat(parent, name),
                  (observed.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { throw failure }
            let fd = name.withCString { openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
            guard fd >= 0 else { throw failure }
            guard let node = directoryNode(fd), node == Node(observed) else { close(fd); throw failure }
            return (fd, node)
        }

        func reserve() throws {
            try checkParentAndDestination()
            do {
                let (reserved, reservedNode) = try Self.reserveDirectory(parentFD, reservationName)
                reservationFD = reserved; reservationNode = reservedNode
                if protectDatedPlaintext {
                    try protectDatedOwnedURL(datedReservationURL,fd:reserved,node:reservedNode,directory:true)
                }
                // Exclusive operation-owned parent plus private child. Publication
                // renames the child FROM the pinned reserved parent, never the
                // mutable outer name in the caller's directory.
                let (fd, node) = try Self.reserveDirectory(reserved, stagingName)
                stagingFD = fd; directories[""] = node
                if protectDatedPlaintext {
                    try protectDatedOwnedURL(datedStageURL,fd:fd,node:node,directory:true)
                }
            } catch let error as DatedCopyFailure where protectDatedPlaintext { throw error }
            catch { throw scratchFailure(.scratchReservation) }
            try checkWhileStaging()
        }

        private func verifyReservationEntry() throws {
            guard let fd = reservationFD, let expected = reservationNode, Self.directoryNode(fd) == expected,
                  let entry = Self.entryStat(parentFD, reservationName),
                  (entry.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR), Node(entry) == expected else {
                throw scratchFailure(.scratchReservation)
            }
        }

        private func verifyStageEntry() throws {
            try verifyReservationEntry()
            guard let reservationFD, let fd = stagingFD, let expected = directories[""], Self.directoryNode(fd) == expected,
                  let entry = Self.entryStat(reservationFD, stagingName),
                  (entry.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR), Node(entry) == expected else {
                throw scratchFailure(.scratchReservation)
            }
        }

        func checkWhileStaging() throws {
            try verifyParentPaths()
            try verifyParentOutsideRepository()
            try verifyStageEntry()
            try requireUnusedDestination(destinationName)
        }

        private var datedReservationURL: URL {
            parentURL.appendingPathComponent(reservationName,isDirectory:true)
        }
        private var datedStageURL: URL {
            datedReservationURL.appendingPathComponent(stagingName,isDirectory:true)
        }

        /// Apple exposes these attributes through public Foundation URL/path
        /// APIs, not through this held descriptor. Bind the original descriptor
        /// and lstat node before and after each synchronous metadata call; no
        /// arbitrary callback occurs inside this interval. This is not an
        /// atomic cross-process filesystem claim. Never inspect/saturate an
        /// unowned subtree or accept an unavailable protection attribute.
        private func requireDatedOwnedURL(_ url: URL,fd: Int32,node: Node,directory: Bool) throws {
            try verifyParentPaths()
            try verifyParentOutsideRepository()
            try verifyReservationEntry()
            if stagingFD != nil { try verifyStageEntry() }
            var held=stat(),entry=stat()
            let expectedMode=directory ? mode_t(S_IFDIR):mode_t(S_IFREG)
            guard fstat(fd,&held)==0,lstat(url.path,&entry)==0,
                  (held.st_mode & mode_t(S_IFMT))==expectedMode,
                  (entry.st_mode & mode_t(S_IFMT))==expectedMode,
                  Node(held)==node,Node(entry)==node,
                  directory || (held.st_nlink==1 && entry.st_nlink==1)
            else { throw DatedCopyFailure.scopeUnavailable }
        }

        private func readDatedProtection(_ url:URL,directory:Bool,node:Node)throws {
            switch datedProtection {
            case .native:try readNativeDatedProtection(url,directory:directory)
            #if DEBUG && targetEnvironment(simulator)
            case let .synthetic(scope):
                try scope.verifyModeled(url,scopeID:stagingName,device:node.device,inode:node.inode,directory:directory)
            #endif
            }
        }

        private func readNativeDatedProtection(_ url: URL,directory: Bool) throws {
            #if os(iOS)
            do {
                // Fresh URL: do not accept a cached setResourceValues result.
                let fresh=URL(fileURLWithPath:url.path,isDirectory:directory)
                let attributes=try FileManager.default.attributesOfItem(atPath:fresh.path)
                let protection=attributes[.protectionKey]
                let complete = (protection as? FileProtectionType) == FileProtectionType.complete
                    || (protection as? String) == FileProtectionType.complete.rawValue
                let excluded=try fresh.resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup
                guard complete,excluded==true else {throw DatedCopyFailure.protectionUnavailable}
            } catch {throw DatedCopyFailure.protectionUnavailable}
            #else
            // No fabricated data-protection claim on a non-iOS host.
            throw DatedCopyFailure.protectionUnavailable
            #endif
        }

        private func protectDatedOwnedURL(_ url: URL,fd: Int32,node: Node,directory: Bool) throws {
            guard protectDatedPlaintext,!denyDatedProtectionForTesting,
                  directory || !denyDatedFileProtectionForTesting else {
                throw DatedCopyFailure.protectionUnavailable
            }
            try requireDatedOwnedURL(url,fd:fd,node:node,directory:directory)
            switch datedProtection {
            case .native:try applyNativeDatedProtection(url,fd:fd,node:node,directory:directory)
            #if DEBUG && targetEnvironment(simulator)
            case let .synthetic(scope):
                try scope.modelCreator(url,fd:fd,scopeID:stagingName,device:node.device,inode:node.inode,directory:directory)
            #endif
            }
            try requireDatedOwnedURL(url,fd:fd,node:node,directory:directory)
            try readDatedProtection(url,directory:directory,node:node)
            try requireDatedOwnedURL(url,fd:fd,node:node,directory:directory)
        }

        private func applyNativeDatedProtection(_ url:URL,fd:Int32,node:Node,directory:Bool)throws {
            #if os(iOS)
            do {
                var fresh=URL(fileURLWithPath:url.path,isDirectory:directory)
                var values=URLResourceValues()
                // Apple's exclusion is backup guidance, not a guarantee that
                // a system backup can never contain this item. Recheck after
                // writes; do not persist or expose the plaintext scope.
                values.isExcludedFromBackup=true
                try fresh.setResourceValues(values)
                try requireDatedOwnedURL(url,fd:fd,node:node,directory:directory)
                try FileManager.default.setAttributes([.protectionKey:FileProtectionType.complete],
                    ofItemAtPath:url.path)
            } catch let failure as DatedCopyFailure {throw failure}
            catch {throw DatedCopyFailure.protectionUnavailable}
            #else
            throw DatedCopyFailure.protectionUnavailable
            #endif
        }

        private func verifyDatedOwnedProtection(_ url: URL,fd: Int32,node: Node,directory: Bool) throws {
            guard protectDatedPlaintext else {throw DatedCopyFailure.protectionUnavailable}
            try requireDatedOwnedURL(url,fd:fd,node:node,directory:directory)
            try readDatedProtection(url,directory:directory,node:node)
            try requireDatedOwnedURL(url,fd:fd,node:node,directory:directory)
        }

        /// Observe the exact original FD and its still-bound directory entry.
        /// This never enrolls an identity from an independently reopened URL.
        private func datedOutputStamp(_ path:String,fd:Int32) throws -> FileStamp {
            guard protectDatedPlaintext,let node=files[path] else {throw DatedCopyFailure.scopeUnavailable}
            let parts=path.split(separator:"/").map(String.init)
            guard let name=parts.last else {throw DatedCopyFailure.scopeUnavailable}
            try checkWhileStaging()
            let parent=try openDirectory(Array(parts.dropLast()),creating:false)
            defer {close(parent)}
            var held=stat()
            guard fstat(fd,&held)==0,let stamp=FileStamp(held),stamp.node==node,
                  let entry=Self.entryStat(parent,name),FileStamp(entry)==stamp
            else {throw DatedCopyFailure.scopeUnavailable}
            return stamp
        }

        func requireDatedFileProtection(_ path: String) throws {
            let (input,stamp)=try openReadFile(path)
            defer {try? input.close()}
            guard datedOwnedStamps[path]==stamp else {throw DatedCopyFailure.scopeUnavailable}
            try verifyDatedOwnedProtection(datedStageURL.appendingPathComponent(path),
                fd:input.fileDescriptor,node:stamp.node,directory:false)
            guard try datedOutputStamp(path,fd:input.fileDescriptor)==stamp else {throw DatedCopyFailure.scopeUnavailable}
        }

        func writeDatedFile(_ data:Data,path:String,output:FileHandle) throws {
            guard !datedSealedFiles.contains(path),let prior=datedOwnedStamps[path],
                  try datedOutputStamp(path,fd:output.fileDescriptor)==prior,
                  let nextBytes=Int64(exactly:data.count),nextBytes<=Int64.max-prior.bytes
            else {throw DatedCopyFailure.scopeUnavailable}
            // Protection was established on the still-empty original FD,
            // and is rechecked at capacity callbacks and at final proof.
            // No arbitrary callbacks between the old stamp check, our own
            // synchronous write and acquisition of the next exact FD stamp.
            // A throwing/uncertain write is never re-stamped for cleanup.
            try output.write(contentsOf:data)
            let after=try datedOutputStamp(path,fd:output.fileDescriptor)
            guard after.bytes==prior.bytes+nextBytes else {throw DatedCopyFailure.scopeUnavailable}
            datedOwnedStamps[path]=after
        }

        func sealDatedFile(_ path:String,output:FileHandle,bytes:Int64) throws {
            guard !datedSealedFiles.contains(path),let prior=datedOwnedStamps[path],
                  prior.bytes==bytes,try datedOutputStamp(path,fd:output.fileDescriptor)==prior
            else {throw DatedCopyFailure.scopeUnavailable}
            try output.synchronize()
            // Do not replace a changed stamp after sync or after a callback.
            guard try datedOutputStamp(path,fd:output.fileDescriptor)==prior else {throw DatedCopyFailure.scopeUnavailable}
            datedSealedFiles.insert(path)
        }

        private func requireDatedScopeProtection(cancelled: () -> Bool) throws {
            guard protectDatedPlaintext,let reservationFD,let reservationNode else {
                throw DatedCopyFailure.protectionUnavailable
            }
            if cancelled(){throw CancellationError()}
            try verifyDatedOwnedProtection(datedReservationURL,fd:reservationFD,node:reservationNode,directory:true)
            for (path,node) in directories {
                if cancelled(){throw CancellationError()}
                let fd=try openDirectory(path.split(separator:"/").map(String.init),creating:false)
                defer {close(fd)}
                let url=path.isEmpty ? datedStageURL:datedStageURL.appendingPathComponent(path,isDirectory:true)
                try verifyDatedOwnedProtection(url,fd:fd,node:node,directory:true)
            }
        }

        private func openDirectory(_ parts: [String], creating: Bool) throws -> Int32 {
            guard let stagingFD, let root = directories[""], Self.directoryNode(stagingFD) == root else { throw Self.failure }
            var fd = dup(stagingFD)
            guard fd >= 0 else { throw Self.failure }
            var prefix = ""
            do {
                for part in parts {
                    guard Self.safeComponent(part) else { throw Self.failure }
                    prefix = prefix.isEmpty ? part : prefix + "/" + part
                    let needsCreation = directories[prefix] == nil
                    if needsCreation {
                        // If a caller inserted a directory, never adopt it.
                        guard creating, part.withCString({ mkdirat(fd, $0, mode_t(0o700)) }) == 0,
                              let entry = Self.entryStat(fd, part),
                              (entry.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { throw Self.failure }
                        directories[prefix] = Node(entry)
                    }
                    let next = part.withCString { openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
                    guard next >= 0 else { throw Self.failure }
                    guard Self.directoryNode(next) == directories[prefix] else { close(next); throw Self.failure }
                    if protectDatedPlaintext,needsCreation,let created=directories[prefix] {
                        do {try protectDatedOwnedURL(datedStageURL.appendingPathComponent(prefix,isDirectory:true),
                            fd:next,node:created,directory:true)}
                        catch {close(next);throw error}
                    }
                    close(fd); fd = next
                }
                return fd
            } catch { close(fd); throw error }
        }

        func createFile(_ path: String,readWriteDated:Bool=false) throws -> FileHandle {
            guard !readWriteDated || protectDatedPlaintext else {throw Self.failure}
            let parts = path.split(separator: "/").map(String.init)
            guard let name = parts.last, Self.safeComponent(name), files[path] == nil else { throw Self.failure }
            let dir = try openDirectory(Array(parts.dropLast()), creating: true)
            defer { close(dir) }
            let access=readWriteDated ? O_RDWR:O_WRONLY
            let fd = name.withCString { openat(dir, $0, access | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600)) }
            guard fd >= 0 else { throw Self.failure }
            var information = stat()
            guard fstat(fd, &information) == 0, let stamp = FileStamp(information) else { close(fd); throw Self.failure }
            files[path] = stamp.node
            if protectDatedPlaintext {
                datedOwnedStamps[path]=stamp
                do {
                    try protectDatedOwnedURL(datedStageURL.appendingPathComponent(path),fd:fd,node:stamp.node,directory:false)
                    // These synchronous metadata operations can legitimately
                    // change ctime on the still-empty original file.
                    let protected=try datedOutputStamp(path,fd:fd)
                    guard protected.bytes==0 else {throw DatedCopyFailure.scopeUnavailable}
                    datedOwnedStamps[path]=protected
                } catch {close(fd);throw error}
            }
            return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }

        // MARK: - Dated archive creator and exclusive publication

        private static func matchesCodec(_ local:FileStamp,_ codec:DatedPortableZIP32.Stamp)->Bool {
            local.node.device==codec.node.device && local.node.inode==codec.node.inode
                && UInt64(exactly:local.bytes)==codec.bytes
                && local.modifiedSeconds==codec.modifiedSeconds && local.modifiedNanos==codec.modifiedNanos
                && local.changeSeconds==codec.changedSeconds && local.changeNanos==codec.changedNanos
        }

        func createDatedArchiveCreator()throws->(handle:FileHandle,parentFD:Int32,stamp:DatedPortableZIP32.Stamp) {
            guard protectDatedPlaintext,let stagingFD,files.isEmpty,datedSealedFiles.isEmpty
            else {throw DatedCopyFailure.scopeUnavailable}
            let file=try createFile("archive.zip.partial",readWriteDated:true)
            do {
                let stamp=try DatedPortableZIP32.creatorStamp(file)
                guard let known=datedOwnedStamps["archive.zip.partial"],Self.matchesCodec(known,stamp),
                      try datedOutputStamp("archive.zip.partial",fd:file.fileDescriptor)==known
                else {throw DatedCopyFailure.scopeUnavailable}
                return (file,stagingFD,stamp)
            } catch {try? file.close();throw error}
        }

        func requireDatedArchiveWrite(_ file:FileHandle,stamp:DatedPortableZIP32.Stamp)throws {
            let path="archive.zip.partial"
            guard !datedSealedFiles.contains(path),let known=datedOwnedStamps[path],Self.matchesCodec(known,stamp),
                  try datedOutputStamp(path,fd:file.fileDescriptor)==known else {throw DatedCopyFailure.scopeUnavailable}
            // Small exact reservation hierarchy only. Recheck actual native
            // metadata after arbitrary capacity/Progress callbacks and
            // before the next original descriptor's own plaintext write.
            try requireDatedScopeProtection(cancelled:{false})
            try verifyDatedOwnedProtection(datedStageURL.appendingPathComponent(path),
                fd:file.fileDescriptor,node:known.node,directory:false)
            guard try datedOutputStamp(path,fd:file.fileDescriptor)==known else {throw DatedCopyFailure.scopeUnavailable}
        }

        func trackDatedArchiveWrite(_ file:FileHandle,before:DatedPortableZIP32.Stamp,
            after:DatedPortableZIP32.Stamp)throws {
            let path="archive.zip.partial"
            guard !datedSealedFiles.contains(path),let known=datedOwnedStamps[path],Self.matchesCodec(known,before),
                  before.node==after.node,after.bytes>before.bytes else {throw DatedCopyFailure.scopeUnavailable}
            let actual=try datedOutputStamp(path,fd:file.fileDescriptor)
            guard Self.matchesCodec(actual,after) else {throw DatedCopyFailure.scopeUnavailable}
            // This exact writer-reported synchronous own-write transition,
            // independently checked on the retained original FD, is the
            // ONLY new cleanup authority. Unknown partials remain held.
            datedOwnedStamps[path]=actual
        }

        func sealDatedArchiveCreator(_ file:FileHandle,proof:DatedPortableZIP32.Proof)throws {
            let path="archive.zip.partial"
            guard !datedSealedFiles.contains(path),let known=datedOwnedStamps[path],
                  Self.matchesCodec(known,proof.originalFinalStamp),
                  try datedOutputStamp(path,fd:file.fileDescriptor)==known
            else {throw DatedCopyFailure.scopeUnavailable}
            try requireDatedFileProtection(path)
            guard try datedOutputStamp(path,fd:file.fileDescriptor)==known else {throw DatedCopyFailure.scopeUnavailable}
            datedSealedFiles.insert(path)
        }

        private func archiveObservation(_ name:String,stamp:FileStamp,sha:String)throws->DatedExportIdentityContract.ArchiveObservation {
            guard let directory=directories[""],let modified=Int32(exactly:stamp.modifiedNanos),
                  let changed=Int32(exactly:stamp.changeNanos) else {throw DatedCopyFailure.scopeUnavailable}
            return .init(parent:Self.contractNode(directory),name:name,
                regularFile:.init(node:Self.contractNode(stamp.node),bytes:stamp.bytes,
                    modified:.init(seconds:stamp.modifiedSeconds,nanoseconds:modified),
                    changed:.init(seconds:stamp.changeSeconds,nanoseconds:changed),sha256:sha))
        }

        /// Both names are in the pinned, still-private protected staging
        /// directory. An actual exclusive rename is required; ctime may
        /// change, but the original creator inode, bytes, mtime and SHA are
        /// preserved. No arbitrary callback is accepted in this transition.
        func renameDatedArchive(_ file:FileHandle,proof:DatedPortableZIP32.Proof,operationID:UUID,
            receipt:DailyLocalBackup.VerifiedReceipt,token:ReceiptProofCancellation,alterAfterRenameForTesting:Bool=false)
            throws->(boundary:DatedExportIdentityContract.ArchiveBoundary,stamp:DatedPortableZIP32.Stamp) {
            let partial="archive.zip.partial",final="archive.zip"
            if token.isCancelled {throw CancellationError()}
            guard let stagingFD,let root=directories[""],files.count==1,datedSealedFiles==[partial],
                  let prior=datedOwnedStamps[partial],Self.matchesCodec(prior,proof.originalFinalStamp)
            else {throw DatedCopyFailure.scopeUnavailable}
            try DatedPortableZIP32.reverifyHeld(proof,parentFD:stagingFD,creator:file,
                entryName:partial,expectedStamp:proof.originalFinalStamp,token:token)
            try requireDatedScopeProtection(cancelled:{token.isCancelled})
            try requireDatedFileProtection(partial)
            guard try datedOutputStamp(partial,fd:file.fileDescriptor)==prior,
                  try Self.children(stagingFD,maximum:1,cancelled:{token.isCancelled})==[Data(partial.utf8)]
            else {throw DatedCopyFailure.scopeUnavailable}
            let original=try archiveObservation(partial,stamp:prior,sha:proof.sha256)
            let node=Self.contractNode(root)
            let creation=DatedExportIdentityContract.ArchiveCreation(operationID:operationID,
                partialParent:node,partialName:partial,createdFile:Self.contractNode(prior.node),
                finalParent:node,finalName:final)
            guard var boundary=DatedExportIdentityContract.ArchiveBoundary(creation:creation,receipt:receipt),
                  boundary.sealVerifiedPartial(original,currentReceipt:receipt,cancelled:token.isCancelled)
            else {throw DatedCopyFailure.scopeUnavailable}
            try Self.requireAbsent(stagingFD,final)
            try checkWhileStaging()
            guard try datedOutputStamp(partial,fd:file.fileDescriptor)==prior,
                  boundary.admitExclusiveRename(original,destination:.absent,currentReceipt:receipt,cancelled:token.isCancelled)
            else {throw DatedCopyFailure.scopeUnavailable}
            let moved=partial.withCString{ from in final.withCString{to in
                #if canImport(Darwin)
                renameatx_np(stagingFD,from,stagingFD,to,UInt32(RENAME_EXCL))
                #else
                strapBudgetRenameNoReplace(stagingFD,from,stagingFD,to,1)
                #endif
            }}
            guard moved==0 else {throw DatedCopyFailure.scopeUnavailable}
            // A failing post-rename observation must not adopt or delete
            // the new name. Its ctime can legitimately change during rename,
            // so node/size/mtime continuity alone cannot authenticate bytes.
            try Self.requireAbsent(stagingFD,partial)
            try checkWhileStaging()
            #if DEBUG
            if alterAfterRenameForTesting {
                // Deterministic synthetic adversary, on this operation's
                // actual derived output FD only. Preserve exact mtime and
                // size while changing bytes, so digest proof is essential.
                // No caller callback and no source/receipt mutation.
                var before=stat()
                guard fstat(file.fileDescriptor,&before)==0,let original=FileStamp(before),
                      original.node==prior.node,original.bytes==prior.bytes,
                      let entry=Self.entryStat(stagingFD,final),FileStamp(entry)==original
                else {throw DatedCopyFailure.scopeUnavailable}
                try file.seek(toOffset:0)
                guard let first=try file.read(upToCount:1)?.first else {throw DatedCopyFailure.scopeUnavailable}
                try file.seek(toOffset:0)
                try file.write(contentsOf:Data([first ^ 0xff]));try file.synchronize()
                #if canImport(Darwin)
                let timestamps=[before.st_atimespec,before.st_mtimespec]
                #else
                let timestamps=[before.st_atim,before.st_mtim]
                #endif
                guard timestamps.withUnsafeBufferPointer({futimens(file.fileDescriptor,$0.baseAddress)})==0
                else {throw DatedCopyFailure.scopeUnavailable}
            }
            #endif
            var held=stat()
            guard fstat(file.fileDescriptor,&held)==0,let actual=FileStamp(held),
                  let entry=Self.entryStat(stagingFD,final),FileStamp(entry)==actual,
                  actual.node==prior.node,actual.bytes==prior.bytes,
                  actual.modifiedSeconds==prior.modifiedSeconds,actual.modifiedNanos==prior.modifiedNanos
            else {throw DatedCopyFailure.scopeUnavailable}
            let stamp=try DatedPortableZIP32.observeHeldStamp(file)
            guard Self.matchesCodec(actual,stamp) else {throw DatedCopyFailure.scopeUnavailable}
            try verifyDatedOwnedProtection(datedStageURL.appendingPathComponent(final),
                fd:file.fileDescriptor,node:prior.node,directory:false)
            // Rehash the SAME original FD at its actual post-rename stamp,
            // BEFORE enrolling that stamp or granting final cleanup authority.
            // Never accept a cached pre-rename SHA for new ctime alone.
            try DatedPortableZIP32.reverifyHeld(proof,parentFD:stagingFD,creator:file,
                entryName:final,expectedStamp:stamp,token:token)
            try verifyDatedOwnedProtection(datedStageURL.appendingPathComponent(final),
                fd:file.fileDescriptor,node:prior.node,directory:false)
            try Self.requireAbsent(stagingFD,partial)
            try checkWhileStaging()
            var checked=stat()
            guard fstat(file.fileDescriptor,&checked)==0,FileStamp(checked)==actual,
                  let confirmed=Self.entryStat(stagingFD,final),FileStamp(confirmed)==actual,
                  try DatedPortableZIP32.observeHeldStamp(file)==stamp,
                  try Self.children(stagingFD,maximum:1,cancelled:{token.isCancelled})==[Data(final.utf8)]
            else {throw DatedCopyFailure.scopeUnavailable}
            let observed=try archiveObservation(final,stamp:actual,sha:proof.sha256)
            guard boundary.observeExclusiveRename(succeeded:true,source:.absent,published:observed,
                currentReceipt:receipt,cancelled:token.isCancelled)
            else {throw DatedCopyFailure.scopeUnavailable}
            // Only this actually rehashed original creator may transfer
            // cleanup authority. An earlier failure leaves the partial map
            // unchanged (its name is absent), retaining uncertain final bytes.
            files.removeValue(forKey:partial);files[final]=prior.node
            datedOwnedStamps.removeValue(forKey:partial);datedOwnedStamps[final]=actual
            datedSealedFiles.remove(partial);datedSealedFiles.insert(final)
            return (boundary,stamp)
        }

        func writeDatedOrigin(_ bytes:Data)throws {
            guard bytes.count>0,bytes.count<=16*1024,files.count==1,datedSealedFiles==["archive.zip"]
            else {throw DatedCopyFailure.scopeUnavailable}
            let path="dated-origin.json"
            let output=try createFile(path)
            defer {try? output.close()}
            try writeDatedFile(bytes,path:path,output:output)
            try sealDatedFile(path,output:output,bytes:Int64(bytes.count))
            try output.close()
            try requireDatedFileProtection(path)
        }

        /// Only a private directory inventory, not a minted repository
        /// snapshot, receipt or restore stage. The existing exact scratch
        /// directory publication performs the actual exclusive parent move.
        func publishDatedArchive(proof:DatedPortableZIP32.Proof,originBytes:Data,token:ReceiptProofCancellation)throws {
            guard let count=Int64(exactly:proof.archiveBytes),
                  datedSealedFiles==["archive.zip","dated-origin.json"] else {throw DatedCopyFailure.scopeUnavailable}
            let inventory=Snapshot(version:1,id:"dated-output-inventory",createdAt:Date(timeIntervalSince1970:0),files:[
                .init(path:"archive.zip",bytes:count,sha256:proof.sha256,chunks:[]),
                .init(path:"dated-origin.json",bytes:Int64(originBytes.count),
                    sha256:ChunkedBackupRepository.hex(SHA256.hash(data:originBytes)),chunks:[])
            ])
            try requireDatedScopeProtection(cancelled:{token.isCancelled})
            try requireDatedFileProtection("archive.zip")
            try requireDatedFileProtection("dated-origin.json")
            let verified=try verifyPrivateCopy(inventory,cancelled:{token.isCancelled})
            try publishVerified(snapshot:inventory,verified:verified,cancelled:{token.isCancelled})
        }

        private func requirePublishedDatedRoot()throws->(fd:Int32,node:Node,url:URL) {
            try verifyParentPaths()
            try verifyParentOutsideRepository()
            guard published,let fd=stagingFD,let node=directories[""],Self.directoryNode(fd)==node,
                  let entry=Self.entryStat(parentFD,destinationName),
                  (entry.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),Node(entry)==node
            else {throw DatedCopyFailure.scopeUnavailable}
            try Self.requireAbsent(parentFD,reservationName)
            let url=parentURL.appendingPathComponent(destinationName,isDirectory:true)
            var info=stat()
            guard lstat(url.path,&info)==0,(info.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR),Node(info)==node
            else {throw DatedCopyFailure.scopeUnavailable}
            return (fd,node,url)
        }

        /// Terminal post-publication proof. Its original archive creator FD
        /// and the renamed private directory remain held. Both path and
        /// relative entries, origin bytes and native protection are checked
        /// around the independent final whole archive digest. No callbacks.
        func verifyPublishedDatedArchive(_ creator:FileHandle,proof:DatedPortableZIP32.Proof,
            stamp:DatedPortableZIP32.Stamp,origin:DatedArchiveOrigin,originBytes:Data,token:ReceiptProofCancellation)
            throws->DatedArchiveVerifiedObservation {
            guard let known=datedOwnedStamps["archive.zip"],Self.matchesCodec(known,stamp),
                  let knownOrigin=datedOwnedStamps["dated-origin.json"]
            else {throw DatedCopyFailure.scopeUnavailable}
            let root=try requirePublishedDatedRoot()
            let (originFile,originStamp)=try openReadFile("dated-origin.json")
            defer {try? originFile.close()}
            guard originStamp==knownOrigin else {throw DatedCopyFailure.scopeUnavailable}
            func bindings()throws {
                if token.isCancelled {throw CancellationError()}
                let current=try requirePublishedDatedRoot()
                guard current.fd==root.fd,current.node==root.node,
                      try Self.children(root.fd,maximum:2,cancelled:{token.isCancelled}) ==
                        [Data("archive.zip".utf8),Data("dated-origin.json".utf8)]
                else {throw DatedCopyFailure.scopeUnavailable}
                for (name,handle,expected) in [("archive.zip",creator,known),("dated-origin.json",originFile,knownOrigin)] {
                    var held=stat(),path=stat()
                    guard fstat(handle.fileDescriptor,&held)==0,FileStamp(held)==expected,
                          let entry=Self.entryStat(root.fd,name),FileStamp(entry)==expected,
                          lstat(root.url.appendingPathComponent(name).path,&path)==0,FileStamp(path)==expected
                    else {throw DatedCopyFailure.scopeUnavailable}
                }
            }
            try bindings()
            try readDatedProtection(root.url,directory:true,node:root.node)
            try readDatedProtection(root.url.appendingPathComponent("archive.zip"),directory:false,node:known.node)
            try readDatedProtection(root.url.appendingPathComponent("dated-origin.json"),directory:false,node:knownOrigin.node)
            try bindings()
            var marker=Data()
            while marker.count<originBytes.count {
                if token.isCancelled {throw CancellationError()}
                guard let bytes=try originFile.read(upToCount:originBytes.count-marker.count),!bytes.isEmpty
                else {throw DatedCopyFailure.scopeUnavailable}
                marker.append(bytes)
            }
            guard marker==originBytes else {throw DatedCopyFailure.scopeUnavailable}
            try DatedPortableZIP32.reverifyHeld(proof,parentFD:root.fd,creator:creator,
                entryName:"archive.zip",expectedStamp:stamp,token:token)
            try bindings()
            if token.isCancelled {throw CancellationError()}
            switch datedProtection {
            case .native:
                // Freeze the final actual original descriptor/marker stamps and
                // the exact support/directory identities for read-only relaunch.
                // The local actor may persist this expected observation, but
                // never re-enroll unknown files from a later pathname or grant
                // current backup freshness / deletion.
                func handoff(_ stamp:FileStamp)->DatedArchiveHandoff.Stamp {
                    .init(node:.init(device:stamp.node.device,inode:stamp.node.inode),bytes:stamp.bytes,
                        modifiedSeconds:stamp.modifiedSeconds,modifiedNanos:stamp.modifiedNanos,
                        changedSeconds:stamp.changeSeconds,changedNanos:stamp.changeNanos)
                }
                let receipt=DatedArchiveHandoff.Receipt(version:1,origin:origin,
                    support:.init(device:parentNode.device,inode:parentNode.inode),
                    directory:.init(device:root.node.device,inode:root.node.inode),
                    archive:handoff(known),marker:handoff(knownOrigin),
                    markerSHA256:ChunkedBackupRepository.hex(SHA256.hash(data:originBytes)))
                guard receipt.valid else {throw DatedCopyFailure.scopeUnavailable}
                return .native(try archiveObservation("archive.zip",stamp:known,sha:proof.sha256),receipt)
            #if DEBUG && targetEnvironment(simulator)
            case .synthetic:
                // Modeled metadata never reaches native receipt construction.
                return .synthetic(try archiveObservation("archive.zip",stamp:known,sha:proof.sha256))
            #endif
            }
        }

        private func expectedChildren(cancelled: () -> Bool) throws -> [String: Set<Data>] {
            var result: [String: Set<Data>] = [:]
            for path in Array(directories.keys) + Array(files.keys) where !path.isEmpty {
                if cancelled(){throw CancellationError()}
                let parts = path.split(separator: "/")
                result[parts.dropLast().joined(separator: "/"), default: []].insert(Data(parts.last!.utf8))
            }
            return result
        }

        private static func children(_ fd: Int32, maximum: Int,cancelled: () -> Bool = {false}) throws -> Set<Data> {
            // Fresh directory description: readdir must not mutate the held
            // descriptor's shared offset or follow a path through a symlink.
            let enumerationFD = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard enumerationFD >= 0 else { throw failure }
            guard let stream = fdopendir(enumerationFD) else { close(enumerationFD); throw failure }
            defer { closedir(stream) }
            var result = Set<Data>()
            while true {
                if cancelled(){throw CancellationError()}
                errno = 0
                guard let entry = readdir(stream) else {
                    guard errno == 0 else { throw failure }
                    return result
                }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) { Data($0.prefix(while: { $0 != 0 })) }
                if name == Data(".".utf8) || name == Data("..".utf8) { continue }
                guard !name.isEmpty, result.count < maximum, result.insert(name).inserted else { throw failure }
            }
        }

        private func verifyInventory(_ snapshot: Snapshot,cancelled: () -> Bool = {false}) throws {
            guard files.count==snapshot.files.count else {throw Self.failure}
            var paths=Set<String>()
            for file in snapshot.files {
                if cancelled(){throw CancellationError()}
                guard files[file.path] != nil,paths.insert(file.path).inserted else {throw Self.failure}
            }
            let expected = try expectedChildren(cancelled:cancelled)
            for path in directories.keys {
                if cancelled(){throw CancellationError()}
                let fd = try openDirectory(path.split(separator: "/").map(String.init), creating: false)
                defer { close(fd) }
                let names = expected[path, default: []]
                guard try Self.children(fd, maximum: names.count,cancelled:cancelled) == names else { throw Self.failure }
            }
        }

        private func openReadFile(_ path: String) throws -> (FileHandle, FileStamp) {
            let parts = path.split(separator: "/").map(String.init)
            guard let name = parts.last, let node = files[path] else { throw Self.failure }
            let dir = try openDirectory(Array(parts.dropLast()), creating: false)
            defer { close(dir) }
            let fd = name.withCString { openat(dir, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
            guard fd >= 0 else { throw Self.failure }
            var information = stat()
            guard fstat(fd, &information) == 0, let stamp = FileStamp(information), stamp.node == node else { close(fd); throw Self.failure }
            return (FileHandle(fileDescriptor: fd, closeOnDealloc: true), stamp)
        }

        func verifyPrivateCopy(_ snapshot: Snapshot, cancelled: () -> Bool) throws -> [String: FileStamp] {
            // Caller passes ONLY the trusted monotonic token read here.
            try checkWhileStaging()
            guard let reservationFD, try Self.children(reservationFD, maximum: 1) == [Data(stagingName.utf8)] else { throw Self.failure }
            if protectDatedPlaintext {
                guard datedSealedFiles.count==snapshot.files.count else {throw DatedCopyFailure.scopeUnavailable}
                try verifyInventory(snapshot,cancelled:cancelled)
            } else {try verifyInventory(snapshot)}
            var verified: [String: FileStamp] = [:]
            for file in snapshot.files {
                if cancelled() { throw CancellationError() }
                let (input, before) = try openReadFile(file.path)
                defer { try? input.close() }
                guard before.bytes == file.bytes else { throw Self.failure }
                if protectDatedPlaintext {
                    guard datedSealedFiles.contains(file.path),datedOwnedStamps[file.path]==before
                    else {throw DatedCopyFailure.scopeUnavailable}
                }
                var digest = SHA256()
                var count: Int64 = 0
                while true {
                    let consumed = try autoreleasepool { () -> Bool in
                        guard let data = try input.read(upToCount: ChunkedBackupRepository.chunkSize), !data.isEmpty else {
                            return false
                        }
                        if cancelled() { throw CancellationError() }
                        guard Int64(data.count) <= file.bytes - count else { throw Self.failure }
                        digest.update(data: data); count += Int64(data.count)
                        return true
                    }
                    if !consumed { break }
                }
                var information = stat()
                guard fstat(input.fileDescriptor, &information) == 0, FileStamp(information) == before,
                      count == file.bytes, ChunkedBackupRepository.hex(digest.finalize()) == file.sha256 else { throw Self.failure }
                verified[file.path] = before
            }
            return verified
        }

        private func verifyFileStamps(_ verified: [String: FileStamp], cancelled: () -> Bool) throws {
            if protectDatedPlaintext {
                guard verified.count==files.count,datedSealedFiles.count==files.count else {throw DatedCopyFailure.scopeUnavailable}
            } else {
                guard Set(verified.keys) == Set(files.keys) else {throw Self.failure}
            }
            for (path, expected) in verified {
                if cancelled() { throw CancellationError() }
                let (handle, current) = try openReadFile(path)
                try handle.close()
                guard current == expected else { throw Self.failure }
                if protectDatedPlaintext {
                    guard datedSealedFiles.contains(path),datedOwnedStamps[path]==expected
                    else {throw DatedCopyFailure.scopeUnavailable}
                }
            }
        }

        private static func contractNode(_ node: Node) -> DatedExportIdentityContract.Node {
            .init(device:node.device,inode:node.inode)
        }

        /// Complete old snapshot structural and inner/outer map validation.
        /// Uses only this operation-owned protected private source tree,
        /// never live history or a restore stage. The caller independently
        /// rechecks all original file stamps, hashes and inventory afterwards.
        func validateDatedWholeSource(_ snapshot:Snapshot,receipt:DailyLocalBackup.VerifiedReceipt,
            token:ReceiptProofCancellation)throws {
            if token.isCancelled {throw CancellationError()}
            try checkWhileStaging()
            let progress=DatedTokenProgress(token)
            let preview=try StrapBackup.validate(datedStageURL,cancellation:progress)
            let inner=preview.manifest
            var outer=[String:FileEntry]()
            for item in snapshot.files {
                if token.isCancelled {throw CancellationError()}
                guard outer.updateValue(item,forKey:item.path)==nil else {throw DatedCopyFailure.invalidContext}
            }
            guard let manifest=outer["manifest.json"],preview.manifestSHA256==manifest.sha256,
                  inner.formatVersion==1,inner.purpose=="strap-backup",inner.scopedDiagnostic==nil,
                  inner.createdAt==receipt.innerCreatedAt,let summary=inner.database,
                  summary.rows>=0,inner.files.count<=100_000
            else {throw DatedCopyFailure.invalidContext}
            let observedLiveSQLitePaths=Set(["strap-history-v18.sqlite",BandMetricsStorage.filename]
                .flatMap{name in ["","-wal","-shm"].map{"source-inventory/"+name+$0}})
            var names=Set<String>(),materialized=Set<String>()
            for item in inner.files {
                if token.isCancelled {throw CancellationError()}
                guard item.path.utf8.allSatisfy({(33...126).contains($0)}),
                      ChunkedBackupRepository.isSafe(item.path),item.bytes>=0,names.insert(item.path).inserted
                else {throw DatedCopyFailure.invalidContext}
                if item.path.hasPrefix("source-inventory/") {
                    // Legacy digest-shaped observations or the exact typed
                    // current producer sentinel, never materialized bytes.
                    guard outer[item.path]==nil,
                          item.sha256.utf8.count==64 ||
                          (observedLiveSQLitePaths.contains(item.path) &&
                           item.sha256==PersistenceDiagnostics.unreadLiveFileDigest)
                    else {throw DatedCopyFailure.invalidContext}
                    continue
                }
                guard StrapBackup.allowedPath(item.path),let entry=outer[item.path],
                      let count=Int64(exactly:item.bytes),entry.bytes==count,entry.sha256==item.sha256,
                      materialized.insert(item.path).inserted
                else {throw DatedCopyFailure.invalidContext}
            }
            guard materialized.contains("history.sqlite"),materialized.contains("persisted-records.plist"),
                  materialized.union(["manifest.json"])==Set(outer.keys)
            else {throw DatedCopyFailure.invalidContext}
            let database=try verifiedInspectionFilePath("history.sqlite")
            try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(database,shouldCancel:{token.isCancelled})
            let actual=try PersistenceDiagnostics.inspectSnapshot(database,cancellation:progress)
            guard actual.rows==summary.rows,actual.oldestUnix==summary.oldestUnix,
                  actual.latestUnix==summary.latestUnix,actual.schema==summary.schema,
                  summary.liveRRRecords.map({actual.liveRRRecords==$0}) ?? true,
                  summary.liveRROldestUnix.map({actual.liveRROldestUnix==$0}) ?? true,
                  summary.liveRRLatestUnix.map({actual.liveRRLatestUnix==$0}) ?? true
            else {throw DatedCopyFailure.invalidContext}
            if token.isCancelled {throw CancellationError()}
            try checkWhileStaging()
        }

        /// Convert only the originally held, already content-verified stamps.
        /// Reconfirm current native protection, inventory, nodes and stamps;
        /// no later path observation can enroll a different file.
        func datedCopyObservation(_ snapshot: Snapshot,stamps: [String:FileStamp],
            cancelled: () -> Bool) throws -> DatedExportIdentityContract.CopyObservation {
            try checkWhileStaging()
            try requireDatedScopeProtection(cancelled:cancelled)
            try verifyInventory(snapshot,cancelled:cancelled)
            try verifyFileStamps(stamps,cancelled:cancelled)
            guard let reservationNode,let root=directories[""] else {throw DatedCopyFailure.scopeUnavailable}
            var files=[String:DatedExportIdentityContract.FileStamp]()
            for item in snapshot.files {
                if cancelled(){throw CancellationError()}
                guard let stamp=stamps[item.path],stamp.bytes==item.bytes,
                      let modified=Int32(exactly:stamp.modifiedNanos),
                      let changed=Int32(exactly:stamp.changeNanos) else {throw DatedCopyFailure.scopeUnavailable}
                try requireDatedFileProtection(item.path)
                files[item.path] = .init(node:Self.contractNode(stamp.node),bytes:stamp.bytes,
                    modified:.init(seconds:stamp.modifiedSeconds,nanoseconds:modified),
                    changed:.init(seconds:stamp.changeSeconds,nanoseconds:changed),sha256:item.sha256)
            }
            try verifyFileStamps(stamps,cancelled:cancelled)
            try checkWhileStaging()
            // Native callers reached both actual metadata checks above. The
            // compile-time simulator test entry models just those checks and
            // returns only its distinct disposable test result.
            return .init(support:Self.contractNode(parentNode),reservation:Self.contractNode(reservationNode),
                directory:Self.contractNode(root),files:files,protectionVerified:true,backupExclusionVerified:true)
        }

        /// Stream only the original verified file descriptor's bytes. No
        /// descriptor or URL escapes; after every consumer callback, recheck
        /// bindings and the exact held file stamp before accepting more data.
        func consumeDatedVerifiedFile(_ path: String,snapshot: Snapshot,stamps: [String:FileStamp],
            cancelled: () -> Bool,consume: (Data) throws -> Void) throws {
            guard protectDatedPlaintext,let expected=stamps[path],
                  let item=snapshot.files.first(where:{$0.path==path}) else {throw DatedCopyFailure.scopeUnavailable}
            if cancelled(){throw CancellationError()}
            try checkWhileStaging()
            let (input,before)=try openReadFile(path)
            defer {try? input.close()}
            guard before==expected,before.bytes==item.bytes else {throw DatedCopyFailure.scopeUnavailable}
            let url=datedStageURL.appendingPathComponent(path)
            try verifyDatedOwnedProtection(url,fd:input.fileDescriptor,node:expected.node,directory:false)
            var hash=SHA256(),count:Int64=0
            while true {
                let consumed = try autoreleasepool { () -> Bool in
                    guard let data=try input.read(upToCount:ChunkedBackupRepository.chunkSize),!data.isEmpty else {
                        return false
                    }
                    if cancelled(){throw CancellationError()}
                    guard Int64(data.count)<=item.bytes-count else {throw DatedCopyFailure.scopeUnavailable}
                    hash.update(data:data);count+=Int64(data.count)
                    try consume(data)
                    if cancelled(){throw CancellationError()}
                    var current=stat()
                    guard fstat(input.fileDescriptor,&current)==0,FileStamp(current)==expected
                    else {throw DatedCopyFailure.scopeUnavailable}
                    try checkWhileStaging()
                    try verifyDatedOwnedProtection(url,fd:input.fileDescriptor,node:expected.node,directory:false)
                    return true
                }
                if !consumed {break}
            }
            var current=stat()
            guard fstat(input.fileDescriptor,&current)==0,FileStamp(current)==expected,
                  count==item.bytes,ChunkedBackupRepository.hex(hash.finalize())==item.sha256
            else {throw DatedCopyFailure.scopeUnavailable}
            try verifyDatedOwnedProtection(url,fd:input.fileDescriptor,node:expected.node,directory:false)
            try checkWhileStaging()
        }

        func publishVerified(snapshot: Snapshot, verified: [String: FileStamp], cancelled: () -> Bool) throws {
            try checkWhileStaging()
            guard let reservationFD, try Self.children(reservationFD, maximum: 1) == [Data(stagingName.utf8)] else { throw Self.failure }
            try verifyInventory(snapshot)
            try verifyFileStamps(verified, cancelled: cancelled)
            if cancelled() { throw CancellationError() }
            // No arbitrary callback after independently verified read-back.
            // Exclusive child rename from the pinned reserved private parent,
            // not the mutable caller pathname, never overwrites a destination.
            try checkWhileStaging()
            let moved = stagingName.withCString { from in destinationName.withCString { to in
                #if canImport(Darwin)
                renameatx_np(reservationFD, from, parentFD, to, UInt32(RENAME_EXCL))
                #else
                strapBudgetRenameNoReplace(reservationFD, from, parentFD, to, 1)
                #endif
            } }
            guard moved == 0 else { throw Self.failure }
            // Once renamed, never clean a destination or replacement name.
            published = true
            guard let node = directories[""], let entry = Self.entryStat(parentFD, destinationName),
                  (entry.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR), Node(entry) == node else { throw Self.failure }
            try verifyParentPaths()
            try verifyParentOutsideRepository()
            try verifyReservationEntry()
            try verifyInventory(snapshot)
            try verifyFileStamps(verified, cancelled: { false })
            // Remove only the exact empty owned reservation, preserving any
            // new/unknown entry. Errors after rename leave the proof bytes
            // in place and do not constitute a successful receipt.
            guard try Self.children(reservationFD, maximum: 0).isEmpty else { throw Self.failure }
            try verifyReservationEntry()
            guard reservationName.withCString({ unlinkat(parentFD, $0, AT_REMOVEDIR) }) == 0 else { throw Self.failure }
        }

        // Exact private inspection path only; never published as a restore. Caller uses only
        // verified immutable SQLite and rechecks stage hashes/stamps afterward.
        func verifiedInspectionFilePath(_ name:String)throws->URL {
            try checkWhileStaging()
            guard files[name] != nil else {throw Self.failure}
            return parentURL.appendingPathComponent(reservationName).appendingPathComponent(stagingName).appendingPathComponent(name)
        }
        func removeOwnedInspectionFiles()throws {
            cleanupOwnedFailure()
            do {
                try Self.requireAbsent(parentFD,reservationName)
                try Self.requireAbsent(parentFD,destinationName)
                try verifyParentPaths()
            } catch { throw scratchFailure(.scratchCleanup) }
        }
        /// Failure cleanup only unlinks entries this instance actually created,
        /// using pinned descriptors and exact identities. Changed/replaced or
        /// unexpected entries are retained, not traversed or deleted.
        func cleanupOwnedFailure() {
            guard !published, let reservationFD, (try? verifyReservationEntry()) != nil,
                  (try? verifyParentOutsideRepository()) != nil else { return }
            if stagingFD != nil, (try? verifyStageEntry()) != nil {
                for (path, node) in files {
                    let parts = path.split(separator: "/").map(String.init)
                    guard let name = parts.last, let dir = try? openDirectory(Array(parts.dropLast()), creating: false) else { continue }
                    if let entry = Self.entryStat(dir, name), (entry.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), Node(entry) == node {
                        // The dated scope never cleans a changed/reused same
                        // inode or an uncertain partial write. Its last exact
                        // original-FD stamp, not a new path stamp, is authority.
                        if !protectDatedPlaintext || (datedOwnedStamps[path] != nil && FileStamp(entry)==datedOwnedStamps[path]) {
                            _ = name.withCString { unlinkat(dir, $0, 0) }
                        }
                    }
                    close(dir)
                }
                for path in directories.keys.filter({ !$0.isEmpty }).sorted(by: { $0.split(separator: "/").count > $1.split(separator: "/").count }) {
                    let parts = path.split(separator: "/").map(String.init)
                    guard let name = parts.last, let node = directories[path],
                          let dir = try? openDirectory(Array(parts.dropLast()), creating: false) else { continue }
                    if let entry = Self.entryStat(dir, name), (entry.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR), Node(entry) == node {
                        _ = name.withCString { unlinkat(dir, $0, AT_REMOVEDIR) }
                    }
                    close(dir)
                }
                if (try? verifyStageEntry()) != nil {
                    _ = stagingName.withCString { unlinkat(reservationFD, $0, AT_REMOVEDIR) }
                }
            }
            if (try? verifyReservationEntry()) != nil {
                // Nonempty/unknown/replaced entries prevent removal. Never
                // follow a caller-replaced directory path to delete it.
                _ = reservationName.withCString { unlinkat(parentFD, $0, AT_REMOVEDIR) }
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
    private static func pack(_ data: Data) -> Data {
        var length = compressBound(uLong(data.count))
        var packed = [UInt8](repeating: 0, count: Int(length) + 1)
        let status = data.withUnsafeBytes { source in
            packed.withUnsafeMutableBufferPointer { target in
                compress2(target.baseAddress! + 1, &length,
                          source.bindMemory(to: UInt8.self).baseAddress!, uLong(data.count), 1)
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

    /// Pure version-1 portable-record codec for the disconnected dated ZIP
    /// format proof. The caller still needs receipt, ownership and output
    /// proof; these functions neither open files nor grant backup authority.
    static func encodeDatedPortableRecord(_ data: Data) throws -> Data {
        guard !data.isEmpty,data.count<=chunkSize else {throw receiptEvidenceFailure}
        return pack(data)
    }

    static func decodeDatedPortableRecord(_ record:Data,named name:String,expectedBytes:Int) throws -> Data {
        guard isChunkName(name),expectedBytes>0,expectedBytes<=chunkSize else {throw receiptEvidenceFailure}
        let data=try unpack(record)
        guard data.count==expectedBytes,hex(SHA256.hash(data:data))==name else {throw receiptEvidenceFailure}
        return data
    }

    /// Compresses, then (when keys are set) encrypts with a fresh random nonce.
    private func store(_ data: Data, name: String, budget: Int64) throws -> Int64 {
        var record = Self.pack(data)
        if let keys { record = try BackupCrypto.sealChunk(record, name: name, keys: keys) }
        guard Int64(record.count) <= budget else { throw Self.noSpace }
        try publish(record, to: chunkURL(name))
        return Int64(record.count)
    }

    /// Reads and verifies one chunk. Plain chunks must hash to their name;
    /// encrypted ones must authenticate and match their keyed name.
    private func load(_ name: String, requireEncrypted: Bool = false, strictReceiptSource: Bool = false) throws -> Data {
        let damaged = Failure(message: "Backup data is missing or damaged.")
        guard Self.isChunkName(name) else { throw damaged }
        let url = chunkURL(name)
        let input: FileHandle
        if strictReceiptSource {
            let fm = FileManager.default
            guard (try fm.attributesOfItem(atPath: chunksURL.path)[.type]) as? FileAttributeType == .typeDirectory,
                  (try fm.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.type]) as? FileAttributeType == .typeDirectory else {
                throw Self.receiptEvidenceFailure
            }
            input = try Self.receiptRegularInput(url)
        } else {
            input = try FileHandle(forReadingFrom: url)
        }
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

    private func assemble(_ file: FileEntry, requireEncrypted: Bool, cancelled: () -> Bool,
                          strictReceiptSource: Bool = false, write: (Data) throws -> Void) throws {
        var hash = SHA256()
        var bytes: Int64 = 0
        for name in file.chunks {
            if cancelled() { throw CancellationError() }
            try autoreleasepool {
                let data = try load(name, requireEncrypted: requireEncrypted, strictReceiptSource: strictReceiptSource)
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

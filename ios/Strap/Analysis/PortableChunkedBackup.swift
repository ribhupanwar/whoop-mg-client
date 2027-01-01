import Foundation
import ZIPFoundation

/// Self-contained, plaintext portable transport of the existing content-addressed
/// backup format. This is a full backup, not a diagnostic. Chunk records are
/// small even when the reconstructed history.sqlite exceeds the legacy ZIP cap.
/// Logical file identity and the ordinary restore validation remain unchanged.
enum PortableChunkedBackup {
    static let marker = "portable-snapshot.json"
    static let maximumManifestBytes = 32 * 1024 * 1024
    // Legitimate chunked portable backups (e.g. 27-29 GB STRAP app data) exceed
    // the legacy single-file ZIP cap of 16 GiB. Enforce a 64 GiB logical ceiling
    // here while keeping StrapBackup.manualZIPMaxExpandedBytes (16 GiB) intact
    // for untrusted legacy single-file ZIPs.
    static let maximumLogicalBytes: UInt64 = 64 * 1024 * 1024 * 1024
    // This transport uses ordinary uncompressed ZIP records. Until native
    // ZIP64/provider validation, reject physical ZIP64 independently of the
    // larger logical history size and the existing legacy ZIP path.
    static let maximumPhysicalZIPBytes = UInt64(UInt32.max) - 1
    static let maximumPhysicalEntries = Int(UInt16.max) - 1
    private static let lock = NSLock()

    /// Fresh-preparation admission only. The SQLite standalone copy is an
    /// unavoidable staging operation; capture copies may clone and later
    /// chunks may deduplicate/compress, so their logical bytes are advisory.
    /// Never extrapolate a guaranteed end-to-end space requirement from them.
    struct StorageEstimate: Equatable, Sendable {
        let databaseBytes: UInt64?
        let verifiedCaptureBytes: UInt64?
        let stagingAvailable: UInt64?
        let preparationAvailable: UInt64?

        private var databaseTarget: UInt64? {
            guard let databaseBytes else { return nil }
            let (target, overflow) = databaseBytes.addingReportingOverflow(UInt64(ChunkedBackupRepository.defaultReserveBytes))
            return overflow ? nil : target
        }

        var knownLogicalInputBytes: UInt64? {
            guard let databaseBytes, let verifiedCaptureBytes else { return nil }
            let (total, overflow) = databaseBytes.addingReportingOverflow(verifiedCaptureBytes)
            return overflow ? nil : total
        }

        private static func gib(_ bytes: UInt64) -> String {
            if bytes < 1_048_576 { return "\(bytes) B" }
            if bytes < 1_073_741_824 { return String(format: "%.2f MiB", Double(bytes) / 1_048_576.0) }
            return String(format: "%.2f GiB", Double(bytes) / 1_073_741_824.0)
        }

        /// The standalone SQLite copy starts on the staging volume and the
        /// preparation is retained on the support volume. Check observed
        /// capacity on each, never add them together (they may be the same).
        /// Unknown sizing/space doesn't manufacture a pass or a denial: the
        /// existing actual chunk, ZIP, readback and restore gates remain.
        func requireKnownDatabaseHeadroom() throws {
            guard let target = databaseTarget else { return }
            for (label, available) in [("Temporary backup storage", stagingAvailable),
                                        ("Saved backup preparation storage", preparationAvailable)] {
                if let available, available < target {
                    throw PersistenceDiagnostics.Failure(message:
                        "\(label) has about \(Self.gib(available)) available. Before preparing the current SQLite snapshot, free at least \(Self.gib(target - available)) more (snapshot + 512 MiB reserve). Other files and later verification may need more. Existing data and backups are unchanged.")
                }
            }
        }

        var advisory: String {
            let inputs = knownLogicalInputBytes.map {
                "Known logical input (current SQLite and verified captures only): " + Self.gib($0) + "."
            } ?? "Complete known-input estimate unavailable."
            let local: String
            if let stagingAvailable, let preparationAvailable {
                local = "Observed local staging/preparation capacity: " + Self.gib(min(stagingAvailable, preparationAvailable)) + "."
            } else {
                local = "Local storage estimate partly or wholly unavailable."
            }
            return inputs + " " + local
                + " Legacy/nested captures and other files are not counted; additional chunk, ZIP and read-back space varies. External folder capacity is unknown. Backup keeps its per-stage storage checks."
        }
    }

    enum PendingStatus: Equatable, Sendable {
        case none
        case ready(Date, UUID)
        case incomplete(UUID?)
    }

    /// A verified local backup (single classic ZIP or multipart directory) and
    /// the exact immutable preparation it represents. Delayed external
    /// completion must not clear a different pending job.
    struct PreparedExport: Sendable {
        let url: URL
        let snapshotCreatedAt: Date
        let isMultipart: Bool
        let partCount: Int
        fileprivate let jobID: UUID
        fileprivate let manifestSHA256: String
        fileprivate let snapshotID: String
        private let archiveBytes: Int
        private let archiveSHA256: String

        fileprivate init(url: URL, jobID: UUID, manifestSHA256: String, snapshotID: String,
                         snapshotCreatedAt: Date, archiveRecord: PersistenceDiagnostics.FileRecord,
                         isMultipart: Bool = false, partCount: Int = 1) {
            self.url = url
            self.snapshotCreatedAt = snapshotCreatedAt
            self.isMultipart = isMultipart
            self.partCount = partCount
            self.jobID = jobID
            self.manifestSHA256 = manifestSHA256
            self.snapshotID = snapshotID
            archiveBytes = archiveRecord.bytes
            archiveSHA256 = archiveRecord.sha256
        }

        func matchesArchive(_ record: PersistenceDiagnostics.FileRecord) -> Bool {
            record.bytes == archiveBytes && record.sha256 == archiveSHA256
        }

        var verifiedArchiveIdentity: ExternalBackupTransport.Identity {
            .init(bytes: Int64(archiveBytes), sha256: archiveSHA256)
        }
    }

    private struct Ready: Codable {
        let jobID: UUID
        let manifestSHA256: String
        let date: Date
        var snapshotID: String?
    }

    private static func failure(_ message: String) -> PersistenceDiagnostics.Failure {
        .init(message: message)
    }

    private static func check(_ progress: Progress?) throws {
        if progress?.isCancelled == true { throw CancellationError() }
        try PersistenceDiagnostics.requireMemoryHeadroom(PersistenceDiagnostics.availableMemoryBytes())
    }

    private static func digestValid(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func idValid(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 64 && s.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
        }
    }

    private static func chunkPath(_ name: String) -> String {
        "chunks/" + String(name.prefix(2)) + "/" + name
    }

    struct Layout {
        let snapshot: ChunkedBackupRepository.Snapshot
        let names: Set<String>
        let logicalBytes: UInt64
    }

    /// Do not trust a package's claimed expansion, path or count. This check is
    /// deliberately stricter than the private repository's historical decoder.
    static func validateLayout(_ snapshot: ChunkedBackupRepository.Snapshot) throws -> Layout {
        guard snapshot.version == 1, idValid(snapshot.id),
              snapshot.createdAt.timeIntervalSince1970.isFinite,
              snapshot.files.count <= StrapBackup.manualZIPMaxEntries else {
            throw failure("Unsupported portable backup manifest.")
        }
        let cap = maximumLogicalBytes
        let segment = UInt64(ChunkedBackupRepository.chunkSize)
        var paths = Set<String>(), foldedPaths = Set<String>(), names = Set<String>()
        var logical: UInt64 = 0
        for file in snapshot.files {
            guard file.path == "manifest.json" || StrapBackup.allowedPath(file.path),
                  paths.insert(file.path).inserted,
                  foldedPaths.insert(file.path.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                  file.bytes >= 0, digestValid(file.sha256) else {
                throw failure("Unsafe or duplicate portable backup file.")
            }
            let bytes = UInt64(file.bytes)
            guard bytes <= cap, logical <= cap - bytes,
                  file.chunks.count == Int(bytes / segment + (bytes % segment == 0 ? 0 : 1)),
                  file.chunks.allSatisfy(digestValid),
                  file.path != "manifest.json" || bytes <= UInt64(maximumManifestBytes) else {
                throw failure("Portable backup exceeds safe expansion or chunk limits.")
            }
            logical += bytes
            names.formUnion(file.chunks)
            guard names.count < maximumPhysicalEntries else {
                throw failure("Portable backup exceeds supported archive entry count.")
            }
        }
        // Refuse file/directory aliases rather than relying on filesystem case
        // sensitivity or creating an untrusted file as a parent directory.
        for path in foldedPaths {
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                guard !foldedPaths.contains(parent) else { throw failure("Conflicting portable backup paths.") }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        guard paths.contains("manifest.json"), paths.contains("persisted-records.plist") else {
            throw failure("Portable backup is missing its full restore manifest.")
        }
        return Layout(snapshot: snapshot, names: names, logicalBytes: logical)
    }

    private static func regularSize(_ url: URL, maximum: Int) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let value = attributes[.size] as? NSNumber, value.int64Value >= 0,
              value.int64Value <= Int64(maximum) else {
            throw failure("Portable backup contains an invalid file.")
        }
        return Int(value.int64Value)
    }

    private static func readBounded(_ url: URL, maximum: Int) throws -> Data {
        let count = try regularSize(url, maximum: maximum)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count == count else { throw failure("Incomplete portable backup metadata.") }
        return data
    }

    private static func decode(_ data: Data) throws -> Layout {
        guard data.count <= maximumManifestBytes else { throw failure("Oversized portable backup manifest.") }
        return try validateLayout(JSONDecoder().decode(ChunkedBackupRepository.Snapshot.self, from: data))
    }

    private struct DirectoryEntry: Equatable {
        let bytes: UInt64
        let checksum: UInt32
    }

    /// The ZIPFoundation sequence can end early at a malformed central or local
    /// header. Independently verify the complete ordinary ZIP structure emitted
    /// by this writer: no ZIP64, encryption, comments, extra fields, splitting,
    /// compression/descriptors, hidden gaps or undeclared trailing entries.
    /// Read only fixed headers and bounded UTF-8 paths, not the archive payload.
    private static func classicDirectory(_ url: URL) throws -> [String: DirectoryEntry] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        func invalid() -> PersistenceDiagnostics.Failure {
            failure("Unsupported or damaged portable ZIP directory (ZIP64 is not yet supported).")
        }
        func read(_ offset: UInt64, _ length: Int) throws -> [UInt8] {
            guard offset <= size, UInt64(length) <= size - offset else { throw invalid() }
            try handle.seek(toOffset: offset)
            var data = Data()
            while data.count < length {
                guard let part = try handle.read(upToCount: length - data.count), !part.isEmpty else { throw invalid() }
                data.append(part)
            }
            return Array(data)
        }
        func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
            UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
            UInt32(u16(bytes, offset)) | (UInt32(u16(bytes, offset + 2)) << 16)
        }
        guard size >= 22, size <= maximumPhysicalZIPBytes else { throw invalid() }
        let trailerOffset = size - 22
        let eocd = try read(trailerOffset, 22)
        let count = Int(u16(eocd, 10))
        let centralSize = UInt64(u32(eocd, 12)), centralOffset = UInt64(u32(eocd, 16))
        guard u32(eocd, 0) == 0x06054b50, u16(eocd, 4) == 0, u16(eocd, 6) == 0,
              Int(u16(eocd, 8)) == count, count > 0, count <= maximumPhysicalEntries,
              u16(eocd, 20) == 0, centralOffset <= trailerOffset,
              centralSize == trailerOffset - centralOffset else { throw invalid() }
        var directoryOffset = centralOffset, localOffset: UInt64 = 0
        var entries: [String: DirectoryEntry] = [:]
        for index in 0..<count {
            guard directoryOffset <= trailerOffset, trailerOffset - directoryOffset >= 46 else { throw invalid() }
            let central = try read(directoryOffset, 46)
            let nameLength = Int(u16(central, 28)), bytes = UInt64(u32(central, 24))
            let crc = u32(central, 16), flags = u16(central, 8)
            guard u32(central, 0) == 0x02014b50, u16(central, 6) == 20,
                  flags == 0x0800, u16(central, 10) == 0,
                  u32(central, 20) == u32(central, 24), nameLength > 0, nameLength <= 128,
                  u16(central, 30) == 0, u16(central, 32) == 0, u16(central, 34) == 0,
                  UInt64(u32(central, 42)) == localOffset,
                  UInt64(nameLength) <= trailerOffset - directoryOffset - 46 else { throw invalid() }
            let nameBytes = try read(directoryOffset + 46, nameLength)
            guard let name = String(bytes: nameBytes, encoding: .utf8), entries[name] == nil,
                  (index == 0 ? name == marker : name != marker),
                  bytes <= UInt64(index == 0 ? maximumManifestBytes : ChunkedBackupRepository.chunkSize + 1),
                  localOffset <= centralOffset, centralOffset - localOffset >= 30 + UInt64(nameLength),
                  bytes <= centralOffset - localOffset - 30 - UInt64(nameLength) else { throw invalid() }
            let local = try read(localOffset, 30)
            guard u32(local, 0) == 0x04034b50, u16(local, 4) == 20,
                  u16(local, 6) == flags, u16(local, 8) == 0, u32(local, 14) == crc,
                  u32(local, 18) == u32(central, 20), u32(local, 22) == u32(central, 24),
                  Int(u16(local, 26)) == nameLength, u16(local, 28) == 0,
                  try read(localOffset + 30, nameLength) == nameBytes else { throw invalid() }
            entries[name] = DirectoryEntry(bytes: bytes, checksum: crc)
            localOffset += 30 + UInt64(nameLength) + bytes
            directoryOffset += 46 + UInt64(nameLength)
        }
        guard directoryOffset == trailerOffset, localOffset == centralOffset else { throw invalid() }
        return entries
    }

    /// Validate the complete transport before extracting anything except bounded
    /// manifest metadata. Exact entry inventory, not just referenced chunks.
    private struct Transport {
        let layout: Layout
        let metadata: Data
        let physicalBytes: UInt64
        // Keep only bounded names and byte counts. Retaining ZIP Entry
        // descriptors could also retain arbitrarily large comments/extra fields.
        let directory: [String: DirectoryEntry]
    }

    private static func transport(_ archive: Archive) throws -> Transport {
        let directory = try classicDirectory(archive.url)
        var entries: [String: UInt64] = [:]
        var manifest: Data?
        var physical: UInt64 = 0
        for entry in archive {
            guard entry.type == .file, entries.count < StrapBackup.manualZIPMaxEntries,
                  entries[entry.path] == nil else { throw failure("Unsafe or duplicate portable backup entry.") }
            let bytes = UInt64(entry.uncompressedSize)
            guard directory[entry.path] == DirectoryEntry(bytes: bytes, checksum: entry.checksum) else {
                throw failure("Portable ZIP iterator does not match its declared directory.")
            }
            if entries.isEmpty && entry.path != marker {
                throw failure("Portable backup header must be the first entry.")
            }
            if entry.path == marker {
                guard bytes <= UInt64(maximumManifestBytes) else { throw failure("Oversized portable backup manifest.") }
                var data = Data()
                let checksum = try archive.extract(entry) { chunk in
                    guard chunk.count <= Int(bytes) - data.count else {
                        throw failure("Portable manifest exceeds its declared size.")
                    }
                    data.append(chunk)
                }
                guard data.count == Int(bytes), checksum == entry.checksum else { throw failure("Incomplete or damaged portable manifest.") }
                manifest = data
            } else {
                let parts = entry.path.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 3, parts[0] == "chunks", digestValid(String(parts[2])),
                      parts[1] == parts[2].prefix(2),
                      bytes > 1, bytes <= UInt64(ChunkedBackupRepository.chunkSize + 1) else {
                    throw failure("Invalid portable backup chunk entry.")
                }
            }
            guard bytes <= maximumPhysicalZIPBytes, physical <= maximumPhysicalZIPBytes - bytes else {
                throw failure("Portable backup exceeds supported physical ZIP size.")
            }
            physical += bytes
            entries[entry.path] = bytes
        }
        guard entries.count == directory.count, let manifest else { throw failure("Portable backup directory is incomplete.") }
        let layout = try decode(manifest)
        guard Set(entries.keys) == Set(layout.names.map(chunkPath) + [marker]) else {
            throw failure("Portable backup is missing chunks or contains unexpected entries.")
        }
        return Transport(layout: layout, metadata: manifest, physicalBytes: physical, directory: directory)
    }

    /// Recheck each current entry against the bounded preflight inventory
    /// before constructing any target path. The source ZIP can change between
    /// passes; metadata and every decoded logical file must still match.
    private static func extractRepository(_ archive: Archive, transport: Transport,
                                          staging: URL, cancellation: Progress? = nil) throws -> ChunkedBackupRepository {
        let fm = FileManager.default
        let repository = ChunkedBackupRepository(root: staging.appendingPathComponent("repository", isDirectory: true))
        let manifestURL = repository.root.appendingPathComponent("snapshots/" + transport.layout.snapshot.id + ".json")
        try fm.createDirectory(at: manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try transport.metadata.write(to: manifestURL, options: .atomic)
        guard try classicDirectory(archive.url) == transport.directory else {
            throw failure("Portable ZIP directory changed after preflight.")
        }
        var remaining = transport.directory
        for entry in archive {
            try check(cancellation)
            guard entry.type == .file, let record = remaining.removeValue(forKey: entry.path),
                  record == DirectoryEntry(bytes: UInt64(entry.uncompressedSize), checksum: entry.checksum) else {
                throw failure("Portable backup entry changed after preflight.")
            }
            if entry.path == marker {
                // Verify the same manifest bytes on the extraction pass,
                // without a second full JSON allocation.
                var offset = 0
                let checksum = try archive.extract(entry) { chunk in
                    if cancellation?.isCancelled == true { throw CancellationError() }
                    guard chunk.count <= transport.metadata.count - offset,
                          transport.metadata[offset..<(offset + chunk.count)].elementsEqual(chunk) else {
                        throw failure("Portable backup manifest changed after preflight.")
                    }
                    offset += chunk.count
                }
                guard offset == transport.metadata.count, checksum == record.checksum else {
                    throw failure("Incomplete or damaged portable backup manifest.")
                }
                continue
            }
            let target = repository.root.appendingPathComponent(entry.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: target.path, contents: nil) else {
                throw failure("Cannot stage portable backup chunk.")
            }
            let handle = try FileHandle(forWritingTo: target)
            defer { try? handle.close() }
            var actual: UInt64 = 0
            let checksum = try archive.extract(entry) { chunk in
                if cancellation?.isCancelled == true { throw CancellationError() }
                guard UInt64(chunk.count) <= UInt64(entry.uncompressedSize) - actual else {
                    throw failure("Portable chunk exceeds its declared size.")
                }
                try handle.write(contentsOf: chunk)
                actual += UInt64(chunk.count)
            }
            guard actual == UInt64(entry.uncompressedSize), checksum == record.checksum else {
                throw failure("Incomplete or damaged portable backup chunk.")
            }
        }
        guard remaining.isEmpty else { throw failure("Portable backup entries disappeared after preflight.") }
        return repository
    }

    /// Verifies a packaged portable ZIP strictly in memory (bounded to one
    /// 256 KiB chunk buffer) without re-extracting the repository to disk.
    private static func verifyPackagedChunksInMemory(_ archive: Archive, transport: Transport,
                                                     cancellation: Progress? = nil) throws {
        guard try classicDirectory(archive.url) == transport.directory else {
            throw failure("Portable ZIP directory changed after preflight.")
        }
        var remaining = transport.directory
        for entry in archive {
            try check(cancellation)
            guard entry.type == .file, let record = remaining.removeValue(forKey: entry.path),
                  record == DirectoryEntry(bytes: UInt64(entry.uncompressedSize), checksum: entry.checksum) else {
                throw failure("Portable backup entry changed after preflight.")
            }
            if entry.path == marker {
                var offset = 0
                let checksum = try archive.extract(entry) { chunk in
                    if cancellation?.isCancelled == true { throw CancellationError() }
                    guard chunk.count <= transport.metadata.count - offset,
                          transport.metadata[offset..<(offset + chunk.count)].elementsEqual(chunk) else {
                        throw failure("Portable backup manifest changed after preflight.")
                    }
                    offset += chunk.count
                }
                guard offset == transport.metadata.count, checksum == record.checksum else {
                    throw failure("Incomplete or damaged portable backup manifest.")
                }
                continue
            }
            let expectedName = (entry.path as NSString).lastPathComponent
            var chunkData = Data()
            chunkData.reserveCapacity(Int(min(UInt64(entry.uncompressedSize), UInt64(ChunkedBackupRepository.chunkSize + 1))))
            let checksum = try archive.extract(entry) { part in
                if cancellation?.isCancelled == true { throw CancellationError() }
                guard UInt64(chunkData.count + part.count) <= UInt64(entry.uncompressedSize) else {
                    throw failure("Portable chunk exceeds its declared size.")
                }
                chunkData.append(part)
            }
            guard UInt64(chunkData.count) == UInt64(entry.uncompressedSize), checksum == record.checksum else {
                throw failure("Incomplete or damaged portable backup chunk.")
            }
            try ChunkedBackupRepository.verifyPlainChunkRecord(chunkData, expectedName: expectedName)
        }
        guard remaining.isEmpty else { throw failure("Portable backup entries disappeared after preflight.") }
    }

    /// Only the disposable private extraction tree is written. The package,
    /// live history and any older backup are never altered.
    static func inspect(_ archive: Archive, staging: URL) throws -> StrapBackup.Preview {
        let fm = FileManager.default
        let transport = try transport(archive)
        let layout = transport.layout, physical = transport.physicalBytes
        let parent = staging.deletingLastPathComponent()
        let restored = parent.appendingPathComponent("restore-preview-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        let reserve = ChunkedBackupRepository.defaultReserveBytes
        guard let free = ChunkedBackupRepository.freeBytes(staging), free > reserve,
              physical <= UInt64(free - reserve), layout.logicalBytes <= UInt64(free - reserve) - physical else {
            throw failure("Insufficient free storage to verify and restore this portable backup.")
        }
        do {
            let repository = try extractRepository(archive, transport: transport, staging: staging)
            // The existing repository checks each decoded chunk and complete
            // logical file digest before publishing the restored temporary tree.
            try repository.materialize(layout.snapshot.id, to: restored)
            var preview = try StrapBackup.validate(restored)
            preview.isDisposable = true
            return preview
        } catch {
            try? fm.removeItem(at: restored)
            throw error
        }
    }

    private static func pending(_ support: URL) -> URL {
        support.appendingPathComponent("portable-backup-pending", isDirectory: true)
    }

    private static func readyURL(_ root: URL) -> URL { root.appendingPathComponent("ready.json") }
    private static func jobURL(_ root: URL) -> URL { root.appendingPathComponent("job.json") }

    private static func readJobID(_ root: URL) throws -> UUID {
        try JSONDecoder().decode(UUID.self, from: readBounded(jobURL(root), maximum: 256))
    }

    private static func readReady(_ root: URL) throws -> Ready {
        let ready = try JSONDecoder().decode(Ready.self, from: readBounded(readyURL(root), maximum: 8 * 1024))
        guard try readJobID(root) == ready.jobID, digestValid(ready.manifestSHA256), ready.date.timeIntervalSince1970.isFinite,
              ready.snapshotID.map(idValid) ?? true else { throw failure("Invalid saved backup preparation.") }
        return ready
    }

    static func pendingStatus(support: URL) -> PendingStatus {
        let root = pending(support)
        guard FileManager.default.fileExists(atPath: root.path) else { return .none }
        return (try? readReady(root)).map { .ready($0.date, $0.jobID) } ?? .incomplete(try? readJobID(root))
    }

    /// Explicit UI discard removes only a private, derived pending job; never
    /// a raw capture, previous backup, or user-selected external destination.
    @discardableResult
    static func discardPending(support: URL, expected: PendingStatus) throws -> Bool {
        guard lock.try() else { throw failure("A portable backup operation is running.") }
        defer { lock.unlock() }
        guard expected != .none, pendingStatus(support: support) == expected else { return false }
        // A damaged/unidentified directory is not proof of ownership. Normal
        // interrupted preparation always has a job ID before root publication.
        if case .incomplete(nil) = expected {
            throw failure("Unrecognized backup preparation; no files were removed.")
        }
        try FileManager.default.removeItem(at: pending(support))
        return true
    }

    /// Used only after the external copy of this ZIP verifies. If another view
    /// explicitly discarded/replaced the preparation while the copy was in
    /// flight, its successful old callback is not authority to delete the new
    /// snapshot. Compare receipt and remove under one lock.
    @discardableResult
    static func discardPending(support: URL, matching export: PreparedExport) throws -> Bool {
        guard lock.try() else { throw failure("A portable backup operation is running.") }
        defer { lock.unlock() }
        let root = pending(support)
        guard let current = try? readReady(root), current.jobID == export.jobID,
              current.manifestSHA256 == export.manifestSHA256,
              current.snapshotID == export.snapshotID else { return false }
        try FileManager.default.removeItem(at: root)
        return true
    }

    /// Fresh preparation must use exactly the same manual runtime proof and
    /// online SQLite snapshot as legacy ZIP. A previous snapshot is never
    /// silently returned as a fresh backup.
    static func start(support: URL, documents: URL, backupProof: BackupCaptureVerification,
                      cancellation: Progress? = nil, defaults: UserDefaults = .standard,
                      destinationDirectory: URL = FileManager.default.temporaryDirectory,
                      storageAvailableBytes: (URL) -> Int64? = ChunkedBackupRepository.freeBytes,
                      reportStorage: (String) -> Void = { _ in }) throws -> PreparedExport {
        guard lock.try() else { throw failure("A portable backup operation is running.") }
        defer { lock.unlock() }
        let root = pending(support)
        guard !FileManager.default.fileExists(atPath: root.path) else {
            throw failure("An earlier backup is pending. Resume its saved snapshot or explicitly discard it first.")
        }
        try check(cancellation)
        let estimate = StorageEstimate(
            databaseBytes: PersistenceDiagnostics.estimatedSQLiteSnapshotBytes(
                support.appendingPathComponent("strap-history-v18.sqlite")),
            verifiedCaptureBytes: backupProof.knownRequiredCaptureBytes,
            stagingAvailable: storageAvailableBytes(destinationDirectory).flatMap { UInt64(exactly: $0) },
            preparationAvailable: storageAvailableBytes(support).flatMap { UInt64(exactly: $0) })
        try estimate.requireKnownDatabaseHeadroom()
        reportStorage(estimate.advisory)
        try check(cancellation)
        var completed: PreparedExport?
        let url = try PersistenceDiagnostics.write(support: support, documents: documents,
            preferenceSource: { .defaults(defaults) }, destinationDirectory: destinationDirectory,
            fullBackup: true, defaults: defaults, cancellation: cancellation, backupCaptureVerification: backupProof,
            packager: { folder, _ in
                try check(cancellation)
                // Validate the exact already captured tree before ownership transfer.
                let metadata = try readBounded(folder.appendingPathComponent("manifest.json"), maximum: maximumManifestBytes)
                let validated = try StrapBackup.validate(folder).manifest
                let jobID = UUID()
                let reservation = root.deletingLastPathComponent()
                    .appendingPathComponent(".portable-preparation-" + jobID.uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: reservation, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: reservation) }
                // Publish the unique ownership marker before moving any saved
                // snapshot into the pending root. Even an incomplete job has
                // its own identity for a delayed discard confirmation.
                var excluded = reservation
                var resource = URLResourceValues()
                resource.isExcludedFromBackup = true
                try excluded.setResourceValues(resource)
                try JSONEncoder().encode(jobID).write(to: jobURL(reservation), options: .atomic)
                try FileManager.default.moveItem(at: reservation, to: root)
                try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("snapshot", isDirectory: true))
                let ready = Ready(jobID: jobID, manifestSHA256: PersistenceDiagnostics.digest(metadata),
                                  date: validated.createdAt, snapshotID: nil)
                try JSONEncoder().encode(ready).write(to: readyURL(root), options: .atomic)
                let result = try finish(root: root, cancellation: cancellation, destinationDirectory: destinationDirectory)
                completed = result
                return result.url
            })
        guard let completed, completed.url == url else { throw failure("Missing verified portable backup receipt.") }
        return completed
    }

    /// Resume only an explicit previous prepared snapshot. A fresh request
    /// must run start and the live writer fence again. Chunks already committed
    /// are reverified/reused; interrupted ZIP creation starts a new ZIP.
    static func resume(support: URL, expected: PendingStatus, cancellation: Progress? = nil,
                       destinationDirectory: URL = FileManager.default.temporaryDirectory) throws -> PreparedExport {
        guard lock.try() else { throw failure("A portable backup operation is running.") }
        defer { lock.unlock() }
        // The button describes a specific saved date and job. Do not silently
        // export a replacement prepared by another view after that selection.
        guard case .ready = expected, pendingStatus(support: support) == expected else {
            throw failure("Saved backup preparation changed. Review the current snapshot before resuming.")
        }
        return try finish(root: pending(support), cancellation: cancellation, destinationDirectory: destinationDirectory)
    }

    static func finish(root: URL, cancellation: Progress?, destinationDirectory: URL,
                       maxSingleZIPBytes: UInt64 = maximumPhysicalZIPBytes,
                       maxSingleZIPEntries: Int = maximumPhysicalEntries,
                       maxPartBytes: Int64 = MultipartBackupArchive.defaultMaxPartBytes,
                       maxPartEntries: Int = MultipartBackupArchive.defaultMaxPartEntries) throws -> PreparedExport {
        try check(cancellation)
        var ready = try readReady(root)
        let folder = root.appendingPathComponent("snapshot", isDirectory: true)
        let metadata = try readBounded(folder.appendingPathComponent("manifest.json"), maximum: maximumManifestBytes)
        guard PersistenceDiagnostics.digest(metadata) == ready.manifestSHA256 else {
            throw failure("Saved backup preparation changed; no archive published.")
        }
        let manifest = try StrapBackup.validate(folder).manifest
        guard manifest.createdAt == ready.date else { throw failure("Saved backup identity changed.") }
        let listed = manifest.files.filter { !$0.path.hasPrefix("source-inventory/") }
        let expected = listed + [.init(path: "manifest.json", bytes: metadata.count, sha256: ready.manifestSHA256)]
        // Check logical admission BEFORE writing potentially huge repository chunks.
        var total: UInt64 = 0
        guard expected.count <= StrapBackup.manualZIPMaxEntries else { throw failure("Too many portable backup files.") }
        for file in expected {
            let cap = maximumLogicalBytes
            guard file.bytes >= 0, UInt64(file.bytes) <= cap, total <= cap - UInt64(file.bytes) else {
                throw failure("Portable backup exceeds supported logical expansion (64 GiB).")
            }
            total += UInt64(file.bytes)
        }
        var repository = ChunkedBackupRepository(root: root.appendingPathComponent("repository", isDirectory: true))
        repository.compressionLevel = 6
        // A completed commit can be reused from the exact same saved snapshot.
        // If the persisted index is damaged, rebuild from the verified source.
        let expectedByPath = Dictionary(uniqueKeysWithValues: expected.map { ($0.path, $0) })
        func matches(_ layout: Layout) -> Bool {
            layout.snapshot.files.count == expected.count && layout.snapshot.files.allSatisfy {
                guard let record = expectedByPath[$0.path] else { return false }
                return Int64(record.bytes) == $0.bytes && record.sha256 == $0.sha256
            }
        }
        func layoutForID(_ id: String) throws -> Layout {
            guard idValid(id) else { throw failure("Invalid saved backup snapshot ID.") }
            let url = repository.root.appendingPathComponent("snapshots/" + id + ".json")
            let layout = try decode(readBounded(url, maximum: maximumManifestBytes))
            guard layout.snapshot.id == id, matches(layout) else { throw failure("Saved backup snapshot identity changed.") }
            return layout
        }
        var prepared: Layout?
        if let id = ready.snapshotID { prepared = try? layoutForID(id) }
        if let candidate = prepared {
            do {
                try repository.verify(candidate.snapshot.id, cancelled: { cancellation?.isCancelled == true })
            } catch is CancellationError { throw CancellationError() }
            catch { prepared = nil }
        }
        if prepared == nil {
            let result = try repository.commit(folder: folder,
                files: expected.map { .init(path: $0.path, expectedSHA256: $0.sha256) },
                now: ready.date, cancelled: { cancellation?.isCancelled == true })
            let layout = try validateLayout(result.snapshot)
            guard matches(layout) else { throw failure("Backup snapshot does not match its saved source.") }
            ready.snapshotID = layout.snapshot.id
            try JSONEncoder().encode(ready).write(to: readyURL(root), options: .atomic)
            prepared = layout
        }
        guard let layout = prepared else { throw failure("Missing prepared backup snapshot.") }
        // Retain the verified preparation until the person explicitly discards
        // this private job. A verified Files read-back does not prove upload.
        // A relaunch / failed provider copy can resume the same saved date.
        let output = try packageAuto(layout: layout, repository: repository,
                                     destinationDirectory: destinationDirectory,
                                     maxPartBytes: maxPartBytes,
                                     maxPartEntries: maxPartEntries,
                                     maxSingleZIPBytes: maxSingleZIPBytes,
                                     maxSingleZIPEntries: maxSingleZIPEntries,
                                     cancellation: cancellation,
                                     alreadyVerified: true)
        switch output {
        case .singleZIP(let url):
            let record = try PersistenceDiagnostics.fileRecord(url, relativePath: "archive", cancellation: cancellation)
            return PreparedExport(url: url, jobID: ready.jobID, manifestSHA256: ready.manifestSHA256,
                                  snapshotID: layout.snapshot.id, snapshotCreatedAt: layout.snapshot.createdAt,
                                  archiveRecord: record, isMultipart: false, partCount: 1)
        case .multipart(let directoryURL, let partCount, _):
            let manifestURL = directoryURL.appendingPathComponent(MultipartBackupArchive.manifestName)
            let record = try PersistenceDiagnostics.fileRecord(manifestURL,
                                                               relativePath: MultipartBackupArchive.manifestName,
                                                               cancellation: cancellation)
            return PreparedExport(url: directoryURL, jobID: ready.jobID, manifestSHA256: ready.manifestSHA256,
                                  snapshotID: layout.snapshot.id, snapshotCreatedAt: layout.snapshot.createdAt,
                                  archiveRecord: record, isMultipart: true, partCount: partCount)
        }
    }

    /// Stream the existing compressed chunk records as stored ZIP entries, and
    /// read back every stored byte in bounded memory before the unique final filename is visible.
    private static func package(_ layout: Layout, repository: ChunkedBackupRepository,
                        cancellation: Progress? = nil, destinationDirectory: URL,
                        alreadyVerified: Bool = false) throws -> URL {
        // Validate even a caller-constructed Layout; its chunk inventory cannot
        // override the actual verified repository manifest.
        let layout = try validateLayout(layout.snapshot)
        if !alreadyVerified {
            try repository.verify(layout.snapshot.id, cancelled: { cancellation?.isCancelled == true })
        }
        let fm = FileManager.default
        let source = repository.root.appendingPathComponent("snapshots/" + layout.snapshot.id + ".json")
        let metadata = try readBounded(source, maximum: maximumManifestBytes)
        let actual = try decode(metadata)
        guard actual.snapshot.id == layout.snapshot.id, actual.snapshot.files == layout.snapshot.files,
              actual.snapshot.createdAt == layout.snapshot.createdAt else {
            throw failure("Portable backup manifest changed during packaging.")
        }
        let folder = repository.root.appendingPathComponent(marker)
        try metadata.write(to: folder, options: .atomic)
        defer { try? fm.removeItem(at: folder) }
        let paths = [marker] + layout.names.sorted().map(chunkPath)
        var expected: [PersistenceDiagnostics.FileRecord] = []
        var total: UInt64 = 0
        for path in paths {
            try check(cancellation)
            let url = repository.root.appendingPathComponent(path)
            _ = try regularSize(url, maximum: path == marker ? maximumManifestBytes : ChunkedBackupRepository.chunkSize + 1)
            let record = try PersistenceDiagnostics.fileRecord(url, relativePath: path, cancellation: cancellation)
            expected.append(record)
            total += UInt64(record.bytes)
        }
        try StrapBackup.validateManualZIPEntries(expected.map { UInt64($0.bytes) })
        let reserve = ChunkedBackupRepository.defaultReserveBytes
        // Exact classic stored ZIP overhead for the deliberately restricted
        // format. Reject before generating any unsupported ZIP64 archive.
        let overhead = UInt64(paths.reduce(22) { $0 + 76 + 2 * $1.utf8.count })
        guard paths.count <= maximumPhysicalEntries, total <= maximumPhysicalZIPBytes,
              overhead <= maximumPhysicalZIPBytes - total else {
            throw failure("Portable ZIP would exceed the supported physical archive size (ZIP64 not yet validated); saved preparation retained.")
        }
        // These fixed paths are owned only by the private pending repository.
        // After a crash, resume can clean its own interrupted packaging files
        // rather than guessing which shared temporary/external ZIPs are ours.
        let partial = repository.root.appendingPathComponent("portable-export.zip.partial")
        let verification = repository.root.appendingPathComponent("portable-verify", isDirectory: true)
        for owned in [partial, verification] where fm.fileExists(atPath: owned.path) {
            try fm.removeItem(at: owned)
        }
        guard let free = ChunkedBackupRepository.freeBytes(repository.root), free > reserve,
              let destinationFree = ChunkedBackupRepository.freeBytes(destinationDirectory), destinationFree > reserve,
              total + overhead <= UInt64(free - reserve), total + overhead <= UInt64(destinationFree - reserve) else {
            throw failure("Insufficient storage to package portable backup; saved preparation retained.")
        }
        let final = destinationDirectory.appendingPathComponent("STRAP-large-backup-" + UUID().uuidString + ".zip")
        do {
            do {
                let archive = try Archive(url: partial, accessMode: .create)
                for path in paths {
                    try check(cancellation)
                    try archive.addEntry(with: path, relativeTo: repository.root, compressionMethod: .none,
                                         progress: cancellation)
                }
            }
            try PersistenceDiagnostics.verifyPackagedArchive(partial, expected: expected, cancellation: cancellation)
            try check(cancellation)
            // Stream-verify manifest bytes, classic ZIP structure, and every
            // chunk's decoded SHA-256 name in memory (no full portable-verify/ copy).
            let archive = try Archive(url: partial, accessMode: .read)
            let copied = try transport(archive)
            guard copied.layout.snapshot.id == layout.snapshot.id,
                  copied.layout.snapshot.files == layout.snapshot.files,
                  copied.layout.snapshot.createdAt == layout.snapshot.createdAt else {
                throw failure("Portable backup read-back identity changed.")
            }
            try verifyPackagedChunksInMemory(archive, transport: copied, cancellation: cancellation)
            try check(cancellation)
            try fm.moveItem(at: partial, to: final)
            return final
        } catch {
            try? fm.removeItem(at: partial)
            throw error
        }
    }

    // MARK: - Multipart Classic-ZIP Transport (> 4 GiB / > 65,534 entries)

    enum PackagedOutput: Equatable {
        case singleZIP(URL)
        case multipart(directory: URL, partCount: Int, totalLogicalBytes: Int64)
    }

    static func requiresMultipart(entryCount: Int, totalBytes: UInt64, overheadBytes: UInt64,
                                  maxSingleZIPBytes: UInt64 = maximumPhysicalZIPBytes,
                                  maxSingleZIPEntries: Int = maximumPhysicalEntries) -> Bool {
        if entryCount > maxSingleZIPEntries || totalBytes > maxSingleZIPBytes {
            return true
        }
        return overheadBytes > maxSingleZIPBytes - totalBytes
    }

    /// Automatically emits a classic single ZIP when within classic limits,
    /// or a verified `strap-multipart-backup-v1` directory when exceeding
    /// 4 GiB physical bytes or 65,534 entries.
    static func packageAuto(
        layout: Layout,
        repository: ChunkedBackupRepository,
        destinationDirectory: URL,
        maxPartBytes: Int64 = MultipartBackupArchive.defaultMaxPartBytes,
        maxPartEntries: Int = MultipartBackupArchive.defaultMaxPartEntries,
        maxSingleZIPBytes: UInt64 = maximumPhysicalZIPBytes,
        maxSingleZIPEntries: Int = maximumPhysicalEntries,
        cancellation: Progress? = nil,
        alreadyVerified: Bool = false
    ) throws -> PackagedOutput {
        let validated = try validateLayout(layout.snapshot)
        let paths = [marker] + validated.names.sorted().map(chunkPath)
        let overhead = UInt64(paths.reduce(22) { $0 + 76 + 2 * $1.utf8.count })
        let manifestSource = repository.root.appendingPathComponent("snapshots/" + validated.snapshot.id + ".json")
        var estimatedBytes: UInt64 = 0
        for path in paths {
            try check(cancellation)
            let url = path == marker ? manifestSource : repository.root.appendingPathComponent(path)
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value {
                let (sum, overflow) = estimatedBytes.addingReportingOverflow(size)
                estimatedBytes = overflow ? UInt64.max : sum
            }
        }
        if requiresMultipart(entryCount: paths.count, totalBytes: estimatedBytes, overheadBytes: overhead,
                             maxSingleZIPBytes: maxSingleZIPBytes, maxSingleZIPEntries: maxSingleZIPEntries) {
            let result = try packageMultipart(
                layout: validated,
                repository: repository,
                destinationDirectory: destinationDirectory,
                maxPartBytes: maxPartBytes,
                maxPartEntries: maxPartEntries,
                cancellation: cancellation,
                alreadyVerified: alreadyVerified
            )
            return .multipart(directory: result.directory, partCount: result.manifest.partCount,
                              totalLogicalBytes: result.manifest.totalLogicalBytes)
        }
        let zipURL = try package(validated, repository: repository, cancellation: cancellation,
                                 destinationDirectory: destinationDirectory, alreadyVerified: alreadyVerified)
        return .singleZIP(zipURL)
    }

    /// Packages a validated chunked repository snapshot into verified classic-ZIP
    /// parts (`strap-multipart-backup-v1`) so backups exceeding 4 GiB or 65,534
    /// entries remain directly readable across Google Drive, Dropbox, and iCloud Drive.
    @discardableResult
    static func packageMultipart(
        layout: Layout,
        repository: ChunkedBackupRepository,
        destinationDirectory: URL,
        maxPartBytes: Int64 = MultipartBackupArchive.defaultMaxPartBytes,
        maxPartEntries: Int = MultipartBackupArchive.defaultMaxPartEntries,
        cancellation: Progress? = nil,
        alreadyVerified: Bool = false
    ) throws -> (directory: URL, manifest: MultipartBackupArchive.Manifest) {
        let validated = try validateLayout(layout.snapshot)
        if !alreadyVerified {
            try repository.verify(validated.snapshot.id, cancelled: { cancellation?.isCancelled == true })
        }
        let fm = FileManager.default
        let source = repository.root.appendingPathComponent("snapshots/" + validated.snapshot.id + ".json")
        let metadata = try readBounded(source, maximum: maximumManifestBytes)
        let markerURL = repository.root.appendingPathComponent(marker)
        try metadata.write(to: markerURL, options: .atomic)
        defer { try? fm.removeItem(at: markerURL) }
        let paths = [marker] + validated.names.sorted().map(chunkPath)
        var totalPhysical: UInt64 = 0
        for path in paths {
            let url = repository.root.appendingPathComponent(path)
            let size = UInt64(try regularSize(url, maximum: path == marker ? maximumManifestBytes : ChunkedBackupRepository.chunkSize + 1))
            let (sum, overflow) = totalPhysical.addingReportingOverflow(size)
            guard !overflow else { throw failure("Multipart backup size overflow; saved preparation retained.") }
            totalPhysical = sum
        }
        let reserve = ChunkedBackupRepository.defaultReserveBytes
        guard let destinationFree = ChunkedBackupRepository.freeBytes(destinationDirectory),
              destinationFree > reserve,
              totalPhysical <= UInt64(destinationFree - reserve) else {
            throw failure("Insufficient storage to package multipart backup; saved preparation retained.")
        }
        let outputDir = destinationDirectory.appendingPathComponent("STRAP-multipart-backup-" + UUID().uuidString, isDirectory: true)
        do {
            let manifest = try MultipartBackupArchive.createArchive(
                sourceRoot: repository.root,
                relativePaths: paths,
                outputDirectory: outputDir,
                snapshotID: validated.snapshot.id,
                maxPartBytes: maxPartBytes,
                maxPartEntries: maxPartEntries,
                cancellation: cancellation
            )
            _ = try MultipartBackupArchive.verifyArchive(at: outputDir, cancellation: cancellation)
            return (outputDir, manifest)
        } catch {
            try? fm.removeItem(at: outputDir)
            throw error
        }
    }

    /// Verifies and restores a `strap-multipart-backup-v1` directory through
    /// the existing `ChunkedBackupRepository` + `StrapBackup.validate` pipeline.
    static func inspectMultipart(
        directory: URL,
        staging: URL,
        cancellation: Progress? = nil
    ) throws -> StrapBackup.Preview {
        let fm = FileManager.default
        let repoStaging = staging.appendingPathComponent("repository", isDirectory: true)
        let restored = staging.deletingLastPathComponent()
            .appendingPathComponent("restore-preview-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        let manifest = try MultipartBackupArchive.restoreArchive(
            from: directory,
            to: repoStaging,
            overwrite: true,
            cancellation: cancellation
        )
        let markerURL = repoStaging.appendingPathComponent(marker)
        let metadata = try readBounded(markerURL, maximum: maximumManifestBytes)
        let layout = try decode(metadata)
        guard layout.snapshot.id == manifest.snapshotID else {
            throw failure("Multipart snapshot ID mismatch.")
        }
        let snapshotManifestURL = repoStaging.appendingPathComponent("snapshots/" + layout.snapshot.id + ".json")
        try fm.createDirectory(at: snapshotManifestURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try metadata.write(to: snapshotManifestURL, options: .atomic)
        let repository = ChunkedBackupRepository(root: repoStaging)
        do {
            try repository.materialize(layout.snapshot.id, to: restored)
            var preview = try StrapBackup.validate(restored)
            preview.isDisposable = true
            return preview
        } catch {
            try? fm.removeItem(at: restored)
            throw error
        }
    }
}

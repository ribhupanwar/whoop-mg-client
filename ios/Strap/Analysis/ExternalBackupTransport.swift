import Foundation
import CryptoKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// User-directed system Files export of an already verified local ZIP.
/// A system picker callback is a handoff, not proof of destination bytes,
/// current availability or remote upload. STRAP never writes provider paths.
enum ExternalBackupTransport {
    static let receiptKey = "strap.backup.filesHandoffReceipt.v1"
    private static let bufferBytes = 256 * 1024

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Identity: Codable, Equatable, Sendable {
        let bytes: Int64
        let sha256: String
        var isValid: Bool {
            bytes > 0 && sha256.utf8.count == 64
                && sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }

    struct Request: Identifiable, Equatable, Sendable {
        let id: UUID
        let localZIP: URL
        let archive: Identity
        let snapshotCreatedAt: Date
        let isMultipart: Bool

        init(id: UUID, localZIP: URL, archive: Identity, snapshotCreatedAt: Date, isMultipart: Bool = false) {
            self.id = id
            self.localZIP = localZIP
            self.archive = archive
            self.snapshotCreatedAt = snapshotCreatedAt
            self.isMultipart = isMultipart
        }
    }

    enum Outcome: Equatable, Sendable { case handedOff, cancelled }

    struct Completion: Equatable, Sendable {
        let requestID: UUID
        let outcome: Outcome
        let callbackAt: Date
    }

    /// Bound to one UIViewControllerRepresentable coordinator. Dismantle
    /// may arrive after its delegate, or after an unrelated sheet begins.
    struct PickerLifecycle {
        let requestID: UUID
        private var finished = false

        init(requestID: UUID) { self.requestID = requestID }

        mutating func finish(_ outcome: Outcome, callbackAt: Date = Date()) -> Completion? {
            guard !finished else { return nil }
            finished = true
            return Completion(requestID: requestID, outcome: outcome, callbackAt: callbackAt)
        }
    }

    /// Only the currently presented picker can consume its request. A late
    /// delegate or dismissal cannot complete a newer export.
    struct Gate {
        private(set) var active: Request?

        mutating func begin(_ request: Request) -> Bool {
            guard active == nil else { return false }
            active = request
            return true
        }

        mutating func take(_ id: UUID) -> Request? {
            guard let active, active.id == id else { return nil }
            self.active = nil
            return active
        }
    }

    /// Local history of the system export handoff only. No provider URL,
    /// bookmark, credential, or verified-destination/remote-success flag.
    struct Receipt: Codable, Equatable, Sendable {
        let version: Int
        let requestID: UUID
        let archive: Identity
        let snapshotCreatedAt: Date
        let handedOffAt: Date
        var isValid: Bool {
            version == 1 && archive.isValid && snapshotCreatedAt.timeIntervalSince1970.isFinite
                && handedOffAt.timeIntervalSince1970.isFinite
        }
    }

    static func lastReceipt(defaults: UserDefaults = .standard) -> Receipt? {
        guard let data = defaults.data(forKey: receiptKey), data.count <= 4096,
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.isValid else { return nil }
        return receipt
    }

    /// Informational local receipt, never authority to delete/archive data.
    @discardableResult
    static func record(_ receipt: Receipt, defaults: UserDefaults = .standard) throws -> Bool {
        guard receipt.isValid else { return false }
        if let prior = lastReceipt(defaults: defaults),
           prior.requestID == receipt.requestID || prior.handedOffAt > receipt.handedOffAt { return false }
        let data = try JSONEncoder().encode(receipt)
        guard data.count <= 4096 else { throw Failure(message: "Invalid Files handoff receipt.") }
        defaults.set(data, forKey: receiptKey)
        return true
    }

    private static func check(_ progress: Progress?) throws {
        if progress?.isCancelled == true { throw CancellationError() }
    }

    private static func regularFileDigest(_ url: URL, maxBytes: Int64?, label: String,
                                          cancellation: Progress? = nil) throws -> (identity: Identity, data: Data?) {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? input.close() }
        var fileStat = stat()
        guard fstat(descriptor, &fileStat) == 0, (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_size > 0, let size = Int64(exactly: fileStat.st_size) else {
            throw Failure(message: "\(label) is not a complete regular file.")
        }
        if let maxBytes, size > maxBytes {
            throw Failure(message: "\(label) exceeds the supported metadata limit.")
        }
        var whole = SHA256()
        var count: Int64 = 0
        var collected = maxBytes != nil ? Data() : nil
        collected?.reserveCapacity(Int(min(size, maxBytes ?? 0)))
        while count < size {
            try check(cancellation)
            let captured = try autoreleasepool { () -> Int in
                let limit = Int(min(Int64(bufferBytes), size - count))
                guard let data = try input.read(upToCount: limit), !data.isEmpty, data.count <= limit else {
                    throw Failure(message: "\(label) ended before its recorded size.")
                }
                whole.update(data: data)
                collected?.append(data)
                return data.count
            }
            count += Int64(captured)
        }
        guard (try input.read(upToCount: 1) ?? Data()).isEmpty else {
            throw Failure(message: "\(label) changed during verification.")
        }
        try check(cancellation)
        return (Identity(bytes: count, sha256: whole.finalize().map { String(format: "%02x", $0) }.joined()), collected)
    }

    private static func isInsideTemporaryDirectory(_ url: URL) -> Bool {
        let root = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        return url.isFileURL && resolved.count > root.count && resolved.starts(with: root)
    }

    /// Identity of a regular, already app-generated ZIP in our own temporary
    /// directory. Reject an external URL, symlink or FIFO; read a bounded
    /// buffer and the exact captured length, not arbitrary archive contents.
    static func identity(of url: URL, cancellation: Progress? = nil) throws -> Identity {
        try check(cancellation)
        guard url.pathExtension.lowercased() == "zip", isInsideTemporaryDirectory(url) else {
            throw Failure(message: "Files handoff requires a verified app-generated local ZIP.")
        }
        return try regularFileDigest(url, maxBytes: nil, label: "Backup ZIP", cancellation: cancellation).identity
    }

    /// Identity of an app-generated `strap-multipart-backup-v1` directory in
    /// our own temporary directory. Validates manifest integrity, digest, and
    /// that every declared classic-ZIP part exists with its recorded byte size.
    static func multipartIdentity(of directory: URL, cancellation: Progress? = nil) throws -> Identity {
        try check(cancellation)
        guard isInsideTemporaryDirectory(directory) else {
            throw Failure(message: "Files handoff requires a verified app-generated multipart backup folder.")
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            throw Failure(message: "Multipart backup folder is unavailable.")
        }
        let manifestURL = directory.appendingPathComponent(MultipartBackupArchive.manifestName)
        let manifestRead = try regularFileDigest(manifestURL, maxBytes: Int64(PortableChunkedBackup.maximumManifestBytes),
                                                 label: "Multipart manifest", cancellation: cancellation)
        guard let manifestData = manifestRead.data,
              let manifest = try? JSONDecoder().decode(MultipartBackupArchive.Manifest.self, from: manifestData) else {
            throw Failure(message: "Multipart backup manifest is unreadable.")
        }
        try MultipartBackupArchive.validateManifest(manifest)
        for part in manifest.parts {
            try check(cancellation)
            let partURL = directory.appendingPathComponent(part.filename)
            let descriptor = open(partURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else {
                throw Failure(message: "Multipart backup part is missing: " + part.filename)
            }
            defer { close(descriptor) }
            var partStat = stat()
            guard fstat(descriptor, &partStat) == 0, (partStat.st_mode & S_IFMT) == S_IFREG,
                  Int64(exactly: partStat.st_size) == part.partBytes else {
                throw Failure(message: "Multipart backup part size changed: " + part.filename)
            }
        }
        return manifestRead.identity
    }

    /// The expected identity came from the portable verified receipt or the
    /// ordinary local archive validated before/after its inspection. The
    /// source ZIP has a unique app-private name, and no writer modifies it.
    static func prepare(_ zip: URL, expected: Identity, snapshotCreatedAt: Date,
                        cancellation: Progress? = nil, id: UUID = UUID()) throws -> Request {
        guard expected.isValid, snapshotCreatedAt.timeIntervalSince1970.isFinite,
              try identity(of: zip, cancellation: cancellation) == expected else {
            throw Failure(message: "Local ZIP no longer matches the verified backup.")
        }
        return Request(id: id, localZIP: zip, archive: expected, snapshotCreatedAt: snapshotCreatedAt, isMultipart: false)
    }

    /// Prepares a user-directed Files export request for a verified local
    /// `strap-multipart-backup-v1` directory without weakening `.zip` checks.
    static func prepareMultipart(_ directory: URL, expected: Identity, snapshotCreatedAt: Date,
                                 cancellation: Progress? = nil, id: UUID = UUID()) throws -> Request {
        guard expected.isValid, snapshotCreatedAt.timeIntervalSince1970.isFinite,
              try multipartIdentity(of: directory, cancellation: cancellation) == expected else {
            throw Failure(message: "Local multipart backup no longer matches the verified backup.")
        }
        return Request(id: id, localZIP: directory, archive: expected, snapshotCreatedAt: snapshotCreatedAt, isMultipart: true)
    }

    /// Recheck the original app-private archive after the system picker signals
    /// handoff. Never inspect a destination URL supplied by the picker or say
    /// that the provider has saved/uploaded the file.
    static func receipt(for request: Request, outcome: Outcome, callbackAt: Date,
                        cancellation: Progress? = nil) throws -> Receipt? {
        guard outcome == .handedOff else { return nil }
        let current = request.isMultipart
            ? try multipartIdentity(of: request.localZIP, cancellation: cancellation)
            : try identity(of: request.localZIP, cancellation: cancellation)
        guard current == request.archive else {
            throw Failure(message: request.isMultipart
                ? "Local multipart backup changed during Files handoff."
                : "Local ZIP changed during Files handoff.")
        }
        let receipt = Receipt(version: 1, requestID: request.id, archive: request.archive,
            snapshotCreatedAt: request.snapshotCreatedAt, handedOffAt: callbackAt)
        guard receipt.isValid else { throw Failure(message: "Invalid Files handoff receipt.") }
        return receipt
    }

    #if os(iOS)
    /// User-picked ZIP restore read, not an upload check. Only a resolved
    /// app-owned path may proceed without a security-scoped grant.
    static func withPickedZIP<T>(_ url: URL, _ work: () throws -> T) throws -> T {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        if !accessed {
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            let fm = FileManager.default
            let roots = fm.urls(for: .documentDirectory, in: .userDomainMask)
                + fm.urls(for: .applicationSupportDirectory, in: .userDomainMask) + [fm.temporaryDirectory]
            guard roots.contains(where: { root in
                let components = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
                return resolved.count > components.count && resolved.starts(with: components)
            }) else {
                throw Failure(message: "Files backup access is unavailable. Select the saved ZIP again.")
            }
        }
        return try work()
    }

    /// User-picked multipart backup directory read (`strap-multipart-backup-v1`).
    /// Keeps `identity(of:)` strictly limited to single `.zip` files while
    /// allowing Google Drive / Dropbox / iCloud Drive directory picks through
    /// the same security-scoped + `NSFileCoordinator` path.
    static func withPickedMultipartDirectory<T>(_ url: URL, _ work: (URL) throws -> T) throws -> T {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL else {
            throw Failure(message: "Files multipart backup requires a local or provider folder URL.")
        }
        var isDir: ObjCBool = false
        let directoryURL: URL
        if url.lastPathComponent == MultipartBackupArchive.manifestName {
            directoryURL = url.deletingLastPathComponent()
        } else if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            directoryURL = url
        } else {
            throw Failure(message: "Select a multipart backup folder or multipart-manifest.json.")
        }
        guard FileManager.default.fileExists(atPath: directoryURL.appendingPathComponent(MultipartBackupArchive.manifestName).path) else {
            throw Failure(message: "Selected folder is missing multipart-manifest.json.")
        }
        var result: Result<T, Error>?
        try coordinatedRead(directoryURL) { coordinatedURL in
            result = Result { try work(coordinatedURL) }
        }
        guard let result else { throw Failure(message: "Files provider did not grant multipart folder access.") }
        return try result.get()
    }

    /// Use the actual coordinated read URL. If the provider refuses access,
    /// the existing restore inspector is never invoked.
    static func coordinatedRead(_ url: URL, work: (URL) throws -> Void) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var error: NSError?
        var performed: Result<Void, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &error) { coordinatedURL in
            performed = Result { try work(coordinatedURL) }
        }
        if let error { throw error }
        guard let performed else { throw Failure(message: "Files provider did not grant read access.") }
        try performed.get()
    }
    #endif
}

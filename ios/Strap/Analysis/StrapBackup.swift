import Foundation
import SQLite3
import ZIPFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Stage and validate while running; activate only before any app store/BLE
/// writer exists. Existing raw seconds, settings and corrections always win.
enum StrapBackup {
    struct Preview {
        let folder: URL
        let manifest: PersistenceDiagnostics.Manifest
        /// Exact bytes of the manifest that was presented to the user.
        let manifestSHA256: String
        /// True when `folder` is a temporary tree this module created for the
        /// preview. The caller may discard it after staging or cancellation.
        var isDisposable = false
        var description: String {
            "\(manifest.database?.rows ?? 0) SQLite records plus retained legacy/capture evidence · \(manifest.files.filter { !$0.path.hasPrefix("source-inventory/") }.count) files. Existing raw seconds and storage keys are retained. Conflicting collections are kept in the recovery archive, not silently replaced. Apply on next app launch."
        }
    }
    struct Journal: Codable {
        let token: String
        let absentKeys: [String]
        let createdFiles: [PersistenceDiagnostics.FileRecord]
        // Required on the versioned pending path. Old pending journals did
        // not have this field and retain their predecessor replay semantics.
        let manifestSHA256: String?

        init(token: String, absentKeys: [String], createdFiles: [PersistenceDiagnostics.FileRecord],
             manifestSHA256: String? = nil) {
            self.token = token
            self.absentKeys = absentKeys
            self.createdFiles = createdFiles
            self.manifestSHA256 = manifestSHA256
        }
    }
    // Legacy pending requests predate structural prevalidation. The new
    // versioned pending path makes a missing receipt fail closed, even if
    // *both* internal marker files disappeared. Never downgrade by absence.
    private static let legacyPendingName = "restore-pending"
    private static let verifiedPendingName = "restore-pending-v1"
    // Both internal files are created inside the owned staging directory and
    // published together by its rename. Neither is accepted from an import.
    private static let restoreStageName = "restore-stage.json"
    private static let restorePreflightName = "restore-preflight.json"
    private struct RestoreStageMarker: Codable {
        let version: Int
        let stageID: UUID
    }
    private struct RestoreHistoryIdentity: Codable, Equatable {
        let bytes: Int
        let sha256: String

        init(_ record: PersistenceDiagnostics.FileRecord) {
            bytes = record.bytes
            sha256 = record.sha256
        }
    }
    private struct RestorePreflightReceipt: Codable {
        let version: Int
        let stageID: UUID
        let manifestSHA256: String
        let history: RestoreHistoryIdentity?
    }
    private struct RestoreFileStamp: Equatable {
        let device: UInt64
        let inode: UInt64
        let bytes: UInt64
        let modified: Date

        init(_ file: URL) throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let device = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber,
                  let bytes = attributes[.size] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date else {
                throw failure("Cannot verify the private restore file's identity.")
            }
            self.device = device.uint64Value
            self.inode = inode.uint64Value
            self.bytes = bytes.uint64Value
            self.modified = modified
        }
    }
    enum PreparationStage: Equatable, Sendable {
        case validatingPreview, copying, verifyingCopiedFiles, checkingHistory, publishing
        var label: String {
            switch self {
            case .validatingPreview: return "Verifying selected backup…"
            case .copying: return "Copying private restore snapshot…"
            case .verifyingCopiedFiles: return "Checking copied backup files…"
            case .checkingHistory: return "Checking copied SQLite structure…"
            case .publishing: return "Staging verified restore…"
            }
        }
    }
    private static func checkRestoreCancellation(_ cancellation: Progress?) throws {
        if cancellation?.isCancelled == true { throw CancellationError() }
    }
    static func failure(_ message: String) -> PersistenceDiagnostics.Failure { .init(message: message) }

    /// A staged archive or interruption whose authority is unknown. The
    /// pending evidence must remain in place; restarting is not permission
    /// to discard it, infer rollback ownership or start live writers.
    struct RestoreHold: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    private static func hold(_ message: String) -> RestoreHold { .init(message: message) }

    private static func pendingRestore(support: URL) throws -> (url: URL, requiresReceipt: Bool)? {
        func exists(_ url: URL) throws -> Bool {
            do {
                _ = try FileManager.default.attributesOfItem(atPath: url.path)
                return true
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                return false
            }
        }
        let legacy = support.appendingPathComponent(legacyPendingName, isDirectory: true)
        let verified = support.appendingPathComponent(verifiedPendingName, isDirectory: true)
        let hasLegacy = try exists(legacy)
        let hasVerified = try exists(verified)
        guard !(hasLegacy && hasVerified) else {
            throw failure("Two restore requests are pending. Both are preserved; neither can be applied safely.")
        }
        if hasVerified { return (verified, true) }
        if hasLegacy { return (legacy, false) }
        return nil
    }

    static func allowedPath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.contains("\\"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
        return ["persisted-records.plist", "history.sqlite", "strap-history-v18.json", "Strap/gps-runs-v2.json"].contains(path)
            || (path.hasPrefix("captures/") && ["bin", "json", "raw", "jsonl", CaptureRecord.fileExtension].contains((path as NSString).pathExtension.lowercased()))
            || (path.hasPrefix("sleep-recovery/") && path.hasSuffix(".json"))
    }
    /// Directory entries must be rooted in a supported backup namespace.
    /// No directory entry is extracted, but malformed metadata is rejected.
    static func allowedDirectoryPath(_ path: String) -> Bool {
        guard path.hasSuffix("/"), !path.contains("\\"),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
        let parts = path.dropLast().split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
        let name = parts.joined(separator: "/")
        // Do not allow a directory to impersonate a supported capture file.
        if name.hasPrefix("captures/"), let leaf = parts.last,
           ["bin", "json", "raw", "jsonl", CaptureRecord.fileExtension].contains((String(leaf) as NSString).pathExtension.lowercased()) {
            return false
        }
        return name == "captures" || name.hasPrefix("captures/")
            || name == "sleep-recovery" || name.hasPrefix("sleep-recovery/")
            || name == "Strap"
    }
    // Keep manual ZIP publication and restore admission on the same limits.
    // Automatic chunked snapshots do not use the ZIP per-entry cap.
    static let manualZIPMaxEntries = 100_000
    static let manualZIPMaxEntryBytes: UInt64 = 1_000_000_000
    static let manualZIPMaxExpandedBytes: UInt64 = 16 * 1024 * 1024 * 1024

    static func validateManualZIPEntries(_ sizes: [UInt64]) throws {
        guard sizes.count <= manualZIPMaxEntries else {
            throw failure("Manual ZIP exceeds the supported restore entry count. Use an automatic backup snapshot.")
        }
        var total: UInt64 = 0
        for size in sizes {
            guard size <= manualZIPMaxEntryBytes, size <= manualZIPMaxExpandedBytes,
                  total <= manualZIPMaxExpandedBytes - size else {
                throw failure("Manual ZIP exceeds supported restore size. Use Backup & Restore → Create large backup ZIP, or an automatic backup snapshot; existing data is unchanged.")
            }
            total += size
        }
    }

    // Bound expanded data by free storage as well as an absolute safety ceiling.
    // The previous 2 GB aggregate limit rejected legitimately retained history.
    // The per-entry limit stays unchanged pending large-entry/ZIP64 validation.
    static func extractionBudget(availableBytes: Int64?) throws -> UInt64 {
        let reserve: Int64 = 512 * 1024 * 1024
        let ceiling = manualZIPMaxExpandedBytes
        guard let availableBytes, availableBytes > reserve else {
            throw failure("Insufficient or unknown free storage for safe backup verification.")
        }
        return min(UInt64(availableBytes - reserve), ceiling)
    }

    /// Restores from an automatic incremental snapshot manifest. Every chunk and
    /// file digest is verified while the tree is rebuilt in a temporary folder,
    /// then the rebuilt tree goes through the same manifest, path, checksum and
    /// preference validation as a ZIP before it can be staged.
    ///
    /// Encrypted snapshots use the Keychain key when present; otherwise pass the
    /// recovery key (`recoveryKey`), which also re-saves the key to the Keychain.
    static func inspectSnapshot(_ manifestURL: URL, recoveryKey: String? = nil,
                                keyStore: BackupKeyStoring = defaultKeyStore) throws -> Preview {
        let directory = manifestURL.deletingLastPathComponent()
        guard manifestURL.pathExtension == "json", directory.lastPathComponent == "snapshots" else {
            throw failure("Unsupported backup snapshot.")
        }
        var repository = ChunkedBackupRepository(root: directory.deletingLastPathComponent())
        let manager = BackupEncryptionManager(store: keyStore)
        if manager.isEnabled(repositoryRoot: repository.root) {
            if let recoveryKey {
                repository.keys = try manager.recover(repositoryRoot: repository.root, recoveryKey: recoveryKey)
            } else {
                repository.keys = try manager.keys(repositoryRoot: repository.root)
            }
        }
        let id = manifestURL.deletingPathExtension().lastPathComponent
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("restore-preview-" + UUID().uuidString)
        do {
            try repository.materialize(id, to: folder)
            var preview = try validate(folder)
            preview.isDisposable = true
            return preview
        } catch {
            try? fm.removeItem(at: folder)
            try? fm.removeItem(at: folder.appendingPathExtension("partial"))
            throw error
        }
    }

    /// Newest automatic snapshot that fully verifies. A damaged newer snapshot is
    /// skipped (and reported only if none verifies), never partially restored.
    static var defaultKeyStore: BackupKeyStoring {
        #if canImport(Security)
        return KeychainBackupKeyStore()
        #else
        return UnavailableKeyStore()
        #endif
    }

    static func inspectLatestAutomatic(support: URL) throws -> Preview {
        let repository = DailyLocalBackup.repository(in: support.appendingPathComponent("daily-backups", isDirectory: true))
        var firstError: Error?
        for url in repository.manifestFilesNewestFirst().prefix(5) {
            do { return try inspectSnapshot(url) } catch { firstError = firstError ?? error }
        }
        throw firstError ?? failure("No automatic backup is available.")
    }

    static func inspect(_ url: URL) throws -> Preview {
        if url.pathExtension.lowercased() == "json" { return try inspectSnapshot(url) }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("restore-preview-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let space = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            let budget = try extractionBudget(availableBytes: space.volumeAvailableCapacityForImportantUsage
                ?? space.volumeAvailableCapacity.map(Int64.init))
            let archive = try Archive(url: url, accessMode: .read)
            // Portable transport is identified by a fixed first entry and uses
            // its own tighter chunk inventory and logical expansion preflight.
            var iterator = archive.makeIterator()
            if iterator.next()?.path == PortableChunkedBackup.marker {
                return try PortableChunkedBackup.inspect(archive, staging: folder)
            }
            var size: UInt64 = 0
            var paths = Set<String>()
            var count = 0
            for entry in archive {
                count += 1
                guard count <= manualZIPMaxEntries, entry.type != .symlink else { throw failure("Unsupported backup entries.") }
                if entry.type == .directory { continue }
                guard entry.path == "manifest.json" || allowedPath(entry.path), paths.insert(entry.path).inserted else {
                    throw failure("Unsafe, unknown or duplicate backup path: " + entry.path)
                }
                let bytes = UInt64(entry.uncompressedSize)
                guard bytes <= manualZIPMaxEntryBytes, bytes <= budget, size <= budget - bytes else {
                    throw failure("Backup exceeds available staging space or supported archive limits.")
                }
                size += bytes
            }
            // Preflight every path (including directories) before extraction.
            for entry in archive {
                guard entry.path == "manifest.json" || allowedPath(entry.path) ||
                      (entry.type == .directory && allowedDirectoryPath(entry.path)) else {
                    throw failure("Unsafe backup path.")
                }
            }
            var extracted: UInt64 = 0
            for entry in archive where entry.type == .file {
                let target = folder.appendingPathComponent(entry.path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard fm.createFile(atPath: target.path, contents: nil) else { throw failure("Cannot stage backup file.") }
                let handle = try FileHandle(forWritingTo: target)
                defer { try? handle.close() }
                var actual: UInt64 = 0
                _ = try archive.extract(entry) { chunk in
                    actual += UInt64(chunk.count)
                    extracted += UInt64(chunk.count)
                    guard actual <= UInt64(entry.uncompressedSize), extracted <= size, extracted <= budget else {
                        throw failure("Backup extraction exceeds declared size.")
                    }
                    try handle.write(contentsOf: chunk)
                }
                guard actual == UInt64(entry.uncompressedSize) else { throw failure("Incomplete backup file.") }
            }
            guard extracted == size else { throw failure("Incomplete backup extraction.") }
            var preview = try validate(folder)
            preview.isDisposable = true
            return preview
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
    static func validate(_ folder: URL, allowJournal: Bool = false,
                         cancellation: Progress? = nil) throws -> Preview {
        let preview = try validateFiles(folder, allowJournal: allowJournal, cancellation: cancellation)
        // Do not retain the decoded preference payload after verification.
        try autoreleasepool { _ = try preferenceKeys(folder, cancellation: cancellation) }
        return preview
    }

    private static func validateFiles(_ folder: URL, allowJournal: Bool,
                                      allowRestoreReceipt: Bool = false,
                                      expectedManifestSHA256: String? = nil,
                                      checkCopiedRestoreHistory: Bool = false,
                                      cancellation: Progress? = nil,
                                      report: (PreparationStage) -> Void = { _ in }) throws -> Preview {
        try checkRestoreCancellation(cancellation)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifestBytes = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        let manifestSHA256 = PersistenceDiagnostics.digest(manifestBytes)
        if let expectedManifestSHA256, manifestSHA256 != expectedManifestSHA256 {
            throw failure("The selected backup changed after its preview. Review it again before restoring.")
        }
        let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: manifestBytes)
        // A date-scoped projection is diagnostic evidence, never a restore
        // source, even when its purpose field contradictorily says backup.
        guard manifest.formatVersion == 1, manifest.purpose == "strap-backup",
              manifest.scopedDiagnostic == nil else { throw failure("Not a supported full STRAP backup.") }
        var paths = Set<String>()
        for record in manifest.files where !record.path.hasPrefix("source-inventory/") {
            try checkRestoreCancellation(cancellation)
            guard allowedPath(record.path), paths.insert(record.path).inserted else { throw failure("Invalid backup manifest path.") }
            let file = folder.appendingPathComponent(record.path)
            let stamp: RestoreFileStamp?
            if checkCopiedRestoreHistory && record.path == "history.sqlite" {
                // Stage-specific, never a generic inspect/export or startup
                // scan. The private copy, not the live archive, is checked.
                report(.checkingHistory)
                stamp = try RestoreFileStamp(file)
                do {
                    try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(file, cancellation: cancellation)
                } catch let error as BackupSQLiteIntegrity.Failure {
                    throw failure(error == .damaged
                        ? "The saved history copy failed SQLite's structural integrity check. Restore not staged; existing records are unchanged."
                        : "Could not verify the saved history copy's SQLite structure. Restore not staged; existing records are unchanged.")
                }
            } else {
                stamp = nil
            }
            // Hash the same private file AFTER the read-only structural check,
            // once, and require its identity stayed stable through both.
            let actual = try PersistenceDiagnostics.fileRecord(file, relativePath: record.path,
                                                               cancellation: cancellation)
            if let stamp, try RestoreFileStamp(file) != stamp {
                throw failure("The private restore history changed during verification. Restore not staged.")
            }
            guard actual.bytes == record.bytes, actual.sha256 == record.sha256 else {
                throw failure("Backup checksum mismatch: " + record.path)
            }
        }
        // URL enumeration exposes traversal failures (atPath can silently
        // omit an unreadable subtree). Resolve the same root and child URLs
        // and compare path components, not absolute string lengths: sandbox
        // aliases such as /var versus /private/var can spell one root differently.
        let fm = FileManager.default
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let rootComponents = root.pathComponents
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        var traversalFailed = false
        guard let entries = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, _ in traversalFailed = true; return false }) else {
            throw failure("Cannot enumerate backup checksum inventory.")
        }
        // Legacy backups may contain distinct case-varied names. Require each
        // declared file to have its own enumerated path on this staging volume,
        // rather than relying on a guessed filesystem case-folding rule.
        var visited = Set<String>()
        for item in entries {
            try checkRestoreCancellation(cancellation)
            guard let url = item as? URL else { throw failure("Cannot enumerate backup checksum inventory.") }
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true else { throw failure("Backup contains a symbolic link.") }
            if values.isRegularFile == true {
                let components = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
                guard components.count > rootComponents.count,
                      Array(components.prefix(rootComponents.count)) == rootComponents else {
                    throw failure("Backup checksum inventory escapes its staging root.")
                }
                let path = components.dropFirst(rootComponents.count).joined(separator: "/")
                if paths.contains(path) {
                    guard visited.insert(path).inserted else { throw failure("Duplicate backup file inventory path.") }
                } else {
                    guard path == "manifest.json" || (allowJournal && path == "restore-journal.json")
                            || (allowRestoreReceipt && (path == restoreStageName || path == restorePreflightName
                                || path == RestoreCaptureActivationAdmission.receiptName)) else {
                        throw failure("Backup file is missing from the checksum manifest: " + path)
                    }
                }
            }
        }
        guard !traversalFailed, visited == paths else { throw failure("Backup checksum inventory is incomplete.") }
        guard paths.contains("persisted-records.plist") else { throw failure("Backup has no persisted-record snapshot.") }
        try checkRestoreCancellation(cancellation)
        return Preview(folder: folder, manifest: manifest, manifestSHA256: manifestSHA256)
    }

    /// Streaming validation pass: every key must be allowlisted and unique and
    /// the file well formed. Large values are consumed in pieces and dropped.
    private static func preferenceKeys(_ folder: URL, cancellation: Progress? = nil) throws -> [String] {
        try checkRestoreCancellation(cancellation)
        var keys: [String] = []
        var visitor = PreferencePlistReader.Visitor()
        visitor.begin = { try checkRestoreCancellation(cancellation); keys.append($0) }
        visitor.chunk = { _ in try checkRestoreCancellation(cancellation) }
        visitor.value = { key, _ in try checkRestoreCancellation(cancellation); keys.append(key) }
        try PreferencePlistReader.visit(folder.appendingPathComponent("persisted-records.plist"),
                                        isAllowed: PersistenceDiagnostics.permittedKey, visitor)
        try checkRestoreCancellation(cancellation)
        return keys
    }

    /// Delivers wanted preferences one at a time. A `Data` value is assembled
    /// only for the key being delivered, so peak memory is one value.
    private static func forEachPreference(_ folder: URL, wanted: Set<String>,
                                          _ body: (String, Any) throws -> Void) throws {
        // `Visitor` stores escaping closures, so a non-escaping `body` cannot be
        // captured directly. The visit completes synchronously before this
        // returns, so `body` never actually outlives the call.
        try withoutActuallyEscaping(body) { deliver in
            var current: (key: String, data: Data)?
            var visitor = PreferencePlistReader.Visitor()
            visitor.begin = { key in if wanted.contains(key) { current = (key, Data()) } }
            visitor.chunk = { piece in if current != nil { current?.data.append(piece) } }
            visitor.end = { _ in
                if let finished = current {
                    current = nil
                    try autoreleasepool { try deliver(finished.key, finished.data) }
                }
            }
            visitor.value = { key, value in
                if wanted.contains(key) { try autoreleasepool { try deliver(key, value) } }
            }
            try PreferencePlistReader.visit(folder.appendingPathComponent("persisted-records.plist"),
                                            isAllowed: PersistenceDiagnostics.permittedKey, visitor)
        }
    }
    /// Run from the restore preparation worker, not the main actor.
    static func stage(_ preview: Preview, support: URL, cancellation: Progress? = nil,
                      report: (PreparationStage) -> Void = { _ in }) throws {
        try checkRestoreCancellation(cancellation)
        let fm = FileManager.default
        let pending = support.appendingPathComponent(verifiedPendingName, isDirectory: true)
        guard try pendingRestore(support: support) == nil else { throw failure("A restore is already pending. Restart STRAP to finish it.") }
        report(.validatingPreview)
        let selected = try validate(preview.folder, cancellation: cancellation)
        guard selected.manifestSHA256 == preview.manifestSHA256 else {
            throw failure("The selected backup changed after its preview. Review it again before restoring.")
        }
        try checkRestoreCancellation(cancellation)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        // Copy only once, to the same unique sibling as the previous stage
        // flow. Validate the copied tree, not a second extraction or live DB.
        // Consume an owned preview only after publication succeeds.
        let stageID = UUID()
        let staging = support.appendingPathComponent("restore-staging-" + stageID.uuidString)
        do {
            report(.copying)
            try checkRestoreCancellation(cancellation)
            // Root aliases are valid previews, but copying a symlink itself
            // would not create a private snapshot. Resolve the checked root
            // and insist on an actual staging directory before any writes.
            try fm.copyItem(at: preview.folder.resolvingSymlinksInPath().standardizedFileURL, to: staging)
            try checkRestoreCancellation(cancellation)
            guard try fm.attributesOfItem(atPath: staging.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw failure("Could not create a private restore staging directory.")
            }
            report(.verifyingCopiedFiles)
            let copied = try validateFiles(staging, allowJournal: false,
                expectedManifestSHA256: selected.manifestSHA256, checkCopiedRestoreHistory: true,
                cancellation: cancellation, report: report)
            // The verified preference bytes match the validated preview,
            // through the same exact manifest; no second plist decoding.
            let marker = RestoreStageMarker(version: 1, stageID: stageID)
            let receipt = RestorePreflightReceipt(version: 1, stageID: stageID,
                manifestSHA256: copied.manifestSHA256,
                history: copied.manifest.files.first { $0.path == "history.sqlite" }.map(RestoreHistoryIdentity.init))
            let markerBytes = try JSONEncoder().encode(marker)
            let preflightBytes = try JSONEncoder().encode(receipt)
            try markerBytes.write(to: staging.appendingPathComponent(restoreStageName), options: .atomic)
            try preflightBytes.write(to: staging.appendingPathComponent(restorePreflightName), options: .atomic)
            // Historical ownership is checked off the startup path against
            // this stage owner's private verified copy; never invent proof
            // for a valid archive that lacks original ownership authority.
            do {
                typealias A = RestoreCaptureOriginReadOnlyAdmission
                if try !RestoreCaptureActivationAdmission.activeRecords(copied.manifest).isEmpty {
                    let original = try PersistenceDiagnostics.fileRecord(staging.appendingPathComponent("manifest.json"),
                        relativePath: "manifest.json", cancellation: cancellation)
                    guard original.sha256 == selected.manifestSHA256 else {
                        throw RestoreCaptureActivationAdmission.Failure.changed
                    }
                    let history = copied.manifest.files.first { $0.path == "history.sqlite" }.map {
                        A.Identity(bytes: Int64($0.bytes), sha256: $0.sha256)
                    }
                    func identity(_ bytes: Data) -> A.Identity {
                        .init(bytes: Int64(bytes.count), sha256: PersistenceDiagnostics.digest(bytes))
                    }
                    let expected = A.ExpectedStage(stageID: stageID, root: try A.observeRoot(staging),
                        manifest: .init(bytes: Int64(original.bytes), sha256: original.sha256),
                        stageMarker: identity(markerBytes), preflightMarker: identity(preflightBytes), history: history)
                    if let proof = try RestoreCaptureActivationAdmission.prepareProof(root: staging, expected: expected,
                        manifest: copied.manifest, cancelled: { cancellation?.isCancelled == true }) {
                        try proof.write(to: staging.appendingPathComponent(RestoreCaptureActivationAdmission.receiptName), options: .atomic)
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                // Retain the exact stage, without a positive ownership
                // receipt. Activation must hold before any live mutation.
                try checkRestoreCancellation(cancellation)
            }
            report(.publishing)
            try checkRestoreCancellation(cancellation)
            guard try pendingRestore(support: support) == nil else {
                throw failure("A restore is already pending. Restart STRAP to finish it.")
            }
            try fm.moveItem(at: staging, to: pending)
        } catch {
            // A failed copy can leave a partial restore-staging directory.
            // Never leave that unvalidated copy behind for a later startup.
            try? fm.removeItem(at: staging)
            throw error
        }
        // Publication already succeeded; a temporary cleanup failure must not
        // turn a committed restore into a reported staging failure.
        discard(preview)
    }
    /// Compare the required local stage receipt to the files already hashed
    /// by ordinary startup validation. Only the versioned pending format
    /// calls this method, and missing either or both records must fail closed.
    /// No structural SQLite scan on startup.
    @discardableResult
    private static func verifyRestoreReceipt(_ preview: Preview) throws -> UUID {
        func boundedRecord(_ name: String) throws -> Data? {
            let url = preview.folder.appendingPathComponent(name)
            let attributes: [FileAttributeKey: Any]
            do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
            catch let error as NSError where error.domain == NSCocoaErrorDomain
                && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) { return nil }
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber, (1...4096).contains(size.intValue) else {
                throw failure("The staged restore verification receipt is invalid.")
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 4097) ?? Data()
            guard data.count == size.intValue else { throw failure("The staged restore verification receipt changed.") }
            return data
        }
        let markerData = try boundedRecord(restoreStageName)
        let receiptData = try boundedRecord(restorePreflightName)
        guard let markerData, let receiptData else {
            throw failure("The staged restore verification receipt is missing.")
        }
        try RestoreCaptureOriginReadOnlyAdmission.requireUniqueJSONKeys(markerData)
        try RestoreCaptureOriginReadOnlyAdmission.requireUniqueJSONKeys(receiptData)
        guard let marker = try? JSONDecoder().decode(RestoreStageMarker.self, from: markerData),
              let receipt = try? JSONDecoder().decode(RestorePreflightReceipt.self, from: receiptData),
              marker.version == 1, receipt.version == 1, marker.stageID == receipt.stageID,
              receipt.manifestSHA256 == preview.manifestSHA256,
              receipt.history == preview.manifest.files.first(where: { $0.path == "history.sqlite" }).map(RestoreHistoryIdentity.init) else {
            throw failure("The staged restore verification receipt does not match this backup.")
        }
        return marker.stageID
    }

    /// Removes the temporary tree of a preview the person declined. Never touches
    /// folders this module did not create, and is harmless after a successful stage.
    static func discard(_ preview: Preview) {
        guard preview.isDisposable else { return }
        try? FileManager.default.removeItem(at: preview.folder)
    }

    private static func streamSamples(_ url: URL, accept: ([V18Sample]) throws -> Void) throws {
        try HistoryDatabase.withVerifiedStandaloneRestoreSource(url) { database in
            try database.forEachSampleBatch(from: Int.min, through: Int.max, batchSize: 1000, accept)
        }
    }

    private static func streamLiveRR(_ url: URL, accept: ([LiveRRRecord]) throws -> Void) throws {
        try HistoryDatabase.withVerifiedStandaloneRestoreSource(url) { database in
            try database.forEachLiveRRBatch(from: Int.min, through: Int.max, batchSize: 1000, accept)
        }
    }

    /// Use a deterministic sibling so interrupted copies can be removed by
    /// the existing transaction journal. The hash avoids long filenames or
    /// path separators while keeping the temporary file on the target volume.
    static func temporaryRestoreFile(for target: URL, relativePath: String, token: String) -> URL {
        let name = PersistenceDiagnostics.digest(Data((token + "|" + relativePath).utf8))
        return target.deletingLastPathComponent().appendingPathComponent(".strap-restore-" + name + ".partial")
    }

    private static func restorePathExistsWithoutFollowingLink(_ url: URL) throws -> Bool {
        var status = stat()
        if lstat(url.path, &status) == 0 { return true }
        guard errno == ENOENT else { throw failure("Cannot verify restore destination absence.") }
        return false
    }

    private static func copyRestoreFile(from source: URL, to target: URL, relativePath: String, token: String,
                                        retainOnFailure: Bool = false) throws {
        let fm = FileManager.default
        let temporary = temporaryRestoreFile(for: target, relativePath: relativePath, token: token)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if retainOnFailure {
            // A companion of an active capture restore must also retain
            // uncertain evidence. It is never an active owner publication.
            guard try !restorePathExistsWithoutFollowingLink(target),
                  try !restorePathExistsWithoutFollowingLink(temporary) else {
                throw failure("Restore destination already exists; original files preserved.")
            }
        } else {
            // Unrelated ordinary no-active-raw restore behavior is unchanged.
            guard !fm.fileExists(atPath: target.path), !fm.fileExists(atPath: temporary.path) else {
                throw failure("Restore destination already exists; original files preserved.")
            }
        }
        defer { if !retainOnFailure { try? fm.removeItem(at: temporary) } }
        // Use the filesystem copy instead of materializing the capture in Data.
        // Publish only after the complete copy, without overwriting a target.
        try fm.copyItem(at: source, to: temporary)
        try fm.moveItem(at: temporary, to: target)
    }

    /// Validate the exact ordinary, no-active journal before any writable
    /// database or rollback. A committed marker is read without migration;
    /// this preserves the existing exact committed replay (including the
    /// documented predecessor) without inventing uncommitted ownership.
    private static func verifyExistingNoActiveJournal(_ url: URL, preview: Preview,
        requiresReceipt: Bool, restoredKeys: [String], databaseURL: URL) throws -> (journal: Journal, committed: Bool) {
        typealias A = RestoreCaptureOriginReadOnlyAdmission
        let root = try A.observeRoot(preview.folder)
        let bytes = try A.readOwnedSmallRecord(root: preview.folder, expectedRoot: root,
            path: url.lastPathComponent, maximum: A.maximumJournalBytes)
        let fixedFields: Set<String> = ["token", "absentKeys", "createdFiles"]
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              Set(object.keys) == fixedFields || Set(object.keys) == fixedFields.union(["manifestSHA256"]),
              let copyRecords = object["createdFiles"] as? [[String: Any]],
              copyRecords.allSatisfy({ Set($0.keys) == ["path", "bytes", "sha256"] }) else {
            throw hold("Interrupted restore journal structure could not be proven.")
        }
        let journal = try JSONDecoder().decode(Journal.self, from: bytes)
        guard RestoreCaptureOriginPlanner.safeComponent(journal.token),
              journal.createdFiles.count <= RestoreCaptureOriginPlanner.maxFiles,
              Set(journal.absentKeys).count == journal.absentKeys.count,
              Set(journal.absentKeys).isSubset(of: Set(restoredKeys)),
              (!requiresReceipt || journal.manifestSHA256 == preview.manifestSHA256),
              (journal.manifestSHA256 == nil || journal.manifestSHA256 == preview.manifestSHA256) else {
            throw hold("Interrupted restore journal identity could not be proven.")
        }

        // Only the manifest's own ordinary copy records may be named by
        // this journal. A changed or guessed path, digest, size, duplicate
        // or case alias is not rollback authority.
        var expected = [String: PersistenceDiagnostics.FileRecord]()
        for record in preview.manifest.files {
            guard allowedPath(record.path),
                  !["persisted-records.plist", "history.sqlite", "strap-history-v18.json"].contains(record.path) else { continue }
            guard expected.updateValue(record, forKey: record.path) == nil else {
                throw hold("Interrupted restore file identity could not be proven.")
            }
        }
        var seen = Set<String>()
        for record in journal.createdFiles {
            let key = record.path.precomposedStringWithCanonicalMapping.lowercased()
            guard seen.insert(key).inserted, let original = expected[record.path],
                  original.path.utf8.elementsEqual(record.path.utf8),
                  original.bytes == record.bytes, original.sha256 == record.sha256 else {
                throw hold("Interrupted restore file identity could not be proven.")
            }
        }

        func regular(_ url: URL) throws -> Bool {
            var status = stat()
            let code = lstat(url.path, &status)
            if code != 0, errno == ENOENT { return false }
            guard code == 0, (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                  status.st_nlink == 1 else {
                throw hold("Interrupted restore transaction identity could not be proven.")
            }
            return true
        }
        for suffix in ["-wal", "-shm", "-journal"] {
            _ = try regular(URL(fileURLWithPath: databaseURL.path + suffix))
        }
        // The actual writer always opens/initializes HistoryDatabase before
        // publishing a journal. A now-missing main DB is not proof of a
        // genuine uncommitted restore, even with no SQLite sidecars.
        guard try regular(databaseURL) else {
            throw hold("Interrupted restore live history identity could not be proven.")
        }
        let reader = try HistoryDatabase(url: databaseURL, readOnly: true)
        let marker = try reader.metadata("restore:" + journal.token)
        guard marker == nil || marker == "committed" else {
            throw hold("Interrupted restore transaction marker could not be proven.")
        }
        let committed = marker == "committed"
        if !committed {
            // The predecessor did not bind a staged journal to a durable
            // verification receipt. Keep unknown uncommitted predecessor
            // evidence and any companion outputs; never guess rollback.
            guard requiresReceipt else { throw hold("Unverified predecessor restore journal is retained.") }
            try verifyRestoreReceipt(preview)
        }
        return (journal, committed)
    }

    /// Crash recovery uses the SQLite commit marker to distinguish rollback
    /// from completion. On failure the app does not construct its live stores.
    static func activatePending(support: URL, documents: URL, defaults: UserDefaults = .standard,
                                startupRestoreToken: UUID? = nil) throws {
        let fm = FileManager.default
        let request: (url: URL, requiresReceipt: Bool)
        do {
            guard let selected = try pendingRestore(support: support) else { return }
            request = selected
        } catch {
            throw hold("Restore held. Pending archive identity could not be established. All staged evidence and existing records are preserved; no live restore was performed.")
        }
        let pending = request.url
        // A directory prefix is not ownership. Never clean unknown staging
        // siblings as a side effect of startup, validation or admission.
        // Verify hashes and paths before any live store or preferences write.
        let journalExists: Bool
        let preview: Preview
        var verifiedDate: String? = nil
        do {
            journalExists = try restorePathExistsWithoutFollowingLink(pending.appendingPathComponent("restore-journal.json"))
            guard try fm.attributesOfItem(atPath: pending.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw failure("The pending restore is not a private directory.")
            }
            preview = try validateFiles(pending, allowJournal: true, allowRestoreReceipt: request.requiresReceipt)
            verifiedDate = preview.manifest.createdAt.ISO8601Format()
            if request.requiresReceipt && !journalExists { try verifyRestoreReceipt(preview) }
        } catch {
            let dated = verifiedDate.map { " for saved snapshot " + $0 } ?? ""
            throw hold("Restore held" + dated + ". Staged backup validation could not be established. The pending archive, other staged evidence and existing records are preserved; no live restore was performed.")
        }
        // A replay-visible raw restore must have full original historical
        // ownership and compatible current local evidence, before any
        // preferences, live history, copy journal or destination are written.
        var scopedToken: UUID? = nil
        defer {
            if let scopedToken { CaptureWriter.finishPriorCaptureReadStartupRestore(scopedToken, captureRoot: nil) }
        }
        let activeRecords: [String: RestoreCaptureOriginReadOnlyAdmission.Identity]
        let admittedCaptureOwners: [String: Bool]
        let captureAdmission: RestoreCaptureActivationAdmission.Admission?
        let captureWriteExclusion: UUID?
        do {
            activeRecords = try RestoreCaptureActivationAdmission.activeRecords(preview.manifest)
            if activeRecords.isEmpty {
                admittedCaptureOwners = [:]
                captureAdmission = nil
                captureWriteExclusion = nil
            } else {
                // The legacy copy journal lacks durable per-file birth and
                // rollback ownership. Preserve interrupted active raw; no
                // retry/removal can infer that ownership from a path.
                guard request.requiresReceipt, !journalExists else {
                    throw RestoreCaptureActivationAdmission.Failure.unproven
                }
                let id = try verifyRestoreReceipt(preview)
                let token: UUID
                if let startupRestoreToken { token = startupRestoreToken }
                else {
                    // Internal startup/test callers use the same exclusion.
                    token = try CaptureWriter.beginPriorCaptureReadStartupRestore()
                    scopedToken = token
                }
                try CaptureWriter.requireStartupRestoreWriterExclusion(token,
                    captureRoot: documents.appendingPathComponent("captures", isDirectory: true))
                let admission = try RestoreCaptureActivationAdmission.admit(preview: preview, stageID: id,
                    support: support, documents: documents, defaults: defaults)
                admittedCaptureOwners = admission.owners
                captureAdmission = admission
                try CaptureWriter.requireStartupRestoreWriterExclusion(token,
                    captureRoot: documents.appendingPathComponent("captures", isDirectory: true))
                captureWriteExclusion = token
            }
        } catch {
            let date = preview.manifest.createdAt.ISO8601Format()
            throw hold("Restore held for saved snapshot " + date + ". Capture ownership or interrupted copy state could not be proven. The pending archive, other staged evidence and existing records are preserved; no new live restore was performed.")
        }
        let restoredKeys: [String]
        do { restoredKeys = try preferenceKeys(pending) }
        catch { throw hold("Restore held. Staged preferences could not be verified. The pending archive and existing records are preserved.") }
        let journalURL = pending.appendingPathComponent("restore-journal.json")
        let databaseURL = support.appendingPathComponent("strap-history-v18.sqlite")
        let admittedJournal: (journal: Journal, committed: Bool)?
        do {
            if journalExists {
                admittedJournal = try verifyExistingNoActiveJournal(journalURL, preview: preview,
                    requiresReceipt: request.requiresReceipt, restoredKeys: restoredKeys, databaseURL: databaseURL)
            } else { admittedJournal = nil }
        } catch {
            throw hold("Restore held for saved snapshot " + preview.manifest.createdAt.ISO8601Format() + ". Interrupted restore authority could not be proven. Pending archive, copy evidence and existing records are preserved; no rollback was performed.")
        }
        let database = try HistoryDatabase(url: databaseURL)
        // Observations of the original exclusive creators, not adopted
        // path stamps or deletion permissions. Retain active outputs on
        // any failure until a durable B2 recovery transaction exists.
        var activePublications = [String: RestoreCaptureOriginReadOnlyAdmission.ActivePublication]()
        func destination(_ path: String) -> URL {
            path.hasPrefix("captures/") ? documents.appendingPathComponent(path) : support.appendingPathComponent(path)
        }
        func rollback(_ journal: Journal) throws {
            // No active-raw transaction, even one that has completed some
            // copies, may reach pathname cleanup without durable birth
            // ownership. Preserve the journal and all companion evidence.
            guard captureAdmission == nil else {
                throw failure("Active capture recovery is paused. Retained evidence was not removed.")
            }
            for key in journal.absentKeys { defaults.removeObject(forKey: key) }
            guard defaults.synchronize() else { throw failure("Cannot persist restore rollback; restart to retry.") }
            for file in journal.createdFiles {
                let target = destination(file.path)
                let temporary = temporaryRestoreFile(for: target, relativePath: file.path, token: journal.token)
                if fm.fileExists(atPath: temporary.path) { try fm.removeItem(at: temporary) }
                if fm.fileExists(atPath: target.path) {
                    // Startup owns these files; refuse to erase unexpected edits.
                    let actual = try PersistenceDiagnostics.fileRecord(target, relativePath: file.path)
                    guard actual.bytes == file.bytes, actual.sha256 == file.sha256 else {
                        throw failure("Restore rollback found changed evidence; original files preserved.")
                    }
                    try fm.removeItem(at: target)
                }
            }
        }
        func finish(_ token: String) throws {
            let history = support.appendingPathComponent("restore-history", isDirectory: true)
            try fm.createDirectory(at: history, withIntermediateDirectories: true)
            try fm.moveItem(at: pending, to: history.appendingPathComponent(token, isDirectory: true))
        }
        if let admittedJournal {
            let journal = admittedJournal.journal
            let markerNow = try database.metadata("restore:" + journal.token)
            let expectedMarker: String? = admittedJournal.committed ? "committed" : nil
            guard markerNow == expectedMarker else {
                throw hold("Restore held. Interrupted restore transaction state changed; retained evidence was not removed.")
            }
            if admittedJournal.committed {
                // Repair preference delivery only from the exact manifest
                // accepted before the SQLite commit. The required v1 journal
                // identity survives even if the stage receipt is unavailable;
                // do not run structural prevalidation or undo committed rows.
                if request.requiresReceipt && journal.manifestSHA256 != preview.manifestSHA256 {
                    throw failure("Committed restore source changed. Existing committed data is preserved; preference delivery is paused.")
                }
                // Never replace an existing value on replay.
                let missing = Set(journal.absentKeys.filter { key in autoreleasepool { defaults.object(forKey: key) == nil } })
                try forEachPreference(pending, wanted: missing) { key, value in defaults.set(value, forKey: key) }
                guard defaults.synchronize() else { throw failure("Cannot finish restored preferences.") }
                try finish(journal.token)
                return
            }
            // Only a verified, versioned, uncommitted no-active journal
            // reaches the inherited ordinary rollback. Validation preceded
            // the writable database and every cleanup operation.
            try rollback(journal)
            do { try verifyRestoreReceipt(preview) }
            catch {
                throw hold("Restore held. Staged verification changed after the previously admitted rollback. The pending archive is preserved.")
            }
        }
        let absent = restoredKeys.filter { key in autoreleasepool { defaults.object(forKey: key) == nil } }.sorted()
        let absentSet = Set(absent)
        let files = preview.manifest.files.filter { record in
            allowedPath(record.path) && !["persisted-records.plist", "history.sqlite", "strap-history-v18.json"].contains(record.path)
                && !fm.fileExists(atPath: destination(record.path).path)
        }
        let copyPaths = Set(files.map { $0.path })
        for path in activeRecords.keys {
            guard let name = try RestoreCaptureOriginPlanner.replayVisibleBasename(path),
                  let wasExisting = admittedCaptureOwners[name],
                  copyPaths.contains(path) == !wasExisting else {
                throw hold("Restore held. Admitted capture destination changed. Pending archive and existing records are preserved.")
            }
        }
        let journal = Journal(token: UUID().uuidString, absentKeys: absent, createdFiles: files,
                              manifestSHA256: request.requiresReceipt ? preview.manifestSHA256 : nil)
        // The verified manifest, not a later existence probe, determines
        // whether the restore has a SQLite source. A missing expected file
        // must fail the private reader rather than silently skip its data.
        let source = preview.manifest.files.contains { $0.path == "history.sqlite" }
            ? pending.appendingPathComponent("history.sqlite") : nil
        let legacy = pending.appendingPathComponent("strap-history-v18.json")
        let journalBytes = try JSONEncoder().encode(journal)
        let activeJournal: RestoreCaptureOriginReadOnlyAdmission.ActiveJournalObservation?
        if let captureAdmission {
            do {
                activeJournal = try RestoreCaptureActivationAdmission.writeJournal(captureAdmission, source: pending, bytes: journalBytes)
            } catch {
                throw hold("Restore held. Active capture journal could not be proven. Pending archive and any uncertain journal bytes are retained.")
            }
        } else {
            try journalBytes.write(to: journalURL, options: .atomic)
            activeJournal = nil
        }
        do {
            try database.restoreMissing(token: journal.token, stream: { accept in
                if let source { try streamSamples(source, accept: accept) }
                // Legacy is streamed separately inside a SQLite savepoint.
                // The source stays in restore-history, not the live migration path.
            }, liveRRStream: { accept in
                if let source { try streamLiveRR(source, accept: accept) }
            }, revisionArchive: source,
               verifiedStandaloneRestore: true,
               documentsCapturesDirectory: documents.appendingPathComponent("captures", isDirectory: true),
               backupCapturesDirectory: pending.appendingPathComponent("captures", isDirectory: true),
               admittedCaptureOwners: admittedCaptureOwners,
               legacyJSON: fm.fileExists(atPath: legacy.path) ? legacy : nil,
               allowMalformedLegacy: source != nil) {
                // Do all actual active publications first, through their
                // original exclusive creator held through rename/readback.
                for file in files where activeRecords[file.path] != nil {
                    guard let captureAdmission else { throw RestoreCaptureActivationAdmission.Failure.unproven }
                    let target = destination(file.path)
                    let temporary = temporaryRestoreFile(for: target, relativePath: file.path, token: journal.token)
                    let publication = try RestoreCaptureActivationAdmission.copyNew(captureAdmission, source: pending,
                        documents: documents, path: file.path, temporaryLeaf: temporary.lastPathComponent)
                    guard activePublications.updateValue(publication, forKey: file.path) == nil else {
                        throw RestoreCaptureActivationAdmission.Failure.changed
                    }
                }
                for file in files where activeRecords[file.path] == nil {
                    let target = destination(file.path)
                    try copyRestoreFile(from: pending.appendingPathComponent(file.path), to: target,
                        relativePath: file.path, token: journal.token, retainOnFailure: captureAdmission != nil)
                }
                if let captureWriteExclusion {
                    try CaptureWriter.requireStartupRestoreWriterExclusion(captureWriteExclusion,
                        captureRoot: documents.appendingPathComponent("captures", isDirectory: true))
                }
                try forEachPreference(pending, wanted: absentSet) { key, value in
                    // This preference was absent locally. Reconcile only the adopted
                    // backup's RR cache; an existing local cache has its own receipt.
                    if key == "strap.live.rr.samples.v1" {
                        guard let data = value as? Data else {
                            throw HistoryDatabase.RejectedRRPreference(message: "Invalid legacy R-R backup preference.")
                        }
                        do {
                            try database.restoreAdoptedLiveRRPreference(data,
                                source: source, verifiedStandaloneRestore: true)
                        } catch let error as LegacyJSONArrayReader.Failure {
                            throw HistoryDatabase.RejectedRRPreference(message: error.localizedDescription)
                        }
                    }
                    defaults.set(value, forKey: key)
                }
                guard defaults.synchronize() else { throw failure("Cannot persist restored preferences; SQLite restore rolled back.") }
                if let captureAdmission {
                    guard let activeJournal, let captureWriteExclusion else {
                        throw RestoreCaptureActivationAdmission.Failure.unproven
                    }
                    // Exact original journal and creator identities, current
                    // existing files, and source stamps before the SQLite
                    // commit. An identical-byte substituted path is a hold.
                    try RestoreCaptureOriginReadOnlyAdmission.verifyActiveJournal(root: pending, observation: activeJournal)
                    try RestoreCaptureActivationAdmission.verifyBeforeCommit(captureAdmission, source: pending,
                        documents: documents, published: activePublications)
                    try CaptureWriter.requireStartupRestoreWriterExclusion(captureWriteExclusion,
                        captureRoot: documents.appendingPathComponent("captures", isDirectory: true))
                }
            }
        } catch {
            if captureAdmission != nil {
                // The SQLite transaction itself rolls back. Do not guess
                // ownership of any raw/temp/final/companion/defaults after
                // a mid-operation fault. Existing values were never replaced;
                // preserve exact pending stage and journal, stop live startup.
                throw hold("Restore held. Original staged archive and any new capture copy evidence are retained; no uncertain cleanup was performed.")
            }
            try rollback(journal)
            let permanentMessage = (error as? HistoryDatabase.RejectedRRPreference)?.message
                ?? (error as? HistoryDatabase.RejectedRevisionAuthority)?.message
            if let permanentMessage, try database.rolledBackRestore(token: journal.token) {
                // The payload/receipt cannot improve on relaunch. Only after both
                // SQLite and accompanying writes rolled back, retain the archive
                // for diagnosis outside the startup path rather than blocking forever.
                let rejected = support.appendingPathComponent("restore-rejected-" + journal.token, isDirectory: true)
                try fm.moveItem(at: pending, to: rejected)
                throw failure("Backup was set aside after rollback. " + permanentMessage)
            }
            throw error
        }
        do { try finish(journal.token) }
        catch {
            if captureAdmission != nil {
                throw hold("Restore held. Active capture completion could not be proven. Pending archive and copy evidence are retained.")
            }
            throw error
        }
    }
}

/// Used only where the Security framework is unavailable (never on iOS).
struct UnavailableKeyStore: BackupKeyStoring {
    func masterKey() throws -> Data? { nil }
    func save(_ key: Data) throws { throw ChunkedBackupRepository.Failure(message: "No key store available.") }
    func delete() throws {}
}

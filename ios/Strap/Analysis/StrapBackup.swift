import Foundation
import SQLite3
import ZIPFoundation

/// Stage and validate while running; activate only before any app store/BLE
/// writer exists. Existing raw seconds, settings and corrections always win.
enum StrapBackup {
    struct Preview {
        let folder: URL
        let manifest: PersistenceDiagnostics.Manifest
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
    }
    static func failure(_ message: String) -> PersistenceDiagnostics.Failure { .init(message: message) }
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
    static func validate(_ folder: URL, allowJournal: Bool = false) throws -> Preview {
        let preview = try validateFiles(folder, allowJournal: allowJournal)
        // Do not retain the decoded preference payload after verification.
        try autoreleasepool { _ = try preferenceKeys(folder) }
        return preview
    }

    private static func validateFiles(_ folder: URL, allowJournal: Bool) throws -> Preview {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self,
            from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        // A date-scoped projection is diagnostic evidence, never a restore
        // source, even when its purpose field contradictorily says backup.
        guard manifest.formatVersion == 1, manifest.purpose == "strap-backup",
              manifest.scopedDiagnostic == nil else { throw failure("Not a supported full STRAP backup.") }
        var paths = Set<String>()
        for record in manifest.files where !record.path.hasPrefix("source-inventory/") {
            guard allowedPath(record.path), paths.insert(record.path).inserted else { throw failure("Invalid backup manifest path.") }
            let actual = try PersistenceDiagnostics.fileRecord(folder.appendingPathComponent(record.path), relativePath: record.path)
            guard actual.bytes == record.bytes, actual.sha256 == record.sha256 else {
                throw failure("Backup checksum mismatch: " + record.path)
            }
        }
        // Obtain paths relative to the enumerator root, rather than slicing
        // absolute URLs that can use different sandbox/symlink spellings
        // (especially after moving the portable preparation directory).
        let fm = FileManager.default
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        guard let entries = fm.enumerator(atPath: root.path) else {
            throw failure("Cannot enumerate backup checksum inventory.")
        }
        // Legacy backups may contain distinct case-varied names. Require each
        // declared file to have its own enumerated path on this staging volume,
        // rather than relying on a guessed filesystem case-folding rule.
        var visited = Set<String>()
        for case let path as String in entries {
            let url = root.appendingPathComponent(path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw failure("Backup contains a symbolic link.") }
            if values.isRegularFile == true {
                if paths.contains(path) {
                    guard visited.insert(path).inserted else { throw failure("Duplicate backup file inventory path.") }
                } else {
                    guard path == "manifest.json" || (allowJournal && path == "restore-journal.json") else {
                        throw failure("Backup file is missing from the checksum manifest: " + path)
                    }
                }
            }
        }
        guard visited == paths else { throw failure("Backup checksum inventory is incomplete.") }
        guard paths.contains("persisted-records.plist") else { throw failure("Backup has no persisted-record snapshot.") }
        return Preview(folder: folder, manifest: manifest)
    }

    /// Streaming validation pass: every key must be allowlisted and unique and
    /// the file well formed. Large values are consumed in pieces and dropped.
    private static func preferenceKeys(_ folder: URL) throws -> [String] {
        var keys: [String] = []
        var visitor = PreferencePlistReader.Visitor()
        visitor.begin = { keys.append($0) }
        visitor.value = { key, _ in keys.append(key) }
        try PreferencePlistReader.visit(folder.appendingPathComponent("persisted-records.plist"),
                                        isAllowed: PersistenceDiagnostics.permittedKey, visitor)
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
    static func stage(_ preview: Preview, support: URL) throws {
        _ = try validate(preview.folder)
        let fm = FileManager.default
        let pending = support.appendingPathComponent("restore-pending", isDirectory: true)
        guard !FileManager.default.fileExists(atPath: pending.path) else { throw failure("A restore is already pending. Restart STRAP to finish it.") }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        // Copy to a unique sibling, then atomically publish the pending request.
        // Preserve borrowed folders. Consume an owned preview only after the
        // pending copy has been successfully published.
        let staging = support.appendingPathComponent("restore-staging-" + UUID().uuidString)
        do {
            try fm.copyItem(at: preview.folder, to: staging)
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
    /// Removes the temporary tree of a preview the person declined. Never touches
    /// folders this module did not create, and is harmless after a successful stage.
    static func discard(_ preview: Preview) {
        guard preview.isDisposable else { return }
        try? FileManager.default.removeItem(at: preview.folder)
    }

    static func streamSamples(_ url: URL, accept: ([V18Sample]) throws -> Void) throws {
        let database = try HistoryDatabase(url: url, readOnly: true)
        try database.forEachSampleBatch(from: Int.min, through: Int.max, batchSize: 1000, accept)
    }

    static func streamLiveRR(_ url: URL, accept: ([LiveRRRecord]) throws -> Void) throws {
        let database = try HistoryDatabase(url: url, readOnly: true)
        try database.forEachLiveRRBatch(from: Int.min, through: Int.max, batchSize: 1000, accept)
    }

    /// Use a deterministic sibling so interrupted copies can be removed by
    /// the existing transaction journal. The hash avoids long filenames or
    /// path separators while keeping the temporary file on the target volume.
    static func temporaryRestoreFile(for target: URL, relativePath: String, token: String) -> URL {
        let name = PersistenceDiagnostics.digest(Data((token + "|" + relativePath).utf8))
        return target.deletingLastPathComponent().appendingPathComponent(".strap-restore-" + name + ".partial")
    }

    private static func copyRestoreFile(from source: URL, to target: URL, relativePath: String, token: String) throws {
        let fm = FileManager.default
        let temporary = temporaryRestoreFile(for: target, relativePath: relativePath, token: token)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !fm.fileExists(atPath: target.path), !fm.fileExists(atPath: temporary.path) else {
            throw failure("Restore destination already exists; original files preserved.")
        }
        defer { try? fm.removeItem(at: temporary) }
        // Use the filesystem copy instead of materializing the capture in Data.
        // Publish only after the complete copy, without overwriting a target.
        try fm.copyItem(at: source, to: temporary)
        try fm.moveItem(at: temporary, to: target)
    }

    /// Crash recovery uses the SQLite commit marker to distinguish rollback
    /// from completion. On failure the app does not construct its live stores.
    static func activatePending(support: URL, documents: URL, defaults: UserDefaults = .standard) throws {
        let fm = FileManager.default
        let pending = support.appendingPathComponent("restore-pending", isDirectory: true)
        guard fm.fileExists(atPath: pending.path) else { return }
        // Remove interrupted staging copies; no live writer exists yet.
        for entry in (try? fm.contentsOfDirectory(atPath: support.path)) ?? [] where entry.hasPrefix("restore-staging-") {
            try? fm.removeItem(at: support.appendingPathComponent(entry))
        }
        // Verify hashes and paths, then stream-validate the allowlisted plist.
        let journalExists = fm.fileExists(atPath: pending.appendingPathComponent("restore-journal.json").path)
        let preview: Preview
        do { preview = try validateFiles(pending, allowJournal: true) }
        catch {
            // A staged backup that never began activation and fails validation
            // can never succeed. Set it aside so startup is not blocked forever.
            if !journalExists {
                let rejected = support.appendingPathComponent("restore-rejected-" + UUID().uuidString, isDirectory: true)
                if (try? fm.moveItem(at: pending, to: rejected)) != nil {
                    throw failure("The staged backup failed validation and was set aside. Existing records are unchanged.")
                }
            }
            throw error
        }
        let restoredKeys = try preferenceKeys(pending)
        let journalURL = pending.appendingPathComponent("restore-journal.json")
        let database = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
        func destination(_ path: String) -> URL {
            path.hasPrefix("captures/") ? documents.appendingPathComponent(path) : support.appendingPathComponent(path)
        }
        func rollback(_ journal: Journal) throws {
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
        if fm.fileExists(atPath: journalURL.path) {
            let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journalURL))
            if try database.metadata("restore:" + journal.token) == "committed" {
                // Repair preference delivery if the process stopped after the
                // SQLite commit. Never replace an existing value on replay.
                let missing = Set(journal.absentKeys.filter { key in autoreleasepool { defaults.object(forKey: key) == nil } })
                try forEachPreference(pending, wanted: missing) { key, value in defaults.set(value, forKey: key) }
                guard defaults.synchronize() else { throw failure("Cannot finish restored preferences.") }
                try finish(journal.token)
                return
            }
            try rollback(journal)
        }
        let absent = restoredKeys.filter { key in autoreleasepool { defaults.object(forKey: key) == nil } }.sorted()
        let absentSet = Set(absent)
        let files = preview.manifest.files.filter { record in
            allowedPath(record.path) && !["persisted-records.plist", "history.sqlite", "strap-history-v18.json"].contains(record.path)
                && !fm.fileExists(atPath: destination(record.path).path)
        }
        let journal = Journal(token: UUID().uuidString, absentKeys: absent, createdFiles: files)
        let source = pending.appendingPathComponent("history.sqlite")
        let legacy = pending.appendingPathComponent("strap-history-v18.json")
        try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
        do {
            try database.restoreMissing(token: journal.token, stream: { accept in
                if fm.fileExists(atPath: source.path) { try streamSamples(source, accept: accept) }
                // Legacy is streamed separately inside a SQLite savepoint.
                // The source stays in restore-history, not the live migration path.
            }, liveRRStream: { accept in
                if fm.fileExists(atPath: source.path) { try streamLiveRR(source, accept: accept) }
            }, revisionArchive: fm.fileExists(atPath: source.path) ? source : nil,
               documentsCapturesDirectory: documents.appendingPathComponent("captures", isDirectory: true),
               backupCapturesDirectory: pending.appendingPathComponent("captures", isDirectory: true),
               legacyJSON: fm.fileExists(atPath: legacy.path) ? legacy : nil,
               allowMalformedLegacy: fm.fileExists(atPath: source.path)) {
                for file in files {
                    let target = destination(file.path)
                    try copyRestoreFile(from: pending.appendingPathComponent(file.path), to: target,
                                        relativePath: file.path, token: journal.token)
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
                                source: fm.fileExists(atPath: source.path) ? source : nil)
                        } catch let error as LegacyJSONArrayReader.Failure {
                            throw HistoryDatabase.RejectedRRPreference(message: error.localizedDescription)
                        }
                    }
                    defaults.set(value, forKey: key)
                }
                guard defaults.synchronize() else { throw failure("Cannot persist restored preferences; SQLite restore rolled back.") }
            }
        } catch {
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
        try finish(journal.token)
    }
}

/// Used only where the Security framework is unavailable (never on iOS).
struct UnavailableKeyStore: BackupKeyStoring {
    func masterKey() throws -> Data? { nil }
    func save(_ key: Data) throws { throw ChunkedBackupRepository.Failure(message: "No key store available.") }
    func delete() throws {}
}

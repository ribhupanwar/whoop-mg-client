import Foundation
import SQLite3
import ZIPFoundation

/// Stage and validate while running; activate only before any app store/BLE
/// writer exists. Existing raw seconds, settings and corrections always win.
enum StrapBackup {
    struct Preview {
        let folder: URL
        let manifest: PersistenceDiagnostics.Manifest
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
    // Bound expanded data by free storage as well as an absolute safety ceiling.
    // The previous 2 GB aggregate limit rejected legitimately retained history.
    // The per-entry limit stays unchanged pending large-entry/ZIP64 validation.
    static func extractionBudget(availableBytes: Int64?) throws -> UInt64 {
        let reserve: Int64 = 512 * 1024 * 1024
        let ceiling: UInt64 = 16 * 1024 * 1024 * 1024
        guard let availableBytes, availableBytes > reserve else {
            throw failure("Insufficient or unknown free storage for safe backup verification.")
        }
        return min(UInt64(availableBytes - reserve), ceiling)
    }

    static func inspect(_ url: URL) throws -> Preview {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("restore-preview-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let space = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            let budget = try extractionBudget(availableBytes: space.volumeAvailableCapacityForImportantUsage
                ?? space.volumeAvailableCapacity.map(Int64.init))
            let archive = try Archive(url: url, accessMode: .read)
            var size: UInt64 = 0
            var paths = Set<String>()
            var count = 0
            for entry in archive {
                count += 1
                guard count <= 100_000, entry.type != .symlink else { throw failure("Unsupported backup entries.") }
                if entry.type == .directory { continue }
                guard entry.path == "manifest.json" || allowedPath(entry.path), paths.insert(entry.path).inserted else {
                    throw failure("Unsafe, unknown or duplicate backup path: " + entry.path)
                }
                let bytes = UInt64(entry.uncompressedSize)
                guard bytes <= 1_000_000_000, bytes <= budget, size <= budget - bytes else {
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
            return try validate(folder)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
    static func validate(_ folder: URL, allowJournal: Bool = false) throws -> Preview {
        let preview = try validateFiles(folder, allowJournal: allowJournal)
        // Do not retain the decoded preference payload after verification.
        try autoreleasepool { _ = try readPreferences(folder) }
        return preview
    }

    private static func validateFiles(_ folder: URL, allowJournal: Bool) throws -> Preview {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self,
            from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        guard manifest.formatVersion == 1, manifest.purpose == "strap-backup" else { throw failure("Not a supported full STRAP backup.") }
        var paths = Set<String>()
        for record in manifest.files where !record.path.hasPrefix("source-inventory/") {
            guard allowedPath(record.path), paths.insert(record.path).inserted else { throw failure("Invalid backup manifest path.") }
            let actual = try PersistenceDiagnostics.fileRecord(folder.appendingPathComponent(record.path), relativePath: record.path)
            guard actual.bytes == record.bytes, actual.sha256 == record.sha256 else {
                throw failure("Backup checksum mismatch: " + record.path)
            }
        }
        let resolvedFolder = folder.resolvingSymlinksInPath().path
        let folderPrefix = resolvedFolder.hasSuffix("/") ? resolvedFolder : resolvedFolder + "/"
        if let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
            for case let url as URL in entries {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { throw failure("Backup contains a symbolic link.") }
                if values.isRegularFile == true {
                    let resolvedURL = url.resolvingSymlinksInPath().path
                    let path = resolvedURL.hasPrefix(folderPrefix)
                        ? String(resolvedURL.dropFirst(folderPrefix.count))
                        : String(url.path.dropFirst(folder.path.count + 1))
                    guard path == "manifest.json" || paths.contains(path) || (allowJournal && path == "restore-journal.json") else {
                        throw failure("Backup file is missing from the checksum manifest.")
                    }
                }
            }
        }
        guard paths.contains("persisted-records.plist") else { throw failure("Backup has no persisted-record snapshot.") }
        return Preview(folder: folder, manifest: manifest)
    }

    private static func readPreferences(_ folder: URL) throws -> [String: Any] {
        try autoreleasepool {
            let data = try Data(contentsOf: folder.appendingPathComponent("persisted-records.plist"), options: .mappedIfSafe)
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
            guard let preferences = plist as? [String: Any], preferences.keys.allSatisfy(PersistenceDiagnostics.permittedKey) else {
                throw failure("Backup contains unsupported settings.")
            }
            return preferences
        }
    }
    static func stage(_ preview: Preview, support: URL) throws {
        _ = try validate(preview.folder)
        let fm = FileManager.default
        let pending = support.appendingPathComponent("restore-pending", isDirectory: true)
        guard !FileManager.default.fileExists(atPath: pending.path) else { throw failure("A restore is already pending. Restart STRAP to finish it.") }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        // Copy to a unique sibling, then atomically publish the pending request.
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
        // Verify hashes and paths, then decode the allowlisted plist once.
        let preview = try validateFiles(pending, allowJournal: true)
        let preferences = try readPreferences(pending)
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
                for key in journal.absentKeys where defaults.object(forKey: key) == nil {
                    defaults.set(preferences[key], forKey: key)
                }
                guard defaults.synchronize() else { throw failure("Cannot finish restored preferences.") }
                try finish(journal.token)
                return
            }
            try rollback(journal)
        }
        let absent = preferences.keys.filter { defaults.object(forKey: $0) == nil }.sorted()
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
               legacyLiveRRImported: preview.manifest.database?.liveRRRecords != nil,
               legacyJSON: fm.fileExists(atPath: legacy.path) ? legacy : nil,
               allowMalformedLegacy: fm.fileExists(atPath: source.path)) {
                for file in files {
                    let target = destination(file.path)
                    try copyRestoreFile(from: pending.appendingPathComponent(file.path), to: target,
                                        relativePath: file.path, token: journal.token)
                }
                for key in absent { defaults.set(preferences[key], forKey: key) }
                guard defaults.synchronize() else { throw failure("Cannot persist restored preferences; SQLite restore rolled back.") }
            }
        } catch {
            try rollback(journal)
            throw error
        }
        try finish(journal.token)
    }
}

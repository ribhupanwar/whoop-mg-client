import Foundation

/// Opportunistic local backups: never promise precise background scheduling.
/// Existing WAL-safe snapshot and manifest are reused; storage is incremental.
actor DailyLocalBackup {
    static let shared = DailyLocalBackup()
    static let enabledKey = "strap.backup.daily.enabled"
    static let intervalKey = "strap.backup.intervalSeconds"
    static let retentionKey = "strap.backup.retentionDays"
    static let lastSuccessKey = "strap.backup.daily.lastSuccess"
    static let lastErrorKey = "strap.backup.daily.lastError"
    private var running = false

    static func interval(_ defaults: UserDefaults = .standard) -> TimeInterval? {
        let seconds = defaults.object(forKey: intervalKey) as? Int ?? 86_400
        guard [0, 3_600, 21_600, 43_200, 86_400, 604_800].contains(seconds) else { return 86_400 }
        return seconds == 0 ? nil : TimeInterval(seconds)
    }

    static func retentionDays(_ defaults: UserDefaults = .standard) -> Int? {
        let days = defaults.object(forKey: retentionKey) as? Int ?? 30
        return days == 0 ? nil : ([7, 30].contains(days) ? days : 30)
    }

    /// A remembered success cannot defer a new backup when every archive was
    /// deleted or moved out of the app's backup directory.
    static func effectiveLastSuccess(newestArchive: Date?, recordedSuccess: Date?) -> Date? {
        guard let newestArchive else { return nil }
        return max(newestArchive, recordedSuccess ?? newestArchive)
    }

    static func isDue(now: Date, lastSuccess: Date?, interval: TimeInterval?) -> Bool {
        guard let interval else { return false }
        guard let lastSuccess else { return true }
        return now.timeIntervalSince(lastSuccess) >= interval
    }

    /// Checks schedule eligibility first. Preferences are then streamed key by key
    /// from the allowlist; the whole defaults dictionary is never copied.
    @discardableResult
    func runIfDueDeferred(now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        guard !running, defaults.bool(forKey: Self.enabledKey),
              let cadence = Self.interval(defaults) else { return false }
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return false }
        let directory = support.appendingPathComponent("daily-backups", isDirectory: true)
        let archives = (try? fm.contentsOfDirectory(at: directory,
                                                    includingPropertiesForKeys: [.creationDateKey],
                                                    options: [.skipsHiddenFiles])) ?? []
        let filtered = archives.filter {
            $0.pathExtension.lowercased() == "zip" && $0.lastPathComponent.hasPrefix("STRAP-backup-")
        }
        let newest = (filtered.compactMap { try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate }
                      + [Self.repository(in: directory).newestDate()].compactMap { $0 }).max()
        let recorded = defaults.object(forKey: Self.lastSuccessKey) as? Date
        let lastSuccess = Self.effectiveLastSuccess(newestArchive: newest, recordedSuccess: recorded)
        guard Self.isDue(now: now, lastSuccess: lastSuccess, interval: cadence) else { return false }
        runIfDue(preferenceSource: { .defaults(defaults) }, now: now)
        return true
    }

    func runIfDue(preferences: [String: Any], now: Date = Date()) {
        runIfDue(preferenceSource: { .dictionary(preferences) }, now: now)
    }

    private func runIfDue(preferenceSource: () throws -> PersistenceDiagnostics.PreferenceSource, now: Date) {
        guard !running, UserDefaults.standard.bool(forKey: Self.enabledKey),
              let cadence = Self.interval() else { return }
        running = true
        defer { running = false }
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let directory = support.appendingPathComponent("daily-backups", isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            Self.removeInterruptedStaging(in: directory)
            let archives = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])
                .filter { $0.pathExtension.lowercased() == "zip" && $0.lastPathComponent.hasPrefix("STRAP-backup-") }
            let repository = Self.repository(in: directory)
            // Fail closed: with encryption enabled but the key unavailable
            // (reinstall, new phone) a backup must not fall back to plaintext.
            if BackupEncryptionManager(store: StrapBackup.defaultKeyStore).isEnabled(repositoryRoot: repository.root),
               repository.keys == nil {
                throw BackupKeyRequired()
            }
            let newest = (archives.compactMap { try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate }
                          + [repository.newestDate()].compactMap { $0 }).max()
            let recorded = UserDefaults.standard.object(forKey: Self.lastSuccessKey) as? Date
            let lastSuccess = Self.effectiveLastSuccess(newestArchive: newest, recordedSuccess: recorded)
            guard Self.isDue(now: now, lastSuccess: lastSuccess, interval: cadence) else { return }
            try Self.requireStagingSpace(support: support, documents: documents)
            let staging = directory.appendingPathComponent(".pending-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staging) }
            _ = try PersistenceDiagnostics.write(
                support: support, documents: documents, preferenceSource: preferenceSource,
                destinationDirectory: staging, fullBackup: true,
                packager: { folder, manifest in
                    try Self.publishSnapshot(folder: folder, manifest: manifest, repository: repository, now: now)
                })
            var retentionError: Error?
            if let days = Self.retentionDays() {
                let cutoff = now.addingTimeInterval(-TimeInterval(days) * 86_400)
                do {
                    // The newest snapshot is always kept, so older legacy ZIPs may expire.
                    try repository.prune(olderThan: cutoff)
                    for old in archives {
                        let created = (try? old.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture
                        if created < cutoff { try? fm.removeItem(at: old) }
                    }
                } catch { retentionError = error }
            } else {
                // Keep-forever still sweeps orphans from interrupted backups.
                do { try repository.cleanup() } catch { retentionError = error }
            }
            UserDefaults.standard.set(now, forKey: Self.lastSuccessKey)
            if let retentionError {
                UserDefaults.standard.set(retentionError.localizedDescription, forKey: Self.lastErrorKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.lastErrorKey)
            }
        } catch {
            // A failed backup must not delete or modify existing archives.
            UserDefaults.standard.set(error.localizedDescription, forKey: Self.lastErrorKey)
        }
    }

    /// Attaches the repository key when encryption is enabled and the Keychain
    /// (or a just-supplied recovery key) provides it.
    static func repository(in directory: URL, keyStore: BackupKeyStoring = StrapBackup.defaultKeyStore) -> ChunkedBackupRepository {
        var repository = ChunkedBackupRepository(root: directory.appendingPathComponent("repository", isDirectory: true))
        repository.keys = try? BackupEncryptionManager(store: keyStore).keys(repositoryRoot: repository.root)
        return repository
    }

    /// Removes `.pending-*` staging trees left by a backup that was interrupted.
    /// Runs only while no backup is active in this process.
    static func removeInterruptedStaging(in directory: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(".pending-") {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// Staging holds one temporary full copy of the source data.
    private static func requireStagingSpace(support: URL, documents: URL) throws {
        let fm = FileManager.default
        var needed = ChunkedBackupRepository.defaultReserveBytes
        var urls = ["", "-wal"].map { support.appendingPathComponent("strap-history-v18.sqlite" + $0) }
        for folder in [documents.appendingPathComponent("captures"), support.appendingPathComponent("sleep-recovery")] {
            urls += (fm.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL]) ?? []
        }
        for url in urls { needed += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        guard let free = ChunkedBackupRepository.freeBytes(support), free >= needed else {
            throw ChunkedBackupRepository.Failure(message: "Not enough free storage for a backup. Existing backups are unchanged.")
        }
    }

    /// Publishes exactly the files the manifest lists, after the same checksum
    /// and preference validation that restore applies, then reads them back.
    static func publishSnapshot(folder: URL, manifest: PersistenceDiagnostics.Manifest,
                                repository: ChunkedBackupRepository, now: Date) throws -> URL {
        let fm = FileManager.default
        let listed = manifest.files.filter { !$0.path.hasPrefix("source-inventory/") }
        let keep = Set(listed.map(\.path) + ["manifest.json"])
        // Drop platform SQLite sidecars from the temporary staging tree.
        if let entries = fm.enumerator(atPath: folder.path) {
            for case let path as String in entries where !keep.contains(path) {
                if entries.fileAttributes?[.type] as? FileAttributeType == .typeRegular {
                    try fm.removeItem(at: folder.appendingPathComponent(path))
                }
            }
        }
        _ = try StrapBackup.validate(folder)
        let files = listed.map { ChunkedBackupRepository.SourceFile(path: $0.path, expectedSHA256: $0.sha256) }
            + [ChunkedBackupRepository.SourceFile(path: "manifest.json", expectedSHA256: nil)]
        let id = try repository.commit(folder: folder, files: files, now: now).snapshot.id
        do { try repository.verify(id) } catch {
            try? repository.remove(id)
            throw error
        }
        return repository.root.appendingPathComponent("snapshots/" + id + ".json")
    }

}

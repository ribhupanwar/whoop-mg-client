import Foundation
import CryptoKit
import SQLite3
import ZIPFoundation
#if os(iOS) && !targetEnvironment(simulator)
import os
#endif

/// Reads the installed container without opening the application's migrating writer.
/// A SQLite online backup includes committed WAL rows without checkpointing the source.
enum PersistenceDiagnostics {
    enum Stage: Equatable {
        case database(copied: Int32, total: Int32)
        case collectingFiles
        case packaging

        var label: String {
            switch self {
            case let .database(copied, total) where total > 0:
                return "Copying committed history · \(copied) of \(total) pages"
            case .database: return "Copying committed history"
            case .collectingFiles: return "Collecting diagnostic files"
            case .packaging: return "Compressing archive"
            }
        }
    }
    struct FileRecord: Codable {
        let path: String
        let bytes: Int
        let sha256: String
    }
    struct DatabaseRecord: Codable {
        let schema: [String]
        let rows: Int64
        let oldestUnix: Int64?
        let latestUnix: Int64?
        let liveRRRecords: Int64?
        let liveRROldestUnix: Int64?
        let liveRRLatestUnix: Int64?
    }
    struct RecordInventory: Codable {
        let key: String
        let decoding: String
        let counts: [String: Int]
        let oldestUnix: Int?
        let latestUnix: Int?
        let sleepAlgorithmVersions: [Int]
    }
    struct Manifest: Codable {
        let formatVersion: Int
        let purpose: String
        let createdAt: Date
        let bundleIdentifier: String
        let build: String
        let algorithmVersion: Int
        let database: DatabaseRecord?
        let files: [FileRecord]
        let persistedRecords: [RecordInventory]
        let missing: [String]
        let note: String
        /// Optional privacy-preserving paired-band identity evidence. Older
        /// archives have no such block and still decode (nil), so strict
        /// restore validation and the Python verifier stay compatible.
        let deviceIdentity: DeviceIdentityEvidence.Record?
        var scopedDiagnostic: ScopedDiagnostics.Receipt? = nil
        // Diagnostics-only supplemental build evidence. Keep the legacy
        // abbreviated build field and omit this from restorable backups.
        var diagnosticBuild: QuickDiagnosticReport.BuildEvidence? = nil
    }
    struct SkipAndAvailabilitySummary: Codable, Equatable, Sendable {
        let generatedAt: Date
        let anonymized: Bool
        let bandMetricsDatabasePresent: Bool
        let incompleteHistory: Bool
        let incompleteHistoryReason: String?
        let missingRawIMUStage: String?
        let totalDataNotifications: Int
        let totalDataReassemblyDrops: Int
        let rejectedByReason: [String: Int]
        let unavailableReasons: [String: String]
        var firmwareRevision: String? = nil
        var hardwareRevision: String? = nil
        var model: String? = nil
        // Explicit model-number provenance, separate from the advertised or
        // user-facing band name which may identify its owner.
        var hardwareModelNumber: String? = nil
    }

    static func diagnosticModelLabel(modelNumber: String?, bandName: String?,
                                     preferredBandName: String?, anonymized: Bool) -> String? {
        modelNumber ?? (anonymized ? nil : (bandName ?? preferredBandName))
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    // A manual export and a scheduled backup must never package simultaneously.
    private static let exportLock = NSLock()
    // Inventory is descriptive metadata, not the authoritative persisted bytes.
    // Avoid a second large JSON object graph; the original bytes remain in the plist.
    static let maximumInventoryJSONBytes = 8 * 1024 * 1024
    // Advisory safety margin, not a device-independent iOS limit.
    static let minimumExportHeadroom: UInt64 = 128 * 1024 * 1024

    static func availableMemoryBytes() -> UInt64? {
        #if os(iOS) && !targetEnvironment(simulator)
        return UInt64(os_proc_available_memory())
        #else
        return nil // Simulator/macOS do not provide the iOS app jetsam budget.
        #endif
    }

    static func requireMemoryHeadroom(_ available: UInt64?) throws {
        guard let available else { return }
        guard available >= minimumExportHeadroom else {
            throw Failure(message: "Export stopped safely because available app memory is low. Retry after sync or analysis finishes. Original data is unchanged.")
        }
    }

    /// Bounded, private breadcrumbs: no health records, filenames, hardware IDs or error strings.
    /// A running marker after relaunch is evidence of interruption, not proof of a crash.
    struct ExportCheckpoint: Codable {
        let operation: String
        let build: String
        let startedAt: Date
        var updatedAt: Date
        var stage: String
        var outcome: String
        var sampledFootprintBytes: UInt64?
        var peakSampledFootprintBytes: UInt64?
        // Optional for backward compatibility with earlier checkpoint JSON.
        var availableMemoryBytes: UInt64? = nil
        var processedFiles: Int
    }

    private static let checkpointName = "last-export-operation.json"
    private static let interruptedName = "previous-interrupted-export.json"

    private final class ExportJournal {
        let url: URL
        var state: ExportCheckpoint
        var lastSampleUptime: TimeInterval = -Double.infinity

        init(support: URL, fullBackup: Bool) {
            let fm = FileManager.default
            let checkpointURL = support.appendingPathComponent(PersistenceDiagnostics.checkpointName)
            url = checkpointURL
            if let size = try? checkpointURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size <= 16_384, let bytes = try? Data(contentsOf: checkpointURL),
               let previous = try? JSONDecoder().decode(ExportCheckpoint.self, from: bytes),
               previous.outcome == "running" {
                try? bytes.write(to: support.appendingPathComponent(PersistenceDiagnostics.interruptedName), options: .atomic)
            }
            let now = Date()
            state = ExportCheckpoint(operation: fullBackup ? "backup" : "diagnostics",
                build: BuildInfo.revision, startedAt: now, updatedAt: now,
                stage: "starting", outcome: "running", sampledFootprintBytes: nil,
                peakSampledFootprintBytes: nil, processedFiles: 0)
            try? fm.createDirectory(at: support, withIntermediateDirectories: true)
            update("starting", force: true)
        }

        func update(_ stage: String, files: Int? = nil, force: Bool = false) {
            let uptime = ProcessInfo.processInfo.systemUptime
            if let files { state.processedFiles = files }
            guard force || stage != state.stage || uptime - lastSampleUptime >= 2 else { return }
            lastSampleUptime = uptime
            state.stage = stage
            state.updatedAt = Date()
            state.availableMemoryBytes = PersistenceDiagnostics.availableMemoryBytes()
            if let sample = HistoryProcessResources.read() {
                state.sampledFootprintBytes = sample.footprintBytes
                state.peakSampledFootprintBytes = max(state.peakSampledFootprintBytes ?? 0, sample.footprintBytes)
            }
            if let bytes = try? JSONEncoder().encode(state) { try? bytes.write(to: url, options: .atomic) }
        }

        func finish(_ outcome: String) {
            state.outcome = outcome
            update(state.stage, force: true)
        }
    }

    /// Snapshot only small operation records; never starts a database or capture export.
    static func exportOperationReport(support: URL, destinationDirectory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        var records: [String: ExportCheckpoint] = [:]
        for (label, name) in [("latest", checkpointName), ("previousInterrupted", interruptedName)] {
            let url = support.appendingPathComponent(name)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= 16_384, let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder().decode(ExportCheckpoint.self, from: data) else { continue }
            records[label] = record
        }
        let output = destinationDirectory.appendingPathComponent("STRAP-export-operation-" + UUID().uuidString + ".json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(records).write(to: output, options: .atomic)
        return output
    }

    static func deferredInventory(key: String) -> RecordInventory {
        RecordInventory(key: key, decoding: "JSON inventory deferred (size limit); original bytes preserved",
            counts: [:], oldestUnix: nil, latestUnix: nil, sleepAlgorithmVersions: [])
    }

    static func inventory(_ values: [String: Any]) -> [RecordInventory] {
        values.keys.sorted().compactMap { key in
            autoreleasepool { () -> RecordInventory? in
                guard var decoded = values[key] else { return nil }
                var status = "property list"
                if let data = decoded as? Data {
                    guard data.count <= maximumInventoryJSONBytes else { return deferredInventory(key: key) }
                    if let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                        decoded = json; status = "JSON decoded"
                    } else { status = "undecodable JSON; original bytes preserved" }
                }
                var counts: [String: Int] = [:]
                var oldest: Int?, latest: Int?
                var versions = Set<Int>()
                func inspect(_ object: [String: Any]) {
                    if let start = object["startUnix"] as? Int ?? object["firstUnix"] as? Int ?? object["unix"] as? Int { oldest = min(oldest ?? start, start) }
                    if let end = object["endUnix"] as? Int ?? object["lastUnix"] as? Int ?? object["unix"] as? Int { latest = max(latest ?? end, end) }
                }
                if let rows = decoded as? [[String: Any]] {
                    counts["records"] = rows.count
                    rows.forEach(inspect)
                } else if let object = decoded as? [String: Any] {
                    counts["entries"] = object.count
                    inspect(object)
                    for field in ["sleepSessions", "sleepPeriods", "activities"] {
                        if let rows = object[field] as? [[String: Any]] {
                            counts[field] = rows.count
                            if field == "sleepSessions" {
                                for row in rows { if let version = row["version"] as? Int { versions.insert(version) } }
                            }
                        }
                    }
                }
                return RecordInventory(key: key, decoding: status, counts: counts,
                    oldestUnix: oldest, latestUnix: latest, sleepAlgorithmVersions: versions.sorted())
            }
        }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func fileRecord(_ url: URL, relativePath: String, cancellation: Progress? = nil) throws -> FileRecord {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var size = 0
        while true {
            if cancellation?.isCancelled == true { throw CancellationError() }
            let count = try autoreleasepool { () -> Int in
                guard let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty else { return 0 }
                hash.update(data: chunk)
                return chunk.count
            }
            if count == 0 { break }
            size += count
        }
        return FileRecord(path: relativePath, bytes: size,
                          sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
    // Explicit data keys only: never export arbitrary strap.* tokens/credentials.
    // `strap.capture.sourceMap.v1` and `strap.capture.sourceOrder.v1` map local
    // capture filenames to raw `CBPeripheral` UUID strings and are intentionally
    // excluded so diagnostic plists/manifests never leak device identifiers;
    // verified capture ownership travels privately inside `history.sqlite`
    // (`capture_inventory`) during full-backup restore.
    private static var permittedKeys: Set<String> {
        let exact: Set<String> = [
            "strap.days.v1", "strap.capture.summary.v1", "strap.sleep.analysis.v1", BandMetricsStorage.estimateKey,
            "strap.live.rr.samples.v1", "strap.history.retained.count.v1", "strap.history.lastComplete.v1",
            SleepCorrectionStore.defaultsKey, "strap.settings.v1", "strap.activities.v1", "strap.journal.entries.v1",
            "strap.live.sessions.v1", "strap.detected.activities.v1",
            "strap.detected.activities.deleted.v1", "strap.whoop.official.workouts.v1",
            WhoopCSVImport.bundleKey, "strap.appleHealth.import.samples.v1", "strap.gps.runs.v1",
            "strap.detected.activity.labels.v1", "strap.wake.alarm.enabled.v1",
            "strap.wake.alarm.minutes.v1", "strap.wake.alarm.schedule.v1",
            "strap.preferences.useMetric", "strap.preferences.use24HourTime",
            "strap.notifications.bedtimeReminders", "strap.notifications.targetAlerts",
            "strap.spo2ResearchEnabled", "strap.spo2ResearchReport",
            "strap.workout.keepScreenOn", "strap.journal.hiddenQuestions",
            "strap.journalReminderEnabled", "strap.journalReminderMinutes",
            "strap.lowBatteryNoticeEnabled", "strap.recoveryRecapNoticeEnabled",
            "strap.workoutSavedNoticeEnabled"
        ]
        return exact.union(["physiological_cycles", "sleeps", "workouts", "journal_entries"].map { "strap.whoop.import." + $0 + ".v1" })
    }

    static func permittedKey(_ key: String) -> Bool { permittedKeys.contains(key) }

    /// Lazy, allowlist-scoped view of the preferences to export. Unlike a
    /// dictionary it holds no values: each is loaded, written and released one
    /// at a time. It never calls `dictionaryRepresentation()`, so unrelated
    /// defaults (including other large blobs) are never copied.
    struct PreferenceSource {
        let keys: [String]
        let load: (String) throws -> Any?
        /// Keys that must contribute nothing, including identity evidence.
        var excluded: Set<String> = []

        static func defaults(_ defaults: UserDefaults = .standard, excluding: Set<String> = []) -> PreferenceSource {
            let keys = PersistenceDiagnostics.permittedKeys
                .union([DeviceIdentityEvidence.preferredBandIDKey]).subtracting(excluding).sorted()
            return PreferenceSource(keys: keys, load: { key in
                guard !excluding.contains(key) else { return nil }
                try PersistenceDiagnostics.requireMemoryHeadroom(PersistenceDiagnostics.availableMemoryBytes())
                return defaults.object(forKey: key)
            }, excluded: excluding)
        }

        static func dictionary(_ values: [String: Any]) -> PreferenceSource {
            PreferenceSource(keys: values.keys.sorted(), load: { values[$0] })
        }
    }

    /// Identifiers withheld from anonymized diagnostics. These are the keys the
    /// app really stores (`BandLink.Keys.preferredBandID` and `.cachedSerial`);
    /// the earlier literals did not match them, so nothing was excluded.
    static let anonymizedExclusions: Set<String> = [
        DeviceIdentityEvidence.preferredBandIDKey,
        "strap.band.preferred.name.v1",
        "strap.band.cached_serial_number"
    ]

    /// Capture only the allowlisted records and the identity hash input.
    /// Materializes every value at once; exports use `PreferenceSource.defaults`.
    static func capturePreferences(_ defaults: UserDefaults = .standard) throws -> [String: Any] {
        var values: [String: Any] = [:]
        for key in permittedKeys.union([DeviceIdentityEvidence.preferredBandIDKey]) {
            try requireMemoryHeadroom(availableMemoryBytes())
            autoreleasepool {
                if let value = defaults.object(forKey: key) { values[key] = value }
            }
        }
        return values
    }

    static func write(support: URL, documents: URL, preferences: [String: Any],
                      destinationDirectory: URL = FileManager.default.temporaryDirectory,
                      fullBackup: Bool = false,
                      diagnosticScope: DiagnosticDateScope? = nil,
                      defaults: UserDefaults = .standard,
                      cancellation: Progress? = nil,
                      skipSummary: SkipAndAvailabilitySummary? = nil,
                      report: (Stage) -> Void = { _ in }) throws -> URL {
        try write(support: support, documents: documents, preferencesProvider: { preferences },
                  destinationDirectory: destinationDirectory, fullBackup: fullBackup, diagnosticScope: diagnosticScope,
                  defaults: defaults, cancellation: cancellation, skipSummary: skipSummary, report: report)
    }

    /// Dictionary-returning provider kept for existing callers and fixtures.
    static func write(support: URL, documents: URL, preferencesProvider: () throws -> [String: Any],
                      destinationDirectory: URL = FileManager.default.temporaryDirectory,
                      fullBackup: Bool = false,
                      diagnosticScope: DiagnosticDateScope? = nil,
                      defaults: UserDefaults = .standard,
                      cancellation: Progress? = nil,
                      skipSummary: SkipAndAvailabilitySummary? = nil,
                      report: (Stage) -> Void = { _ in },
                      packager: ((URL, Manifest) throws -> URL)? = nil) throws -> URL {
        try write(support: support, documents: documents,
                  preferenceSource: { .dictionary(try preferencesProvider()) },
                  destinationDirectory: destinationDirectory, fullBackup: fullBackup, diagnosticScope: diagnosticScope,
                  defaults: defaults, cancellation: cancellation, skipSummary: skipSummary, report: report, packager: packager)
    }

    /// Full version-1 backup transports still admit only flat, ordinary .json
    /// recovery-vault records. Compressed or interrupted/unknown evidence must
    /// never disappear from a successful backup merely because it is unlisted.
    /// This is an observational, metadata-only admission check, not a lock
    /// against concurrent vault writers and not proof of record contents.
    @discardableResult
    static func fullBackupVaultEntries(in support: URL,
                                       checkCancellation: () throws -> Void = {}) throws -> [URL] {
        let fm = FileManager.default
        let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
        let failure = Failure(message: "Full backup not verified: recovery vault contains unsupported or unreadable evidence. Original records and existing backups are unchanged.")
        try checkCancellation()
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try fm.attributesOfItem(atPath: vault.path)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            return []
        } catch {
            throw failure
        }
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw failure }
        let entries: [URL]
        do {
            entries = try fm.contentsOfDirectory(at: vault, includingPropertiesForKeys: nil)
        } catch {
            throw failure
        }
        guard entries.count <= StrapBackup.manualZIPMaxEntries else { throw failure }
        for url in entries {
            try checkCancellation()
            let relative = "sleep-recovery/" + url.lastPathComponent
            guard url.pathExtension == "json", StrapBackup.allowedPath(relative) else { throw failure }
            let values: [FileAttributeKey: Any]
            do {
                values = try fm.attributesOfItem(atPath: url.path)
            } catch {
                throw failure
            }
            guard values[.type] as? FileAttributeType == .typeRegular else { throw failure }
        }
        return entries
    }

    /// Acquire the export lease before creating any large preference snapshot.
    /// Call from a background worker. Preferences are streamed key by key into
    /// the plist; no full dictionary or serialized buffer is ever built.
    static func write(support: URL, documents: URL, preferenceSource: () throws -> PreferenceSource,
                      destinationDirectory: URL = FileManager.default.temporaryDirectory,
                      fullBackup: Bool = false,
                      diagnosticScope: DiagnosticDateScope? = nil,
                      defaults: UserDefaults = .standard,
                      cancellation: Progress? = nil,
                      skipSummary: SkipAndAvailabilitySummary? = nil,
                      report: (Stage) -> Void = { _ in },
                      backupCaptureVerification: BackupCaptureVerification? = nil,
                      packager: ((URL, Manifest) throws -> URL)? = nil) throws -> URL {
        func checkCancellation() throws {
            if cancellation?.isCancelled == true { throw CancellationError() }
            try requireMemoryHeadroom(availableMemoryBytes())
        }
        if cancellation?.isCancelled == true { throw CancellationError() }
        guard !fullBackup || diagnosticScope == nil else {
            throw Failure(message: "A full restorable backup cannot be date-filtered.")
        }
        guard fullBackup || backupCaptureVerification == nil else {
            throw Failure(message: "Manual backup verification belongs only to a full backup.")
        }
        guard exportLock.try() else { throw Failure(message: "Another diagnostics or backup export is running. Retry when it finishes.") }
        defer { exportLock.unlock() }
        if fullBackup { try fullBackupVaultEntries(in: support, checkCancellation: checkCancellation) }
        let journal = ExportJournal(support: support, fullBackup: fullBackup)
        var outcome = "failed"
        defer { journal.finish(cancellation?.isCancelled == true && outcome != "completed" ? "cancelled" : outcome) }
        let fm = FileManager.default
        let folder = destinationDirectory.appendingPathComponent("STRAP-\(fullBackup ? "backup" : "diagnostics")-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        var files: [FileRecord] = []
        var missing: [String] = []
        func requireFullBackupVaultInventory() throws {
            guard fullBackup else { return }
            try fullBackupVaultEntries(in: support, checkCancellation: checkCancellation)
            let copied = try fullBackupVaultEntries(in: folder, checkCancellation: checkCancellation)
            let paths = Set(copied.map { "sleep-recovery/" + $0.lastPathComponent })
            let listed = Set(files.filter { $0.path.hasPrefix("sleep-recovery/") }.map(\.path))
            guard paths == listed else {
                throw Failure(message: "Full backup not verified: recovery vault inventory changed. Original records and existing backups are unchanged.")
            }
        }
        var scopedReceipt = diagnosticScope.map { ScopedDiagnostics.Receipt(range: $0) }
        func record(_ relative: String) throws {
            try autoreleasepool {
                files.append(try fileRecord(folder.appendingPathComponent(relative),
                                            relativePath: relative, cancellation: cancellation))
            }
            if journal.state.stage == "collectingFiles" { journal.update("collectingFiles", files: files.count) }
        }
        journal.update("preferences", force: true)
        try checkCancellation()
        // Stream preferences straight into the plist: one value in memory at a
        // time, plus compact inventory and identity evidence for later phases.
        let preferenceSource = try preferenceSource()
        let anonymizedExport = preferenceSource.excluded.contains(DeviceIdentityEvidence.preferredBandIDKey)
            || skipSummary?.anonymized == true
        let preferenceEvidence: (identifier: String?, records: [RecordInventory])
        if var receipt = scopedReceipt {
            let range = receipt.range
            try ScopedDiagnostics.writeDays(source: preferenceSource, support: support,
                to: folder.appendingPathComponent("persisted-records.plist"), range: range,
                checkCancellation: checkCancellation, receipt: &receipt)
            let identifier: String?
            if anonymizedExport { identifier = nil }
            else {
                let preferred = try preferenceSource.load(DeviceIdentityEvidence.preferredBandIDKey)
                identifier = DeviceIdentityEvidence.preferredBandID(
                    preferences: preferred.map { [DeviceIdentityEvidence.preferredBandIDKey: $0] } ?? [:],
                    defaults: defaults)
            }
            preferenceEvidence = (identifier, [RecordInventory(key: BandMetricsStorage.daysKey,
                decoding: "Scoped local-day metrics", counts: ["records": receipt.includedDayRows],
                oldestUnix: nil, latestUnix: nil, sleepAlgorithmVersions: [])])
            scopedReceipt = receipt
        } else {
            preferenceEvidence = try writePreferenceSnapshot(
                source: preferenceSource, support: support,
                to: folder.appendingPathComponent("persisted-records.plist"),
                defaults: defaults, checkCancellation: checkCancellation)
        }
        try checkCancellation()
        try record("persisted-records.plist")
        let databaseURL = support.appendingPathComponent("strap-history-v18.sqlite")
        var database: DatabaseRecord?
        var checkpoint: DeviceIdentityEvidence.CheckpointIdentity?
        if fm.fileExists(atPath: databaseURL.path) {
            journal.update("database", force: true)
            report(.database(copied: 0, total: 0))
            let target = folder.appendingPathComponent("history.sqlite")
            if var receipt = scopedReceipt {
                let range = receipt.range
                try ScopedDiagnostics.projectHistory(source: databaseURL, destination: target,
                    range: range, cancellation: cancellation, receipt: &receipt)
                database = try inspectSnapshot(target, cancellation: cancellation)
                scopedReceipt = receipt
            } else {
                database = try snapshot(databaseURL, to: target, cancellation: cancellation) { stage in
                    journal.update("database")
                    report(stage)
                }
                // Read checkpoint identity from the standalone copy, never the live file.
                checkpoint = DeviceIdentityEvidence.checkpoint(at: target)
                try requireNoSQLiteSidecars(target, phase: "checkpoint inspection")
            }
            try checkCancellation()
            if fullBackup {
                // This single check is on the completed private SQLite copy,
                // before a new backup manifest or portable preparation can
                // be published. Diagnostic projections and export readback
                // deliberately do not add another whole-database scan.
                journal.update("verifyingDatabaseIntegrity", force: true)
                try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(target, cancellation: cancellation)
                try checkCancellation()
            }
            try record("history.sqlite")
            // Record live database files by stat() only. They are never opened:
            // closing any extra descriptor on a live SQLite file in this process
            // can release the app connections' POSIX locks, and WAL/SHM change
            // between reads. The online snapshot is the coherent copy.
            for suffix in ["", "-wal", "-shm"] {
                let url = URL(fileURLWithPath: databaseURL.path + suffix)
                if fm.fileExists(atPath: url.path) {
                    files.append(observedRecord(url, relativePath: "source-inventory/" + url.lastPathComponent))
                } else { missing.append(url.lastPathComponent) }
            }
        } else { missing.append(databaseURL.lastPathComponent) }
        let metricsDatabaseURL = support.appendingPathComponent(BandMetricsStorage.filename)
        let metricsDatabaseExists = fm.fileExists(atPath: metricsDatabaseURL.path)
        if metricsDatabaseExists {
            for suffix in ["", "-wal", "-shm"] {
                let url = URL(fileURLWithPath: metricsDatabaseURL.path + suffix)
                if fm.fileExists(atPath: url.path) {
                    files.append(observedRecord(url, relativePath: "source-inventory/" + url.lastPathComponent))
                } else { missing.append(url.lastPathComponent) }
            }
            if !fullBackup && !anonymizedExport && diagnosticScope == nil {
                try copySQLiteOnlineBackup(metricsDatabaseURL, to: folder.appendingPathComponent("band-metrics.sqlite"),
                                           cancellation: cancellation) { _ in }
                try record("band-metrics.sqlite")
            }
        } else {
            missing.append(metricsDatabaseURL.lastPathComponent)
        }
        journal.update("collectingFiles", force: true)
        report(.collectingFiles)
        try checkCancellation()
        if var receipt = scopedReceipt {
            let range = receipt.range
            try ScopedDiagnostics.countOmissions(support: support, documents: documents,
                cancellation: cancellation, receipt: &receipt)
            if try ScopedDiagnostics.writeLogs(documents: documents,
                to: folder.appendingPathComponent("ble-diagnostics.log"), range: range,
                cancellation: cancellation, receipt: &receipt) {
                try record("ble-diagnostics.log")
            } else { missing.append("ble-diagnostics.log") }
            scopedReceipt = receipt
        } else {
            let legacy = support.appendingPathComponent("strap-history-v18.json")
            if fm.fileExists(atPath: legacy.path) {
                try fm.copyItem(at: legacy, to: folder.appendingPathComponent(legacy.lastPathComponent))
                try record(legacy.lastPathComponent)
            } else { missing.append(legacy.lastPathComponent) }
            let captures = documents.appendingPathComponent("captures", isDirectory: true)
            let resolvedCaptures = captures.resolvingSymlinksInPath().path
            let capturesPrefix = resolvedCaptures.hasSuffix("/") ? resolvedCaptures : resolvedCaptures + "/"
            if let entries = fm.enumerator(at: captures, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
                for case let url as URL in entries {
                    try checkCancellation()
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true,
                          ["bin", "json", "raw", "jsonl", CaptureRecord.fileExtension].contains(url.pathExtension.lowercased()) else { continue }
                    let resolvedURL = url.resolvingSymlinksInPath().path
                    guard resolvedURL.hasPrefix(capturesPrefix) else { continue }
                    let relative = "captures/" + String(resolvedURL.dropFirst(capturesPrefix.count))
                    let target = folder.appendingPathComponent(relative)
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.copyItem(at: url, to: target)
                    try record(relative)
                }
            }
            let gps = support.appendingPathComponent("Strap/gps-runs-v2.json")
            if fm.fileExists(atPath: gps.path) {
                try fm.createDirectory(at: folder.appendingPathComponent("Strap"), withIntermediateDirectories: true)
                try fm.copyItem(at: gps, to: folder.appendingPathComponent("Strap/gps-runs-v2.json"))
                try record("Strap/gps-runs-v2.json")
            }
            // Evidence is diagnostics-only, excluded from restorable backups.
            if !fullBackup {
                let shadow = WorkoutCalorieShadowCapture.directory(support: support)
                if let entries = try? fm.contentsOfDirectory(at: shadow, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) {
                    for url in entries where url.pathExtension == "json" && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
                        try checkCancellation()
                        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                        guard values.isRegularFile == true, values.isSymbolicLink != true,
                              let size = values.fileSize, size <= 32_000_000 else { continue }
                        let relative = "calorie-shadow/" + url.lastPathComponent
                        let target = folder.appendingPathComponent(relative)
                        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fm.copyItem(at: url, to: target)
                        try record(relative)
                    }
                }
            }
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            if fullBackup { try fullBackupVaultEntries(in: support, checkCancellation: checkCancellation) }
            if fm.fileExists(atPath: vault.path) {
                try fm.copyItem(at: vault, to: folder.appendingPathComponent("sleep-recovery", isDirectory: true))
                if fullBackup {
                    // Inventory the actual private copy, not a second enumeration
                    // of the mutable source that could omit a copied entry.
                    for url in try fullBackupVaultEntries(in: folder, checkCancellation: checkCancellation) {
                        try record("sleep-recovery/" + url.lastPathComponent)
                    }
                } else {
                    for url in try fm.contentsOfDirectory(at: vault, includingPropertiesForKeys: nil) where url.pathExtension == "json" {
                        try record("sleep-recovery/" + url.lastPathComponent)
                    }
                }
            }
        }
        if !fullBackup {
            // Explicit Full history also includes the complete currently
            // retained log files (not an unrestricted log history promise).
            if diagnosticScope == nil {
                try BLEDiagnosticLog.shared.withStableExportFiles(documents: documents) { urls in
                    for url in urls where fm.fileExists(atPath: url.path) {
                        try checkCancellation()
                        let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else {
                            throw Failure(message: "Unsupported BLE log file.")
                        }
                        let relative = url.lastPathComponent
                        try fm.copyItem(at: url, to: folder.appendingPathComponent(relative))
                        try record(relative)
                    }
                }
            }
            let resolvedSummary = skipSummary.map { existing in
                let anonymous = anonymizedExport || existing.anonymized
                // The final serialization boundary must honor anonymization
                // even if a caller supplied an ordinary display-name context.
                return SkipAndAvailabilitySummary(
                    generatedAt: existing.generatedAt,
                    anonymized: anonymous,
                    bandMetricsDatabasePresent: metricsDatabaseExists,
                    incompleteHistory: existing.incompleteHistory,
                    incompleteHistoryReason: existing.incompleteHistoryReason,
                    missingRawIMUStage: existing.missingRawIMUStage,
                    totalDataNotifications: existing.totalDataNotifications,
                    totalDataReassemblyDrops: existing.totalDataReassemblyDrops,
                    rejectedByReason: existing.rejectedByReason,
                    unavailableReasons: existing.unavailableReasons,
                    firmwareRevision: existing.firmwareRevision, hardwareRevision: existing.hardwareRevision,
                    model: diagnosticModelLabel(modelNumber: existing.hardwareModelNumber,
                        bandName: existing.model, preferredBandName: nil, anonymized: anonymous),
                    hardwareModelNumber: existing.hardwareModelNumber
                )
            } ?? SkipAndAvailabilitySummary(
                generatedAt: Date(),
                anonymized: anonymizedExport,
                bandMetricsDatabasePresent: metricsDatabaseExists,
                incompleteHistory: false,
                incompleteHistoryReason: nil,
                missingRawIMUStage: nil,
                totalDataNotifications: 0,
                totalDataReassemblyDrops: 0,
                rejectedByReason: [:],
                unavailableReasons: [:]
            )
            let summaryEncoder = JSONEncoder()
            summaryEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            summaryEncoder.dateEncodingStrategy = .iso8601
            try summaryEncoder.encode(resolvedSummary)
                .write(to: folder.appendingPathComponent("diagnostics-context.json"), options: .atomic)
            try record("diagnostics-context.json")
        }
        journal.update("manifest", files: files.count, force: true)
        try checkCancellation()
        // Optional identity evidence for the upgrade verifier. Contains only a
        // salted SHA-256 of the paired-band identifier, never the raw value.
        let deviceIdentity = DeviceIdentityEvidence.make(
            identifier: preferenceEvidence.identifier,
            checkpoint: checkpoint)
        let inventoryRecords = preferenceEvidence.records
        try checkCancellation()
        if fullBackup {
            let copiedDatabase = folder.appendingPathComponent("history.sqlite")
            let copied = fm.fileExists(atPath: copiedDatabase.path)
                ? try HistoryDatabase(url: copiedDatabase, readOnly: true) : nil
            if let copied {
                let issues = try copied.backupCaptureMetadataIssueSummary()
                if issues.rejected > 0 { throw BackupCaptureVerification.Failure(reason: .metadataRejected) }
                if issues.retryable > 0 { throw BackupCaptureVerification.Failure(reason: .metadataPending) }
            }
            let registry = CaptureSourceRegistry.snapshot(defaults: defaults)
            if let backupCaptureVerification {
                try backupCaptureVerification.verifyCopiedFiles(files, database: copied,
                    registry: registry, checkCancellation: checkCancellation)
            } else {
                try BackupCaptureVerification.verifyKnownCopiedFiles(files,
                    database: copied, registry: registry, checkCancellation: checkCancellation)
            }
        }
        if fullBackup {
            let copiedDatabase = folder.appendingPathComponent("history.sqlite")
            if fm.fileExists(atPath: copiedDatabase.path) {
                try requireNoSQLiteSidecars(copiedDatabase, phase: "capture metadata verification")
            }
        }
        let backupProvenanceNote: String
        if fullBackup {
            backupProvenanceNote = backupCaptureVerification == nil
                ? " Automatic or offline snapshots do not verify the live runtime capture fence."
                : " Manual backup verification compared required runtime capture ownership and checkpoints to the copied archive."
        } else {
            backupProvenanceNote = ""
        }
        let manifest = Manifest(formatVersion: 1, purpose: fullBackup ? "strap-backup" : "diagnostics", createdAt: Date(),
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "unknown", build: BuildInfo.revision,
            algorithmVersion: SleepSession.algorithmVersion, database: database,
            files: files.sorted { $0.path < $1.path }, persistedRecords: inventoryRecords, missing: missing,
            note: diagnosticScope != nil ? "Time-scoped diagnostic projection; not restorable. Scope and omissions are recorded in scopedDiagnostic. Raw evidence may contain identifying information." : "Versioned persisted-record snapshot; health data is private. Live SQLite source files are recorded by size only and are never opened or hashed; they are observations, not a cross-file snapshot. history.sqlite is a consistent committed snapshot. No authentication data is included. Restore merges missing raw seconds and missing storage keys; existing values and manual corrections take precedence. Derived caches remain evidence and may be recomputed. Unattributed legacy capture files and older files without verified checkpoints are preserved as evidence, not newly certified for source-associated revision replay." + backupProvenanceNote,
            deviceIdentity: deviceIdentity, scopedDiagnostic: scopedReceipt,
            diagnosticBuild: fullBackup ? nil : QuickDiagnosticReport.BuildEvidence.capture(algorithmVersion: SleepSession.algorithmVersion))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
        // Automatic backups store the staged tree incrementally instead of zipping it.
        if let packager {
            try checkCancellation()
            journal.update("packaging", files: 0, force: true)
            report(.packaging)
            try requireFullBackupVaultInventory()
            let published = try packager(folder, manifest)
            outcome = "completed"
            return published
        }
        let destination = destinationDirectory.appendingPathComponent(folder.lastPathComponent + ".zip")
        let partial = destination.appendingPathExtension("partial")
        let packagedFiles = manifest.files.filter { !$0.path.hasPrefix("source-inventory/") }
        let manifestRecord = try fileRecord(folder.appendingPathComponent("manifest.json"),
                                            relativePath: "manifest.json", cancellation: cancellation)
        if fullBackup {
            // Use the same path admission contract as restore. A successful
            // checksum read-back alone cannot make an unsafe path restorable.
            // Do not rename, omit silently, or delete a retained source file.
            guard packagedFiles.allSatisfy({ StrapBackup.allowedPath($0.path) }) else {
                throw Failure(message: "Manual backup contains a file path the strict restorer cannot accept; no backup published. Original files are unchanged.")
            }
            try StrapBackup.validateManualZIPEntries((packagedFiles + [manifestRecord]).map { UInt64($0.bytes) })
        }
        do {
            try checkCancellation()
            journal.update("packaging", files: 0, force: true)
            report(.packaging)
            try requireFullBackupVaultInventory()
            // Write only the manifest entries to an unpublished sibling. Never
            // expose a final ZIP merely because writing the last entry succeeded.
            do {
                let archive = try Archive(url: partial, accessMode: .create)
                var packaged = 0
                for file in packagedFiles + [manifestRecord] {
                    try checkCancellation()
                    try autoreleasepool {
                        try archive.addEntry(with: file.path, relativeTo: folder, compressionMethod: .deflate,
                                             progress: cancellation)
                    }
                    packaged += 1
                    journal.update("packaging", files: packaged)
                }
            }
            try verifyPackagedArchive(partial, expected: packagedFiles + [manifestRecord], cancellation: cancellation)
            try checkCancellation()
            try requireFullBackupVaultInventory()
            // Same directory, unique UUID, no overwrite of any previous backup.
            try fm.moveItem(at: partial, to: destination)
            outcome = "completed"
            return destination
        } catch { try? fm.removeItem(at: partial); throw error }
    }

    /// Stream verification of the newly written ZIP; all declared byte counts
    /// and SHA-256 digests must match before the final filename is published.
    static func verifyPackagedArchive(_ url: URL, expected: [FileRecord],
                                      cancellation: Progress? = nil) throws {
        let archive = try Archive(url: url, accessMode: .read)
        var remaining: [String: FileRecord] = [:]
        for item in expected {
            guard item.bytes >= 0, remaining.updateValue(item, forKey: item.path) == nil else {
                throw Failure(message: "Duplicate expected diagnostic archive entry.")
            }
        }
        for entry in archive {
            if cancellation?.isCancelled == true { throw CancellationError() }
            guard entry.type == .file, let item = remaining.removeValue(forKey: entry.path),
                  UInt64(entry.uncompressedSize) == UInt64(item.bytes) else {
                throw Failure(message: "Archive entries do not match the export manifest.")
            }
            var hash = SHA256()
            var bytes = 0
            _ = try archive.extract(entry) { chunk in
                if cancellation?.isCancelled == true { throw CancellationError() }
                guard chunk.count <= item.bytes - bytes else {
                    throw Failure(message: "Archive entry exceeds the recorded size.")
                }
                bytes += chunk.count
                hash.update(data: chunk)
            }
            let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
            guard bytes == item.bytes, digest == item.sha256 else {
                throw Failure(message: "Archive read-back digest does not match the export manifest.")
            }
        }
        guard remaining.isEmpty else { throw Failure(message: "Archive is missing expected files.") }
    }

    /// Placeholder digest for live files that are deliberately not read. Restore
    /// and the upgrade verifier skip `source-inventory/` entries.
    static let unreadLiveFileDigest = "not-read:live-sqlite-file"

    /// Size-only observation of a live SQLite file; performs no open or read.
    static func observedRecord(_ url: URL, relativePath: String) -> FileRecord {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return FileRecord(path: relativePath, bytes: size, sha256: unreadLiveFileDigest)
    }

    /// Streams the allowlisted preferences into `url` as an XML property list.
    /// SQLite-held metrics payloads replace their legacy defaults keys (same
    /// rule as before) and are copied with incremental blob reads.
    static func writePreferenceSnapshot(source: PreferenceSource, support: URL, to url: URL,
                                        defaults: UserDefaults,
                                        checkCancellation: () throws -> Void) throws -> (identifier: String?, records: [RecordInventory]) {
        try BandMetricsStorage.withRawPreferenceSnapshot(support: support) {
            (stored: BandMetricsStorage.RawPreferenceSnapshot?) throws -> (identifier: String?, records: [RecordInventory]) in
            let storedKeys = Set(stored?.keys ?? [])
            var keys = Set(source.keys)
            if stored != nil { keys.subtract(BandMetricsStorage.legacyKeys) }
            keys.formUnion(storedKeys)
            let writer = try StreamingPreferencePlistWriter(url: url)
            var finished = false
            defer { if !finished { writer.abandon() } }
            var records: [RecordInventory] = []
            for key in keys.sorted() where permittedKey(key) {
                try checkCancellation()
                try autoreleasepool {
                    if let stored, storedKeys.contains(key) {
                        let size = stored.byteCount(of: key) ?? 0
                        try writer.beginData(key: key)
                        try stored.forEachChunk(of: key) { piece in
                            try checkCancellation()
                            try writer.append(piece)
                        }
                        try writer.endData()
                        if size > maximumInventoryJSONBytes {
                            records.append(deferredInventory(key: key))
                        } else {
                            let bytes = try stored.data(of: key)
                            records += inventory([key: bytes])
                        }
                    } else if let value = try source.load(key) {
                        try writer.write(key: key, value: value)
                        records += inventory([key: value])
                    }
                }
            }
            try writer.finish()
            finished = true
            // An anonymized export carries no paired-band identity evidence, and
            // must not fall back to reading it from defaults either.
            if source.excluded.contains(DeviceIdentityEvidence.preferredBandIDKey) { return (nil, records) }
            let preferred = try source.load(DeviceIdentityEvidence.preferredBandIDKey)
            let identifier = DeviceIdentityEvidence.preferredBandID(
                preferences: preferred.map { [DeviceIdentityEvidence.preferredBandIDKey: $0] } ?? [:],
                defaults: defaults)
            return (identifier, records)
        }
    }

    /// A short metadata-only read of the current committed SQLite page view.
    /// Unlike a main-file stat (or main+WAL size), page_count includes committed
    /// growth in WAL and does not count obsolete WAL frames. Never open the
    /// live SQLite file through FileHandle or enumerate sensor rows.
    /// The writer may advance after this observation; the real backup's own
    /// pinned read transaction and storage guards are still authoritative.
    static func estimatedSQLiteSnapshotBytes(_ source: URL) -> UInt64? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            return 0 // genuinely absent database, not an unreadable one
        } catch { return nil }

        var input: OpaquePointer?
        guard sqlite3_open_v2(source.path, &input, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(input)
            return nil
        }
        defer { sqlite3_close(input) }
        // Do not hold a foreground history writer up to collect an estimate.
        guard sqlite3_busy_timeout(input, 250) == SQLITE_OK,
              sqlite3_exec(input, "BEGIN", nil, nil, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_exec(input, "ROLLBACK", nil, nil, nil) }
        func scalar(_ sql: String) -> UInt64? {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(input, sql, -1, &statement, nil) == SQLITE_OK else {
                sqlite3_finalize(statement)
                return nil
            }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW,
                  sqlite3_column_type(statement, 0) == SQLITE_INTEGER,
                  let value = UInt64(exactly: sqlite3_column_int64(statement, 0)),
                  sqlite3_step(statement) == SQLITE_DONE else { return nil }
            return value
        }
        guard let pages = scalar("PRAGMA main.page_count"),
              let pageSize = scalar("PRAGMA main.page_size"),
              (512...65_536).contains(pageSize), pageSize.nonzeroBitCount == 1 else { return nil }
        let (bytes, overflow) = pages.multipliedReportingOverflow(by: pageSize)
        return overflow ? nil : bytes
    }

    private static func copySQLiteOnlineBackup(_ source: URL, to destination: URL, cancellation: Progress? = nil,
                                               report: (Stage) -> Void = { _ in }) throws {
        var input: OpaquePointer?, output: OpaquePointer?
        guard sqlite3_open_v2(source.path, &input, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(input); throw Failure(message: "Cannot read retained SQLite history; original files preserved.")
        }
        defer { sqlite3_close(input) }
        sqlite3_busy_timeout(input, 5000)
        // Pin one WAL read snapshot for the whole copy. Writers keep committing
        // to the WAL meanwhile, yet the backup neither restarts nor mixes pages
        // from different commits. The deferred ROLLBACK below runs before close.
        guard sqlite3_exec(input, "BEGIN; SELECT COUNT(*) FROM sqlite_master;", nil, nil, nil) == SQLITE_OK else {
            throw Failure(message: "History is busy; retry diagnostics after sync finishes.")
        }
        defer { sqlite3_exec(input, "ROLLBACK", nil, nil, nil) }
        guard sqlite3_open_v2(destination.path, &output, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            sqlite3_close(output); throw Failure(message: "Cannot create diagnostic snapshot.")
        }
        defer { if let output { sqlite3_close(output) } }
        guard let backup = sqlite3_backup_init(output, "main", input, "main") else {
            throw Failure(message: "Cannot initialize read-only history snapshot.")
        }
        var status = SQLITE_OK
        var bestRemaining = Int32.max
        var lastReportedRemaining = Int32.max
        var lastProgress = ProcessInfo.processInfo.systemUptime
        while status == SQLITE_OK || status == SQLITE_BUSY || status == SQLITE_LOCKED {
            if cancellation?.isCancelled == true { break }
            status = sqlite3_backup_step(backup, 512)
            let remaining = sqlite3_backup_remaining(backup)
            let total = sqlite3_backup_pagecount(backup)
            if total > 0 && remaining < bestRemaining {
                bestRemaining = remaining
                lastProgress = ProcessInfo.processInfo.systemUptime
                if remaining == 0 || lastReportedRemaining - remaining >= max(1, total / 100) {
                    report(.database(copied: total - remaining, total: total))
                    lastReportedRemaining = remaining
                }
            }
            if ProcessInfo.processInfo.systemUptime - lastProgress > 10 { break }
            if status == SQLITE_BUSY || status == SQLITE_LOCKED { Thread.sleep(forTimeInterval: 0.05) }
        }
        let finished = sqlite3_backup_finish(backup)
        if cancellation?.isCancelled == true { throw CancellationError() }
        guard status == SQLITE_DONE, finished == SQLITE_OK else {
            throw Failure(message: "History changed or is busy; retry diagnostics after sync finishes.")
        }
        // The copied page-one header can retain the source's persistent WAL
        // mode, even though the destination originally opened in DELETE mode.
        // Close the backup connection first; normalize through a fresh private
        // destination connection before any read-only inspection or hashing.
        guard sqlite3_close(output) == SQLITE_OK else {
            throw Failure(message: "Cannot close copied SQLite snapshot; original history is unchanged.")
        }
        output = nil
        if cancellation?.isCancelled == true { throw CancellationError() }
        try finalizePrivateSQLiteSnapshot(destination)
    }

    /// Only for an owned, unpublished SQLite copy, never the live archive.
    /// Let SQLite checkpoint/normalize its own transaction files. An OK
    /// statement result alone is not proof that journal_mode actually changed.
    static func finalizePrivateSQLiteSnapshot(_ destination: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(destination.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            throw Failure(message: "Cannot reopen copied SQLite snapshot for standalone verification.")
        }
        defer { if let handle { sqlite3_close(handle) } }
        guard sqlite3_busy_timeout(handle, 1000) == SQLITE_OK else {
            throw Failure(message: "Cannot configure copied SQLite snapshot for standalone verification.")
        }
        try normalizeOwnedSQLiteSnapshotConnection(handle)
        guard sqlite3_close(handle) == SQLITE_OK else {
            throw Failure(message: "Cannot close normalized SQLite snapshot; no backup was published.")
        }
        handle = nil
        // Read the persistent header only after all connections to this
        // private copy have closed. Never open a live database with FileHandle.
        let file = try FileHandle(forReadingFrom: destination)
        defer { try? file.close() }
        let header = Array(try file.read(upToCount: 20) ?? Data())
        guard header.count == 20, header.prefix(16).elementsEqual("SQLite format 3\0".utf8),
              header[18] == 1, header[19] == 1 else {
            throw Failure(message: "Copied SQLite snapshot did not persist standalone journal mode; no backup was published.")
        }
        try requireNoSQLiteSidecars(destination, phase: "normalization")
    }

    /// This is only the private, writable standalone-copy connection. Some
    /// SQLite VFS configurations persist WAL/SHM even when journal_mode changes
    /// to DELETE. Give SQLite explicit permission to clean its own files.
    static func normalizeOwnedSQLiteSnapshotConnection(_ handle: OpaquePointer?) throws {
        var persistWAL: Int32 = 0
        let control = sqlite3_file_control(handle, "main", SQLITE_FCNTL_PERSIST_WAL, &persistWAL)
        guard control == SQLITE_OK || control == SQLITE_NOTFOUND else {
            throw Failure(message: "Cannot configure copied SQLite transaction-file cleanup.")
        }
        if control == SQLITE_OK {
            var actual: Int32 = -1
            guard sqlite3_file_control(handle, "main", SQLITE_FCNTL_PERSIST_WAL, &actual) == SQLITE_OK,
                  actual == 0 else {
                throw Failure(message: "Copied SQLite transaction-file cleanup was not verified.")
            }
        }
        // Unsupported file_control is allowed only with the outer checked
        // close, persistent header and actual absence of all sidecars.
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA journal_mode=DELETE", -1, &statement, nil) == SQLITE_OK else {
            sqlite3_finalize(statement)
            throw Failure(message: "Cannot prepare copied SQLite journal-mode normalization.")
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let raw = sqlite3_column_text(statement, 0) else {
            throw Failure(message: "Cannot normalize copied SQLite journal mode; original history is unchanged.")
        }
        let mode = String(cString: raw).lowercased()
        guard mode == "delete", sqlite3_step(statement) == SQLITE_DONE else {
            throw Failure(message: mode == "wal"
                ? "Copied SQLite snapshot still requires WAL; no backup was published."
                : "Copied SQLite journal mode was not verified as DELETE; no backup was published.")
        }
    }

    /// These callers own the staged file. Do not remove or ignore an unexplained
    /// sidecar: it may contain data. SQLite itself owns transaction cleanup.
    private static func requireNoSQLiteSidecars(_ destination: URL, phase: String) throws {
        for suffix in ["-wal", "-shm", "-journal"] {
            do {
                _ = try FileManager.default.attributesOfItem(atPath: destination.path + suffix)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                continue
            } catch {
                throw Failure(message: "Cannot verify copied SQLite sidecars after " + phase + "; no backup was published.")
            }
            throw Failure(message: "Copied SQLite snapshot has an unexpected transaction sidecar after " + phase + "; no backup was published.")
        }
    }

    static func snapshot(_ source: URL, to destination: URL, cancellation: Progress? = nil,
                         report: (Stage) -> Void = { _ in }) throws -> DatabaseRecord {
        try copySQLiteOnlineBackup(source, to: destination, cancellation: cancellation, report: report)
        let record = try inspectSnapshot(destination, cancellation: cancellation)
        try requireNoSQLiteSidecars(destination, phase: "schema inspection")
        return record
    }

    static func inspectSnapshot(_ destination: URL, cancellation: Progress? = nil) throws -> DatabaseRecord {
        var output: OpaquePointer?
        guard sqlite3_open_v2(destination.path, &output, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(output); throw Failure(message: "Cannot inspect portable diagnostic snapshot.")
        }
        defer { sqlite3_close(output) }
        if let cancellation {
            sqlite3_progress_handler(output, 4096, { context in
                guard let context else { return 0 }
                return Unmanaged<Progress>.fromOpaque(context).takeUnretainedValue().isCancelled ? 1 : 0
            }, Unmanaged.passUnretained(cancellation).toOpaque())
        }
        defer { sqlite3_progress_handler(output, 0, nil, nil) }
        func query(_ sql: String) throws -> [[String?]] {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(output, sql, -1, &statement, nil) == SQLITE_OK else {
                throw Failure(message: "Cannot inspect history schema.")
            }
            defer { sqlite3_finalize(statement) }
            var rows: [[String?]] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { return rows }
                if result == SQLITE_INTERRUPT, cancellation?.isCancelled == true { throw CancellationError() }
                guard result == SQLITE_ROW else { throw Failure(message: "Cannot inspect history rows.") }
                rows.append((0..<sqlite3_column_count(statement)).map { column in
                    sqlite3_column_text(statement, column).map { String(cString: $0) }
                })
            }
        }
        let schema = try query("SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY name").compactMap { $0[0] }
        // Separate COUNT from the bound lookups so SQLite can use the integer
        // B-tree endpoints rather than aggregating across every payload row.
        func bounds(_ table: String) throws -> [String?] {
            if cancellation?.isCancelled == true { throw CancellationError() }
            return try query("""
                SELECT (SELECT COUNT(*) FROM \(table)),
                    (SELECT MIN(unix) FROM \(table)),
                    (SELECT MAX(unix) FROM \(table))
                """)[0]
        }
        let history = try bounds("history_sample")
        let hasRR = !(try query("SELECT name FROM sqlite_master WHERE type='table' AND name='live_rr_record'")).isEmpty
        let rr = hasRR ? try bounds("live_rr_record") : [nil, nil, nil]
        return DatabaseRecord(schema: schema, rows: Int64(history[0] ?? "0") ?? 0,
            oldestUnix: history[1].flatMap(Int64.init), latestUnix: history[2].flatMap(Int64.init),
            liveRRRecords: rr[0].flatMap(Int64.init), liveRROldestUnix: rr[1].flatMap(Int64.init),
            liveRRLatestUnix: rr[2].flatMap(Int64.init))
    }
}

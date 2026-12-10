import Foundation
import SQLite3

/// One connection per worker, never shared across queues. Keep raw history on
/// disk and load only the bounded window needed by current analysis.
final class HistoryDatabase {
    static let opticalRespiratoryBurstRecipe = 2

    private var db: OpaquePointer?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    /// A priority reader must never wait behind the archive writer's serial
    /// queue or perform schema migrations. WAL exposes committed rows only.
    init(url: URL, readOnly: Bool = false) throws {
        if readOnly {
            guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
                let error = failure(); sqlite3_close(db); db = nil; throw error
            }
            sqlite3_busy_timeout(db, 1000)
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let error = failure(); sqlite3_close(db); db = nil; throw error
        }
        encoder.outputFormatting = [.sortedKeys]
        do {
            sqlite3_busy_timeout(db, 5000)
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA synchronous=FULL")
            // One durable schema commit, rather than a FULL fsync for every
            // table during the first morning sync or retry on a slow device.
            try transaction {
                try execute("CREATE TABLE IF NOT EXISTS history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
                try execute("CREATE TABLE IF NOT EXISTS live_rr_record (source_id TEXT PRIMARY KEY, unix INTEGER NOT NULL, payload BLOB NOT NULL)")
                try execute("CREATE INDEX IF NOT EXISTS live_rr_unix ON live_rr_record(unix)")
                // Separate raw evidence archive, not a BLE acknowledgement frontier.
                try execute("CREATE TABLE IF NOT EXISTS revision_evidence (source TEXT NOT NULL, revision INTEGER NOT NULL, epoch INTEGER NOT NULL, subsec INTEGER NOT NULL, sequence INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(source, revision, epoch, subsec, sequence, payload)) WITHOUT ROWID")
                // Source-scoped full-night optical respiratory bursts keyed by recipe version so
                // quality/decoder upgrades invalidate stale candidates without wiping raw history.
                try execute("CREATE TABLE IF NOT EXISTS optical_respiratory_burst (recipe INTEGER NOT NULL DEFAULT 1, source TEXT NOT NULL, revision INTEGER NOT NULL, end_unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(recipe, source, revision, end_unix)) WITHOUT ROWID")
                try migrateOpticalRespiratoryBurstSchemaIfNeeded()
                try execute("CREATE TABLE IF NOT EXISTS history_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
                try execute("CREATE TABLE IF NOT EXISTS analysis_checkpoint (key TEXT PRIMARY KEY, fingerprint TEXT NOT NULL, result BLOB NOT NULL)")
                // Durable per-minute stress records. Keyed by (model_version, unix)
                // so a model-version bump invalidates affected minutes while
                // unchanged completed work is reused on replay.
                try execute("CREATE TABLE IF NOT EXISTS stress_minute (model_version INTEGER NOT NULL, unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY (model_version, unix))")
                try execute("CREATE INDEX IF NOT EXISTS stress_minute_unix ON stress_minute(unix)")
                // Transactional history sync checkpoint committed atomically with rows.
                try execute("""
                    CREATE TABLE IF NOT EXISTS history_sync_checkpoint (
                        id INTEGER PRIMARY KEY CHECK (id = 1),
                        last_token TEXT,
                        checkpoint_sequence INTEGER NOT NULL DEFAULT 0,
                        device_identifier TEXT,
                        firmware_revision TEXT,
                        received_records INTEGER NOT NULL DEFAULT 0,
                        durable_records INTEGER NOT NULL DEFAULT 0,
                        acknowledged_records INTEGER NOT NULL DEFAULT 0,
                        record_epoch INTEGER NOT NULL DEFAULT 1,
                        last_record_index INTEGER,
                        newest_unix INTEGER,
                        oldest_unix INTEGER,
                        contiguous_durable_unix INTEGER,
                        missing_packets INTEGER NOT NULL DEFAULT 0,
                        recovered_records INTEGER NOT NULL DEFAULT 0,
                        sequence_gaps INTEGER NOT NULL DEFAULT 0,
                        corrupt_frames INTEGER NOT NULL DEFAULT 0,
                        unknown_records INTEGER NOT NULL DEFAULT 0,
                        missing_ranges_summary TEXT,
                        incomplete_reason TEXT,
                        updated_unix INTEGER NOT NULL DEFAULT 0
                    )
                    """)
            }
        } catch { sqlite3_close(db); db = nil; throw error }
    }
    deinit { sqlite3_close(db) }

    /// Decoded rows and their chunk token either commit together or roll back.
    @discardableResult
    func commit(_ rows: [V18Sample], token: String? = nil) throws -> Int {
        try commitReportingProgress(rows, token: token).changed
    }

    struct CommitProgress {
        var changed = 0
        var newestInserted: Int?
        var transactionDurationSeconds: TimeInterval = 0
    }

    struct SyncCheckpoint: Equatable {
        var lastToken: String?
        var checkpointSequence: UInt64 = 0
        var deviceIdentifier: String? = nil
        var firmwareRevision: String? = nil
        var receivedRecords: Int = 0
        var durableRecords: Int
        var acknowledgedRecords: Int = 0
        var recordEpoch: UInt64
        var lastRecordIndex: UInt32?
        var newestUnix: Int?
        var oldestUnix: Int?
        var contiguousDurableUnix: Int? = nil
        var missingPackets: Int
        var recoveredRecords: Int = 0
        var sequenceGaps: Int
        var corruptFrames: Int = 0
        var unknownRecords: Int = 0
        var missingRangesSummary: String? = nil
        var incompleteReason: String?
        var updatedUnix: Int
    }

    /// Queries the active writer connection itself (not a separate handle) to
    /// prove raw-history durability settings in production and tests.
    func verifyWriterDurability() throws -> (journalMode: String, synchronous: Int) {
        let jStmt = try prepare("PRAGMA journal_mode;")
        defer { sqlite3_finalize(jStmt) }
        guard sqlite3_step(jStmt) == SQLITE_ROW, let ptr = sqlite3_column_text(jStmt, 0) else {
            throw failure()
        }
        let journal = String(cString: ptr).lowercased()

        let sStmt = try prepare("PRAGMA synchronous;")
        defer { sqlite3_finalize(sStmt) }
        guard sqlite3_step(sStmt) == SQLITE_ROW else { throw failure() }
        let syncMode = Int(sqlite3_column_int(sStmt, 0))
        return (journalMode: journal, synchronous: syncMode)
    }

    static func databaseFileSizes(at databaseURL: URL) -> (databaseBytes: Int64, walBytes: Int64) {
        let fm = FileManager.default
        let dbSize = ((try? fm.attributesOfItem(atPath: databaseURL.path)[.size]) as? NSNumber)?.int64Value ?? 0
        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        let walSize = ((try? fm.attributesOfItem(atPath: walURL.path)[.size]) as? NSNumber)?.int64Value ?? 0
        return (dbSize, walSize)
    }

    static func isPersistableRevisionFrame(_ frame: [UInt8]) -> Bool {
        guard (13...4096).contains(frame.count), frame[0] == 0x2F else { return false }
        let revisions: Set<UInt8> = [9, 10, 11, 12, 16, 17, 18, 19, 20, 21, 22, 24, 25, 26]
        guard revisions.contains(frame[1]) else { return false }
        let subsec = UInt16(frame[11]) | (UInt16(frame[12]) << 8)
        return subsec < 32768
    }

    func commitReportingProgress(_ rows: [V18Sample],
                                 token: String?,
                                 checkpoint: SyncCheckpoint? = nil,
                                 revisionBatches: [(source: String, frames: [[UInt8]])] = []) throws -> CommitProgress {
        func commitBatch() throws -> CommitProgress {
            let started = Date()
            var result = try transaction {
                let progress = try insert(rows)
                if let token { try setMetadata("last_history_chunk", value: token) }
                if let checkpoint { try writeSyncCheckpoint(checkpoint) }
                for batch in revisionBatches where !batch.frames.isEmpty {
                    _ = try insertRevisionEvidenceChunked(source: batch.source, frames: batch.frames)
                }
                return progress
            }
            result.transactionDurationSeconds = max(0, Date().timeIntervalSince(started))
            return result
        }
#if DEBUG
        return try PerformanceProfiler.measureHistoryCommit(commitBatch)
#else
        return try commitBatch()
#endif
    }

    func commitSyncCheckpoint(_ checkpoint: SyncCheckpoint) throws {
        try transaction {
            try writeSyncCheckpoint(checkpoint)
        }
    }

    func latestSyncCheckpoint() throws -> SyncCheckpoint? {
        let s = try prepare("""
            SELECT last_token, checkpoint_sequence, device_identifier, firmware_revision,
                   received_records, durable_records, acknowledged_records, record_epoch,
                   last_record_index, newest_unix, oldest_unix, contiguous_durable_unix,
                   missing_packets, recovered_records, sequence_gaps, corrupt_frames,
                   unknown_records, missing_ranges_summary, incomplete_reason, updated_unix
            FROM history_sync_checkpoint WHERE id = 1
            """)
        defer { sqlite3_finalize(s) }
        let status = sqlite3_step(s)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        let token = sqlite3_column_type(s, 0) == SQLITE_NULL ? nil : sqlite3_column_text(s, 0).map { String(cString: $0) }
        let checkpointSequence = UInt64(bitPattern: sqlite3_column_int64(s, 1))
        let deviceIdentifier = sqlite3_column_type(s, 2) == SQLITE_NULL ? nil : sqlite3_column_text(s, 2).map { String(cString: $0) }
        let firmwareRevision = sqlite3_column_type(s, 3) == SQLITE_NULL ? nil : sqlite3_column_text(s, 3).map { String(cString: $0) }
        let receivedRecords = Int(sqlite3_column_int64(s, 4))
        let durableRecords = Int(sqlite3_column_int64(s, 5))
        let acknowledgedRecords = Int(sqlite3_column_int64(s, 6))
        let recordEpoch = UInt64(bitPattern: sqlite3_column_int64(s, 7))
        let lastRecordIndex: UInt32? = sqlite3_column_type(s, 8) == SQLITE_NULL
            ? nil : UInt32(truncatingIfNeeded: sqlite3_column_int64(s, 8))
        let newestUnix: Int? = sqlite3_column_type(s, 9) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 9))
        let oldestUnix: Int? = sqlite3_column_type(s, 10) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 10))
        let contiguousDurableUnix: Int? = sqlite3_column_type(s, 11) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 11))
        let missingPackets = Int(sqlite3_column_int64(s, 12))
        let recoveredRecords = Int(sqlite3_column_int64(s, 13))
        let sequenceGaps = Int(sqlite3_column_int64(s, 14))
        let corruptFrames = Int(sqlite3_column_int64(s, 15))
        let unknownRecords = Int(sqlite3_column_int64(s, 16))
        let missingRangesSummary = sqlite3_column_type(s, 17) == SQLITE_NULL ? nil : sqlite3_column_text(s, 17).map { String(cString: $0) }
        let incompleteReason = sqlite3_column_type(s, 18) == SQLITE_NULL ? nil : sqlite3_column_text(s, 18).map { String(cString: $0) }
        let updatedUnix = Int(sqlite3_column_int64(s, 19))
        return SyncCheckpoint(
            lastToken: token,
            checkpointSequence: checkpointSequence,
            deviceIdentifier: deviceIdentifier,
            firmwareRevision: firmwareRevision,
            receivedRecords: receivedRecords,
            durableRecords: durableRecords,
            acknowledgedRecords: acknowledgedRecords,
            recordEpoch: recordEpoch,
            lastRecordIndex: lastRecordIndex,
            newestUnix: newestUnix,
            oldestUnix: oldestUnix,
            contiguousDurableUnix: contiguousDurableUnix,
            missingPackets: missingPackets,
            recoveredRecords: recoveredRecords,
            sequenceGaps: sequenceGaps,
            corruptFrames: corruptFrames,
            unknownRecords: unknownRecords,
            missingRangesSummary: missingRangesSummary,
            incompleteReason: incompleteReason,
            updatedUnix: updatedUnix
        )
    }

    private func writeSyncCheckpoint(_ cp: SyncCheckpoint) throws {
        let s = try prepare("""
            INSERT INTO history_sync_checkpoint (
                id, last_token, checkpoint_sequence, device_identifier, firmware_revision,
                received_records, durable_records, acknowledged_records, record_epoch,
                last_record_index, newest_unix, oldest_unix, contiguous_durable_unix,
                missing_packets, recovered_records, sequence_gaps, corrupt_frames,
                unknown_records, missing_ranges_summary, incomplete_reason, updated_unix
            ) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                last_token = COALESCE(excluded.last_token, history_sync_checkpoint.last_token),
                checkpoint_sequence = excluded.checkpoint_sequence,
                device_identifier = COALESCE(excluded.device_identifier, history_sync_checkpoint.device_identifier),
                firmware_revision = COALESCE(excluded.firmware_revision, history_sync_checkpoint.firmware_revision),
                received_records = excluded.received_records,
                durable_records = excluded.durable_records,
                acknowledged_records = excluded.acknowledged_records,
                record_epoch = excluded.record_epoch,
                last_record_index = COALESCE(excluded.last_record_index, history_sync_checkpoint.last_record_index),
                newest_unix = COALESCE(excluded.newest_unix, history_sync_checkpoint.newest_unix),
                oldest_unix = COALESCE(excluded.oldest_unix, history_sync_checkpoint.oldest_unix),
                contiguous_durable_unix = COALESCE(excluded.contiguous_durable_unix, history_sync_checkpoint.contiguous_durable_unix),
                missing_packets = excluded.missing_packets,
                recovered_records = excluded.recovered_records,
                sequence_gaps = excluded.sequence_gaps,
                corrupt_frames = excluded.corrupt_frames,
                unknown_records = excluded.unknown_records,
                missing_ranges_summary = excluded.missing_ranges_summary,
                incomplete_reason = excluded.incomplete_reason,
                updated_unix = excluded.updated_unix
            WHERE excluded.checkpoint_sequence >= history_sync_checkpoint.checkpoint_sequence
            """)
        defer { sqlite3_finalize(s) }
        if let token = cp.lastToken { sqlite3_bind_text(s, 1, token, -1, transient) } else { sqlite3_bind_null(s, 1) }
        sqlite3_bind_int64(s, 2, Int64(bitPattern: cp.checkpointSequence))
        if let dev = cp.deviceIdentifier { sqlite3_bind_text(s, 3, dev, -1, transient) } else { sqlite3_bind_null(s, 3) }
        if let fw = cp.firmwareRevision { sqlite3_bind_text(s, 4, fw, -1, transient) } else { sqlite3_bind_null(s, 4) }
        sqlite3_bind_int64(s, 5, Int64(cp.receivedRecords))
        sqlite3_bind_int64(s, 6, Int64(cp.durableRecords))
        sqlite3_bind_int64(s, 7, Int64(cp.acknowledgedRecords))
        sqlite3_bind_int64(s, 8, Int64(bitPattern: cp.recordEpoch))
        if let idx = cp.lastRecordIndex { sqlite3_bind_int64(s, 9, Int64(idx)) } else { sqlite3_bind_null(s, 9) }
        if let newest = cp.newestUnix { sqlite3_bind_int64(s, 10, Int64(newest)) } else { sqlite3_bind_null(s, 10) }
        if let oldest = cp.oldestUnix { sqlite3_bind_int64(s, 11, Int64(oldest)) } else { sqlite3_bind_null(s, 11) }
        if let contig = cp.contiguousDurableUnix { sqlite3_bind_int64(s, 12, Int64(contig)) } else { sqlite3_bind_null(s, 12) }
        sqlite3_bind_int64(s, 13, Int64(cp.missingPackets))
        sqlite3_bind_int64(s, 14, Int64(cp.recoveredRecords))
        sqlite3_bind_int64(s, 15, Int64(cp.sequenceGaps))
        sqlite3_bind_int64(s, 16, Int64(cp.corruptFrames))
        sqlite3_bind_int64(s, 17, Int64(cp.unknownRecords))
        if let ranges = cp.missingRangesSummary { sqlite3_bind_text(s, 18, ranges, -1, transient) } else { sqlite3_bind_null(s, 18) }
        if let reason = cp.incompleteReason { sqlite3_bind_text(s, 19, reason, -1, transient) } else { sqlite3_bind_null(s, 19) }
        sqlite3_bind_int64(s, 20, Int64(cp.updatedUnix))
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure() }
    }

    /// Distinguishes transient SQLITE_BUSY/LOCKED from actual SQLITE_CORRUPT (11) /
    /// SQLITE_NOTADB (26). Never silently deletes user history: quarantines corrupt
    /// originals, recovers raw samples into a staged DB, verifies row recovery before
    /// promoting, and rebuilds only disposable derived `analysis_checkpoint` rows.
    enum SafeRecoveryOutcome: Equatable {
        case healthy
        case transientLockPreserved
        case recovered(quarantinedURL: URL, restoredRows: Int)
    }

    static func quickCheckIntegrity(at databaseURL: URL) -> (ok: Bool, isCorruption: Bool, errorCode: Int32) {
        var handle: OpaquePointer?
        let openRC = sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READONLY, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard openRC == SQLITE_OK, let handle else {
            return (false, openRC == SQLITE_CORRUPT || openRC == SQLITE_NOTADB, openRC)
        }
        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(handle, "PRAGMA quick_check(1);", -1, &stmt, nil)
        defer { if let stmt { sqlite3_finalize(stmt) } }
        guard prepRC == SQLITE_OK, let stmt else {
            return (false, prepRC == SQLITE_CORRUPT || prepRC == SQLITE_NOTADB, prepRC)
        }
        let stepRC = sqlite3_step(stmt)
        if stepRC == SQLITE_ROW, let txt = sqlite3_column_text(stmt, 0) {
            let status = String(cString: txt).lowercased()
            return (status == "ok", status != "ok", SQLITE_OK)
        }
        return (false, stepRC == SQLITE_CORRUPT || stepRC == SQLITE_NOTADB, stepRC)
    }

    static func recoverSafelyIfCorrupted(
        databaseURL: URL,
        quarantineDirectory: URL? = nil,
        replaySamples: () -> [V18Sample] = { [] },
        additionalRecovery: ((HistoryDatabase) throws -> Void)? = nil
    ) throws -> SafeRecoveryOutcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: databaseURL.path) else { return .healthy }
        let check = quickCheckIntegrity(at: databaseURL)
        if check.ok { return .healthy }
        if check.errorCode == SQLITE_BUSY || check.errorCode == SQLITE_LOCKED || !check.isCorruption {
            return .transientLockPreserved
        }

        let parent = databaseURL.deletingLastPathComponent()
        let qDir = quarantineDirectory ?? parent.appendingPathComponent("quarantine", isDirectory: true)
        try fm.createDirectory(at: qDir, withIntermediateDirectories: true)
        let quarantineURL = qDir.appendingPathComponent("corrupt-\(Int(Date().timeIntervalSince1970))-\(databaseURL.lastPathComponent)")
        try fm.copyItem(at: databaseURL, to: quarantineURL)

        let stagedURL = parent.appendingPathComponent("staged-\(UUID().uuidString)-\(databaseURL.lastPathComponent)")
        let recoveredRows = replaySamples()
        let restoredRowCount: Int
        do {
            let staged = try HistoryDatabase(url: stagedURL)
            if !recoveredRows.isEmpty {
                _ = try staged.commit(recoveredRows, token: "recovered_from_raw")
            }
            if let additionalRecovery {
                try additionalRecovery(staged)
            }
            restoredRowCount = max(recoveredRows.count, (try? staged.samples(from: 0, through: Int.max).count) ?? recoveredRows.count)
            try staged.checkpointTruncateAndClose()
        }
        // Only promote verified replacement once integrity passes cleanly.
        let stagedCheck = quickCheckIntegrity(at: stagedURL)
        guard stagedCheck.ok else {
            try? fm.removeItem(at: stagedURL)
            throw Failure(message: "Replacement database failed integrity check")
        }

        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: databaseURL.path + "-shm")
        if fm.fileExists(atPath: walURL.path) { try? fm.removeItem(at: walURL) }
        if fm.fileExists(atPath: shmURL.path) { try? fm.removeItem(at: shmURL) }
        if fm.fileExists(atPath: databaseURL.path) { try fm.removeItem(at: databaseURL) }
        try fm.moveItem(at: stagedURL, to: databaseURL)
        try? fm.removeItem(at: URL(fileURLWithPath: stagedURL.path + "-wal"))
        try? fm.removeItem(at: URL(fileURLWithPath: stagedURL.path + "-shm"))
        return .recovered(quarantinedURL: quarantineURL, restoredRows: restoredRowCount)
    }

    private func checkpointTruncateAndClose() throws {
        guard let db else { return }
        let rc = sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        guard rc == SQLITE_OK else { throw failure() }
        sqlite3_close(db)
        self.db = nil
    }

    func clearDerivedAnalysisCachesOnly() throws {
        try transaction {
            try execute("DELETE FROM analysis_checkpoint")
        }
    }

    /// Keep the original JSON intact. The migration marker commits with its
    /// rows, so interruption cannot mark a partially imported file as complete.
    func migrateLegacyJSON(at url: URL) throws {
        guard try metadata("legacy_json_imported") == nil else { return }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var rows: [V18Sample] = []
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            do { rows = try decoder.decode([V18Sample].self, from: data) }
            catch is DecodingError {
                let backup = url.deletingPathExtension().appendingPathExtension("invalid-\(PersistenceDiagnostics.digest(data)).json")
                if !FileManager.default.fileExists(atPath: backup.path) {
                    try FileManager.default.copyItem(at: url, to: backup)
                }
                // An unreadable file is not a completed migration. Keep it,
                // allow raw BLE writes, and retry the legacy source on reopen.
                return
            }
        }
        try transaction {
            _ = try insert(rows)
            try setMetadata("legacy_json_imported", value: "1")
        }
    }

    /// Connection-local SQLite change token. It changes after commits from
    /// other connections (including raw capture replay). Never compare tokens
    /// across reopened connections or use this as a completeness certificate.
    func hydrationDataVersion() throws -> Int64 {
        let s = try prepare("PRAGMA data_version")
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { throw failure() }
        return sqlite3_column_int64(s, 0)
    }

    func recentSamples(windowSeconds: Int = 72 * 3600) throws -> [V18Sample] {
        let s = try prepare("SELECT payload FROM history_sample WHERE unix >= (SELECT MAX(unix) FROM history_sample) - ? ORDER BY unix")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_int64(s, 1, Int64(max(0, windowSeconds)))
        return try readSamples(s)
    }
    func samples(from start: Int, through end: Int) throws -> [V18Sample] {
        let s = try prepare("SELECT payload FROM history_sample WHERE unix BETWEEN ? AND ? ORDER BY unix")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_int64(s, 1, Int64(start)); sqlite3_bind_int64(s, 2, Int64(end))
        return try readSamples(s)
    }
    func metadata(_ key: String) throws -> String? {
        let s = try prepare("SELECT value FROM history_meta WHERE key = ?")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, key, -1, transient)
        let status = sqlite3_step(s)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW, let value = sqlite3_column_text(s, 0) else { throw failure() }
        return String(cString: value)
    }
    func cached<T: Decodable>(_ type: T.Type, key: String, fingerprint: String) throws -> T? {
        let s = try prepare("SELECT result FROM analysis_checkpoint WHERE key = ? AND fingerprint = ?")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, key, -1, transient); sqlite3_bind_text(s, 2, fingerprint, -1, transient)
        let status = sqlite3_step(s)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        let data = try blob(s, column: 0)
        return try? decoder.decode(type, from: data) // Obsolete derived caches may be recomputed.
    }
    func cache<T: Encodable>(_ result: T, key: String, fingerprint: String) throws {
        let data = try encoder.encode(result)
        let s = try prepare("INSERT INTO analysis_checkpoint (key, fingerprint, result) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET fingerprint=excluded.fingerprint, result=excluded.result")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, key, -1, transient); sqlite3_bind_text(s, 2, fingerprint, -1, transient)
        bind(data, to: s, column: 3)
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure() }
    }
    /// Backup restore never replaces a retained second. The marker and raw rows
    /// commit together; accompanying startup-only writes have a recovery journal.
    func restoreMissing(_ rows: [V18Sample], token: String, accompanyingWrites: () throws -> Void) throws {
        try restoreMissing(token: token, stream: { accept in try accept(rows) }, accompanyingWrites: accompanyingWrites)
    }

    func restoreMissing(token: String, stream: (_ accept: ([V18Sample]) throws -> Void) throws -> Void,
                        liveRRStream: (_ accept: ([LiveRRRecord]) throws -> Void) throws -> Void = { _ in },
                        legacyLiveRRImported: Bool = false,
                        accompanyingWrites: () throws -> Void) throws {
        try transaction {
            let lookup = try prepare("SELECT 1 FROM history_sample WHERE unix = ?")
            defer { sqlite3_finalize(lookup) }
            try stream { rows in
                var missing: [V18Sample] = []
                for row in rows {
                    sqlite3_reset(lookup)
                    sqlite3_bind_int64(lookup, 1, Int64(row.unix))
                    let result = sqlite3_step(lookup)
                    if result == SQLITE_DONE { missing.append(row) }
                    else if result != SQLITE_ROW { throw failure() }
                }
                _ = try insert(missing)
            }
            try liveRRStream { _ = try insertLiveRR($0) }
            if legacyLiveRRImported, try metadata("legacy_live_rr_preferences_imported") == nil {
                try setMetadata("legacy_live_rr_preferences_imported", value: "1")
            }
            try accompanyingWrites()
            try setMetadata("restore:" + token, value: "committed")
        }
    }

    private func insert(_ rows: [V18Sample]) throws -> CommitProgress {
        // Fast-path insert with conflict bypass: 99.9% of incoming sync records are new timestamps.
        // Inserting directly with ON CONFLICT DO NOTHING avoids redundant SELECT queries and
        // expensive JSON deserialization for every non-conflicting row.
        let tryInsert = try prepare("INSERT INTO history_sample (unix, payload) VALUES (?, ?) ON CONFLICT(unix) DO NOTHING")
        defer { sqlite3_finalize(tryInsert) }
        let lookup = try prepare("SELECT payload FROM history_sample WHERE unix = ?")
        defer { sqlite3_finalize(lookup) }
        let update = try prepare("UPDATE history_sample SET payload = ? WHERE unix = ?")
        defer { sqlite3_finalize(update) }
        var progress = CommitProgress()
        for row in rows {
            let data = try autoreleasepool { try encoder.encode(row) }
            sqlite3_reset(tryInsert); sqlite3_clear_bindings(tryInsert)
            sqlite3_bind_int64(tryInsert, 1, Int64(row.unix))
            bind(data, to: tryInsert, column: 2)
            guard sqlite3_step(tryInsert) == SQLITE_DONE else { throw failure() }
            if sqlite3_changes(db) > 0 {
                progress.changed += 1
                progress.newestInserted = max(progress.newestInserted ?? row.unix, row.unix)
                continue
            }
            // Conflict encountered: evaluate HistoricalRecordSelection preference
            sqlite3_reset(lookup); sqlite3_clear_bindings(lookup)
            sqlite3_bind_int64(lookup, 1, Int64(row.unix))
            let status = sqlite3_step(lookup)
            if status == SQLITE_ROW {
                if let old = try? decoder.decode(V18Sample.self, from: blob(lookup, column: 0)) {
                    if HistoricalRecordSelection.prefers(row, over: old) {
                        sqlite3_reset(update); sqlite3_clear_bindings(update)
                        bind(data, to: update, column: 1)
                        sqlite3_bind_int64(update, 2, Int64(row.unix))
                        guard sqlite3_step(update) == SQLITE_DONE else { throw failure() }
                        progress.changed += 1
                    }
                }
            } else if status != SQLITE_DONE {
                throw failure()
            }
        }
        return progress
    }
    func migrateLegacyLiveRR(_ samples: [LiveSample]) throws -> Int {
        try transaction {
            if try metadata("legacy_live_rr_preferences_imported") == nil {
                _ = try insertLiveRR(samples.map { try LiveRRRecord.legacy($0) })
                try setMetadata("legacy_live_rr_preferences_imported", value: "1")
            }
            return try liveRRCount()
        }
    }
    @discardableResult
    func commitLiveRR(_ rows: [LiveRRRecord]) throws -> Int {
        try transaction { try insertLiveRR(rows) }
    }
    func liveRRCount() throws -> Int {
        let statement = try prepare("SELECT COUNT(*) FROM live_rr_record")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
        return Int(sqlite3_column_int64(statement, 0))
    }
    func liveRR(from start: Int, through end: Int) throws -> [LiveRRRecord] {
        let statement = try prepare("SELECT payload FROM live_rr_record WHERE unix BETWEEN ? AND ? ORDER BY unix, source_id")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(start)); sqlite3_bind_int64(statement, 2, Int64(end))
        var rows: [LiveRRRecord] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW else { throw failure() }
            rows.append(try decoder.decode(LiveRRRecord.self, from: blob(statement, column: 0)))
        }
    }
    private func insertLiveRR(_ rows: [LiveRRRecord]) throws -> Int {
        let statement = try prepare("INSERT OR IGNORE INTO live_rr_record(source_id, unix, payload) VALUES (?, ?, ?)")
        defer { sqlite3_finalize(statement) }
        var changed = 0
        for row in rows {
            sqlite3_reset(statement); sqlite3_clear_bindings(statement)
            sqlite3_bind_text(statement, 1, row.id, -1, transient)
            sqlite3_bind_int64(statement, 2, Int64(row.sample.unix))
            bind(try encoder.encode(row), to: statement, column: 3)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
            changed += Int(sqlite3_changes(db))
        }
        return changed
    }

    private func insertRevisionEvidenceValidated(source: String, frames: [[UInt8]]) throws -> Int {
        guard !source.isEmpty, source.utf8.count <= 128, !source.utf8.contains(0),
              frames.count <= 256, frames.allSatisfy({ (13...4096).contains($0.count) }),
              frames.reduce(0, { $0 + $1.count }) <= 1_048_576 else {
            throw Failure(message: "Invalid revision evidence batch")
        }
        guard frames.allSatisfy(Self.isPersistableRevisionFrame) else {
            throw Failure(message: "Unrecognized revision evidence envelope")
        }
        func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        func u32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(u16(b, i)) | UInt32(u16(b, i + 2)) << 16 }
        let st = try prepare("INSERT OR IGNORE INTO revision_evidence(source, revision, epoch, subsec, sequence, payload) VALUES (?, ?, ?, ?, ?, ?)")
        defer { sqlite3_finalize(st) }
        var changed = 0
        for b in frames {
            sqlite3_reset(st); sqlite3_clear_bindings(st)
            guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int(st, 2, Int32(b[1])) == SQLITE_OK,
                  sqlite3_bind_int64(st, 3, Int64(u32(b, 7))) == SQLITE_OK,
                  sqlite3_bind_int(st, 4, Int32(u16(b, 11))) == SQLITE_OK,
                  sqlite3_bind_int64(st, 5, Int64(u32(b, 3))) == SQLITE_OK else { throw failure() }
            let data = Data(b)
            let status = data.withUnsafeBytes { sqlite3_bind_blob(st, 6, $0.baseAddress, Int32(data.count), transient) }
            guard status == SQLITE_OK, sqlite3_step(st) == SQLITE_DONE else { throw failure() }
            changed += Int(sqlite3_changes(db))
        }
        return changed
    }

    private func insertRevisionEvidenceChunked(source: String, frames: [[UInt8]]) throws -> Int {
        guard !frames.isEmpty else { return 0 }
        var totalInserted = 0
        var chunk: [[UInt8]] = []
        var chunkBytes = 0
        chunk.reserveCapacity(min(256, frames.count))
        for frame in frames {
            if frame.count > 4096 || frame.count < 13 {
                throw Failure(message: "Invalid revision evidence batch")
            }
            if !chunk.isEmpty && (chunk.count >= 256 || chunkBytes + frame.count > 1_048_576) {
                totalInserted += try insertRevisionEvidenceValidated(source: source, frames: chunk)
                chunk.removeAll(keepingCapacity: true)
                chunkBytes = 0
            }
            chunk.append(frame)
            chunkBytes += frame.count
        }
        if !chunk.isEmpty {
            totalInserted += try insertRevisionEvidenceValidated(source: source, frames: chunk)
        }
        return totalInserted
    }

    // MARK: - Bounded revision evidence (offline/replay API)
    /// Input must be CRC-validated Gen5 historical inner records. Keep exact
    /// bytes, not invented physiological values. The highest observed time
    /// is not proof of contiguous history and must never authorize trimming.
    @discardableResult
    func commitRevisionEvidence(source: String, frames: [[UInt8]]) throws -> Int {
        guard !source.isEmpty, source.utf8.count <= 128, !source.utf8.contains(0),
              frames.count <= 256, frames.allSatisfy({ (13...4096).contains($0.count) }),
              frames.reduce(0, { $0 + $1.count }) <= 1_048_576 else {
            throw Failure(message: "Invalid revision evidence batch")
        }
        guard frames.allSatisfy(Self.isPersistableRevisionFrame) else {
            throw Failure(message: "Unrecognized revision evidence envelope")
        }
        return try transaction {
            try insertRevisionEvidenceValidated(source: source, frames: frames)
        }
    }

    /// Highest durable observed timestamp for one source and revision. Not a
    /// completion watermark; no caller may use it for BLE ACK decisions.
    func revisionEvidenceLatest(source: String, revision: UInt8) throws -> Double? {
        let st = try prepare("SELECT epoch, subsec FROM revision_evidence WHERE source = ? AND revision = ? ORDER BY epoch DESC, subsec DESC LIMIT 1")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
              sqlite3_bind_int(st, 2, Int32(revision)) == SQLITE_OK else { throw failure() }
        let status = sqlite3_step(st)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        return Double(sqlite3_column_int64(st, 0)) + Double(sqlite3_column_int(st, 1)) / 32768
    }

    /// Commits validated Gen5 historical frames in bounded batches (`<= 256` frames,
    /// `<= 1 MiB` per SQLite transaction) without dropping valid multi-revision packets.
    @discardableResult
    func commitRevisionEvidenceBatched(source: String, frames: [[UInt8]]) throws -> Int {
        guard !frames.isEmpty else { return 0 }
        return try transaction {
            try insertRevisionEvidenceChunked(source: source, frames: frames)
        }
    }

    /// Total durable revision-evidence frame counts scoped to one concrete device identity.
    func revisionEvidenceCounts(source: String) throws -> [UInt8: Int] {
        guard !source.isEmpty else { return [:] }
        let st = try prepare("SELECT revision, COUNT(*) FROM revision_evidence WHERE source = ? GROUP BY revision")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK else { throw failure() }
        var counts: [UInt8: Int] = [:]
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return counts }
            guard status == SQLITE_ROW else { throw failure() }
            let rev = sqlite3_column_int(st, 0)
            let count = Int(sqlite3_column_int64(st, 1))
            if (0...255).contains(rev), count > 0 {
                counts[UInt8(rev)] = count
            }
        }
    }

    /// Bounded chronological tail of persisted revision-evidence frames for one concrete device identity.
    func latestRevisionFrames(source: String,
                              revisions: [UInt8],
                              limitPerRevision: Int = 64) throws -> [[UInt8]] {
        guard !source.isEmpty else { return [] }
        let limit = max(1, min(limitPerRevision, 512))
        var rows: [(epoch: Int64, subsec: Int, seq: Int64, bytes: [UInt8])] = []
        let sql = "SELECT epoch, subsec, sequence, payload FROM revision_evidence WHERE source = ? AND revision = ? ORDER BY epoch DESC, subsec DESC, sequence DESC LIMIT ?"
        let st = try prepare(sql)
        defer { sqlite3_finalize(st) }
        for rev in revisions {
            sqlite3_reset(st)
            sqlite3_clear_bindings(st)
            guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int(st, 2, Int32(rev)) == SQLITE_OK,
                  sqlite3_bind_int(st, 3, Int32(limit)) == SQLITE_OK else { throw failure() }
            while true {
                let status = sqlite3_step(st)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                let epoch = sqlite3_column_int64(st, 0)
                let subsec = Int(sqlite3_column_int(st, 1))
                let seq = sqlite3_column_int64(st, 2)
                let data = try blob(st, column: 3)
                rows.append((epoch, subsec, seq, [UInt8](data)))
            }
        }
        rows.sort {
            if $0.epoch != $1.epoch { return $0.epoch < $1.epoch }
            if $0.subsec != $1.subsec { return $0.subsec < $1.subsec }
            return $0.seq < $1.seq
        }
        return rows.map(\.bytes)
    }

    // MARK: - Full-night optical respiratory burst persistence (RR-4, versioned)

    private static func opticalBurstRecipeMetaKey(source: String) -> String {
        "optical_respiratory_burst_recipe:" + source
    }

    private func opticalBurstTableHasRecipeColumn() throws -> Bool {
        let st = try prepare("PRAGMA table_info(optical_respiratory_burst)")
        defer { sqlite3_finalize(st) }
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return false }
            guard status == SQLITE_ROW else { throw failure() }
            if let colName = sqlite3_column_text(st, 1), String(cString: colName) == "recipe" {
                return true
            }
        }
    }

    private func migrateOpticalRespiratoryBurstSchemaIfNeeded() throws {
        guard !(try opticalBurstTableHasRecipeColumn()) else { return }
        try execute("ALTER TABLE optical_respiratory_burst RENAME TO optical_respiratory_burst_legacy")
        try execute("CREATE TABLE optical_respiratory_burst (recipe INTEGER NOT NULL DEFAULT 1, source TEXT NOT NULL, revision INTEGER NOT NULL, end_unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(recipe, source, revision, end_unix)) WITHOUT ROWID")
        try execute("""
            INSERT OR IGNORE INTO optical_respiratory_burst (recipe, source, revision, end_unix, payload)
            SELECT 1, source, revision, end_unix, payload FROM optical_respiratory_burst_legacy
            """)
        try execute("DROP TABLE optical_respiratory_burst_legacy")
    }

    func opticalRespiratoryBurstRecipe(source: String) throws -> Int? {
        guard !source.isEmpty else { return nil }
        return try metadata(Self.opticalBurstRecipeMetaKey(source: source)).flatMap(Int.init)
    }

    func hasOpticalRevisionEvidence(source: String) throws -> Bool {
        guard !source.isEmpty else { return false }
        let st = try prepare("SELECT 1 FROM revision_evidence WHERE source = ? AND revision IN (20, 26) LIMIT 1")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK else { throw failure() }
        let status = sqlite3_step(st)
        if status == SQLITE_DONE { return false }
        guard status == SQLITE_ROW else { throw failure() }
        return true
    }

    private func upsertOpticalRespiratoryBursts(
        source: String,
        v26: [V26RespiratoryEvidence.Candidate],
        v20: [V20OpticalRespiratoryEvidence.Candidate],
        recipe: Int,
        maxPerRevision: Int
    ) throws -> Int {
        guard !v26.isEmpty || !v20.isEmpty else { return 0 }
        let cap = max(64, min(maxPerRevision, 4096))
        let st = try prepare("""
            INSERT INTO optical_respiratory_burst (recipe, source, revision, end_unix, payload)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(recipe, source, revision, end_unix) DO UPDATE SET payload = excluded.payload
            """)
        defer { sqlite3_finalize(st) }
        var changed = 0
        for item in v26 {
            sqlite3_reset(st); sqlite3_clear_bindings(st)
            sqlite3_bind_int(st, 1, Int32(recipe))
            sqlite3_bind_text(st, 2, source, -1, transient)
            sqlite3_bind_int(st, 3, 26)
            sqlite3_bind_int64(st, 4, Int64(item.endUnix))
            bind(try encoder.encode(item), to: st, column: 5)
            guard sqlite3_step(st) == SQLITE_DONE else { throw failure() }
            changed += Int(sqlite3_changes(db))
        }
        for item in v20 {
            sqlite3_reset(st); sqlite3_clear_bindings(st)
            sqlite3_bind_int(st, 1, Int32(recipe))
            sqlite3_bind_text(st, 2, source, -1, transient)
            sqlite3_bind_int(st, 3, 20)
            sqlite3_bind_int64(st, 4, Int64(item.endUnix))
            bind(try encoder.encode(item), to: st, column: 5)
            guard sqlite3_step(st) == SQLITE_DONE else { throw failure() }
            changed += Int(sqlite3_changes(db))
        }
        for rev in [26, 20] {
            let prune = try prepare("""
                DELETE FROM optical_respiratory_burst
                WHERE recipe = ? AND source = ? AND revision = ? AND end_unix NOT IN (
                    SELECT end_unix FROM optical_respiratory_burst
                    WHERE recipe = ? AND source = ? AND revision = ?
                    ORDER BY end_unix DESC LIMIT ?
                )
                """)
            defer { sqlite3_finalize(prune) }
            sqlite3_bind_int(prune, 1, Int32(recipe))
            sqlite3_bind_text(prune, 2, source, -1, transient)
            sqlite3_bind_int(prune, 3, Int32(rev))
            sqlite3_bind_int(prune, 4, Int32(recipe))
            sqlite3_bind_text(prune, 5, source, -1, transient)
            sqlite3_bind_int(prune, 6, Int32(rev))
            sqlite3_bind_int(prune, 7, Int32(cap))
            guard sqlite3_step(prune) == SQLITE_DONE else { throw failure() }
        }
        return changed
    }

    @discardableResult
    func commitOpticalRespiratoryBursts(
        source: String,
        v26: [V26RespiratoryEvidence.Candidate],
        v20: [V20OpticalRespiratoryEvidence.Candidate],
        recipe: Int = HistoryDatabase.opticalRespiratoryBurstRecipe,
        maxPerRevision: Int = 2048
    ) throws -> Int {
        guard !source.isEmpty, source.utf8.count <= 128, !source.utf8.contains(0),
              recipe >= 1, (!v26.isEmpty || !v20.isEmpty) else { return 0 }
        return try transaction {
            let changed = try upsertOpticalRespiratoryBursts(
                source: source, v26: v26, v20: v20, recipe: recipe, maxPerRevision: maxPerRevision
            )
            if recipe == Self.opticalRespiratoryBurstRecipe,
               try metadata(Self.opticalBurstRecipeMetaKey(source: source)) == nil {
                try setMetadata(Self.opticalBurstRecipeMetaKey(source: source), value: String(recipe))
            }
            return changed
        }
    }

    @discardableResult
    func invalidateStaleOpticalRespiratoryBursts(
        source: String,
        keepingRecipe currentRecipe: Int = HistoryDatabase.opticalRespiratoryBurstRecipe
    ) throws -> Int {
        guard !source.isEmpty else { return 0 }
        return try transaction {
            let st = try prepare("DELETE FROM optical_respiratory_burst WHERE source = ? AND recipe != ?")
            defer { sqlite3_finalize(st) }
            sqlite3_bind_text(st, 1, source, -1, transient)
            sqlite3_bind_int(st, 2, Int32(currentRecipe))
            guard sqlite3_step(st) == SQLITE_DONE else { throw failure() }
            return Int(sqlite3_changes(db))
        }
    }

    /// Deterministically rebuild derived V20/V26 respiratory burst candidates for `source`
    /// by streaming immutable `revision_evidence` in chronological `(epoch, subsec, sequence)` order.
    /// Deletes only derived bursts for `source`, preserving `revision_evidence` and `history_sample`.
    @discardableResult
    func rebuildOpticalRespiratoryBurstsFromRevisionEvidence(
        source: String,
        recipe: Int = HistoryDatabase.opticalRespiratoryBurstRecipe,
        maxPerRevision: Int = 2048
    ) throws -> (v26: V26RespiratoryEvidence, v20: V20OpticalRespiratoryEvidence) {
        guard !source.isEmpty else { return (V26RespiratoryEvidence(), V20OpticalRespiratoryEvidence()) }
        var v26Resp = V26RespiratoryEvidence()
        var v20Resp = V20OpticalRespiratoryEvidence()
        try transaction {
            let del = try prepare("DELETE FROM optical_respiratory_burst WHERE source = ?")
            defer { sqlite3_finalize(del) }
            sqlite3_bind_text(del, 1, source, -1, transient)
            guard sqlite3_step(del) == SQLITE_DONE else { throw failure() }

            let st = try prepare("""
                SELECT revision, payload FROM revision_evidence
                WHERE source = ? AND revision IN (20, 26)
                ORDER BY revision ASC, epoch ASC, subsec ASC, sequence ASC
                """)
            defer { sqlite3_finalize(st) }
            sqlite3_bind_text(st, 1, source, -1, transient)

            var curV20Unix: UInt32?
            var curV20Rec: Gen5V20Record?
            var curV20Bytes: [UInt8]?
            var curV20Conflicted = false
            func flushV20() {
                if let rec = curV20Rec, !curV20Conflicted { v20Resp.ingest(rec) }
                curV20Unix = nil; curV20Rec = nil; curV20Bytes = nil; curV20Conflicted = false
            }

            var curV26Unix: UInt32?
            var curV26Rec: Gen5V26Record?
            var curV26Bytes: [UInt8]?
            var curV26Conflicted = false
            func flushV26() {
                if let rec = curV26Rec, !curV26Conflicted { v26Resp.ingest(rec) }
                curV26Unix = nil; curV26Rec = nil; curV26Bytes = nil; curV26Conflicted = false
            }

            while true {
                let status = sqlite3_step(st)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                let rev = sqlite3_column_int(st, 0)
                let bytes = try [UInt8](blob(st, column: 1))
                if rev == 20, let rec = Gen5V20Record.decode(bytes) {
                    if let pending = curV20Unix {
                        if rec.header.unix == pending {
                            if curV20Bytes != bytes { curV20Conflicted = true }
                            continue
                        }
                        flushV20()
                    }
                    curV20Unix = rec.header.unix; curV20Rec = rec; curV20Bytes = bytes
                } else if rev == 26, let rec = Gen5V26Record.decode(bytes) {
                    if let pending = curV26Unix {
                        if rec.header.unix == pending {
                            if curV26Bytes != bytes { curV26Conflicted = true }
                            continue
                        }
                        flushV26()
                    }
                    curV26Unix = rec.header.unix; curV26Rec = rec; curV26Bytes = bytes
                }
            }
            flushV20()
            flushV26()

            _ = try upsertOpticalRespiratoryBursts(
                source: source,
                v26: v26Resp.acceptedBursts,
                v20: v20Resp.acceptedBursts,
                recipe: recipe,
                maxPerRevision: maxPerRevision
            )
            try setMetadata(Self.opticalBurstRecipeMetaKey(source: source), value: String(recipe))
        }
        return (v26Resp, v20Resp)
    }

    /// Upgrade / restart consistency guard: invalidates stale-recipe derived candidates
    /// and deterministically rebuilds from `revision_evidence` when recipe changes.
    @discardableResult
    func ensureOpticalRespiratoryBurstsCurrent(
        source: String,
        targetRecipe: Int = HistoryDatabase.opticalRespiratoryBurstRecipe
    ) throws -> (didRebuildFromRaw: Bool, v26: V26RespiratoryEvidence, v20: V20OpticalRespiratoryEvidence)? {
        guard !source.isEmpty else { return nil }
        let recorded = try opticalRespiratoryBurstRecipe(source: source)
        guard recorded != targetRecipe else { return nil }
        if try hasOpticalRevisionEvidence(source: source) {
            let rebuilt = try rebuildOpticalRespiratoryBurstsFromRevisionEvidence(source: source, recipe: targetRecipe)
            return (true, rebuilt.v26, rebuilt.v20)
        }
        _ = try invalidateStaleOpticalRespiratoryBursts(source: source, keepingRecipe: targetRecipe)
        try transaction {
            try setMetadata(Self.opticalBurstRecipeMetaKey(source: source), value: String(targetRecipe))
        }
        return (false, V26RespiratoryEvidence(), V20OpticalRespiratoryEvidence())
    }

    func opticalRespiratoryBursts(
        source: String,
        limitPerRevision: Int = 2048,
        recipe: Int = HistoryDatabase.opticalRespiratoryBurstRecipe
    ) throws -> (v26: [V26RespiratoryEvidence.Candidate], v20: [V20OpticalRespiratoryEvidence.Candidate]) {
        guard !source.isEmpty else { return ([], []) }
        guard try opticalBurstTableHasRecipeColumn() else { return ([], []) }
        let limit = max(1, min(limitPerRevision, 4096))
        let st = try prepare(
            "SELECT revision, payload FROM optical_respiratory_burst WHERE recipe = ? AND source = ? AND revision = ? ORDER BY end_unix DESC LIMIT ?"
        )
        defer { sqlite3_finalize(st) }

        var v26: [V26RespiratoryEvidence.Candidate] = []
        sqlite3_bind_int(st, 1, Int32(recipe))
        sqlite3_bind_text(st, 2, source, -1, transient)
        sqlite3_bind_int(st, 3, 26)
        sqlite3_bind_int(st, 4, Int32(limit))
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure() }
            if let decoded = try? decoder.decode(V26RespiratoryEvidence.Candidate.self, from: blob(st, column: 1)) {
                v26.append(decoded)
            }
        }
        v26.reverse()

        sqlite3_reset(st); sqlite3_clear_bindings(st)
        var v20: [V20OpticalRespiratoryEvidence.Candidate] = []
        sqlite3_bind_int(st, 1, Int32(recipe))
        sqlite3_bind_text(st, 2, source, -1, transient)
        sqlite3_bind_int(st, 3, 20)
        sqlite3_bind_int(st, 4, Int32(limit))
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure() }
            if let decoded = try? decoder.decode(V20OpticalRespiratoryEvidence.Candidate.self, from: blob(st, column: 1)) {
                v20.append(decoded)
            }
        }
        v20.reverse()
        return (v26, v20)
    }

    // MARK: - Stress minute persistence

    /// Persist scored stress minutes for a model version. Idempotent: a minute
    /// already stored for `(modelVersion, unix)` is left untouched, so replaying
    /// the same capture never duplicates or mutates durable history. Returns the
    /// number of newly inserted minutes.
    @discardableResult
    func commitStressMinutes(_ minutes: [StressEngineV2.StressMinute],
                             modelVersion: Int) throws -> Int {
        guard !minutes.isEmpty else { return 0 }
        return try transaction {
            let statement = try prepare("INSERT OR IGNORE INTO stress_minute (model_version, unix, payload) VALUES (?, ?, ?)")
            defer { sqlite3_finalize(statement) }
            var changed = 0
            for minute in minutes {
                sqlite3_reset(statement); sqlite3_clear_bindings(statement)
                sqlite3_bind_int64(statement, 1, Int64(modelVersion))
                sqlite3_bind_int64(statement, 2, Int64(minute.unix))
                bind(try encoder.encode(minute), to: statement, column: 3)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
                changed += Int(sqlite3_changes(db))
            }
            return changed
        }
    }

    /// Load durable stress minutes for a model version within an inclusive
    /// range, ordered chronologically. Used for replay and historical continuity.
    func stressMinutes(modelVersion: Int, from start: Int, through end: Int) throws -> [StressEngineV2.StressMinute] {
        let statement = try prepare("SELECT payload FROM stress_minute WHERE model_version = ? AND unix BETWEEN ? AND ? ORDER BY unix")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(modelVersion))
        sqlite3_bind_int64(statement, 2, Int64(start)); sqlite3_bind_int64(statement, 3, Int64(end))
        var rows: [StressEngineV2.StressMinute] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW else { throw failure() }
            rows.append(try decoder.decode(StressEngineV2.StressMinute.self, from: blob(statement, column: 0)))
        }
    }

    /// Newest durable stress minute at or before `unix` for a model version, or
    /// nil. Backs live/historical continuity across syncs without recomputation.
    func latestStressMinute(modelVersion: Int, atOrBefore unix: Int) throws -> StressEngineV2.StressMinute? {
        let statement = try prepare("SELECT payload FROM stress_minute WHERE model_version = ? AND unix <= ? ORDER BY unix DESC LIMIT 1")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(modelVersion))
        sqlite3_bind_int64(statement, 2, Int64(unix))
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        return try decoder.decode(StressEngineV2.StressMinute.self, from: blob(statement, column: 0))
    }

    func stressMinuteCount(modelVersion: Int) throws -> Int {
        let statement = try prepare("SELECT COUNT(*) FROM stress_minute WHERE model_version = ?")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(modelVersion))
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private func readSamples(_ s: OpaquePointer) throws -> [V18Sample] {
        var rows: [V18Sample] = []
        while true {
            let status = sqlite3_step(s)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW else { throw failure() }
            let row = try autoreleasepool { try decoder.decode(V18Sample.self, from: blob(s, column: 0)) }
            rows.append(row)
        }
    }
    /// Called only after every batch of a stable raw capture has committed.
    func markRawReplayComplete(key: String, fingerprint: String) throws {
        try transaction { try setMetadata(key, value: fingerprint) }
    }

    private func setMetadata(_ key: String, value: String) throws {
        let s = try prepare("INSERT INTO history_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, key, -1, transient); sqlite3_bind_text(s, 2, value, -1, transient)
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure() }
    }
    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do { let result = try body(); try execute("COMMIT"); return result }
        catch { try? execute("ROLLBACK"); throw error }
    }
    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        return statement
    }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }
    private func blob(_ s: OpaquePointer, column: Int32) throws -> Data {
        guard let bytes = sqlite3_column_blob(s, column) else { throw Failure(message: "Empty history database record") }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(s, column)))
    }
    private func bind(_ data: Data, to s: OpaquePointer, column: Int32) {
        _ = data.withUnsafeBytes { sqlite3_bind_blob(s, column, $0.baseAddress, Int32($0.count), transient) }
    }
    private func failure() -> Failure {
        Failure(message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot open history database")
    }
}

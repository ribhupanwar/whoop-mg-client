import CryptoKit
import Foundation
import SQLite3

/// Private fixed-category read-only observation outcome. Never print file,
/// source identifiers, checksums or raw SQLite errors in UI/logging.
enum BackupRecoveryReadHold: String, Error {
    case filename, cancelled, budget, archiveUnavailable, pendingMetadata, schemaOrJournal
    case noCurrentEntry, owner, checkpoint, prefix, alreadyFull, registryUnavailable, registryConflict, changed
    static func supportedName(_ name: String) -> Bool {
        let pattern = "^capture-[0-9]{8}-[0-9]{6}-[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}\\.(jsonl|strapcap)$"
        guard let match = name.range(of:pattern,options:.regularExpression) else { return false }
        return match == name.startIndex..<name.endIndex
    }
}
final class BackupRecoveryReadCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

/// One connection per worker, never shared across queues. Keep raw history on
/// disk and load only the bounded window needed by current analysis.
final class HistoryDatabase {
    // Recipe 4 also isolates V26 acquisition counter/state boundaries.
    // Recipe 3 excluded zero-drive V20 slots. Rebuild only derived evidence
    // from retained raw revisions; never reuse stale optical candidates.
    // Recipe 5 also separates raw V20 AFE/collection/block-flag changes.
    // Recipe 6 includes the independent fourth-block header routing flag.
    static let opticalRespiratoryBurstRecipe = 6

    struct StorageMetrics: Equatable {
        let pageCount: Int64
        let pageSize: Int64
        let freelistCount: Int64
        let autoVacuumMode: Int
        let walBytes: Int64

        var databaseBytes: Int64 { pageCount * pageSize }
        var freelistBytes: Int64 { freelistCount * pageSize }
    }

    enum IdleMaintenanceOutcome: Equatable {
        case skippedSyncActive
        case skippedBelowThreshold(StorageMetrics)
        case skippedReadOnly(StorageMetrics)
        case walCheckpointBusy(StorageMetrics)
        case walCheckpointUnavailable(StorageMetrics)
        case walCheckpointPartial(before: StorageMetrics, logFrames: Int32, checkpointedFrames: Int32)
        case completed(
            before: StorageMetrics,
            walLogFrames: Int32,
            walCheckpointedFrames: Int32,
            ranIncrementalVacuum: Bool
        )
    }

    // Ephemeral identity of this particular SQLite connection; never persisted.
    private let recoveryObservationConnection = UUID()
    private let databaseURL: URL
    private var db: OpaquePointer?
    private var historyStatements: [HistoryStatement: OpaquePointer] = [:]
    private var transactionDepth = 0
    // Recovery-only scope; a fresh staged archive owns this connection.
    private var recoveryStepScopeStarted = false
    private var recoveryStepHasUnverifiedRaw = false
    private var recoveryStepExplicitProofSeen = false

    private enum HistoryStatement: String {
        case insert = "INSERT INTO history_sample (unix, payload) VALUES (?, ?) ON CONFLICT(unix) DO NOTHING"
        case lookup = "SELECT payload FROM history_sample WHERE unix = ?"
        case update = "UPDATE history_sample SET payload = ? WHERE unix = ?"
        case tail = "SELECT MAX(unix) FROM history_sample"
        case range = "SELECT payload FROM history_sample WHERE unix BETWEEN ? AND ? ORDER BY unix"
    }
    var opticalBurstRebuildErrorForTesting: Error?
    private(set) var opticalBurstRebuildCount = 0
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    /// Read ONLY the already validated, privately owned restore snapshot.
    /// Never use immutable mode on generic archive readers or a live database.
    /// A standalone legacy WAL-header main file must not cause a new -wal/-shm
    /// pair when its committed contents are streamed into a restore.
    private init(immutableRestoreURL url: URL) throws {
        self.databaseURL = url
        guard url.isFileURL, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil else {
            throw Failure(message: "Cannot open private standalone restore snapshot.")
        }
        components.queryItems = [URLQueryItem(name: "immutable", value: "1")]
        guard let uri = components.string,
              sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            let error = failure(); sqlite3_close(db); db = nil; throw error
        }
        guard sqlite3_busy_timeout(db, 1000) == SQLITE_OK else {
            let error = failure(); sqlite3_close(db); db = nil; throw error
        }
    }

    /// The caller has checked the exact backup manifest and private source
    /// inventory, and for a new stage its structural verification receipt.
    /// This only verifies standalone files (not a second structural scan).
    /// Existing SQLite-managed sidecars are never ignored or removed.
    static func withVerifiedStandaloneRestoreSource(_ url: URL,
                                                    _ body: (HistoryDatabase) throws -> Void) throws {
        func requireStandalone() throws {
            do { try BackupSQLiteIntegrity.requireStandaloneFile(url) }
            catch { throw Failure(message: "Private restore history is not a verified standalone file.") }
        }
        try requireStandalone()
        let incoming = try HistoryDatabase(immutableRestoreURL: url)
        let result = Result { try body(incoming) }
        incoming.finalizeHistoryStatements()
        // All source statements have completed/finalized before closing.
        // Check the actual close and absence of companions on either outcome.
        guard let handle = incoming.db, sqlite3_close(handle) == SQLITE_OK else {
            throw Failure(message: "Cannot close private restore history.")
        }
        incoming.db = nil
        try requireStandalone()
        try result.get()
    }

    /// A priority reader must never wait behind the archive writer's serial
    /// queue or perform schema migrations. WAL exposes committed rows only.
    init(url: URL, readOnly: Bool = false) throws {
        self.databaseURL = url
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
            // Bound recycled WAL space. Active readers can pin pages until
            // their snapshot ends, and FULL durability remains in force.
            try execute("PRAGMA wal_autocheckpoint=1000")
            try execute("PRAGMA journal_size_limit=8388608")
            // One durable schema commit, rather than a FULL fsync for every
            // table during the first morning sync or retry on a slow device.
            try transaction {
                try execute("CREATE TABLE IF NOT EXISTS history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
                // One source-qualified step receipt per globally selected raw second.
                // An unowned row is a durable ambiguity barrier, not a device.
                try execute("""
                    CREATE TABLE IF NOT EXISTS durable_step_observation_v1 (
                        unix INTEGER PRIMARY KEY,
                        device_identifier TEXT,
                        state INTEGER NOT NULL CHECK(state IN (0,1,2)),
                        counter INTEGER,
                        selector INTEGER,
                        CHECK(device_identifier IS NOT NULL OR state = 2),
                        CHECK((state = 1 AND counter IS NOT NULL AND counter >= 0 AND counter < 65536)
                              OR (state != 1 AND counter IS NULL AND selector IS NULL))
                    )
                    """)
                try execute("CREATE TABLE IF NOT EXISTS live_rr_record (source_id TEXT PRIMARY KEY, unix INTEGER NOT NULL, payload BLOB NOT NULL)")
                try execute("CREATE INDEX IF NOT EXISTS live_rr_unix ON live_rr_record(unix)")
                // Separate raw evidence archive, not a BLE acknowledgement frontier.
                try execute("CREATE TABLE IF NOT EXISTS revision_evidence (source TEXT NOT NULL, revision INTEGER NOT NULL, epoch INTEGER NOT NULL, subsec INTEGER NOT NULL, sequence INTEGER NOT NULL, payload BLOB NOT NULL, provenance TEXT NOT NULL DEFAULT 'runtime', PRIMARY KEY(source, revision, epoch, subsec, sequence, payload)) WITHOUT ROWID")
                try migrateRevisionEvidenceSchemaIfNeeded()
                // Genuine conflicting payloads sharing (source, revision, packet_type, epoch, subsec, sequence)
                // are isolated here so primary evidence stays deterministic and conflicts are never discarded.
                try execute("""
                    CREATE TABLE IF NOT EXISTS revision_evidence_conflict (
                        source TEXT NOT NULL,
                        revision INTEGER NOT NULL,
                        packet_type INTEGER NOT NULL,
                        epoch INTEGER NOT NULL,
                        subsec INTEGER NOT NULL,
                        sequence INTEGER NOT NULL,
                        first_payload_sha256 TEXT NOT NULL,
                        conflicting_payload_sha256 TEXT NOT NULL,
                        conflicting_payload BLOB NOT NULL,
                        detected_unix INTEGER NOT NULL,
                        PRIMARY KEY(source, revision, packet_type, epoch, subsec, sequence, conflicting_payload)
                    ) WITHOUT ROWID
                    """)
                try execute("CREATE INDEX IF NOT EXISTS revision_conflict_epoch ON revision_evidence_conflict(source, revision, epoch)")
                try execute("CREATE INDEX IF NOT EXISTS revision_evidence_identity ON revision_evidence(revision, epoch, subsec, sequence)")
                try execute("CREATE INDEX IF NOT EXISTS revision_conflict_identity ON revision_evidence_conflict(revision, epoch, subsec, sequence)")
                // Persistent capture corpus inventory, verified source attribution, and atomic byte-offset checkpoints.
                try execute("""
                    CREATE TABLE IF NOT EXISTS capture_inventory (
                        filename TEXT PRIMARY KEY,
                        source TEXT,
                        source_confidence TEXT NOT NULL DEFAULT 'unattributed',
                        file_size INTEGER NOT NULL DEFAULT 0,
                        modified_unix REAL NOT NULL DEFAULT 0,
                        byte_offset INTEGER NOT NULL DEFAULT 0,
                        v18_complete INTEGER NOT NULL DEFAULT 0,
                        revision_complete INTEGER NOT NULL DEFAULT 0,
                        status TEXT NOT NULL DEFAULT 'pending',
                        attempted_records INTEGER NOT NULL DEFAULT 0,
                        valid_records INTEGER NOT NULL DEFAULT 0,
                        newly_inserted_records INTEGER NOT NULL DEFAULT 0,
                        exact_duplicates INTEGER NOT NULL DEFAULT 0,
                        cross_transport_duplicates INTEGER NOT NULL DEFAULT 0,
                        conflicting_payloads INTEGER NOT NULL DEFAULT 0,
                        rejected_records INTEGER NOT NULL DEFAULT 0,
                        failed_transactions INTEGER NOT NULL DEFAULT 0,
                        unattributed_records INTEGER NOT NULL DEFAULT 0,
                        durably_persisted_records INTEGER NOT NULL DEFAULT 0,
                        last_error TEXT,
                        updated_unix REAL NOT NULL DEFAULT 0,
                        retained_bytes INTEGER NOT NULL DEFAULT 0,
                        prefix_bytes INTEGER NOT NULL DEFAULT 0,
                        prefix_sha256 TEXT,
                        decoded_offset INTEGER NOT NULL DEFAULT 0,
                        committed_offset INTEGER NOT NULL DEFAULT 0,
                        anchor_checked_revision_count INTEGER NOT NULL DEFAULT 0
                    )
                    """)
                try migrateCaptureInventorySchemaIfNeeded()
                // Source-scoped full-night optical respiratory bursts keyed by recipe version so
                // quality/decoder upgrades invalidate stale candidates without wiping raw history.
                try execute("CREATE TABLE IF NOT EXISTS optical_respiratory_burst (recipe INTEGER NOT NULL DEFAULT 1, source TEXT NOT NULL, revision INTEGER NOT NULL, end_unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(recipe, source, revision, end_unix)) WITHOUT ROWID")
                try migrateOpticalRespiratoryBurstSchemaIfNeeded()
                // Source-scoped per-second V21 high-frequency IMU motion/posture summaries persisted
                // atomically alongside raw revision_evidence so full-night Sleep Staging, Activity,
                // and SpO2 quality gates consume V21 across full 72h windows on relaunch.
                try execute("CREATE TABLE IF NOT EXISTS imu_second_summary (source TEXT NOT NULL, unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(source, unix)) WITHOUT ROWID")
                // Bounded per-second R22 Tag-6 fallback, Tag-5/R26 dedup, and Tag-9/8 status
                // derived incrementally alongside revision_evidence without duplicating raw frames.
                try execute("CREATE TABLE IF NOT EXISTS firmware_second_summary (source TEXT NOT NULL, unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(source, unix)) WITHOUT ROWID")
                // Bounded automatic continuous-activity & shadow gym-set persistence keyed per source and start unix.
                try execute("CREATE TABLE IF NOT EXISTS continuous_activity_session (source TEXT NOT NULL, start_unix INTEGER NOT NULL, sport TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(source, start_unix)) WITHOUT ROWID")
                try execute("CREATE TABLE IF NOT EXISTS shadow_gym_set (source TEXT NOT NULL, start_unix INTEGER NOT NULL, exercise TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(source, start_unix, exercise)) WITHOUT ROWID")
                try migrateShadowGymSetSchemaIfNeeded()
                try execute("CREATE TABLE IF NOT EXISTS history_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
                try execute("CREATE TABLE IF NOT EXISTS analysis_checkpoint (key TEXT PRIMARY KEY, fingerprint TEXT NOT NULL, result BLOB NOT NULL)")
                // Durable per-minute stress records. Keyed by (model_version, unix)
                // so a model-version bump invalidates affected minutes while
                // unchanged completed work is reused on replay.
                try execute("CREATE TABLE IF NOT EXISTS stress_minute (model_version INTEGER NOT NULL, device_id TEXT NOT NULL DEFAULT '', unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY (model_version, device_id, unix))")
                try migrateStressMinuteDeviceColumnIfNeeded()
                try execute("CREATE INDEX IF NOT EXISTS stress_minute_unix ON stress_minute(unix)")
                try execute("CREATE INDEX IF NOT EXISTS stress_minute_device_unix ON stress_minute(model_version, device_id, unix)")
                try execute("""
                    CREATE TABLE IF NOT EXISTS history_sequence_evidence (
                        device TEXT NOT NULL, sequence INTEGER NOT NULL,
                        unix INTEGER NOT NULL, inner BLOB NOT NULL,
                        PRIMARY KEY(device, sequence, unix, inner)
                    ) WITHOUT ROWID
                    """)
                try execute("""
                    CREATE TABLE IF NOT EXISTS history_burst_receipt (
                        device TEXT PRIMARY KEY, payload BLOB NOT NULL,
                        recovery_pending INTEGER NOT NULL
                    ) WITHOUT ROWID
                    """)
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
    deinit {
        finalizeHistoryStatements()
        sqlite3_close(db)
    }

    private func finalizeHistoryStatements() {
        for statement in historyStatements.values { sqlite3_finalize(statement) }
        historyStatements.removeAll()
    }

    private func historyStatement(_ query: HistoryStatement) throws -> OpaquePointer {
        if let existing = historyStatements[query] { return existing }
        let statement = try prepare(query.rawValue)
        historyStatements[query] = statement
        return statement
    }

    private func reset(_ statement: OpaquePointer) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    /// Decoded rows and their chunk token either commit together or roll back.
    @discardableResult
    func commit(_ rows: [V18Sample], token: String? = nil) throws -> Int {
        try commitReportingProgress(rows, token: token).changed
    }

    struct CommitProgress {
        var stepEvidenceChanged = false
        var changed = 0
        var newestInserted: Int?
        var earliestChangedUnix: Int?
        var transactionDurationSeconds: TimeInterval = 0
        var insertedOpticalSources: Set<String> = []
        var reconciledSequenceIndices: Set<UInt32> = []
        var burstCanAcknowledge = false
        var remainingBurstSequenceGaps: Int?
        // Populated only by an explicit persist-only empty-drain frontier query.
        var verifiedEmptyDrainFrontierUnix: Int? = nil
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

    enum RevisionTransport: String, Equatable {
        case live0x2B = "live_0x2B"
        case historical0x2F = "historical_0x2F"
    }

    enum RevisionValidationStatus: Equatable {
        case valid(revision: UInt8, packetType: UInt8, epoch: UInt32, subsec: UInt16, sequence: UInt32, transport: RevisionTransport)
        case rejected(reason: String)

        var isValid: Bool {
            if case .valid = self { return true }
            return false
        }
    }

    static func validateRevisionFrame(_ frame: [UInt8]) -> RevisionValidationStatus {
        guard (13...4096).contains(frame.count) else {
            return .rejected(reason: "invalid_length_\(frame.count)")
        }
        func u16(_ i: Int) -> UInt16 { UInt16(frame[i]) | (UInt16(frame[i + 1]) << 8) }
        func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | (UInt32(u16(i + 2)) << 16) }
        let packetType = frame[0]
        let revision = frame[1]
        let sequence = u32(3)
        let epoch = u32(7)
        let subsec = u16(11)
        guard subsec < 32768 else {
            return .rejected(reason: "invalid_subsec_\(subsec)")
        }
        func validateR16Structure() -> String? {
            guard frame.count == 1572, frame[1571] == 0 else { return "r16_invalid_structure" }
            let sampleCount = Int(u16(24))
            let leadCount = Int(frame[1526])
            guard sampleCount <= 500, leadCount <= 11 else { return "r16_invalid_structure" }
            return nil
        }
        func validateR17Structure() -> (error: String?, sampleCount: Int) {
            guard frame.count == 228, frame[226] == 0, frame[227] == 0 else {
                return ("r17_invalid_structure", 0)
            }
            let sampleCount = Int(u16(24))
            guard sampleCount <= 100 else { return ("r17_invalid_structure", 0) }
            return (nil, sampleCount)
        }
        func validateV21Structure() -> String? {
            guard frame.count == 1232 else { return "v21_bad_length_\(frame.count)" }
            let accelCount = Int(u16(16))
            let gyroCount = Int(u16(622))
            guard accelCount <= 100 else { return "v21_accel_count_gt_100_\(accelCount)" }
            guard gyroCount <= 100 else { return "v21_gyro_count_gt_100_\(gyroCount)" }
            guard accelCount > 0 || gyroCount > 0 else { return "v21_both_counts_zero" }
            return nil
        }
        func validateV20Structure() -> String? {
            guard frame.count == Gen5V20Record.innerLength else {
                return "v20_bad_length_\(frame.count)"
            }
            for idx in 0..<Gen5V20Record.numBlocks {
                let countOffset = Gen5V20Record.bodyStart + idx * Gen5V20Record.blockLength + 1
                if frame[countOffset] > 50 {
                    return "v20_invalid_structure"
                }
            }
            return nil
        }
        switch packetType {
        case 0x2B:
            switch revision {
            case 16:
                if let err = validateR16Structure() { return .rejected(reason: err) }
                guard epoch > 0 else { return .rejected(reason: "r16_zero_timestamp") }
                return .valid(revision: revision, packetType: packetType, epoch: epoch, subsec: subsec, sequence: sequence, transport: .live0x2B)
            case 17:
                let r17 = validateR17Structure()
                if let err = r17.error { return .rejected(reason: err) }
                guard epoch > 0 || r17.sampleCount > 0 else {
                    return .rejected(reason: "r17_control_or_zero_timestamp")
                }
                return .valid(revision: revision, packetType: packetType, epoch: epoch, subsec: subsec, sequence: sequence, transport: .live0x2B)
            case 21:
                if let err = validateV21Structure() { return .rejected(reason: err) }
                guard epoch > 0 else { return .rejected(reason: "v21_zero_timestamp") }
                return .valid(revision: revision, packetType: packetType, epoch: epoch, subsec: subsec, sequence: sequence, transport: .live0x2B)
            default:
                return .rejected(reason: "unsupported_live_revision_\(revision)")
            }
        case 0x2F:
            switch revision {
            case 16:
                if let err = validateR16Structure() { return .rejected(reason: err) }
                guard epoch > 0 else { return .rejected(reason: "r16_zero_timestamp") }
            case 17:
                let r17 = validateR17Structure()
                if let err = r17.error { return .rejected(reason: err) }
                guard epoch > 0 else { return .rejected(reason: "r17_zero_timestamp") }
            case 18:
                guard frame.count == 112 else { return .rejected(reason: "v18_bad_length_\(frame.count)") }
                guard epoch > 0 else { return .rejected(reason: "v18_zero_timestamp") }
            case 20:
                if let err = validateV20Structure() { return .rejected(reason: err) }
                guard epoch > 0 else { return .rejected(reason: "v20_zero_timestamp") }
            case 21:
                if let err = validateV21Structure() { return .rejected(reason: err) }
                guard epoch > 0 else { return .rejected(reason: "v21_zero_timestamp") }
            case 22:
                guard frame.count == Gen5V22Record.innerLength else {
                    return .rejected(reason: "v22_bad_length_\(frame.count)")
                }
                guard epoch > 0 else { return .rejected(reason: "v22_zero_timestamp") }
            case 24:
                // Vendor alias fixture compatibility (HistoryDatabaseTests).
                guard frame.count == 24 || frame.count == 112 else {
                    return .rejected(reason: "v24_bad_length_\(frame.count)")
                }
                guard epoch > 0 else { return .rejected(reason: "v24_zero_timestamp") }
            case 26:
                guard frame.count == 76 else { return .rejected(reason: "v26_bad_length_\(frame.count)") }
                guard epoch > 0 else { return .rejected(reason: "v26_zero_timestamp") }
            default:
                return .rejected(reason: "unsupported_historical_revision_\(revision)")
            }
            return .valid(revision: revision, packetType: packetType, epoch: epoch, subsec: subsec, sequence: sequence, transport: .historical0x2F)
        default:
            return .rejected(reason: String(format: "unsupported_packet_type_0x%02X", packetType))
        }
    }

    static func isPersistableRevisionFrame(_ frame: [UInt8]) -> Bool {
        validateRevisionFrame(frame).isValid
    }

    struct BurstCommit {
        let receipt: HistoryBurstReceipt
        let currentFrames: Set<Data>
        let archiveCandidates: Set<Data>
        let recoveredMarker: Bool
    }

    func pendingBurstReceipt(device: String, link: UUID, end: Data) throws -> HistoryBurstReceipt? {
        let st = try prepare("SELECT payload FROM history_burst_receipt WHERE device = ? AND recovery_pending = 1")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, device, -1, transient) == SQLITE_OK else { throw failure() }
        let status = sqlite3_step(st)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        let receipt = try decoder.decode(HistoryBurstReceipt.self, from: blob(st, column: 0))
        guard receipt.device == device, receipt.link == link, receipt.end == end,
              let count = HistoryBurstReceipt.frameCount(in: end), count > 0,
              Set(receipt.frameDigests).count == count else { return nil }
        return receipt
    }

    private func matchingStoredSample(_ inner: Data) throws -> V18Sample? {
        guard inner.count == 112, let sample = V18Decoder.decode(Array(inner)) else { return nil }
        let st = try historyStatement(.lookup)
        defer { reset(st) }
        sqlite3_bind_int64(st, 1, Int64(sample.unix))
        let status = sqlite3_step(st)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        let stored = try decoder.decode(V18Sample.self, from: blob(st, column: 0))
        return try encoder.encode(stored) == encoder.encode(sample) ? sample : nil
    }

    private func commitBurst(_ burst: BurstCommit, progress: inout CommitProgress) throws {
        let receipt = burst.receipt
        guard let inventory = try captureInventoryEntry(filename: receipt.capture),
              inventory.source == receipt.device, inventory.sourceConfidence == "explicit_runtime",
              let count = HistoryBurstReceipt.frameCount(in: receipt.end), count == receipt.frameDigests.count
        else { return }
        if burst.recoveredMarker {
            guard try pendingBurstReceipt(device: receipt.device, link: receipt.link, end: receipt.end) != nil else { return }
        }
        let lookup = try prepare("""
            SELECT inner FROM history_sequence_evidence
            WHERE device = ? AND sequence = ? AND unix = ?
            """)
        defer { sqlite3_finalize(lookup) }
        let boundedLookup = try prepare("""
            SELECT unix, inner FROM history_sequence_evidence
            WHERE device = ? AND sequence = ? AND unix >= ? AND unix <= ?
            """)
        defer { sqlite3_finalize(boundedLookup) }
        let insert = try prepare("INSERT OR IGNORE INTO history_sequence_evidence VALUES (?, ?, ?, ?)")
        defer { sqlite3_finalize(insert) }

        var matches: [UInt32: Set<Data>] = [:]
        for payload in burst.archiveCandidates {
            guard let sample = try matchingStoredSample(payload),
                  receipt.gaps[sample.header.recordIndex]?.matchesArchive(
                    unix: sample.unix, subsecQ15: sample.header.subsecQ15) == true else { continue }
            matches[sample.header.recordIndex, default: []].insert(payload)
        }
        for (index, window) in receipt.gaps {
            if let unix = window.expectedArchiveUnix ?? window.mixedRevisionEvidenceUnix,
               window.contains(unix) {
                guard sqlite3_bind_text(lookup, 1, receipt.device, -1, transient) == SQLITE_OK else { throw failure() }
                sqlite3_bind_int64(lookup, 2, Int64(index))
                sqlite3_bind_int64(lookup, 3, Int64(unix))
                var storedIdentities = 0
                while true {
                    let status = sqlite3_step(lookup)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw failure() }
                    storedIdentities += 1
                    let payload = try blob(lookup, column: 0)
                    // The primary key alone is insufficient. Re-decode the raw
                    // evidence and compare the entire sample with history_sample.
                    guard let sample = try matchingStoredSample(payload),
                          sample.header.recordIndex == index, sample.unix == unix else { continue }
                    let phase = sample.header.subsecQ15
                    if window.matchesArchive(unix: unix, subsecQ15: phase)
                        || (window.mixedRevisionEvidenceUnix == unix
                            && (phase == window.lowerSubsecQ15 || phase == window.upperSubsecQ15)) {
                        matches[index, default: []].insert(payload)
                    }
                }
                reset(lookup)
                if window.mixedRevisionEvidenceUnix != nil && storedIdentities != 1 {
                    matches[index] = nil
                    continue
                }
            } else if window.expectedArchiveUnix == nil,
                      window.expectedArchiveSubsecQ15 == nil,
                      window.lowerSubsecQ15 != nil,
                      window.upperSubsecQ15 != nil,
                      window.upperUnix > window.lowerUnix,
                      window.upperUnix - window.lowerUnix <= 4_096 {
                // Reconciled with PR #722 (3f007d6b): sub-second jitter across a burst gap
                // leaves expectedArchiveUnix nil. Only resolve from durable sequence evidence
                // when strictly inside the bounded (lower, upper) tuple window, every in-window
                // row (including corrupt/mismatched rows) resolves to one identity
                // (boundedIdentities == 1), recordIndex matches the gap key, and full payload
                // matches history_sample.
                var boundedIdentities = 0
                var sawInWindowRow = false
                guard sqlite3_bind_text(boundedLookup, 1, receipt.device, -1, transient) == SQLITE_OK else { throw failure() }
                sqlite3_bind_int64(boundedLookup, 2, Int64(index))
                sqlite3_bind_int64(boundedLookup, 3, Int64(window.lowerUnix))
                sqlite3_bind_int64(boundedLookup, 4, Int64(window.upperUnix))
                while true {
                    let status = sqlite3_step(boundedLookup)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw failure() }
                    let rowUnix = Int(sqlite3_column_int64(boundedLookup, 0))
                    let payload = try blob(boundedLookup, column: 1)
                    guard let header = V18Decoder.header(of: Array(payload)) else {
                        // Corrupt evidence inside [lowerUnix, upperUnix] fails closed.
                        sawInWindowRow = true
                        boundedIdentities += 1
                        continue
                    }
                    guard header.version == 18, Int(header.unix) == rowUnix else {
                        if window.containsLive(unix: Int(header.unix), subsecQ15: header.subsecQ15, sameSlotRetransmission: false)
                            || (window.lowerUnix < rowUnix && rowUnix < window.upperUnix) {
                            sawInWindowRow = true
                            boundedIdentities += 1
                        }
                        continue
                    }
                    guard window.containsLive(unix: Int(header.unix), subsecQ15: header.subsecQ15, sameSlotRetransmission: false) else {
                        continue
                    }
                    sawInWindowRow = true
                    boundedIdentities += 1
                    if let sample = try matchingStoredSample(payload),
                       sample.header.recordIndex == index,
                       window.containsLive(unix: sample.unix, subsecQ15: sample.header.subsecQ15, sameSlotRetransmission: false) {
                        matches[index, default: []].insert(payload)
                    }
                }
                reset(boundedLookup)
                if sawInWindowRow && boundedIdentities != 1 {
                    matches[index] = nil
                    continue
                }
            }
            if matches[index]?.count == 1 { progress.reconciledSequenceIndices.insert(index) }
        }
        let verifiedCandidates = progress.reconciledSequenceIndices.compactMap { matches[$0]?.first }
        for payload in burst.currentFrames.union(verifiedCandidates) {
            guard let sample = try matchingStoredSample(payload) else { continue }
            guard sqlite3_bind_text(insert, 1, receipt.device, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(insert, 2, Int64(sample.header.recordIndex)) == SQLITE_OK,
                  sqlite3_bind_int64(insert, 3, Int64(sample.unix)) == SQLITE_OK else { throw failure() }
            let bound = payload.withUnsafeBytes {
                sqlite3_bind_blob(insert, 4, $0.baseAddress, Int32($0.count), transient)
            }
            guard bound == SQLITE_OK else { throw failure() }
            guard sqlite3_step(insert) == SQLITE_DONE else { throw failure() }
            reset(insert)
        }

        let remaining = receipt.gaps.count - progress.reconciledSequenceIndices.count
        progress.remainingBurstSequenceGaps = remaining + (receipt.unboundedGaps ? 1 : 0)
        let clean = !receipt.unboundedGaps && remaining == 0
        progress.burstCanAcknowledge = clean
        let st = try prepare("""
            INSERT INTO history_burst_receipt(device, payload, recovery_pending) VALUES (?, ?, ?)
            ON CONFLICT(device) DO UPDATE SET payload = excluded.payload, recovery_pending = excluded.recovery_pending
            """)
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, receipt.device, -1, transient) == SQLITE_OK,
              sqlite3_bind_int(st, 3, !clean ? 1 : 0) == SQLITE_OK else { throw failure() }
        let data = try encoder.encode(receipt)
        let bound = data.withUnsafeBytes {
            sqlite3_bind_blob(st, 2, $0.baseAddress, Int32($0.count), transient)
        }
        guard bound == SQLITE_OK else { throw failure() }
        guard sqlite3_step(st) == SQLITE_DONE else { throw failure() }
    }

    func commitReportingProgress(_ rows: [V18Sample],
                                 token: String?,
                                 checkpoint: SyncCheckpoint? = nil,
                                 revisionBatches: [(source: String, frames: [[UInt8]])] = [],
                                 burst: BurstCommit? = nil,
                                 stepEvidence: [Int: DurableStepObservation] = [:]) throws -> CommitProgress {
        guard !rows.isEmpty || token != nil || checkpoint != nil || revisionBatches.contains(where: { !$0.frames.isEmpty }) else {
            return CommitProgress()
        }
        func commitBatch() throws -> CommitProgress {
            let started = Date()
            var result = try transaction {
                var progress = try insert(rows, stepEvidence: stepEvidence)
                for batch in revisionBatches where !batch.frames.isEmpty {
                    let outcome = try insertRevisionEvidenceChunked(source: batch.source, frames: batch.frames)
                    if outcome.opticalDirtyTouched,
                       let minU = outcome.opticalMinUnix,
                       let maxU = outcome.opticalMaxUnix {
                        try markOpticalRespiratoryBurstDirty(
                            source: batch.source,
                            minUnix: minU,
                            maxUnix: maxU
                        )
                        progress.insertedOpticalSources.insert(batch.source)
                    }
                }
                if let burst, let token,
                   token == burst.receipt.end.dropFirst(13).prefix(8).map({ String(format: "%02x", $0) }).joined() {
                    try commitBurst(burst, progress: &progress)
                }
                let permitToken = burst == nil || progress.burstCanAcknowledge
                if permitToken, let token { try setMetadata("last_history_chunk", value: token) }
                if var checkpoint {
                    if !permitToken { checkpoint.lastToken = nil }
                    if burst != nil {
                        checkpoint.sequenceGaps = max(checkpoint.sequenceGaps - progress.reconciledSequenceIndices.count,
                                                      progress.remainingBurstSequenceGaps ?? 0)
                        if checkpoint.sequenceGaps == 0 && checkpoint.missingPackets == 0 && checkpoint.corruptFrames == 0 {
                            checkpoint.incompleteReason = nil
                            checkpoint.missingRangesSummary = nil
                        }
                    }
                    try writeSyncCheckpoint(checkpoint, requireAdvance: burst != nil)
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

    private func writeSyncCheckpoint(_ cp: SyncCheckpoint, requireAdvance: Bool = false) throws {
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
            WHERE excluded.checkpoint_sequence > history_sync_checkpoint.checkpoint_sequence
               OR (? = 0 AND excluded.checkpoint_sequence = history_sync_checkpoint.checkpoint_sequence)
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
        guard sqlite3_bind_int(s, 21, requireAdvance ? 1 : 0) == SQLITE_OK else { throw failure() }
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure() }
        // SQLITE_DONE also describes a no-op UPSERT. Never publish a token
        // or authorize trim if this transaction lost the checkpoint race.
        if requireAdvance && sqlite3_changes(db) != 1 {
            throw Failure(message: "History burst did not advance the durable checkpoint")
        }
    }

    /// Distinguishes transient SQLITE_BUSY/LOCKED from actual SQLITE_CORRUPT (11) /
    /// SQLITE_NOTADB (26). Never silently deletes user history: quarantines corrupt
    /// originals, recovers raw samples into a staged DB, verifies row recovery before
    /// promoting, and rebuilds only disposable derived `analysis_checkpoint` rows.
    enum SafeRecoveryOutcome: Equatable {
        case healthy
        case transientLockPreserved
        /// Failure-only audit classification. Recovery must still throw its
        /// typed authority error; this is never a promoted database or rows.
        case authorityBlocked
        case recovered(quarantinedURL: URL, restoredRows: Int)
    }

    static func quickCheckIntegrity(at databaseURL: URL) -> (ok: Bool, isCorruption: Bool, errorCode: Int32) {
        let fm = FileManager.default
        let hasWAL = fm.fileExists(atPath: databaseURL.path + "-wal")
        let hasSHM = fm.fileExists(atPath: databaseURL.path + "-shm")
        var handle: OpaquePointer?
        let openRC: Int32
        if !hasWAL && !hasSHM {
            // A cleanly checkpointed WAL database without -wal/-shm sidecars cannot
            // allocate -shm under SQLITE_OPEN_READONLY; inspect the main file immutably.
            var escaped = databaseURL.path.replacingOccurrences(of: "%", with: "%25")
            escaped = escaped.replacingOccurrences(of: "?", with: "%3F")
            escaped = escaped.replacingOccurrences(of: "#", with: "%23")
            openRC = sqlite3_open_v2(
                "file:\(escaped)?immutable=1",
                &handle,
                SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,
                nil
            )
        } else {
            openRC = sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READONLY, nil)
        }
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
            restoredRowCount = max(recoveredRows.count, (try? staged.historySampleCount()) ?? recoveredRows.count)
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
        finalizeHistoryStatements()
        sqlite3_close(db)
        self.db = nil
    }

    func clearDerivedAnalysisCachesOnly() throws {
        try transaction {
            try execute("DELETE FROM analysis_checkpoint")
        }
    }

    /// Read-only storage telemetry (zero mutation, safe while inspecting backups/diagnostics).
    func storageMetrics() throws -> StorageMetrics {
        func int64Pragma(_ sql: String) throws -> Int64 {
            let st = try prepare(sql)
            defer { sqlite3_finalize(st) }
            guard sqlite3_step(st) == SQLITE_ROW else { return 0 }
            return sqlite3_column_int64(st, 0)
        }
        let walPath = databaseURL.path + "-wal"
        let walSize = ((try? FileManager.default.attributesOfItem(atPath: walPath)[.size]) as? NSNumber)?.int64Value ?? 0
        return StorageMetrics(
            pageCount: try int64Pragma("PRAGMA page_count"),
            pageSize: try int64Pragma("PRAGMA page_size"),
            freelistCount: try int64Pragma("PRAGMA freelist_count"),
            autoVacuumMode: Int(try int64Pragma("PRAGMA auto_vacuum")),
            walBytes: walSize
        )
    }

    /// Call only from the serialized archive writer while sync is idle. Passive
    /// checkpointing never deletes raw records or guarantees file-size savings.
    func performIdleMaintenance(
        isSyncActive: Bool,
        isCharging: Bool,
        walCheckpointThresholdBytes: Int64 = 8 * 1024 * 1024,
        incrementalVacuumFreelistThresholdBytes: Int64 = 4 * 1024 * 1024,
        incrementalVacuumMaxPages: Int = 256
    ) throws -> IdleMaintenanceOutcome {
        guard !isSyncActive else { return .skippedSyncActive }
        let before = try storageMetrics()
        let shouldCheckpoint = before.walBytes >= walCheckpointThresholdBytes
        let shouldVacuum = isCharging
            && before.autoVacuumMode == 2
            && before.freelistBytes >= incrementalVacuumFreelistThresholdBytes
            && incrementalVacuumMaxPages > 0
        guard shouldCheckpoint || shouldVacuum else {
            return .skippedBelowThreshold(before)
        }
        guard let db else { return .walCheckpointUnavailable(before) }
        guard sqlite3_db_readonly(db, "main") == 0 else { return .skippedReadOnly(before) }
        var logFrames: Int32 = 0
        var checkpointedFrames: Int32 = 0
        if shouldCheckpoint {
            // Explicitly name main; SQLite leaves the counts undefined for nil.
            let rc = sqlite3_wal_checkpoint_v2(db, "main", SQLITE_CHECKPOINT_PASSIVE, &logFrames, &checkpointedFrames)
            if rc == SQLITE_BUSY { return .walCheckpointBusy(before) }
            guard rc == SQLITE_OK else { throw failure() }
            guard checkpointedFrames >= 0, logFrames >= checkpointedFrames else {
                return .walCheckpointUnavailable(before)
            }
            if checkpointedFrames < logFrames {
                return .walCheckpointPartial(
                    before: before, logFrames: logFrames, checkpointedFrames: checkpointedFrames
                )
            }
        }
        if shouldVacuum {
            try execute("PRAGMA incremental_vacuum(\(incrementalVacuumMaxPages))")
        }
        return .completed(
            before: before,
            walLogFrames: logFrames,
            walCheckpointedFrames: checkpointedFrames,
            ranIncrementalVacuum: shouldVacuum
        )
    }

    /// Keep the original JSON intact. The migration marker commits with its
    /// rows, so interruption cannot mark a partially imported file as complete.
    func migrateLegacyJSON(at url: URL) throws {
        guard try metadata("legacy_json_imported") == nil else { return }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try transaction {
                // Check again inside the transaction to avoid racing a second
                // connection that just completed the same migration.
                guard try metadata("legacy_json_imported") == nil else { return }
                var batch: [V18Sample] = []
                var encodedBytes = 0
                let batchLimit = 256
                let byteLimit = 1024 * 1024
                func flushBatch() throws {
                    guard !batch.isEmpty else { return }
                    _ = try self.insert(batch)
                    batch.removeAll(keepingCapacity: true)
                    encodedBytes = 0
                }
                try LegacyJSONObjectArray.read(url) { data in
                    if batch.count >= batchLimit || encodedBytes > byteLimit - data.count {
                        try flushBatch()
                    }
                    let row = try autoreleasepool { try self.decoder.decode(V18Sample.self, from: data) }
                    batch.append(row)
                    encodedBytes += data.count
                    if encodedBytes >= byteLimit { try flushBatch() }
                }
                try flushBatch()
                // The parser has now validated the entire outer array, including
                // the last delimiter and trailing bytes. A failure rolls back
                // every earlier batch; original legacy bytes remain untouched.
                try setMetadata("legacy_json_imported", value: "1")
            }
        } catch let error as DecodingError {
            // Hash in chunks; do not allocate the malformed file just to name
            // its evidence copy. Keep raw BLE writes available and retry later.
            let hash = try PersistenceDiagnostics.fileRecord(url, relativePath: url.lastPathComponent).sha256
            let backup = url.deletingPathExtension().appendingPathExtension("invalid-\(hash).json")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.copyItem(at: url, to: backup)
            }
            BLEDiagnosticLog.shared.log("legacy JSON migration deferred: \(error.localizedDescription)")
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

    /// Read-model diagnostics only. The wall clock bound is not peer clock
    /// attestation; timestamp eligibility never establishes archival coverage,
    /// canonical settlement, or any right to trim/ACK history. Keep invalid raw
    /// keys and their payloads intact for later recovery and inspection.
    struct RetainedTimestampEligibility: Equatable {
        // This is a raw SQL key, not a decoded or verified sample.
        let newestEligibleUnix: Int?
        let outsidePlausibleRange: Int64
        let beyondReference: Int64
    }

    func retainedTimestampEligibility(atOrBefore reference: Int) throws -> RetainedTimestampEligibility {
        let minimum = DataRangeResponse.minPlausibleUnix
        let maximum = DataRangeResponse.maxPlausibleUnix
        let upper = min(reference, maximum)
        // One SQLite snapshot. Every subquery uses the indexed INTEGER key;
        // no payload decode, full-archive allocation, or mutation.
        let statement = try prepare("""
            SELECT
                (SELECT MAX(unix) FROM history_sample WHERE unix BETWEEN ?1 AND ?3),
                (SELECT COUNT(*) FROM history_sample WHERE unix < ?1) +
                    (SELECT COUNT(*) FROM history_sample WHERE unix > ?2),
                (SELECT COUNT(*) FROM history_sample WHERE unix BETWEEN ?1 AND ?2 AND unix > ?3)
            """)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(minimum))
        sqlite3_bind_int64(statement, 2, Int64(maximum))
        sqlite3_bind_int64(statement, 3, Int64(upper))
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
        let tail = sqlite3_column_type(statement, 0) == SQLITE_NULL ? nil : Int(exactly: sqlite3_column_int64(statement, 0))
        return RetainedTimestampEligibility(newestEligibleUnix: tail,
            outsidePlausibleRange: sqlite3_column_int64(statement, 1),
            beyondReference: sqlite3_column_int64(statement, 2))
    }

    /// Explicit opt-in bounded read model, for display/research consumers only.
    /// Anchor the window to the latest timestamp-eligible raw key, not the
    /// unrestricted MAX(unix). Reject inconsistent payload identity instead
    /// of silently skipping it. No caller may substitute these rows for a
    /// successful full/canonical hydration or a verified durable frontier.
    func timestampEligibleRecentSamples(windowSeconds: Int, atOrBefore reference: Int) throws -> [V18Sample] {
        let minimum = DataRangeResponse.minPlausibleUnix
        let upper = min(reference, DataRangeResponse.maxPlausibleUnix)
        guard upper >= minimum else { return [] }
        let statement = try prepare("""
            SELECT unix,payload FROM history_sample
            WHERE unix BETWEEN MAX(?1, (SELECT MAX(unix) FROM history_sample WHERE unix BETWEEN ?1 AND ?2) - ?3) AND ?2
            ORDER BY unix
            """)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(minimum))
        sqlite3_bind_int64(statement, 2, Int64(upper))
        sqlite3_bind_int64(statement, 3, Int64(min(max(0, windowSeconds), SleepUpgradeReconciliation.maxUpgradeHydrationWindowSeconds)))
        var samples: [V18Sample] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return samples }
            guard status == SQLITE_ROW else { throw failure() }
            let sample = try autoreleasepool { try decoder.decode(V18Sample.self, from: blob(statement, column: 1)) }
            guard sample.header.version == 18, Int64(sample.unix) == sqlite3_column_int64(statement, 0) else {
                throw Failure(message: "Timestamp-eligible history has an inconsistent record identity.")
            }
            samples.append(sample)
        }
    }

    func newestHistoryUnix() throws -> Int? {
        let statement = try historyStatement(.tail)
        defer { reset(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// Read one exact key/payload pair from the existing personal history.
    /// This is projection admission only, never a peer or ACK frontier.
    func verifiedCanonicalProjectionTail(atOrBefore now: Int) throws -> Int? {
        let statement = try prepare("SELECT unix,payload FROM history_sample ORDER BY unix DESC LIMIT 1")
        defer { sqlite3_finalize(statement) }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        guard let unix = Int(exactly: sqlite3_column_int64(statement, 0)),
              (DataRangeResponse.minPlausibleUnix...DataRangeResponse.maxPlausibleUnix).contains(unix),
              unix <= now else {
            throw Failure(message: "Retained metrics tail has an unverified timestamp.")
        }
        let sample = try decoder.decode(V18Sample.self, from: blob(statement, column: 1))
        guard sample.header.version == 18, sample.unix == unix else {
            throw Failure(message: "Retained metrics tail has an inconsistent record identity.")
        }
        return unix
    }

    /// A cold launch must not rely on hydrated samples or the unscoped
    /// global V18 tail to prove that this band is caught up. Only use a
    /// clean, device-attributed durable checkpoint whose exact row still
    /// exists in SQLite. This is a frontier, not a completeness certificate.
    func verifiedEmptyDrainFrontier(for deviceID: String) throws -> Int? {
        guard !deviceID.isEmpty, let checkpoint = try latestSyncCheckpoint(),
              checkpoint.deviceIdentifier == deviceID,
              checkpoint.checkpointSequence > 0,
              checkpoint.durableRecords > 0,
              checkpoint.receivedRecords >= checkpoint.durableRecords,
              checkpoint.missingPackets == 0, checkpoint.sequenceGaps == 0,
              checkpoint.corruptFrames == 0, checkpoint.unknownRecords == 0,
              checkpoint.incompleteReason == nil,
              let frontier = checkpoint.contiguousDurableUnix, frontier > 0,
              checkpoint.newestUnix == frontier,
              let oldest = checkpoint.oldestUnix, oldest <= frontier else { return nil }
        let rows = try samples(from: frontier, through: frontier)
        return rows.count == 1 && rows.first?.unix == frontier ? frontier : nil
    }

    /// One row of immutable prior positive checkpoint evidence, scoped only to
    /// an adjacent warm authenticated drain. This is not an ACK receipt.
    struct PriorEmptyDrainFrontier: Equatable, Sendable {
        let deviceID: String
        let checkpointSequence: UInt64
        let frontierUnix: Int
        let payloadDigest: Data
    }

    struct EmptyDrainFrontierRecheck: Equatable, Sendable {
        let prior: PriorEmptyDrainFrontier
        let emptyCheckpointSequence: UInt64
        let acknowledgedToken: String
    }

    /// Read the old positive checkpoint and its exact SQLite row under one
    /// statement snapshot, before the next empty transfer overwrites the
    /// transport counters. All original positive-frontier conditions remain.
    func priorEmptyDrainFrontier(for deviceID: String, checkpointSequence: UInt64) throws -> PriorEmptyDrainFrontier? {
        guard !deviceID.isEmpty, checkpointSequence > 0, checkpointSequence <= UInt64(Int64.max) else { return nil }
        let statement = try prepare("""
            SELECT c.contiguous_durable_unix, s.payload
            FROM history_sync_checkpoint AS c
            JOIN history_sample AS s ON s.unix = c.contiguous_durable_unix
            WHERE c.id = 1 AND c.device_identifier = ? AND c.checkpoint_sequence = ?
              AND c.durable_records > 0 AND c.received_records >= c.durable_records
              AND c.missing_packets = 0 AND c.sequence_gaps = 0
              AND c.corrupt_frames = 0 AND c.unknown_records = 0 AND c.incomplete_reason IS NULL
              AND c.contiguous_durable_unix > 0 AND c.newest_unix = c.contiguous_durable_unix
              AND c.oldest_unix <= c.contiguous_durable_unix
            """)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, deviceID, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(statement, 2, Int64(checkpointSequence)) == SQLITE_OK else { throw failure() }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        let frontierUnix = Int(sqlite3_column_int64(statement, 0))
        let payload = try blob(statement, column: 1)
        let sample = try decoder.decode(V18Sample.self, from: payload)
        guard sample.header.version == 18, sample.unix == frontierUnix else { return nil }
        return .init(deviceID: deviceID, checkpointSequence: checkpointSequence, frontierUnix: frontierUnix,
                     payloadDigest: Data(SHA256.hash(data: payload)))
    }

    /// A validated current empty checkpoint must still be the exact one
    /// acknowledged by the active transfer; even a same-second row replacement
    /// invalidates the earlier proof. No transport checkpoint is rewritten here.
    func reverifiedEmptyDrainFrontier(_ recheck: EmptyDrainFrontierRecheck) throws -> Int? {
        let prior = recheck.prior
        guard !prior.deviceID.isEmpty, prior.frontierUnix > 0, prior.payloadDigest.count == 32,
              prior.checkpointSequence > 0,
              recheck.emptyCheckpointSequence > prior.checkpointSequence,
              recheck.emptyCheckpointSequence <= UInt64(Int64.max),
              !recheck.acknowledgedToken.isEmpty else { return nil }
        let statement = try prepare("""
            SELECT s.payload
            FROM history_sync_checkpoint AS c
            JOIN history_sample AS s ON s.unix = c.contiguous_durable_unix
            WHERE c.id = 1 AND c.device_identifier = ? AND c.checkpoint_sequence = ?
              AND c.last_token = ? AND c.received_records = 0 AND c.durable_records = 0
              AND c.missing_packets = 0 AND c.sequence_gaps = 0
              AND c.corrupt_frames = 0 AND c.unknown_records = 0 AND c.incomplete_reason IS NULL
              AND c.contiguous_durable_unix = ? AND c.newest_unix = c.contiguous_durable_unix
              AND c.oldest_unix <= c.contiguous_durable_unix
            """)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, prior.deviceID, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(statement, 2, Int64(recheck.emptyCheckpointSequence)) == SQLITE_OK,
              sqlite3_bind_text(statement, 3, recheck.acknowledgedToken, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(statement, 4, Int64(prior.frontierUnix)) == SQLITE_OK else { throw failure() }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        let payload = try blob(statement, column: 0)
        guard Data(SHA256.hash(data: payload)) == prior.payloadDigest else { return nil }
        let sample = try decoder.decode(V18Sample.self, from: payload)
        return sample.header.version == 18 && sample.unix == prior.frontierUnix ? prior.frontierUnix : nil
    }

    func samples(from start: Int, through end: Int) throws -> [V18Sample] {
        let statement = try historyStatement(.range)
        defer { reset(statement) }
        sqlite3_bind_int64(statement, 1, Int64(start))
        sqlite3_bind_int64(statement, 2, Int64(end))
        return try readSamples(statement)
    }
    /// A stable SQLite cursor, with bounded decoded batches. Use for archive
    /// operations whose results need not be materialized simultaneously.
    /// Callback must consume the batch synchronously without re-entering this
    /// connection. A thrown error finalizes the cursor and releases its snapshot.
    func forEachSampleBatch(from start: Int, through end: Int, batchSize: Int = 2000,
                            _ accept: ([V18Sample]) throws -> Void) throws {
        guard start <= end else { return }
        let statement = try prepare(HistoryStatement.range.rawValue)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(start))
        sqlite3_bind_int64(statement, 2, Int64(end))
        try streamDecodedBatches(V18Sample.self, statement: statement, batchSize: batchSize, accept)
    }

    /// Require one committed history row for every second in the half-open night.
    /// The primary key makes retries unable to hide a missing second.
    func hasCompleteOxygenCoverage(in night: NightSpan, analyzedSeconds: Int) throws -> Bool {
        guard night.startUnix >= 0, night.endUnix > night.startUnix else { return false }
        let expected = night.endUnix - night.startUnix
        guard analyzedSeconds == expected else { return false }
        let statement = try prepare("SELECT COUNT(*) FROM history_sample WHERE unix >= ? AND unix < ?")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(night.startUnix))
        sqlite3_bind_int64(statement, 2, Int64(night.endUnix))
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
        return sqlite3_column_int64(statement, 0) == Int64(expected)
    }

    /// Research-only archive bounds; not a continuous coverage assertion.
    func researchSampleBounds() throws -> ClosedRange<Int>? {
        let s = try prepare("SELECT MIN(unix), MAX(unix) FROM history_sample")
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { throw failure() }
        guard sqlite3_column_type(s, 0) != SQLITE_NULL,
              sqlite3_column_type(s, 1) != SQLITE_NULL else { return nil }
        let first = Int(sqlite3_column_int64(s, 0))
        let last = Int(sqlite3_column_int64(s, 1))
        return first <= last ? first...last : nil
    }

    // Explicit research archive, isolated from strict production revision_evidence,
    // derived-cache invalidation, physiological inputs and BLE ACK state.
    private func prepareResearchRevisionEvidence() throws {
        try execute("CREATE TABLE IF NOT EXISTS research_revision_evidence (source TEXT NOT NULL, revision INTEGER NOT NULL, epoch INTEGER NOT NULL, subsec INTEGER NOT NULL, sequence INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(source, revision, epoch, subsec, sequence, payload)) WITHOUT ROWID")
    }

    private func researchTableExists() throws -> Bool {
        let st = try prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='research_revision_evidence'")
        defer { sqlite3_finalize(st) }
        let status = sqlite3_step(st)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw failure() }
        return status == SQLITE_ROW
    }

    /// Caller must supply CRC-verified inner frames. This is a raw research
    /// envelope store, not admission to the production revision decoder.
    @discardableResult
    func commitResearchRevisionEvidence(source: String, frames: [[UInt8]]) throws -> Int {
        let allowed: Set<UInt8> = [9, 10, 11, 12, 16, 17, 19, 20, 21, 22, 24, 25, 26]
        guard source.hasPrefix("capture:"), source.utf8.count <= 128, !source.utf8.contains(0),
              frames.count <= 128, frames.reduce(0, { $0 + $1.count }) <= 1_048_576,
              frames.allSatisfy({ (13...4096).contains($0.count) && $0[0] == 0x2f &&
                  allowed.contains($0[1]) && V18Decoder.header(of: $0).map { $0.subsecQ15 < 32768 } == true }) else {
            throw Failure(message: "Invalid isolated research envelope batch")
        }
        try prepareResearchRevisionEvidence()
        return try transaction {
            let st = try prepare("INSERT OR IGNORE INTO research_revision_evidence(source, revision, epoch, subsec, sequence, payload) VALUES (?, ?, ?, ?, ?, ?)")
            defer { sqlite3_finalize(st) }
            var inserted = 0
            for frame in frames {
                guard let header = V18Decoder.header(of: frame) else { throw failure() }
                sqlite3_reset(st); sqlite3_clear_bindings(st)
                guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int(st, 2, Int32(header.version)) == SQLITE_OK,
                      sqlite3_bind_int64(st, 3, Int64(header.unix)) == SQLITE_OK,
                      sqlite3_bind_int(st, 4, Int32(header.subsecQ15)) == SQLITE_OK,
                      sqlite3_bind_int64(st, 5, Int64(header.recordIndex)) == SQLITE_OK else { throw failure() }
                let data = Data(frame)
                let status = data.withUnsafeBytes {
                    sqlite3_bind_blob(st, 6, $0.baseAddress, Int32(data.count), transient)
                }
                guard status == SQLITE_OK, sqlite3_step(st) == SQLITE_DONE else { throw failure() }
                inserted += Int(sqlite3_changes(db))
            }
            return inserted
        }
    }

    func researchRevisionEvidenceLatest(source: String, revision: UInt8) throws -> Double? {
        guard try researchTableExists() else { return nil }
        let st = try prepare("SELECT epoch, subsec FROM research_revision_evidence WHERE source = ? AND revision = ? ORDER BY epoch DESC, subsec DESC LIMIT 1")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
              sqlite3_bind_int(st, 2, Int32(revision)) == SQLITE_OK else { throw failure() }
        let status = sqlite3_step(st)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        return Double(sqlite3_column_int64(st, 0)) + Double(sqlite3_column_int(st, 1)) / 32768
    }

    /// Ordered, cursor-based research reader. Deliberately reads the isolated
    /// table only; no cross-device pooling or mutation of production records.
    func visitRevisionEvidence(_ visit: (String, [UInt8]) throws -> Bool) throws -> Bool {
        guard try researchTableExists() else { return true }
        let st = try prepare("SELECT source, payload FROM research_revision_evidence ORDER BY source, revision, epoch, subsec, sequence, payload")
        defer { sqlite3_finalize(st) }
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return true }
            guard status == SQLITE_ROW, let source = sqlite3_column_text(st, 0),
                  (13...4096).contains(Int(sqlite3_column_bytes(st, 1))) else { throw failure() }
            if try !visit(String(cString: source), [UInt8](blob(st, column: 1))) { return false }
        }
    }

    /// Bounded header-time research read. Keep archive tiers and capture identities
    /// separate so a live row and an imported copy cannot be stitched together.
    func visitRecordedSensorEvidence(startUnix: Int, endUnix: Int,
                                     _ visit: (String, [UInt8]) throws -> Bool) throws -> Bool {
        guard startUnix >= 0, endUnix > startUnix, endUnix - startUnix <= 26 * 3600 else {
            throw Failure(message: "Invalid recorded sensor window")
        }
        func read(_ table: String, prefix: String) throws -> Bool {
            let st = try prepare("SELECT source, payload FROM \(table) WHERE revision != 18 AND epoch >= ? AND epoch < ? ORDER BY source, revision, epoch, subsec, sequence, payload")
            defer { sqlite3_finalize(st) }
            guard sqlite3_bind_int64(st, 1, Int64(startUnix)) == SQLITE_OK,
                  sqlite3_bind_int64(st, 2, Int64(endUnix)) == SQLITE_OK else { throw failure() }
            while true {
                let status = sqlite3_step(st)
                if status == SQLITE_DONE { return true }
                guard status == SQLITE_ROW, let source = sqlite3_column_text(st, 0),
                      (13...4096).contains(Int(sqlite3_column_bytes(st, 1))) else { throw failure() }
                if try !visit(prefix + String(cString: source), [UInt8](blob(st, column: 1))) { return false }
            }
        }
        guard try read("revision_evidence", prefix: "band/") else { return false }
        guard try researchTableExists() else { return true }
        return try read("research_revision_evidence", prefix: "research/")
    }

    /// Dedicated routes do not have a verified shared historical clock.
    /// Preserve CRC-verified payloads in capture order, never as V18 samples.
    func prepareSupplementalRoutes() throws {
        try execute("CREATE TABLE IF NOT EXISTS supplemental_route (source TEXT NOT NULL, ordinal INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(source, ordinal, payload)) WITHOUT ROWID")
    }

    @discardableResult
    func commitSupplementalRoutes(source: String, records: [SupplementalRoutes.Record]) throws -> Int {
        guard !source.isEmpty, source.utf8.count <= 128, !source.utf8.contains(0),
              records.count <= 16,
              records.allSatisfy({ $0.ordinal > 0 && (4...65_520).contains($0.bytes.count) && SupplementalRoutes.accepts($0.bytes) }),
              records.reduce(0, { $0 + $1.bytes.count }) <= 1_048_576 else {
            throw Failure(message: "Invalid supplemental route batch")
        }
        return try transaction {
            let st = try prepare("INSERT OR IGNORE INTO supplemental_route(source, ordinal, payload) VALUES (?, ?, ?)")
            defer { sqlite3_finalize(st) }
            var changed = 0
            for record in records {
                sqlite3_reset(st); sqlite3_clear_bindings(st)
                guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(st, 2, Int64(record.ordinal)) == SQLITE_OK else { throw failure() }
                let data = Data(record.bytes)
                let status = data.withUnsafeBytes {
                    sqlite3_bind_blob(st, 3, $0.baseAddress, Int32(data.count), transient)
                }
                guard status == SQLITE_OK, sqlite3_step(st) == SQLITE_DONE else { throw failure() }
                changed += Int(sqlite3_changes(db))
            }
            return changed
        }
    }

    func visitSupplementalRoutes(_ visit: (String, Int, [UInt8]) throws -> Bool) throws -> Bool {
        let exists = try prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='supplemental_route'")
        let status = sqlite3_step(exists)
        sqlite3_finalize(exists)
        if status == SQLITE_DONE { return true }
        guard status == SQLITE_ROW else { throw failure() }
        let st = try prepare("SELECT source, ordinal, payload FROM supplemental_route ORDER BY source, ordinal, payload")
        defer { sqlite3_finalize(st) }
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return true }
            guard status == SQLITE_ROW, let source = sqlite3_column_text(st, 0),
                  (4...65_520).contains(Int(sqlite3_column_bytes(st, 2))) else { throw failure() }
            let ordinal = Int(sqlite3_column_int64(st, 1))
            guard ordinal > 0 else { throw Failure(message: "Invalid supplemental route ordinal") }
            if try !visit(String(cString: source), ordinal, [UInt8](blob(st, column: 2))) { return false }
        }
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
        guard let data = try cachedPayload(key: key, fingerprint: fingerprint) else { return nil }
        return try? decoder.decode(type, from: data) // Obsolete derived caches may be recomputed.
    }

    /// Share the exact persisted bytes with the memory cache, without a second encode.
    func cachedPayload(key: String, fingerprint: String) throws -> Data? {
        let s = try prepare("SELECT result FROM analysis_checkpoint WHERE key = ? AND fingerprint = ?")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, key, -1, transient); sqlite3_bind_text(s, 2, fingerprint, -1, transient)
        let status = sqlite3_step(s)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        return try blob(s, column: 0)
    }

    func cache<T: Encodable>(_ result: T, key: String, fingerprint: String) throws {
        try cacheEncoded(encoder.encode(result), key: key, fingerprint: fingerprint)
    }

    /// Encoded checkpoint supplied by the same analysis worker.
    func cacheEncoded(_ data: Data, key: String, fingerprint: String) throws {
        let s = try prepare("INSERT INTO analysis_checkpoint (key, fingerprint, result) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET fingerprint=excluded.fingerprint, result=excluded.result WHERE analysis_checkpoint.fingerprint IS NOT excluded.fingerprint OR analysis_checkpoint.result IS NOT excluded.result")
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
                        revisionArchive: URL? = nil,
                        verifiedStandaloneRestore: Bool = false,
                        documentsCapturesDirectory: URL? = nil,
                        backupCapturesDirectory: URL? = nil,
                        legacyJSON: URL? = nil,
                        allowMalformedLegacy: Bool = false,
                        accompanyingWrites: () throws -> Void) throws {
        // Keep eligibility keys on SQLite's temporary storage rather than
        // retaining every restored second in a Swift collection.
        if legacyJSON != nil { try execute("PRAGMA temp_store=FILE") }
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
                // Missing restored raw rows start unowned. Their exact source
                // receipt, if any, is reconciled below in this transaction.
                _ = try insert(missing, recordUnattributedStepEvidence: false)
            }
            // The last lookup may still be positioned on SQLITE_ROW. Reset
            // it before temporary-schema DDL in the legacy savepoint.
            sqlite3_reset(lookup)
            if let legacyJSON {
                try restoreLegacyJSON(at: legacyJSON, allowMalformed: allowMalformedLegacy)
            }
            try liveRRStream { _ = try insertLiveRR($0) }
            if let revisionArchive {
                func restoreEvidence(from incoming: HistoryDatabase) throws {
                    try restoreRevisionEvidence(
                        from: incoming,
                        documentsCapturesDirectory: documentsCapturesDirectory,
                        backupCapturesDirectory: backupCapturesDirectory
                    )
                    try restoreDurableStepEvidence(from: incoming)
                }
                if verifiedStandaloneRestore {
                    try Self.withVerifiedStandaloneRestoreSource(revisionArchive, restoreEvidence)
                } else {
                    // Existing generic/internal restore callers may hold an
                    // active archive writer. Keep their normal WAL reader.
                    let incoming = try HistoryDatabase(url: revisionArchive, readOnly: true)
                    try restoreEvidence(from: incoming)
                }
            }
            try accompanyingWrites()
            try setMetadata("restore:" + token, value: "committed")
        }
    }

    /// Transfer only an actual archived receipt tied to its exact source and
    /// selected raw payload. Older backups carry no such proof. Existing
    /// target raw rows retain their ordinary precedence; a conflict can only
    /// reduce the source-qualified claim, never replace health history.
    private func restoreDurableStepEvidence(from incoming: HistoryDatabase) throws {
        guard transactionDepth > 0 else { throw Failure(message: "Step evidence restore requires transaction") }
        guard try incoming.hasTable("durable_step_observation_v1") else { return }
        let read = try incoming.prepare("""
            SELECT e.unix, e.device_identifier, e.state, e.counter, e.selector, h.payload
            FROM durable_step_observation_v1 AS e
            LEFT JOIN history_sample AS h ON h.unix = e.unix
            ORDER BY e.unix
            """)
        defer { sqlite3_finalize(read) }
        let retained = try prepare("SELECT payload FROM history_sample WHERE unix = ?")
        defer { sqlite3_finalize(retained) }
        var batch: [Int: DurableStepObservation] = [:]
        var identical: Set<Int> = []
        var previousUnix: Int?
        func flush() throws {
            guard !batch.isEmpty else { return }
            _ = try commitDurableStepEvidence(batch, selectedSeconds: identical)
            batch.removeAll(keepingCapacity: true)
            identical.removeAll(keepingCapacity: true)
        }
        while true {
            let status = sqlite3_step(read)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW, sqlite3_column_type(read, 0) == SQLITE_INTEGER,
                  sqlite3_column_type(read, 5) == SQLITE_BLOB else {
                throw Failure(message: "Step backup receipt has no source raw row")
            }
            let unix = Int(sqlite3_column_int64(read, 0))
            guard previousUnix.map({ $0 < unix }) ?? true else {
                throw Failure(message: "Duplicate step backup receipt")
            }
            previousUnix = unix
            let row = try incoming.readDurableStepObservation(read, unix: unix, column: 1)
            let payload = try incoming.blob(read, column: 5)
            let decoded = try incoming.decoder.decode(V18Sample.self, from: payload)
            guard unix > 0, decoded.header.version == 18, decoded.unix == unix,
                  row.state == .barrier || row.matchesSelectedSample(decoded) else {
                throw Failure(message: "Step backup receipt contradicts source raw row")
            }
            sqlite3_reset(retained); sqlite3_clear_bindings(retained)
            guard sqlite3_bind_int64(retained, 1, Int64(unix)) == SQLITE_OK,
                  sqlite3_step(retained) == SQLITE_ROW else {
                throw Failure(message: "Step backup receipt has no retained raw row")
            }
            batch[unix] = row
            if try blob(retained, column: 0) == payload { identical.insert(unix) }
            if batch.count >= 256 { try flush() }
        }
        try flush()
    }

    func rolledBackRestore(token: String) throws -> Bool {
        guard let db, sqlite3_get_autocommit(db) != 0 else { return false }
        return try metadata("restore:" + token) == nil
    }

    struct RejectedRRPreference: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Permanent invalid source evidence in a checksummed backup. Activation
    /// must roll back before the preserved input can leave the startup path.
    struct RejectedRevisionAuthority: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Called only while adopting a previously absent legacy preference, inside
    /// the restore transaction. An RR count (including zero) is not an import
    /// receipt. Nor does the destination's receipt certify an incoming cache.
    func restoreAdoptedLiveRRPreference(_ data: Data, source: URL?,
                                        verifiedStandaloneRestore: Bool = false) throws {
        guard transactionDepth > 0 else { throw Failure(message: "R-R restore requires the enclosing restore transaction.") }
        if let source, verifiedStandaloneRestore {
            try Self.withVerifiedStandaloneRestoreSource(source) { archive in
                try restoreAdoptedLiveRRPreference(data, archive: archive)
            }
        } else {
            try restoreAdoptedLiveRRPreference(data, archive: source.map { try HistoryDatabase(url: $0, readOnly: true) })
        }
    }

    private func restoreAdoptedLiveRRPreference(_ data: Data, archive: HistoryDatabase?) throws {
        let key = "legacy_live_rr_preferences_imported"
        let hasRR = try archive?.hasTable("live_rr_record") == true
        if hasRR, let archive, try archive.hasTable("history_meta"),
           let receipt = try archive.metadata(key) {
            guard receipt == "1" else { throw RejectedRRPreference(message: "Unrecognized R-R migration receipt.") }
            // Native notifications were restored by their actual IDs. Do not
            // manufacture additional legacy IDs from their post-migration cache.
            try setMetadata(key, value: "1")
            return
        }
        // For an unreceipted source, retain novel preference samples with
        // their usual deterministic legacy IDs. A sample already represented
        // in the source's native rows is not proof of another notification.
        let matched = try hasRR ? archive?.prepare("SELECT payload FROM live_rr_record WHERE unix = ?") : nil
        defer { sqlite3_finalize(matched) }
        let retained = try hasRR ? prepare("SELECT payload FROM live_rr_record WHERE source_id = ?") : nil
        defer { sqlite3_finalize(retained) }
        try LegacyJSONArrayReader.forEachBatch(LiveSample.self, data: data) { rows in
            var missing: [LiveRRRecord] = []
            for sample in rows {
                var represented = false
                if let matched, let retained, let archive {
                    sqlite3_reset(matched)
                    guard sqlite3_bind_int64(matched, 1, Int64(sample.unix)) == SQLITE_OK else { throw archive.failure() }
                    while true {
                        let status = sqlite3_step(matched)
                        if status == SQLITE_DONE { break }
                        guard status == SQLITE_ROW else { throw archive.failure() }
                        let row = try archive.decoder.decode(LiveRRRecord.self, from: archive.blob(matched, column: 0))
                        guard row.sample == sample else { continue }
                        // Existing target IDs win on conflicts. A matching row
                        // in just the backup is not proof it reached the target.
                        sqlite3_reset(retained)
                        guard sqlite3_bind_text(retained, 1, row.id, -1, transient) == SQLITE_OK else { throw failure() }
                        let stored = sqlite3_step(retained)
                        if stored == SQLITE_DONE { continue }
                        guard stored == SQLITE_ROW else { throw failure() }
                        if try decoder.decode(LiveRRRecord.self, from: blob(retained, column: 0)).sample == sample {
                            represented = true; break
                        }
                    }
                }
                if !represented { missing.append(try LiveRRRecord.legacy(sample)) }
            }
            _ = try insertLiveRR(missing)
        }
        // Mark only after the complete input succeeded. Its rows, receipt and
        // normal restore marker share the outer SQLite transaction.
        try setMetadata(key, value: "1")
    }

    /// A legacy backup can contain duplicate seconds across JSON batches.
    /// Remember only seconds absent at the START of this legacy stream, so
    /// HistoricalRecordSelection still chooses among its duplicates without
    /// ever replacing a retained second or an earlier SQLite-backup row.
    private func restoreLegacyJSON(at url: URL, allowMalformed: Bool) throws {
        try execute("SAVEPOINT restore_legacy_json")
        do {
            try execute("CREATE TEMP TABLE restore_legacy_eligible (unix INTEGER PRIMARY KEY)")
            try insertEligibleLegacyRows(at: url)
            try execute("DROP TABLE restore_legacy_eligible")
            try execute("RELEASE SAVEPOINT restore_legacy_json")
        } catch let error as LegacyJSONArrayReader.Failure {
            // A malformed tail must not leave a prefix of legacy-only rows.
            try execute("ROLLBACK TO SAVEPOINT restore_legacy_json")
            try execute("RELEASE SAVEPOINT restore_legacy_json")
            // Preserve the old fallback policy only for malformed JSON when
            // a coherent SQLite backup was already read. Oversize is explicit.
            if case .malformed = error, allowMalformed { return }
            throw error
        }
    }

    private func insertEligibleLegacyRows(at url: URL) throws {
        let mark = try prepare("""
            INSERT OR IGNORE INTO restore_legacy_eligible(unix)
            SELECT ? WHERE NOT EXISTS(SELECT 1 FROM history_sample WHERE unix = ?)
            """)
        defer { sqlite3_finalize(mark) }
        let eligible = try prepare("SELECT 1 FROM restore_legacy_eligible WHERE unix = ?")
        defer { sqlite3_finalize(eligible) }
        try LegacyJSONArrayReader.forEachBatch(V18Sample.self, at: url) { rows in
            var selected: [V18Sample] = []
            selected.reserveCapacity(rows.count)
            for row in rows {
                sqlite3_reset(mark)
                guard sqlite3_bind_int64(mark, 1, Int64(row.unix)) == SQLITE_OK,
                      sqlite3_bind_int64(mark, 2, Int64(row.unix)) == SQLITE_OK,
                      sqlite3_step(mark) == SQLITE_DONE else { throw failure() }
                sqlite3_reset(eligible)
                guard sqlite3_bind_int64(eligible, 1, Int64(row.unix)) == SQLITE_OK else { throw failure() }
                switch sqlite3_step(eligible) {
                case SQLITE_ROW: selected.append(row)
                case SQLITE_DONE: break
                default: throw failure()
                }
            }
            _ = try insert(selected)
        }
    }

    private func hasTable(_ name: String) throws -> Bool {
        let statement = try prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, name, -1, transient) == SQLITE_OK else { throw failure() }
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw failure()
        }
    }

    /// Backup rows were already stripped of wire framing. Verify their stored
    /// identity against the inner bytes without asserting a new CRC result.
    /// Obsolete or unclassified layouts remain in the retained restore archive.
    private func backupRevisionFrame(_ statement: OpaquePointer) throws -> (source: String, frame: [UInt8])? {
        let sourceLength = Int(sqlite3_column_bytes(statement, 0))
        guard sqlite3_column_type(statement, 0) == SQLITE_TEXT,
              (1...128).contains(sourceLength), let bytes = sqlite3_column_text(statement, 0),
              let source = String(bytes: UnsafeBufferPointer(start: bytes, count: sourceLength), encoding: .utf8),
              !source.utf8.contains(0),
              (1...4).allSatisfy({ sqlite3_column_type(statement, Int32($0)) == SQLITE_INTEGER }),
              sqlite3_column_type(statement, 5) == SQLITE_BLOB,
              (13...4096).contains(sqlite3_column_bytes(statement, 5)) else { return nil }
        let frame = [UInt8](try blob(statement, column: 5))
        guard case .valid(let revision, _, let epoch, let subsec, let sequence, _) = Self.validateRevisionFrame(frame),
              sqlite3_column_int64(statement, 1) == Int64(revision),
              sqlite3_column_int64(statement, 2) == Int64(epoch),
              sqlite3_column_int64(statement, 3) == Int64(subsec),
              sqlite3_column_int64(statement, 4) == Int64(sequence) else { return nil }
        return (source, frame)
    }

    /// Corruption salvage verifies the stored identity and exact trust label.
    /// An absent or malformed label is not evidence of a runtime observation.
    func verifiedSalvageRevisionRow(_ statement: OpaquePointer) throws -> (source: String, frame: [UInt8], provenance: String)? {
        guard let row = try backupRevisionFrame(statement),
              let provenance = Self.salvageText(statement, column: 6, maxBytes: 32),
              provenance == "runtime" || provenance == "inferred_anchor" else { return nil }
        // Recovery can have multiple independently preserved evidence copies.
        // The same stored bytes with contradictory trust labels have no safe
        // ordering rule. Do not silently keep whichever label was read first.
        let existing = try prepare("""
            SELECT provenance FROM revision_evidence
            WHERE source = ? AND revision = ? AND epoch = ? AND subsec = ? AND sequence = ? AND payload = ?
            """)
        defer { sqlite3_finalize(existing) }
        guard sqlite3_bind_text(existing, 1, row.source, -1, transient) == SQLITE_OK else { throw failure() }
        for column: Int32 in 1...4 {
            guard sqlite3_bind_int64(existing, column + 1, sqlite3_column_int64(statement, column)) == SQLITE_OK else { throw failure() }
        }
        let payloadStatus = row.frame.withUnsafeBytes {
            sqlite3_bind_blob(existing, 6, $0.baseAddress, Int32($0.count), transient)
        }
        guard payloadStatus == SQLITE_OK else { throw failure() }
        switch sqlite3_step(existing) {
        case SQLITE_DONE: break
        case SQLITE_ROW:
            guard Self.salvageText(existing, column: 0, maxBytes: 32) == provenance else {
                throw HistoryCorruptionRecovery.AuthorityBlocked(reason: "History recovery found contradictory revision provenance")
            }
        default: throw failure()
        }
        return (row.source, row.frame, provenance)
    }

    private static func salvageText(_ statement: OpaquePointer, column: Int32, maxBytes: Int) -> String? {
        guard sqlite3_column_type(statement, column) == SQLITE_TEXT else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        guard (0...maxBytes).contains(count), let bytes = sqlite3_column_text(statement, column),
              let value = String(bytes: UnsafeBufferPointer(start: bytes, count: count), encoding: .utf8),
              !value.utf8.contains(0) else { return nil }
        return value
    }

    private func tableColumns(_ table: String) throws -> Set<String> {
        let st = try prepare("PRAGMA table_info(\(table))")
        defer { sqlite3_finalize(st) }
        var cols: Set<String> = []
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return cols }
            guard status == SQLITE_ROW else { throw failure() }
            if let name = sqlite3_column_text(st, 1) {
                cols.insert(String(cString: name))
            }
        }
    }

    /// An absent predecessor table is compatible. A view or unsupported
    /// authority schema is not proof that no contradictory evidence exists.
    private func restoreAuthorityColumns(_ name: String) throws -> Set<String>? {
        let statement = try prepare("""
            SELECT type, name, sql FROM sqlite_master
            WHERE name = ? COLLATE NOCASE AND type IN ('table', 'view')
            """)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, name, -1, transient) == SQLITE_OK else { throw failure() }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        guard Self.salvageText(statement, column: 0, maxBytes: 16) == "table",
              Self.salvageText(statement, column: 1, maxBytes: 128) == name,
              let sql = Self.salvageText(statement, column: 2, maxBytes: 65_536),
              !sql.uppercased().contains("VIRTUAL TABLE") else {
            throw RejectedRevisionAuthority(message: "Backup revision authority has an unsupported table layout.")
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
        // table_info hides generated columns, including an explicit but
        // untrusted provenance expression. Only stored ordinary columns can
        // establish the documented absent-provenance predecessor schema.
        let fields = try prepare("PRAGMA table_xinfo(\(name))")
        defer { sqlite3_finalize(fields) }
        var columns: Set<String> = []
        while true {
            let status = sqlite3_step(fields)
            if status == SQLITE_DONE { return columns }
            guard status == SQLITE_ROW else { throw failure() }
            guard sqlite3_column_type(fields, 6) == SQLITE_INTEGER,
                  sqlite3_column_int64(fields, 6) == 0,
                  let column = Self.salvageText(fields, column: 1, maxBytes: 128),
                  columns.insert(column).inserted else {
                throw RejectedRevisionAuthority(message: "Backup revision authority contains an unsupported column.")
            }
        }
    }

    private func restoreRevisionEvidence(
        from archive: HistoryDatabase,
        documentsCapturesDirectory: URL? = nil,
        backupCapturesDirectory: URL? = nil
    ) throws {
        if let columns = try archive.restoreAuthorityColumns("revision_evidence") {
            let legacyColumns: Set<String> = ["source", "revision", "epoch", "subsec", "sequence", "payload"]
            let hasProvenance = columns.contains("provenance")
            guard legacyColumns.isSubset(of: columns), hasProvenance || columns == legacyColumns else {
                throw RejectedRevisionAuthority(message: "Backup revision authority has an unsupported schema.")
            }
            let sql = hasProvenance
                ? """
                  SELECT source, revision, epoch, subsec, sequence, payload, provenance
                  FROM revision_evidence ORDER BY provenance, source, revision, epoch, subsec, sequence, payload
                  """
                : """
                  SELECT source, revision, epoch, subsec, sequence, payload, 'runtime'
                  FROM revision_evidence ORDER BY source, revision, epoch, subsec, sequence, payload
                  """
            let read = try archive.prepare(sql)
            defer { sqlite3_finalize(read) }
            var source = ""
            var provenance = "runtime"
            var batch: [[UInt8]] = []
            func flush() throws {
                guard !batch.isEmpty else { return }
                let outcome = try insertRevisionEvidenceValidated(source: source, frames: batch, provenance: provenance)
                if outcome.opticalDirtyTouched, let first = outcome.opticalMinUnix, let last = outcome.opticalMaxUnix {
                    try markOpticalRespiratoryBurstDirty(source: source, minUnix: first, maxUnix: last)
                }
                batch.removeAll(keepingCapacity: true)
            }
            while true {
                let status = sqlite3_step(read)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw archive.failure() }
                guard let row = try archive.backupRevisionFrame(read) else {
                    // Unclassified/obsolete non-anchor layouts stay in the
                    // preserved backup. An invalid, currently supported
                    // revision key can hide a contradiction to a valid primary.
                    guard sqlite3_column_type(read, 1) == SQLITE_INTEGER,
                          ![16, 17, 20, 21, 22, 24, 26].contains(sqlite3_column_int64(read, 1)) else {
                        throw RejectedRevisionAuthority(message: "Backup contains unverifiable revision authority.")
                    }
                    continue
                }
                // Only the documented absent-column predecessor supplies
                // the runtime default through the SELECT above. An explicit
                // label must be exact UTF-8 TEXT, never normalized to runtime.
                guard let rowProvenance = Self.salvageText(read, column: 6, maxBytes: 32),
                      rowProvenance == "runtime" || rowProvenance == "inferred_anchor" else {
                    throw RejectedRevisionAuthority(message: "Backup contains unrecognized revision provenance.")
                }
                if source != row.source || provenance != rowProvenance || batch.count == 256 { try flush() }
                source = row.source
                provenance = rowProvenance
                batch.append(row.frame)
            }
            try flush()
        }
        if let columns = try archive.restoreAuthorityColumns("revision_evidence_conflict") {
            let required: Set<String> = ["source", "revision", "epoch", "subsec", "sequence",
                "conflicting_payload", "packet_type", "first_payload_sha256",
                "conflicting_payload_sha256", "detected_unix"]
            guard required.isSubset(of: columns) else {
                throw RejectedRevisionAuthority(message: "Backup revision conflict authority has an unsupported schema.")
            }
            try restoreRevisionConflicts(from: archive)
        }
        if try archive.hasTable("capture_inventory") {
            try restoreCaptureInventory(
                from: archive,
                documentsCapturesDirectory: documentsCapturesDirectory,
                backupCapturesDirectory: backupCapturesDirectory
            )
        }
    }

    private static func locateCaptureFile(filename: String, in directory: URL?) -> URL? {
        guard let directory else { return nil }
        let fm = FileManager.default
        let candidates = [
            directory.appendingPathComponent(filename),
            directory.appendingPathComponent("passive-live", isDirectory: true).appendingPathComponent(filename),
            directory.appendingPathComponent("aptures", isDirectory: true).appendingPathComponent(filename),
            directory.appendingPathComponent("aptures/passive-live", isDirectory: true).appendingPathComponent(filename),
        ]
        for candidate in candidates {
            guard fm.fileExists(atPath: candidate.path),
                  let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            return candidate
        }
        return nil
    }

    private func restoreCaptureInventory(
        from archive: HistoryDatabase,
        documentsCapturesDirectory: URL?,
        backupCapturesDirectory: URL?
    ) throws {
        let trustedConfidences: Set<String> = [
            "explicit_runtime",
            "verified_registry",
            "owner_confirmed_same_band",
            "verified_payload_anchor"
        ]
        let archiveCols = try archive.tableColumns("capture_inventory")
        let hasPrefixCols = archiveCols.contains("prefix_bytes") && archiveCols.contains("prefix_sha256")
        let sql = hasPrefixCols
            ? """
              SELECT filename, source, source_confidence, file_size, modified_unix, status, prefix_bytes, prefix_sha256
              FROM capture_inventory
              WHERE source IS NOT NULL AND source != ''
              """
            : """
              SELECT filename, source, source_confidence, file_size, modified_unix, status, 0, NULL
              FROM capture_inventory
              WHERE source IS NOT NULL AND source != ''
              """
        let read = try archive.prepare(sql)
        defer { sqlite3_finalize(read) }
        let lookup = try prepare("SELECT source, last_error FROM capture_inventory WHERE filename = ?")
        defer { sqlite3_finalize(lookup) }
        let insert = try prepare("""
            INSERT INTO capture_inventory(
                filename, source, source_confidence, file_size, modified_unix, byte_offset,
                v18_complete, revision_complete, status, updated_unix,
                retained_bytes, prefix_bytes, prefix_sha256, decoded_offset, committed_offset
            ) VALUES (?, ?, ?, ?, ?, 0, 0, 0, ?, ?, ?, ?, ?, 0, 0)
            """)
        defer { sqlite3_finalize(insert) }
        let promote = try prepare("""
            UPDATE capture_inventory
            SET source = ?, source_confidence = ?, file_size = ?, modified_unix = ?,
                revision_complete = 0, byte_offset = 0, decoded_offset = 0, committed_offset = 0,
                status = ?, updated_unix = ?, retained_bytes = ?, prefix_bytes = ?, prefix_sha256 = ?
            WHERE filename = ?
            """)
        defer { sqlite3_finalize(promote) }
        let recordConflict = try prepare("""
            UPDATE capture_inventory
            SET last_error = COALESCE(last_error, ?), updated_unix = ?
            WHERE filename = ?
            """)
        defer { sqlite3_finalize(recordConflict) }
        let nowUnix = Date().timeIntervalSince1970

        while true {
            let status = sqlite3_step(read)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else { throw archive.failure() }
            guard let fnPtr = sqlite3_column_text(read, 0),
                  let srcPtr = sqlite3_column_text(read, 1),
                  let confPtr = sqlite3_column_text(read, 2) else { continue }
            let filename = String(cString: fnPtr)
            let source = String(cString: srcPtr)
            let confidence = String(cString: confPtr)
            guard Self.isValidCaptureFilename(filename),
                  Self.isValidCaptureSource(source),
                  trustedConfidences.contains(confidence) else { continue }

            let backupRecordedSize = sqlite3_column_int64(read, 3)
            let backupModifiedUnix = sqlite3_column_double(read, 4)
            let backupStatus = sqlite3_column_text(read, 5).map { String(cString: $0) } ?? "pending"
            let backupPrefixBytes = sqlite3_column_int64(read, 6)
            let backupPrefixSha = sqlite3_column_text(read, 7).map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }

            let destFile = Self.locateCaptureFile(filename: filename, in: documentsCapturesDirectory)
            let backupFile = Self.locateCaptureFile(filename: filename, in: backupCapturesDirectory)

            var verifiedFileSize: Int64 = backupRecordedSize
            var verifiedModifiedUnix: Double = confidence == "owner_confirmed_same_band" ? backupModifiedUnix : 0
            var verifiedPrefixBytes: Int64 = backupPrefixBytes
            var verifiedPrefixSha: String? = backupPrefixSha

            // Verify backup capture content against its own prefix attestation if present.
            var backupFileSha: String?
            if let backupFile {
                let bVals = try backupFile.resourceValues(forKeys: [.fileSizeKey])
                let bSize = Int64(bVals.fileSize ?? 0)
                if backupPrefixBytes > 0 {
                    guard let expected = backupPrefixSha, bSize >= backupPrefixBytes,
                          let actual = try Self.prefixSHA256(of: backupFile, byteCount: backupPrefixBytes),
                          actual == expected else { continue }
                }
                if confidence == "owner_confirmed_same_band", backupRecordedSize > 0, bSize != backupRecordedSize {
                    continue
                }
                if bSize > 0 {
                    backupFileSha = try Self.prefixSHA256(of: backupFile, byteCount: bSize)
                    guard backupFileSha != nil else { continue }
                    verifiedFileSize = bSize
                    verifiedPrefixBytes = bSize
                    verifiedPrefixSha = backupFileSha
                } else {
                    verifiedFileSize = 0
                    verifiedPrefixBytes = 0
                    verifiedPrefixSha = nil
                }
            }

            // Never attribute a pre-existing destination file merely because its filename matches.
            if let destFile {
                let dVals = try destFile.resourceValues(forKeys: [.fileSizeKey])
                let dSize = Int64(dVals.fileSize ?? 0)
                var contentVerified = false
                if let backupFile {
                    let bVals = try backupFile.resourceValues(forKeys: [.fileSizeKey])
                    let bSize = Int64(bVals.fileSize ?? 0)
                    if dSize == bSize {
                        if dSize == 0 {
                            contentVerified = true
                        } else if let backupFileSha,
                                  let destSha = try Self.prefixSHA256(of: destFile, byteCount: dSize),
                                  destSha == backupFileSha {
                            contentVerified = true
                        }
                    }
                } else if backupPrefixBytes > 0, backupRecordedSize == backupPrefixBytes,
                          let expected = backupPrefixSha, dSize == backupRecordedSize,
                          let destSha = try Self.prefixSHA256(of: destFile, byteCount: dSize),
                          destSha == expected {
                    contentVerified = true
                    verifiedFileSize = dSize
                }
                guard contentVerified else {
                    sqlite3_reset(lookup); sqlite3_clear_bindings(lookup)
                    guard sqlite3_bind_text(lookup, 1, filename, -1, transient) == SQLITE_OK else { throw failure() }
                    if sqlite3_step(lookup) == SQLITE_ROW {
                        sqlite3_reset(recordConflict); sqlite3_clear_bindings(recordConflict)
                        guard sqlite3_bind_text(recordConflict, 1, "Backup restore skipped source for changed existing file \(filename)", -1, transient) == SQLITE_OK,
                              sqlite3_bind_double(recordConflict, 2, nowUnix) == SQLITE_OK,
                              sqlite3_bind_text(recordConflict, 3, filename, -1, transient) == SQLITE_OK,
                              sqlite3_step(recordConflict) == SQLITE_DONE else { throw failure() }
                    }
                    continue
                }
            } else {
                // Without a destination file already present, require the backed-up file itself.
                guard backupFile != nil else { continue }
            }

            let targetStatus = backupStatus == "passive_live_retained" ? "passive_live_retained" : "pending"

            sqlite3_reset(lookup); sqlite3_clear_bindings(lookup)
            guard sqlite3_bind_text(lookup, 1, filename, -1, transient) == SQLITE_OK else { throw failure() }
            let lookupStatus = sqlite3_step(lookup)
            if lookupStatus == SQLITE_DONE {
                sqlite3_reset(insert); sqlite3_clear_bindings(insert)
                guard sqlite3_bind_text(insert, 1, filename, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 2, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 3, confidence, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(insert, 4, verifiedFileSize) == SQLITE_OK,
                      sqlite3_bind_double(insert, 5, verifiedModifiedUnix) == SQLITE_OK,
                      sqlite3_bind_text(insert, 6, targetStatus, -1, transient) == SQLITE_OK,
                      sqlite3_bind_double(insert, 7, nowUnix) == SQLITE_OK,
                      sqlite3_bind_int64(insert, 8, verifiedFileSize) == SQLITE_OK,
                      sqlite3_bind_int64(insert, 9, verifiedPrefixBytes) == SQLITE_OK else { throw failure() }
                if let verifiedPrefixSha, !verifiedPrefixSha.isEmpty {
                    guard sqlite3_bind_text(insert, 10, verifiedPrefixSha, -1, transient) == SQLITE_OK else { throw failure() }
                } else {
                    guard sqlite3_bind_null(insert, 10) == SQLITE_OK else { throw failure() }
                }
                guard sqlite3_step(insert) == SQLITE_DONE else { throw failure() }
            } else if lookupStatus == SQLITE_ROW {
                let existingSource = sqlite3_column_text(lookup, 0).map { String(cString: $0) }
                if let existingSource, !existingSource.isEmpty {
                    if existingSource != source {
                        sqlite3_reset(recordConflict); sqlite3_clear_bindings(recordConflict)
                        guard sqlite3_bind_text(recordConflict, 1, "Backup restore skipped conflicting source for \(filename)", -1, transient) == SQLITE_OK,
                              sqlite3_bind_double(recordConflict, 2, nowUnix) == SQLITE_OK,
                              sqlite3_bind_text(recordConflict, 3, filename, -1, transient) == SQLITE_OK,
                              sqlite3_step(recordConflict) == SQLITE_DONE else { throw failure() }
                    }
                } else {
                    sqlite3_reset(promote); sqlite3_clear_bindings(promote)
                    guard sqlite3_bind_text(promote, 1, source, -1, transient) == SQLITE_OK,
                          sqlite3_bind_text(promote, 2, confidence, -1, transient) == SQLITE_OK,
                          sqlite3_bind_int64(promote, 3, verifiedFileSize) == SQLITE_OK,
                          sqlite3_bind_double(promote, 4, verifiedModifiedUnix) == SQLITE_OK,
                          sqlite3_bind_text(promote, 5, targetStatus, -1, transient) == SQLITE_OK,
                          sqlite3_bind_double(promote, 6, nowUnix) == SQLITE_OK,
                          sqlite3_bind_int64(promote, 7, verifiedFileSize) == SQLITE_OK,
                          sqlite3_bind_int64(promote, 8, verifiedPrefixBytes) == SQLITE_OK else { throw failure() }
                    if let verifiedPrefixSha, !verifiedPrefixSha.isEmpty {
                        guard sqlite3_bind_text(promote, 9, verifiedPrefixSha, -1, transient) == SQLITE_OK else { throw failure() }
                    } else {
                        guard sqlite3_bind_null(promote, 9) == SQLITE_OK else { throw failure() }
                    }
                    guard sqlite3_bind_text(promote, 10, filename, -1, transient) == SQLITE_OK,
                          sqlite3_step(promote) == SQLITE_DONE else { throw failure() }
                }
            } else {
                throw failure()
            }
        }
    }

    private func restoreRevisionConflicts(from archive: HistoryDatabase) throws {
        // Copy the conflict ledger directly so even an alternate with no
        // surviving primary row cannot enter the metric path.
        let read = try archive.prepare("""
            SELECT source, revision, epoch, subsec, sequence, conflicting_payload,
                   packet_type, first_payload_sha256, conflicting_payload_sha256, detected_unix
            FROM revision_evidence_conflict
            """)
        defer { sqlite3_finalize(read) }
        let insert = try prepareRevisionConflictRestore()
        defer { sqlite3_finalize(insert) }
        while true {
            let status = sqlite3_step(read)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else { throw archive.failure() }
            // Dropping a malformed conflict would make its otherwise valid
            // primary a new source anchor. Reject the entire restore instead.
            guard sqlite3_column_type(read, 6) == SQLITE_INTEGER,
                  sqlite3_column_type(read, 9) == SQLITE_INTEGER,
                  Self.salvageText(read, column: 7, maxBytes: 64) != nil,
                  Self.salvageText(read, column: 8, maxBytes: 64) != nil,
                  try insertVerifiedRevisionConflictRow(read, using: insert) else {
                throw RejectedRevisionAuthority(message: "Backup contains an unverifiable revision conflict.")
            }
        }
    }

    private func prepareRevisionConflictRestore() throws -> OpaquePointer {
        try prepare("""
            INSERT OR IGNORE INTO revision_evidence_conflict(
                source, revision, epoch, subsec, sequence, conflicting_payload,
                packet_type, first_payload_sha256, conflicting_payload_sha256, detected_unix
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
    }

    /// Same validation and insert used by backup restore, but corruption salvage
    /// must never silently drop a conflict and make its primary a new anchor.
    func salvageRevisionConflictRow(_ statement: OpaquePointer) throws {
        guard sqlite3_column_type(statement, 6) == SQLITE_INTEGER,
              sqlite3_column_type(statement, 9) == SQLITE_INTEGER,
              Self.salvageText(statement, column: 7, maxBytes: 64) != nil,
              Self.salvageText(statement, column: 8, maxBytes: 64) != nil else {
            throw HistoryCorruptionRecovery.AuthorityBlocked(reason: "History recovery cannot verify a stored revision conflict")
        }
        let insert = try prepareRevisionConflictRestore()
        defer { sqlite3_finalize(insert) }
        guard try insertVerifiedRevisionConflictRow(statement, using: insert) else {
            throw HistoryCorruptionRecovery.AuthorityBlocked(reason: "History recovery cannot verify a stored revision conflict")
        }
    }

    private func insertVerifiedRevisionConflictRow(_ read: OpaquePointer, using insert: OpaquePointer) throws -> Bool {
        guard let row = try backupRevisionFrame(read),
              Int64(row.frame[0]) == sqlite3_column_int64(read, 6),
              sqlite3_column_bytes(read, 7) == 64, let first = sqlite3_column_text(read, 7),
              sqlite3_column_bytes(read, 8) == 64, let alternate = sqlite3_column_text(read, 8) else { return false }
        let firstHash = String(cString: first)
        let alternateHash = String(cString: alternate)
        guard firstHash.utf8.count == 64, firstHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              alternateHash == Self.sha256Hex(row.frame), alternateHash != firstHash else { return false }
        sqlite3_reset(insert)
        sqlite3_clear_bindings(insert)
        guard sqlite3_bind_text(insert, 1, row.source, -1, transient) == SQLITE_OK,
              sqlite3_bind_text(insert, 8, firstHash, -1, transient) == SQLITE_OK,
              sqlite3_bind_text(insert, 9, alternateHash, -1, transient) == SQLITE_OK else { throw failure() }
        let integerColumns: [Int32] = [1, 2, 3, 4, 6, 9]
        for column in integerColumns {
            guard sqlite3_bind_int64(insert, column + 1, sqlite3_column_int64(read, column)) == SQLITE_OK else { throw failure() }
        }
        let payloadStatus = row.frame.withUnsafeBytes {
            sqlite3_bind_blob(insert, 6, $0.baseAddress, Int32($0.count), transient)
        }
        guard payloadStatus == SQLITE_OK, sqlite3_step(insert) == SQLITE_DONE else { throw failure() }
        if sqlite3_changes(db) > 0, row.frame[1] == 20 || row.frame[1] == 26 {
            let epoch = UInt32(sqlite3_column_int64(read, 2))
            try markOpticalRespiratoryBurstDirty(source: row.source, minUnix: epoch, maxUnix: epoch)
        }
        return true
    }

    /// Ascending keys reduce interior B-tree writes. Keep the input ordering
    /// of equal seconds because record selection is intentionally unchanged.
    static func ascendingByUnix(_ rows: [V18Sample]) -> [V18Sample] {
        var previous = Int.min
        for row in rows {
            if row.unix < previous {
                // Swift 5.8+ guarantees stable sorting. Equal seconds keep
                // input order without allocating an indexed tuple array.
                return rows.sorted { $0.unix < $1.unix }
            }
            previous = row.unix
        }
        return rows
    }

    private func insert(_ rows: [V18Sample],
                        stepEvidence: [Int: DurableStepObservation] = [:],
                        recordUnattributedStepEvidence: Bool = true,
                        recoveringVerifiedSteps: Bool = false) throws -> CommitProgress {
        // Fast-path insert with conflict bypass: 99.9% of incoming sync records are new timestamps.
        // Inserting directly with ON CONFLICT DO NOTHING avoids redundant SELECT queries and
        // expensive JSON deserialization for every non-conflicting row.
        guard !rows.isEmpty else { return CommitProgress() }
        let rows = Self.ascendingByUnix(rows)
        var evidence: [Int: DurableStepObservation] = [:]
        if recoveringVerifiedSteps {
            // Only the recovery helper can supply an exact archived receipt at
            // any age. A receiptless rebuilt row must not manufacture a new
            // ambiguity receipt which could erase a valid original receipt.
            evidence = stepEvidence
        } else {
            let evidenceNow = Date()
            // Outside the current-day admission horizon, do not create proofs
            // for a full backfill. But never leave an earlier existing proof
            // attached to a newly competing old raw second.
            let priorProof = try prepare("SELECT 1 FROM durable_step_observation_v1 WHERE unix = ?")
            defer { sqlite3_finalize(priorProof) }
            for row in rows {
                let admitted = stepEvidence[row.unix]
                if recordUnattributedStepEvidence,
                   DurableStepObservation.inAdmissionWindow(row.unix, now: evidenceNow) {
                    evidence[row.unix] = admitted ?? .barrier(unix: row.unix)
                    continue
                }
                sqlite3_reset(priorProof); sqlite3_clear_bindings(priorProof)
                guard sqlite3_bind_int64(priorProof, 1, Int64(row.unix)) == SQLITE_OK else { throw failure() }
                let status = sqlite3_step(priorProof)
                if status == SQLITE_ROW {
                    // Restore calls this mode only for missing raw rows. An
                    // existing receipt there is an orphan, never a scope that
                    // a newly inserted legacy payload can inherit.
                    guard recordUnattributedStepEvidence else {
                        throw Failure(message: "Orphan durable step receipt for missing restored raw row")
                    }
                    evidence[row.unix] = admitted ?? .barrier(unix: row.unix)
                } else if status != SQLITE_DONE { throw failure() }
            }
            sqlite3_reset(priorProof)
        }
        var selectedEvidenceSeconds: Set<Int> = []
        var changedOrConflictingEvidenceSeconds: Set<Int> = []
        func noteSelectedEvidence(_ row: V18Sample) {
            if evidence[row.unix]?.matchesSelectedSample(row) == true {
                selectedEvidenceSeconds.insert(row.unix)
            } else {
                selectedEvidenceSeconds.remove(row.unix)
            }
        }
        let tryInsert = try historyStatement(.insert)
        defer { reset(tryInsert) }
        let lookup = try historyStatement(.lookup)
        defer { reset(lookup) }
        let update = try historyStatement(.update)
        defer { reset(update) }
        var progress = CommitProgress()
        let poolBatchSize = 256
        for batchStart in stride(from: 0, to: rows.count, by: poolBatchSize) {
            let batchEnd = min(rows.count, batchStart + poolBatchSize)
            try autoreleasepool {
                for row in rows[batchStart..<batchEnd] {
                    let data = try encoder.encode(row)
                    sqlite3_reset(tryInsert); sqlite3_clear_bindings(tryInsert)
                    sqlite3_bind_int64(tryInsert, 1, Int64(row.unix))
                    bind(data, to: tryInsert, column: 2)
                    guard sqlite3_step(tryInsert) == SQLITE_DONE else { throw failure() }
                    if sqlite3_changes(db) > 0 {
                        if evidence[row.unix] != nil { changedOrConflictingEvidenceSeconds.insert(row.unix) }
                        noteSelectedEvidence(row)
                        progress.changed += 1
                        progress.newestInserted = max(progress.newestInserted ?? row.unix, row.unix)
                        progress.earliestChangedUnix = min(progress.earliestChangedUnix ?? row.unix, row.unix)
                        continue
                    }
                    // Conflict encountered: evaluate HistoricalRecordSelection preference
                    sqlite3_reset(lookup); sqlite3_clear_bindings(lookup)
                    sqlite3_bind_int64(lookup, 1, Int64(row.unix))
                    let status = sqlite3_step(lookup)
                    if status == SQLITE_ROW {
                        // Exact replay is common after reconnect. Compare the existing
                        // blob directly and decode only when its selection could change.
                        if let stored = sqlite3_column_blob(lookup, 0),
                           Int(sqlite3_column_bytes(lookup, 0)) == data.count,
                           data.withUnsafeBytes({ bytes in
                               bytes.elementsEqual(UnsafeRawBufferPointer(start: stored, count: data.count))
                           }) {
                            noteSelectedEvidence(row)
                            continue
                        }
                        if evidence[row.unix] != nil { changedOrConflictingEvidenceSeconds.insert(row.unix) }
                        let old = try? decoder.decode(V18Sample.self, from: blob(lookup, column: 0))
                        // A stored row that cannot be decoded holds no usable history, so the
                        // valid incoming row replaces it. Skipping it would let the commit
                        // succeed and the band be acknowledged for a second that is not stored.
                        if old.map({ HistoricalRecordSelection.prefers(row, over: $0) }) ?? true {
                            sqlite3_reset(update); sqlite3_clear_bindings(update)
                            bind(data, to: update, column: 1)
                            sqlite3_bind_int64(update, 2, Int64(row.unix))
                            guard sqlite3_step(update) == SQLITE_DONE else { throw failure() }
                            noteSelectedEvidence(row)
                            progress.changed += 1
                            progress.earliestChangedUnix = min(progress.earliestChangedUnix ?? row.unix, row.unix)
                        }
                    } else if status != SQLITE_DONE {
                        throw failure()
                    }
                }
            }
        }
        // A failure rolls back the enclosing raw transaction. The writer
        // keeps its pending input and cannot authorize a trim ACK on failure.
        // Generic capture/migration replay of unchanged bytes is not a new
        // observation and cannot erase an existing exact admission receipt.
        // A new or competing unowned row (including discarded candidates),
        // or an explicit writer admission with ambiguous ownership, must
        // still break continuity.
        for unix in evidence.keys.filter({ stepEvidence[$0] == nil && !changedOrConflictingEvidenceSeconds.contains($0) }) {
            evidence.removeValue(forKey: unix)
        }
        if !evidence.isEmpty {
            progress.stepEvidenceChanged = try commitDurableStepEvidence(evidence, selectedSeconds: selectedEvidenceSeconds)
        }
        return progress
    }

    /// Atomic with raw insertion, including an exact same-payload replay. A
    /// proof never survives a conflicting or unowned candidate at its second.
    private func commitDurableStepEvidence(_ evidence: [Int: DurableStepObservation],
                                           selectedSeconds: Set<Int>) throws -> Bool {
        var changed = false
        let lookup = try prepare("SELECT device_identifier, state, counter, selector FROM durable_step_observation_v1 WHERE unix = ?")
        defer { sqlite3_finalize(lookup) }
        let write = try prepare("""
            INSERT INTO durable_step_observation_v1(unix, device_identifier, state, counter, selector)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(unix) DO UPDATE SET device_identifier = excluded.device_identifier,
              state = excluded.state, counter = excluded.counter, selector = excluded.selector
            """)
        defer { sqlite3_finalize(write) }
        for unix in evidence.keys.sorted() {
            guard let incoming = evidence[unix] else { continue }
            let admitted = incoming.requiringSelectedRow(selectedSeconds.contains(unix))
            sqlite3_reset(lookup); sqlite3_clear_bindings(lookup)
            guard sqlite3_bind_int64(lookup, 1, Int64(unix)) == SQLITE_OK else { throw failure() }
            let status = sqlite3_step(lookup)
            let value: DurableStepObservation
            if status == SQLITE_ROW {
                let old = try readDurableStepObservation(lookup, unix: unix, column: 0)
                let merged = old.merging(admitted)
                // A formerly selected counter cannot continue claiming the
                // current raw row when a newly selected no-counter payload
                // displaced it. Keep an explicit conservative barrier.
                value = merged.state == .counter && admitted.state == .noCounter
                    ? .barrier(unix: unix, source: merged.source) : merged
                if value == old { continue }
            } else if status == SQLITE_DONE {
                value = admitted
            } else { throw failure() }
            sqlite3_reset(write); sqlite3_clear_bindings(write)
            guard sqlite3_bind_int64(write, 1, Int64(unix)) == SQLITE_OK,
                  (value.source.map { sqlite3_bind_text(write, 2, $0, -1, transient) } ?? sqlite3_bind_null(write, 2)) == SQLITE_OK,
                  sqlite3_bind_int(write, 3, Int32(value.state.rawValue)) == SQLITE_OK,
                  (value.counter.map { sqlite3_bind_int64(write, 4, Int64($0)) } ?? sqlite3_bind_null(write, 4)) == SQLITE_OK,
                  (value.selector.map { sqlite3_bind_int64(write, 5, Int64($0)) } ?? sqlite3_bind_null(write, 5)) == SQLITE_OK,
                  sqlite3_step(write) == SQLITE_DONE else { throw failure() }
            changed = true
        }
        return changed
    }

    private func readDurableStepObservation(_ statement: OpaquePointer, unix: Int,
                                            column: Int32) throws -> DurableStepObservation {
        let sourceType = sqlite3_column_type(statement, column)
        let counterType = sqlite3_column_type(statement, column + 2)
        let selectorType = sqlite3_column_type(statement, column + 3)
        guard (sourceType == SQLITE_NULL || sourceType == SQLITE_TEXT),
              sqlite3_column_type(statement, column + 1) == SQLITE_INTEGER,
              (counterType == SQLITE_NULL || counterType == SQLITE_INTEGER),
              (selectorType == SQLITE_NULL || selectorType == SQLITE_INTEGER) else {
            throw Failure(message: "Invalid durable step evidence column type")
        }
        let source = sqlite3_column_text(statement, column).map { String(cString: $0) }
        guard sourceType == SQLITE_NULL || source?.utf8.count == Int(sqlite3_column_bytes(statement, column)),
              let state = DurableStepObservation.State(rawValue: Int(sqlite3_column_int64(statement, column + 1))) else {
            throw Failure(message: "Invalid durable step evidence state")
        }
        let counter = sqlite3_column_type(statement, column + 2) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, column + 2))
        let selector = sqlite3_column_type(statement, column + 3) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, column + 3))
        let validSource = DurableStepObservation.verifiedSource(source)
        if source != validSource || (validSource == nil && state != .barrier)
            || (state == .counter && (counter.map { !(0..<StepCounter.modulus).contains($0) } != false
                                      || !StepCounter.isQualifiedStepSource(selector)))
            || (state != .counter && (counter != nil || selector != nil)) {
            throw Failure(message: "Invalid durable step evidence")
        }
        return .init(unix: unix, source: validSource, state: state, counter: counter, selector: selector)
    }

    /// Start on a new, isolated recovery target. This TEMP ledger records
    /// actual competing raw candidates only, even outside the live horizon.
    /// It is disk-backed and never becomes part of the promoted archive.
    func prepareRecoveryStepEvidence() throws {
        guard !recoveryStepScopeStarted, transactionDepth == 0 else {
            throw HistoryCorruptionRecovery.AuthorityBlocked(reason: "Invalid staged step recovery lifecycle")
        }
        let empty = try prepare("SELECT 1 FROM durable_step_observation_v1 LIMIT 1")
        do {
            defer { sqlite3_finalize(empty) }
            guard sqlite3_step(empty) == SQLITE_DONE else {
                throw HistoryCorruptionRecovery.AuthorityBlocked(reason: "Step recovery target is not fresh")
            }
        }
        try execute("PRAGMA temp_store=FILE")
        try execute("CREATE TEMP TABLE recovery_step_raw_conflict (unix INTEGER PRIMARY KEY)")
        recoveryStepScopeStarted = true
    }

    /// The source table is optional in predecessor archives. Once present, it
    /// must be the real supported receipt schema, not a similarly named table.
    func verifyRecoveryStepSchema(in source: OpaquePointer) throws {
        let failed = HistoryCorruptionRecovery.AuthorityBlocked(reason: "History recovery cannot verify the step receipt schema")
        let sql = "SELECT sql FROM sqlite_master WHERE type='table' AND name='durable_step_observation_v1'"
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(source, sql, -1, &raw, nil) == SQLITE_OK, let raw else { throw failed }
        defer { sqlite3_finalize(raw) }
        let expected = try prepare(sql)
        defer { sqlite3_finalize(expected) }
        guard sqlite3_step(raw) == SQLITE_ROW, sqlite3_step(expected) == SQLITE_ROW,
              let actualSQL = Self.salvageText(raw, column: 0, maxBytes: 4096),
              let expectedSQL = Self.salvageText(expected, column: 0, maxBytes: 4096),
              actualSQL.lowercased().filter({ !$0.isWhitespace }) == expectedSQL.lowercased().filter({ !$0.isWhitespace }),
              sqlite3_step(raw) == SQLITE_DONE, sqlite3_step(expected) == SQLITE_DONE else { throw failed }
    }

    /// A retained receipt must have its own exact selected raw row in the same
    /// verified original pair. Reuse the ordinary restore's typed decoder;
    /// recovery is stricter about canonical selected bytes and ambiguities.
    func verifyRecoveryStepReceiptRow(_ statement: OpaquePointer) throws -> (observation: DurableStepObservation, payload: Data) {
        let failed = HistoryCorruptionRecovery.AuthorityBlocked(reason: "History recovery cannot verify a stored step receipt and its raw row")
        do {
            return try autoreleasepool {
                guard sqlite3_column_type(statement, 0) == SQLITE_INTEGER,
                      sqlite3_column_type(statement, 5) == SQLITE_BLOB,
                      sqlite3_column_type(statement, 6) == SQLITE_INTEGER,
                      sqlite3_column_int64(statement, 6) == sqlite3_column_int64(statement, 0) else { throw failed }
                let unix = Int(sqlite3_column_int64(statement, 0))
                let observation = try readDurableStepObservation(statement, unix: unix, column: 1)
                let payload = try blob(statement, column: 5)
                let sample = try decoder.decode(V18Sample.self, from: payload)
                guard unix > 0, sample.header.version == 18, sample.unix == unix,
                      observation.state == .barrier || observation.matchesSelectedSample(sample),
                      try encoder.encode(sample) == payload else { throw failed }
                return (observation, payload)
            }
        } catch { throw failed }
    }

    func noteRecoveryRawUnverified() {
        recoveryStepHasUnverifiedRaw = true
    }

    /// Raw salvage and its actual source receipts commit atomically through the
    /// unchanged raw selector and typed merge. No source can be inferred from
    /// a rebuilt timestamp. Contradictory raw/receipt evidence is held rather
    /// than resolved by original-pair iteration order. An identical legacy
    /// raw replay is not an observation and creates no receipt.
    @discardableResult
    func commitRecoveredStepSamples(_ rows: [(sample: V18Sample, payload: Data, receipt: DurableStepObservation?)]) throws -> Int {
        let failed = HistoryCorruptionRecovery.AuthorityBlocked(reason: "History recovery found conflicting or unverifiable step provenance")
        guard recoveryStepScopeStarted else { throw failed }
        guard !rows.isEmpty else { return 0 }
        do {
            return try transaction {
                let raw = try prepare("SELECT payload FROM history_sample WHERE unix = ?")
                defer { sqlite3_finalize(raw) }
                let receipt = try prepare("SELECT device_identifier, state, counter, selector FROM durable_step_observation_v1 WHERE unix = ?")
                defer { sqlite3_finalize(receipt) }
                let conflicted = try prepare("SELECT 1 FROM temp.recovery_step_raw_conflict WHERE unix = ?")
                defer { sqlite3_finalize(conflicted) }
                let conflict = try prepare("INSERT OR IGNORE INTO temp.recovery_step_raw_conflict(unix) VALUES (?)")
                defer { sqlite3_finalize(conflict) }
                func start(_ statement: OpaquePointer, _ unix: Int) throws -> Int32 {
                    reset(statement)
                    guard sqlite3_bind_int64(statement, 1, Int64(unix)) == SQLITE_OK else { throw failure() }
                    return sqlite3_step(statement)
                }
                func retainedRaw(_ unix: Int) throws -> Data? {
                    switch try start(raw, unix) {
                    case SQLITE_DONE: return nil
                    case SQLITE_ROW:
                        guard sqlite3_column_type(raw, 0) == SQLITE_BLOB else { throw failed }
                        let data = try blob(raw, column: 0)
                        guard sqlite3_step(raw) == SQLITE_DONE else { throw failed }
                        return data
                    default: throw failure()
                    }
                }
                func retainedReceipt(_ unix: Int) throws -> DurableStepObservation? {
                    switch try start(receipt, unix) {
                    case SQLITE_DONE: return nil
                    case SQLITE_ROW:
                        let value = try readDurableStepObservation(receipt, unix: unix, column: 0)
                        guard sqlite3_step(receipt) == SQLITE_DONE else { throw failed }
                        return value
                    default: throw failure()
                    }
                }
                func hasConflict(_ unix: Int) throws -> Bool {
                    switch try start(conflicted, unix) {
                    case SQLITE_ROW: return true
                    case SQLITE_DONE: return false
                    default: throw failure()
                    }
                }
                var seen: [Int: Data] = [:]
                var admitted: [Int: DurableStepObservation] = [:]
                var admittedPayload: [Int: Data] = [:]
                for row in rows {
                    let unix = row.sample.unix
                    let previousRaw = try retainedRaw(unix)
                    let previous = try retainedReceipt(unix)
                    guard previous == nil || previousRaw != nil else { throw failed }
                    if let incoming = row.receipt {
                        guard incoming.unix == unix, unix > 0, row.sample.header.version == 18,
                              incoming.state == .barrier || incoming.matchesSelectedSample(row.sample),
                              try autoreleasepool(invoking: { try encoder.encode(row.sample) }) == row.payload,
                              try !hasConflict(unix),
                              previous == nil || previous == incoming,
                              admitted[unix] == nil || admitted[unix] == incoming else { throw failed }
                        admitted[unix] = incoming
                        admittedPayload[unix] = row.payload
                        if incoming.state != .barrier { recoveryStepExplicitProofSeen = true }
                    }
                    let hasDifferentRaw = previousRaw.map { $0 != row.payload } == true
                        || seen[unix].map { $0 != row.payload } == true
                    if hasDifferentRaw {
                        // This includes a raw candidate discarded by the ordinary
                        // selector. An actual receipt and a competing candidate
                        // must never certify a source in either input order.
                        guard previous == nil, admitted[unix] == nil else { throw failed }
                        guard try start(conflict, unix) == SQLITE_DONE else { throw failure() }
                    }
                    if seen[unix] == nil { seen[unix] = row.payload }
                }
                reset(raw); reset(receipt); reset(conflicted); reset(conflict)
                let progress = try insert(rows.map(\.sample), stepEvidence: admitted, recoveringVerifiedSteps: true)
                for (unix, value) in admitted {
                    guard let expected = admittedPayload[unix],
                          try retainedRaw(unix) == expected, try retainedReceipt(unix) == value else { throw failed }
                }
                reset(raw); reset(receipt)
                return progress.changed
            }
        } catch { throw failed }
    }

    /// A partial raw read from any nonempty original could hide a competing
    /// sample. Never promote positive recovered receipt authority on that basis.
    func finishRecoveryStepEvidence() throws {
        guard recoveryStepScopeStarted,
              !recoveryStepHasUnverifiedRaw || !recoveryStepExplicitProofSeen else {
            throw HistoryCorruptionRecovery.AuthorityBlocked(reason: "History recovery cannot exclude competing step evidence in unreadable raw history")
        }
        try execute("DROP TABLE temp.recovery_step_raw_conflict")
        recoveryStepScopeStarted = false
    }

    /// Read only today's indexed raw seconds. Legacy or other-device raw rows
    /// break continuity, without fabricating ownership or rewriting history.
    func durableStepSnapshot(source: String, now: Date, calendar: Calendar) throws -> DailyStepLedger.TodaySnapshot {
        guard let source = DurableStepObservation.verifiedSource(source),
              let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else {
            return .init(steps: nil, lastObservedAt: nil, lastIncreaseAt: nil)
        }
        let lower = Int(calendar.startOfDay(for: now).timeIntervalSince1970)
        let upper = Int(end.timeIntervalSince1970)
        let statement = try prepare("""
            SELECT h.unix, e.device_identifier, e.state, e.counter, e.selector
            FROM history_sample AS h
            LEFT JOIN durable_step_observation_v1 AS e ON e.unix = h.unix
            WHERE h.unix >= ? AND h.unix < ?
            ORDER BY h.unix
            """)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_int64(statement, 1, Int64(lower)) == SQLITE_OK,
              sqlite3_bind_int64(statement, 2, Int64(upper)) == SQLITE_OK else { throw failure() }
        var rows: [DurableStepObservation] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure() }
            let unix = Int(sqlite3_column_int64(statement, 0))
            if sqlite3_column_type(statement, 2) == SQLITE_NULL {
                rows.append(.barrier(unix: unix))
            } else {
                let row = try readDurableStepObservation(statement, unix: unix, column: 1)
                rows.append(row.source == source ? row : .barrier(unix: unix))
            }
        }
        return DailyStepLedger.durableSnapshot(rows, source: source)
    }

    func migrateLegacyLiveRR(_ samples: [LiveSample]) throws -> Int {
        try migrateLegacyLiveRR(.samples(samples))
    }

    func migrateLegacyLiveRR(_ input: LegacyLiveRRInput) throws -> Int {
        try transaction {
            if try metadata("legacy_live_rr_preferences_imported") == nil {
                // The complete input must validate before committing its
                // receipt. Each batch is bounded even for oversized preferences.
                var rows: [LiveRRRecord] = []
                rows.reserveCapacity(256)
                func flushBatch() throws {
                    guard !rows.isEmpty else { return }
                    try autoreleasepool { _ = try self.insertLiveRR(rows) }
                    rows.removeAll(keepingCapacity: true)
                }
                try input.forEach { sample in
                    rows.append(try LiveRRRecord.legacy(sample))
                    if rows.count == 256 { try flushBatch() }
                }
                try flushBatch()
                try setMetadata("legacy_live_rr_preferences_imported", value: "1")
            }
            return try liveRRCount()
        }
    }
    /// Preserve exact legacy notification IDs and original suffix ordering
    /// while decoding at most one bounded JSON batch at a time. The marker
    /// and all insertions share one rollback boundary.
    func migrateLegacyLiveRR(data: Data) throws -> (count: Int, recent: [LiveSample], sourceCount: Int) {
        try transaction {
            let needsMigration = try metadata("legacy_live_rr_preferences_imported") == nil
            var recent: [LiveSample] = []
            var sourceCount = 0
            try LegacyJSONArrayReader.forEachBatch(LiveSample.self, data: data) { batch in
                sourceCount += batch.count
                if needsMigration {
                    _ = try insertLiveRR(batch.map { try LiveRRRecord.legacy($0) })
                }
                recent.append(contentsOf: batch)
                if recent.count > 3600 { recent.removeFirst(recent.count - 3600) }
            }
            if needsMigration { try setMetadata("legacy_live_rr_preferences_imported", value: "1") }
            return (try liveRRCount(), recent, sourceCount)
        }
    }
    @discardableResult
    func commitLiveRR<Rows: Collection>(_ rows: Rows) throws -> Int where Rows.Element == LiveRRRecord {
        guard !rows.isEmpty else { return 0 }
        return try transaction { try insertLiveRR(rows) }
    }
    /// A replay receipt and its original RR identities commit together.
    /// Retained segment files are immutable evidence and are not deleted here.
    func hasLiveRRRetryReceipt(_ digest: String) throws -> Bool {
        try metadata("live_rr_retry:" + digest) == "1"
    }

    @discardableResult
    func commitLiveRRRetrySegment(_ rows: [LiveRRRecord], digest: String) throws -> Int {
        try transaction {
            guard try !hasLiveRRRetryReceipt(digest) else { return 0 }
            let inserted = try insertLiveRR(rows)
            try setMetadata("live_rr_retry:" + digest, value: "1")
            return inserted
        }
    }

    /// Row count without decoding or materializing any payload.
    func historySampleCount() throws -> Int {
        let statement = try prepare("SELECT COUNT(*) FROM history_sample")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
        return Int(sqlite3_column_int64(statement, 0))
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
            let row = try autoreleasepool { try decoder.decode(LiveRRRecord.self, from: blob(statement, column: 0)) }
            rows.append(row)
        }
    }

    /// Same timestamp/source ordering as liveRR(from:through:), including
    /// distinct notifications in one second. Older backup schemas may lack
    /// the table entirely; that is an empty legacy stream, not invented data.
    func forEachLiveRRBatch(from start: Int, through end: Int, batchSize: Int = 2000,
                            _ accept: ([LiveRRRecord]) throws -> Void) throws {
        guard start <= end, try hasTable("live_rr_record") else { return }
        let statement = try prepare("SELECT payload FROM live_rr_record WHERE unix BETWEEN ? AND ? ORDER BY unix, source_id")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(start))
        sqlite3_bind_int64(statement, 2, Int64(end))
        try streamDecodedBatches(LiveRRRecord.self, statement: statement, batchSize: batchSize, accept)
    }

    /// A stress-analysis-only bounded read. The archive and its normal export
    /// ordering stay unchanged. Stop stepping SQLite when canceled or full.
    func newestEligibleLiveRR(from start: Int, through end: Int, limit: Int,
                              shouldContinue: () -> Bool,
                              accepts: (LiveRRRecord) -> Bool) throws -> [LiveRRRecord] {
        guard start <= end, limit > 0, shouldContinue(), try hasTable("live_rr_record") else { return [] }
        let statement = try prepare("SELECT payload FROM live_rr_record WHERE unix BETWEEN ? AND ? ORDER BY unix DESC, source_id DESC")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(start))
        sqlite3_bind_int64(statement, 2, Int64(end))
        var rows: [LiveRRRecord] = []
        while rows.count < limit && shouldContinue() {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure() }
            // A malformed stored payload is not physiological evidence.
            if let row = try? autoreleasepool(invoking: {
                try decoder.decode(LiveRRRecord.self, from: blob(statement, column: 0))
            }), accepts(row) {
                rows.append(row)
            }
        }
        return Array(rows.reversed())
    }

    private func streamDecodedBatches<T: Decodable>(_ type: T.Type, statement: OpaquePointer,
                                                     batchSize: Int,
                                                     _ accept: ([T]) throws -> Void) throws {
        let limit = min(2000, max(1, batchSize))
        var batch: [T] = []
        batch.reserveCapacity(limit)
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE {
                if !batch.isEmpty { try autoreleasepool { try accept(batch) } }
                return
            }
            guard status == SQLITE_ROW else { throw failure() }
            batch.append(try autoreleasepool { try decoder.decode(type, from: blob(statement, column: 0)) })
            if batch.count == limit {
                try autoreleasepool { try accept(batch) }
                batch.removeAll(keepingCapacity: true)
            }
        }
    }

    private func insertLiveRR<Rows: Collection>(_ rows: Rows) throws -> Int where Rows.Element == LiveRRRecord {
        let statement = try prepare("INSERT OR IGNORE INTO live_rr_record(source_id, unix, payload) VALUES (?, ?, ?)")
        defer { sqlite3_finalize(statement) }
        var changed = 0
        for row in rows {
            sqlite3_reset(statement); sqlite3_clear_bindings(statement)
            sqlite3_bind_text(statement, 1, row.id, -1, transient)
            sqlite3_bind_int64(statement, 2, Int64(row.sample.unix))
            let payload = try autoreleasepool { try encoder.encode(row) }
            bind(payload, to: statement, column: 3)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
            changed += Int(sqlite3_changes(db))
        }
        return changed
    }

    struct RevisionInsertOutcome: Equatable {
        var attemptedRecords = 0
        var structurallyValidRecords = 0
        var newlyInsertedRecords = 0
        var exactDuplicates = 0
        var crossTransportDuplicates = 0
        var conflictingPayloads = 0
        var rejectedRecords = 0
        var rejectedByReason: [String: Int] = [:]
        var durablyPersistedRecords = 0
        var totalInserted = 0
        var opticalInserted = 0
        var opticalConflicted = 0
        var opticalMinUnix: UInt32?
        var opticalMaxUnix: UInt32?

        var opticalDirtyTouched: Bool { opticalInserted > 0 || opticalConflicted > 0 }

        mutating func merge(_ other: RevisionInsertOutcome) {
            attemptedRecords += other.attemptedRecords
            structurallyValidRecords += other.structurallyValidRecords
            newlyInsertedRecords += other.newlyInsertedRecords
            exactDuplicates += other.exactDuplicates
            crossTransportDuplicates += other.crossTransportDuplicates
            conflictingPayloads += other.conflictingPayloads
            rejectedRecords += other.rejectedRecords
            for (reason, count) in other.rejectedByReason {
                rejectedByReason[reason, default: 0] += count
            }
            durablyPersistedRecords += other.durablyPersistedRecords
            totalInserted += other.totalInserted
            opticalInserted += other.opticalInserted
            opticalConflicted += other.opticalConflicted
            if let minU = other.opticalMinUnix {
                opticalMinUnix = opticalMinUnix.map { min($0, minU) } ?? minU
            }
            if let maxU = other.opticalMaxUnix {
                opticalMaxUnix = opticalMaxUnix.map { max($0, maxU) } ?? maxU
            }
        }
    }

    struct RevisionConflictRecord: Equatable {
        let source: String
        let revision: UInt8
        let packetType: UInt8
        let epoch: UInt32
        let subsec: UInt16
        let sequence: UInt32
        let firstPayloadSHA256: String
        let conflictingPayloadSHA256: String
        let detectedUnix: Int
    }

    struct CaptureInventoryEntry: Equatable, Sendable {
        var filename: String
        var source: String?
        var sourceConfidence: String
        var fileSize: Int64
        var modifiedUnix: Double
        var byteOffset: Int64
        var v18Complete: Bool
        var revisionComplete: Bool
        var status: String
        var attemptedRecords: Int
        var validRecords: Int
        var newlyInsertedRecords: Int
        var exactDuplicates: Int
        var crossTransportDuplicates: Int
        var conflictingPayloads: Int
        var rejectedRecords: Int
        var failedTransactions: Int
        var unattributedRecords: Int
        var durablyPersistedRecords: Int
        var lastError: String?
        var updatedUnix: Double
        var retainedBytes: Int64 = 0
        var prefixBytes: Int64 = 0
        var prefixSha256: String? = nil
        var decodedOffset: Int64 = 0
        var committedOffset: Int64 = 0
        var anchorCheckedRevisionCount: Int64 = 0
    }

    struct RevisionAnchorKey: Hashable {
        let revision: UInt8
        let epoch: UInt32
        let subsec: UInt16
        let sequence: UInt32
    }

    enum PayloadAnchorMatch: Equatable {
        case none
        case matched(source: String, key: RevisionAnchorKey)
        case conflictedOrAmbiguous
    }

    static func isValidCaptureFilename(_ filename: String) -> Bool {
        !filename.isEmpty && filename.utf8.count <= 255 && !filename.utf8.contains(0)
            && !filename.contains("/") && !filename.contains("\\")
            && filename != "." && filename != ".."
    }

    static func isValidCaptureSource(_ source: String) -> Bool {
        !source.isEmpty && source.utf8.count <= 128 && !source.utf8.contains(0)
    }

    static func verifiedPrefixSnapshot(
        of url: URL,
        expectedPriorBytes: Int64,
        expectedPriorSha256: String?,
        targetPrefixBytes: Int64
    ) throws -> (fileSize: Int64, prefixBytes: Int64, prefixSha256: String?) {
        let fm = FileManager.default
        let attrsBefore = try fm.attributesOfItem(atPath: url.path)
        let sizeBefore = (attrsBefore[.size] as? NSNumber)?.int64Value ?? 0
        let inodeBefore = (attrsBefore[.systemFileNumber] as? NSNumber)?.uint64Value
        guard sizeBefore >= targetPrefixBytes, targetPrefixBytes >= 0 else {
            throw Failure(message: "Capture file shrunk or truncated before prefix verification.")
        }
        if expectedPriorBytes > 0 {
            guard targetPrefixBytes >= expectedPriorBytes,
                  sizeBefore >= expectedPriorBytes,
                  let expectedPriorSha256, !expectedPriorSha256.isEmpty else {
                throw Failure(message: "Missing or inconsistent prior prefix digest.")
            }
        }
        guard targetPrefixBytes > 0 else {
            return (fileSize: sizeBefore, prefixBytes: 0, prefixSha256: nil)
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var priorHasher = SHA256()
        var targetHasher = SHA256()
        // Discovery commonly verifies the same committed prefix. Hash that
        // exact byte range once, but reuse its digest only after the existing
        // prior-digest comparison succeeds. Never skip reading or validation.
        let equalPrefix = expectedPriorBytes > 0 && targetPrefixBytes == expectedPriorBytes
        var verifiedPriorDigest: String?
        var offset: Int64 = 0

        while offset < targetPrefixBytes {
            let limit: Int64
            if expectedPriorBytes > 0 && offset < expectedPriorBytes {
                limit = expectedPriorBytes - offset
            } else {
                limit = targetPrefixBytes - offset
            }
            let toRead = Int(min(Int64(256 * 1024), limit))
            guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                throw Failure(message: "Capture file truncated during prefix verification.")
            }
            if expectedPriorBytes > 0 && offset < expectedPriorBytes {
                priorHasher.update(data: chunk)
            }
            if !equalPrefix { targetHasher.update(data: chunk) }
            offset += Int64(chunk.count)
            if expectedPriorBytes > 0 && offset == expectedPriorBytes {
                let priorDigest = priorHasher.finalize().map { String(format: "%02x", $0) }.joined()
                guard priorDigest == expectedPriorSha256 else {
                    throw Failure(message: "Capture prefix digest mismatch — existing prefix modified.")
                }
                verifiedPriorDigest = priorDigest
            }
        }

        let attrsAfter = try fm.attributesOfItem(atPath: url.path)
        let sizeAfter = (attrsAfter[.size] as? NSNumber)?.int64Value ?? 0
        let inodeAfter = (attrsAfter[.systemFileNumber] as? NSNumber)?.uint64Value
        if let inodeBefore, let inodeAfter, inodeBefore != inodeAfter {
            throw Failure(message: "Capture file was replaced during prefix verification.")
        }
        guard sizeAfter >= sizeBefore && sizeAfter >= targetPrefixBytes else {
            throw Failure(message: "Capture file changed or shrunk during prefix verification.")
        }

        let targetDigest: String
        if equalPrefix {
            guard let verifiedPriorDigest else { throw Failure(message: "Missing or inconsistent prior prefix digest.") }
            targetDigest = verifiedPriorDigest
        } else {
            targetDigest = targetHasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        return (fileSize: sizeAfter, prefixBytes: targetPrefixBytes, prefixSha256: targetDigest)
    }

    static func prefixSHA256(of url: URL, byteCount: Int64) throws -> String? {
        guard byteCount > 0 else { return nil }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var remaining = byteCount
        while remaining > 0 {
            let toRead = Int(min(Int64(256 * 1024), remaining))
            guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                return nil
            }
            hasher.update(data: chunk)
            remaining -= Int64(chunk.count)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256Hex(_ bytes: [UInt8]) -> String {
        SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    }

    private func insertRevisionEvidenceValidated(
        source: String,
        frames: [[UInt8]],
        provenance: String = "runtime"
    ) throws -> RevisionInsertOutcome {
        guard !source.isEmpty, source.utf8.count <= 128, !source.utf8.contains(0),
              frames.count <= 256, frames.allSatisfy({ (13...4096).contains($0.count) }),
              frames.reduce(0, { $0 + $1.count }) <= 1_048_576 else {
            throw Failure(message: "Invalid revision evidence batch")
        }
        guard frames.allSatisfy(Self.isPersistableRevisionFrame) else {
            throw Failure(message: "Unrecognized revision evidence envelope")
        }
        let normalizedProvenance = provenance == "inferred_anchor" ? "inferred_anchor" : "runtime"
        func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        func u32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(u16(b, i)) | UInt32(u16(b, i + 2)) << 16 }
        let selectSt = try prepare("SELECT payload FROM revision_evidence WHERE source = ? AND revision = ? AND epoch = ? AND subsec = ? AND sequence = ?")
        defer { sqlite3_finalize(selectSt) }
        let st = try prepare("INSERT OR IGNORE INTO revision_evidence(source, revision, epoch, subsec, sequence, payload, provenance) VALUES (?, ?, ?, ?, ?, ?, ?)")
        defer { sqlite3_finalize(st) }
        let conflictSt = try prepare("""
            INSERT OR IGNORE INTO revision_evidence_conflict(
                source, revision, packet_type, epoch, subsec, sequence,
                first_payload_sha256, conflicting_payload_sha256, conflicting_payload, detected_unix
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
        defer { sqlite3_finalize(conflictSt) }
        let detectedUnix = Int64(Date().timeIntervalSince1970)
        var outcome = RevisionInsertOutcome()
        for b in frames {
            outcome.attemptedRecords += 1
            outcome.structurallyValidRecords += 1
            let revision = b[1]
            let packetType = b[0]
            let sequence = u32(b, 3)
            let epoch = u32(b, 7)
            let subsec = u16(b, 11)

            sqlite3_reset(selectSt); sqlite3_clear_bindings(selectSt)
            guard sqlite3_bind_text(selectSt, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int(selectSt, 2, Int32(revision)) == SQLITE_OK,
                  sqlite3_bind_int64(selectSt, 3, Int64(epoch)) == SQLITE_OK,
                  sqlite3_bind_int(selectSt, 4, Int32(subsec)) == SQLITE_OK,
                  sqlite3_bind_int64(selectSt, 5, Int64(sequence)) == SQLITE_OK else { throw failure() }
            var existingPayloads: [[UInt8]] = []
            while true {
                let s = sqlite3_step(selectSt)
                if s == SQLITE_DONE { break }
                guard s == SQLITE_ROW else { throw failure() }
                existingPayloads.append([UInt8](try blob(selectSt, column: 0)))
            }

            if existingPayloads.contains(where: { $0 == b }) {
                outcome.exactDuplicates += 1
                continue
            }

            if let sameTransportFirst = existingPayloads.first(where: { $0.first == packetType }) {
                // Same-transport conflicting payload at identical header identity: isolate
                // into revision_evidence_conflict rather than silently discarding or overwriting.
                outcome.conflictingPayloads += 1
                let firstHash = Self.sha256Hex(sameTransportFirst)
                let newHash = Self.sha256Hex(b)
                sqlite3_reset(conflictSt); sqlite3_clear_bindings(conflictSt)
                guard sqlite3_bind_text(conflictSt, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int(conflictSt, 2, Int32(revision)) == SQLITE_OK,
                      sqlite3_bind_int(conflictSt, 3, Int32(packetType)) == SQLITE_OK,
                      sqlite3_bind_int64(conflictSt, 4, Int64(epoch)) == SQLITE_OK,
                      sqlite3_bind_int(conflictSt, 5, Int32(subsec)) == SQLITE_OK,
                      sqlite3_bind_int64(conflictSt, 6, Int64(sequence)) == SQLITE_OK,
                      sqlite3_bind_text(conflictSt, 7, firstHash, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(conflictSt, 8, newHash, -1, transient) == SQLITE_OK else { throw failure() }
                let conflictData = Data(b)
                let cBind = conflictData.withUnsafeBytes {
                    sqlite3_bind_blob(conflictSt, 9, $0.baseAddress, Int32(conflictData.count), transient)
                }
                guard cBind == SQLITE_OK,
                      sqlite3_bind_int64(conflictSt, 10, detectedUnix) == SQLITE_OK,
                      sqlite3_step(conflictSt) == SQLITE_DONE else { throw failure() }
                if revision == 20 || revision == 26 {
                    outcome.opticalConflicted += 1
                    outcome.opticalMinUnix = outcome.opticalMinUnix.map { min($0, epoch) } ?? epoch
                    outcome.opticalMaxUnix = outcome.opticalMaxUnix.map { max($0, epoch) } ?? epoch
                }
                continue
            }

            var isCrossTransportEquivalent = false
            if !existingPayloads.isEmpty {
                if existingPayloads.contains(where: { $0.dropFirst() == b.dropFirst() }) {
                    isCrossTransportEquivalent = true
                    outcome.crossTransportDuplicates += 1
                } else {
                    // Cross-transport body mismatch: preserve existing primary row and record conflict.
                    outcome.conflictingPayloads += 1
                    let firstHash = Self.sha256Hex(existingPayloads[0])
                    let newHash = Self.sha256Hex(b)
                    sqlite3_reset(conflictSt); sqlite3_clear_bindings(conflictSt)
                    guard sqlite3_bind_text(conflictSt, 1, source, -1, transient) == SQLITE_OK,
                          sqlite3_bind_int(conflictSt, 2, Int32(revision)) == SQLITE_OK,
                          sqlite3_bind_int(conflictSt, 3, Int32(packetType)) == SQLITE_OK,
                          sqlite3_bind_int64(conflictSt, 4, Int64(epoch)) == SQLITE_OK,
                          sqlite3_bind_int(conflictSt, 5, Int32(subsec)) == SQLITE_OK,
                          sqlite3_bind_int64(conflictSt, 6, Int64(sequence)) == SQLITE_OK,
                          sqlite3_bind_text(conflictSt, 7, firstHash, -1, transient) == SQLITE_OK,
                          sqlite3_bind_text(conflictSt, 8, newHash, -1, transient) == SQLITE_OK else { throw failure() }
                    let conflictData = Data(b)
                    let cBind = conflictData.withUnsafeBytes {
                        sqlite3_bind_blob(conflictSt, 9, $0.baseAddress, Int32(conflictData.count), transient)
                    }
                    guard cBind == SQLITE_OK,
                          sqlite3_bind_int64(conflictSt, 10, detectedUnix) == SQLITE_OK,
                          sqlite3_step(conflictSt) == SQLITE_DONE else { throw failure() }
                    if revision == 20 || revision == 26 {
                        outcome.opticalConflicted += 1
                        outcome.opticalMinUnix = outcome.opticalMinUnix.map { min($0, epoch) } ?? epoch
                        outcome.opticalMaxUnix = outcome.opticalMaxUnix.map { max($0, epoch) } ?? epoch
                    }
                    continue
                }
            }

            sqlite3_reset(st); sqlite3_clear_bindings(st)
            guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int(st, 2, Int32(revision)) == SQLITE_OK,
                  sqlite3_bind_int64(st, 3, Int64(epoch)) == SQLITE_OK,
                  sqlite3_bind_int(st, 4, Int32(subsec)) == SQLITE_OK,
                  sqlite3_bind_int64(st, 5, Int64(sequence)) == SQLITE_OK else { throw failure() }
            let data = Data(b)
            let status = data.withUnsafeBytes { sqlite3_bind_blob(st, 6, $0.baseAddress, Int32(data.count), transient) }
            guard status == SQLITE_OK,
                  sqlite3_bind_text(st, 7, normalizedProvenance, -1, transient) == SQLITE_OK,
                  sqlite3_step(st) == SQLITE_DONE else { throw failure() }
            let rowChanges = Int(sqlite3_changes(db))
            outcome.totalInserted += rowChanges
            outcome.durablyPersistedRecords += rowChanges
            if !isCrossTransportEquivalent && rowChanges > 0 {
                outcome.newlyInsertedRecords += rowChanges
            }
            if !isCrossTransportEquivalent && rowChanges > 0 && (revision == 20 || revision == 26) {
                outcome.opticalInserted += rowChanges
                outcome.opticalMinUnix = outcome.opticalMinUnix.map { min($0, epoch) } ?? epoch
                outcome.opticalMaxUnix = outcome.opticalMaxUnix.map { max($0, epoch) } ?? epoch
            }
            if !isCrossTransportEquivalent && rowChanges > 0 && revision == 21,
               let summary = PhysiologicalFeatureProvider.V21SecondSummary.from(frame: b) {
                try upsertIMUSecondSummary(source: source, summary: summary)
            }
            if !isCrossTransportEquivalent && rowChanges > 0 && revision == 22,
               let v22 = Gen5V22Record.decode(b) {
                try upsertFirmwareSecondSummary(source: source, record: v22)
            }
        }
        return outcome
    }

    private func upsertIMUSecondSummary(source: String, summary: PhysiologicalFeatureProvider.V21SecondSummary) throws {
        let lookup = try prepare("SELECT payload FROM imu_second_summary WHERE source = ? AND unix = ?")
        defer { sqlite3_finalize(lookup) }
        guard sqlite3_bind_text(lookup, 1, source, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(lookup, 2, Int64(summary.unix)) == SQLITE_OK else { throw failure() }
        var toStore = summary
        let lookupStatus = sqlite3_step(lookup)
        if lookupStatus == SQLITE_ROW {
            let data = try blob(lookup, column: 0)
            if let existing = try? decoder.decode(PhysiologicalFeatureProvider.V21SecondSummary.self, from: data) {
                toStore = PhysiologicalFeatureProvider.V21SecondSummary.merge(existing, with: summary)
                if toStore == existing { return }
            } else {
                // A corrupt derived cache must not block retention of new raw evidence.
                // Preserve an explicitly unqualified replacement until verified replay.
                toStore.hasConflictingFrames = true
            }
        } else if lookupStatus != SQLITE_DONE { throw failure() }
        let encoded = try encoder.encode(toStore)
        let st = try prepare("INSERT OR REPLACE INTO imu_second_summary (source, unix, payload) VALUES (?, ?, ?)")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(st, 2, Int64(toStore.unix)) == SQLITE_OK else { throw failure() }
        let bindStatus = encoded.withUnsafeBytes {
            sqlite3_bind_blob(st, 3, $0.baseAddress, Int32(encoded.count), transient)
        }
        guard bindStatus == SQLITE_OK, sqlite3_step(st) == SQLITE_DONE else { throw failure() }
    }

    /// Resume upgrade migration even if new packets already populated part of
    /// the summary table. Commit a bounded newest-first cursor with its cache.
    /// Newly arriving and late raw rows continue to be summarized on insertion.
    private func advanceIMUSummaryBackfill(source: String, cutoff: Int64, latest: Int64) throws {
        let key = "imu_summary_backfill_v4:" + source
        let checkpoint = try metadata(key)
        if checkpoint == "done" { return }
        let upper = min(checkpoint.flatMap { Int64($0) } ?? latest, latest)
        guard upper >= cutoff else {
            try transaction { try setMetadata(key, value: "done") }
            return
        }
        try transaction {
            let st = try prepare("""
                WITH selected_seconds AS (
                    SELECT DISTINCT epoch FROM revision_evidence
                    WHERE source = ? AND revision = 21 AND epoch BETWEEN ? AND ?
                    ORDER BY epoch DESC LIMIT 1024
                )
                SELECT r.epoch, r.payload FROM selected_seconds s
                JOIN revision_evidence r ON r.source = ? AND r.revision = 21 AND r.epoch = s.epoch
                ORDER BY r.epoch DESC, r.subsec DESC, r.sequence DESC, r.payload
                """)
            defer { sqlite3_finalize(st) }
            guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(st, 2, cutoff) == SQLITE_OK,
                  sqlite3_bind_int64(st, 3, upper) == SQLITE_OK,
                  sqlite3_bind_text(st, 4, source, -1, transient) == SQLITE_OK else { throw failure() }
            var summaries: [Int: PhysiologicalFeatureProvider.V21SecondSummary] = [:]
            var earliest: Int64?
            var distinctSeconds = 0
            while true {
                let status = sqlite3_step(st)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                let epoch = sqlite3_column_int64(st, 0)
                if earliest != epoch { distinctSeconds += 1; earliest = epoch }
                let bytes = [UInt8](try blob(st, column: 1))
                if let summary = PhysiologicalFeatureProvider.V21SecondSummary.from(frame: bytes) {
                    if let existing = summaries[summary.unix] {
                        summaries[summary.unix] = PhysiologicalFeatureProvider.V21SecondSummary.merge(existing, with: summary)
                    } else {
                        summaries[summary.unix] = summary
                    }
                }
            }
            for item in summaries.values { try upsertIMUSecondSummary(source: source, summary: item) }
            let next: String
            if distinctSeconds == 1024, let earliest, earliest > cutoff {
                next = String(earliest - 1)
            } else {
                next = "done"
            }
            try setMetadata(key, value: next)
        }
    }

    func imuSummaryBackfillPending(source: String) throws -> Bool {
        guard try revisionEvidenceLatest(source: source, revision: 21) != nil else { return false }
        return try metadata("imu_summary_backfill_v4:" + source) != "done"
    }

    /// Bounded chronological source-scoped summaries. The migration always
    /// covers the complete retained 72h window, independent of a caller's
    /// narrower query. Quarantined seconds remain visible to diagnostics but
    /// are not eligible for physiological consumers.
    func imuSecondSummaries(
        source: String,
        maxAgeSeconds: Int = PhysiologicalFeatureProvider.maxRetainedSeconds,
        limit: Int = 259_200,
        shouldContinue: () -> Bool = { true }
    ) throws -> [PhysiologicalFeatureProvider.V21SecondSummary] {
        guard shouldContinue() else { throw CancellationError() }
        guard !source.isEmpty,
              let latestRaw = try revisionEvidenceLatest(source: source, revision: 21),
              latestRaw.isFinite, latestRaw >= 0, latestRaw < Double(UInt32.max) + 1 else { return [] }
        let latest = Int64(latestRaw)
        let retainedAge = Int64(PhysiologicalFeatureProvider.maxRetainedSeconds)
        let age = Int64(max(1, min(maxAgeSeconds, PhysiologicalFeatureProvider.maxRetainedSeconds)))
        let cutoff = max(0, latest - age)
        let cappedLimit = max(1, min(limit, 259_200))
        if sqlite3_db_readonly(db, "main") == 0 {
            try advanceIMUSummaryBackfill(source: source, cutoff: max(0, latest - retainedAge), latest: latest)
        }
        guard shouldContinue() else { throw CancellationError() }
        let st = try prepare("""
            SELECT s.payload, EXISTS(
                SELECT 1 FROM revision_evidence_conflict c
                WHERE c.source = s.source AND c.revision = 21 AND c.epoch = s.unix
            )
            FROM imu_second_summary s
            WHERE s.source = ? AND s.unix BETWEEN ? AND ?
            ORDER BY s.unix DESC LIMIT ?
            """)
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(st, 2, cutoff) == SQLITE_OK,
              sqlite3_bind_int64(st, 3, latest) == SQLITE_OK,
              sqlite3_bind_int(st, 4, Int32(cappedLimit)) == SQLITE_OK else { throw failure() }
        var rows: [PhysiologicalFeatureProvider.V21SecondSummary] = []
        while true {
            if rows.count.isMultiple(of: 256), !shouldContinue() { throw CancellationError() }
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure() }
            var decoded = try autoreleasepool {
                try decoder.decode(PhysiologicalFeatureProvider.V21SecondSummary.self,
                                   from: blob(st, column: 0))
            }
            decoded.hasConflictingFrames = decoded.hasConflictingFrames || sqlite3_column_int(st, 1) != 0
            rows.append(decoded)
        }
        guard shouldContinue() else { throw CancellationError() }
        rows.reverse()
        return rows
    }

    struct FirmwareSecondSummary: Codable, Equatable {
        let unix: Int
        let tag: UInt8
        var hasTag6Accel: Bool = false
        var tag6PeakJerkG: Double? = nil
        var tag6MeanGravityG: [Double]? = nil
        var tag6AxisZeroCrossings: [Int]? = nil
        var isOpticalRingCopyOfR26: Bool = false
        var isUnsupportedOpaqueTag8: Bool = false
        var queuedOpticalChannel: UInt8? = nil
    }

    private func upsertFirmwareSecondSummary(source: String, record: Gen5V22Record) throws {
        let tag6 = record.tag6WireFields
        let summary = FirmwareSecondSummary(
            unix: Int(record.header.unix),
            tag: record.tag,
            hasTag6Accel: tag6 != nil,
            tag6PeakJerkG: tag6?.dynamicAccelPeakJerkG,
            tag6MeanGravityG: tag6?.meanGravityG.map { [$0.x, $0.y, $0.z] },
            tag6AxisZeroCrossings: tag6?.axisZeroCrossings.map { [$0.x, $0.y, $0.z] },
            isOpticalRingCopyOfR26: record.isOpticalRingCopyOfR26,
            isUnsupportedOpaqueTag8: record.isUnsupportedOpaqueTag8,
            queuedOpticalChannel: record.queuedOptical?.channel
        )
        let encoded = try encoder.encode(summary)
        let st = try prepare("INSERT OR REPLACE INTO firmware_second_summary (source, unix, payload) VALUES (?, ?, ?)")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(st, 2, Int64(summary.unix)) == SQLITE_OK else { throw failure() }
        let bindStatus = encoded.withUnsafeBytes {
            sqlite3_bind_blob(st, 3, $0.baseAddress, Int32(encoded.count), transient)
        }
        guard bindStatus == SQLITE_OK, sqlite3_step(st) == SQLITE_DONE else { throw failure() }
    }

    private func advanceFirmwareSummaryBackfill(source: String, cutoff: Int64, latest: Int64) throws {
        let key = "firmware_summary_backfill_v1:" + source
        let checkpoint = try metadata(key)
        if checkpoint == "done" { return }
        let upper = min(checkpoint.flatMap { Int64($0) } ?? latest, latest)
        guard upper >= cutoff else {
            try transaction { try setMetadata(key, value: "done") }
            return
        }
        try transaction {
            let st = try prepare("""
                WITH selected_seconds AS (
                    SELECT DISTINCT epoch FROM revision_evidence
                    WHERE source = ? AND revision = 22 AND epoch BETWEEN ? AND ?
                    ORDER BY epoch DESC LIMIT 1024
                )
                SELECT r.epoch, r.payload FROM selected_seconds s
                JOIN revision_evidence r ON r.source = ? AND r.revision = 22 AND r.epoch = s.epoch
                ORDER BY r.epoch DESC, r.subsec DESC, r.sequence DESC, r.payload
                """)
            defer { sqlite3_finalize(st) }
            guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(st, 2, cutoff) == SQLITE_OK,
                  sqlite3_bind_int64(st, 3, upper) == SQLITE_OK,
                  sqlite3_bind_text(st, 4, source, -1, transient) == SQLITE_OK else { throw failure() }
            var earliest: Int64?
            var distinctSeconds = 0
            while true {
                let status = sqlite3_step(st)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                let epoch = sqlite3_column_int64(st, 0)
                if earliest != epoch { distinctSeconds += 1; earliest = epoch }
                let bytes = [UInt8](try blob(st, column: 1))
                if let v22 = Gen5V22Record.decode(bytes) {
                    try upsertFirmwareSecondSummary(source: source, record: v22)
                }
            }
            let next: String
            if distinctSeconds == 1024, let earliest, earliest > cutoff {
                next = String(earliest - 1)
            } else {
                next = "done"
            }
            try setMetadata(key, value: next)
        }
    }

    func queryFirmwareSecondSummaries(
        source: String,
        maxAgeSeconds: Int = PhysiologicalFeatureProvider.maxRetainedSeconds,
        limit: Int = 259_200
    ) throws -> [FirmwareSecondSummary] {
        guard !source.isEmpty else { return [] }
        let cappedLimit = max(1, min(limit, 259_200))
        guard let latestRaw = try revisionEvidenceLatest(source: source, revision: 22),
              latestRaw.isFinite, latestRaw >= 0, latestRaw < Double(UInt32.max) + 1 else {
            return []
        }
        let latest = Int64(latestRaw)
        let retainedAge = Int64(PhysiologicalFeatureProvider.maxRetainedSeconds)
        let age = Int64(max(1, min(maxAgeSeconds, PhysiologicalFeatureProvider.maxRetainedSeconds)))
        let cutoff = max(0, latest - age)
        if sqlite3_db_readonly(db, "main") == 0 {
            try advanceFirmwareSummaryBackfill(source: source, cutoff: max(0, latest - retainedAge), latest: latest)
        }

        let st = try prepare("""
            SELECT payload FROM firmware_second_summary
            WHERE source = ? AND unix BETWEEN ? AND ?
            ORDER BY unix DESC LIMIT ?
            """)
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(st, 2, cutoff) == SQLITE_OK,
              sqlite3_bind_int64(st, 3, latest) == SQLITE_OK,
              sqlite3_bind_int(st, 4, Int32(cappedLimit)) == SQLITE_OK else { throw failure() }
        var rows: [FirmwareSecondSummary] = []
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure() }
            let decoded = try decoder.decode(FirmwareSecondSummary.self, from: blob(st, column: 0))
            rows.append(decoded)
        }
        rows.reverse()
        return rows
    }

    /// Limit lookups by candidate duration, not a fixed lookback. If an
    /// earlier session has IoU >= 1/2 with [start, end], the intersection is
    /// at most the candidate duration d and the union is at least end -
    /// earlierStart + 1. Therefore earlierStart >= start - d. A later
    /// matching start cannot exceed end. The extra 60 seconds preserve
    /// existing start-jitter tolerance, also requiring actual overlap.
    static func continuousWorkoutCandidateStarts(start: Int, end: Int) throws -> ClosedRange<Int> {
        guard start >= 0, end >= start, end < Int.max else {
            throw Failure(message: "Invalid continuous workout interval")
        }
        let duration = end - start + 1
        return max(0, start - max(duration, 60))...max(end, start + min(60, Int.max - start))
    }

    /// Incremental persistence of continuous automatic workouts using a
    /// duration-bounded primary-key lookup per candidate. Replace only a
    /// matched row, without rewriting unrelated or older workouts. Keep the
    /// existing schema so all previously saved sessions remain readable.
    func persistContinuousWorkouts(
        source: String,
        sessions: [ContinuousActivityIntelligence.ContinuousSession]
    ) throws {
        guard !source.isEmpty, !sessions.isEmpty, sqlite3_db_readonly(db, "main") == 0 else { return }
        try transaction {
            let existingSt = try prepare("""
                SELECT start_unix, payload FROM continuous_activity_session
                WHERE source = ? AND start_unix BETWEEN ? AND ?
                ORDER BY start_unix ASC
                """)
            defer { sqlite3_finalize(existingSt) }
            let del = try prepare("DELETE FROM continuous_activity_session WHERE source = ? AND start_unix = ?")
            defer { sqlite3_finalize(del) }
            let ins = try prepare("INSERT OR REPLACE INTO continuous_activity_session (source, start_unix, sport, payload) VALUES (?, ?, ?, ?)")
            defer { sqlite3_finalize(ins) }

            var maxEnd = 0
            for cand in sessions {
                let range = try Self.continuousWorkoutCandidateStarts(start: cand.startUnix, end: cand.endUnix)
                sqlite3_reset(existingSt); sqlite3_clear_bindings(existingSt)
                guard sqlite3_bind_text(existingSt, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(existingSt, 2, Int64(range.lowerBound)) == SQLITE_OK,
                      sqlite3_bind_int64(existingSt, 3, Int64(range.upperBound)) == SQLITE_OK else { throw failure() }
                var match: ContinuousActivityIntelligence.ContinuousSession?
                while true {
                    let status = sqlite3_step(existingSt)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw failure() }
                    let keyStart = sqlite3_column_int64(existingSt, 0)
                    let prev = try decoder.decode(ContinuousActivityIntelligence.ContinuousSession.self, from: blob(existingSt, column: 1))
                    guard Int64(prev.startUnix) == keyStart else {
                        throw Failure(message: "Continuous workout key does not match payload")
                    }
                    _ = try Self.continuousWorkoutCandidateStarts(start: prev.startUnix, end: prev.endUnix)
                    let inter = min(prev.endUnix, cand.endUnix) - max(prev.startUnix, cand.startUnix) + 1
                    let union = max(prev.endUnix, cand.endUnix) - min(prev.startUnix, cand.startUnix) + 1
                    // Exact ceil(union/2) avoids floating-point boundary
                    // rounding and multiplication overflow for unusual timestamps.
                    if inter > 0 && (abs(prev.startUnix - cand.startUnix) <= 60 || inter >= union / 2 + union % 2) {
                        // Never displace a different overlapping session if the
                        // exact durable key exists. Otherwise retain the existing
                        // oldest-first deterministic matching rule. Ambiguous old
                        // duplicates are not silently scrubbed.
                        if match == nil || prev.startUnix == cand.startUnix {
                            match = prev
                        }
                    }
                }
                guard sqlite3_reset(existingSt) == SQLITE_OK else { throw failure() }
                if let prev = match {
                    let rankCand = cand.provenance == .r21Primary ? 3 : (cand.provenance == .r22Tag6Fallback ? 2 : 1)
                    let rankPrev = prev.provenance == .r21Primary ? 3 : (prev.provenance == .r22Tag6Fallback ? 2 : 1)
                    // Retain the existing evidence preference for delayed backfill.
                    guard rankCand > rankPrev || (rankCand == rankPrev && (cand.durationS > prev.durationS || (cand.durationS == prev.durationS && cand.confidence >= prev.confidence))) else {
                        maxEnd = max(maxEnd, prev.endUnix)
                        continue
                    }
                    if prev == cand {
                        maxEnd = max(maxEnd, prev.endUnix)
                        continue
                    }
                    if prev.startUnix != cand.startUnix {
                        sqlite3_reset(del); sqlite3_clear_bindings(del)
                        guard sqlite3_bind_text(del, 1, source, -1, transient) == SQLITE_OK,
                              sqlite3_bind_int64(del, 2, Int64(prev.startUnix)) == SQLITE_OK,
                              sqlite3_step(del) == SQLITE_DONE else { throw failure() }
                    }
                }

                let encoded = try encoder.encode(cand)
                sqlite3_reset(ins); sqlite3_clear_bindings(ins)
                guard sqlite3_bind_text(ins, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(ins, 2, Int64(cand.startUnix)) == SQLITE_OK,
                      sqlite3_bind_text(ins, 3, cand.sport.rawValue, -1, transient) == SQLITE_OK else { throw failure() }
                let bStat = encoded.withUnsafeBytes {
                    sqlite3_bind_blob(ins, 4, $0.baseAddress, Int32(encoded.count), transient)
                }
                guard bStat == SQLITE_OK, sqlite3_step(ins) == SQLITE_DONE else { throw failure() }
                maxEnd = max(maxEnd, cand.endUnix)
            }
            try setMetadata("continuous_activity_backfill_v1:" + source, value: String(maxEnd))
        }
    }

    /// Bounded keyset-paginated read of durable continuous workouts (`beforeStartUnix` pages backward).
    func queryContinuousWorkouts(
        source: String,
        maxAgeSeconds: Int? = nil,
        limit: Int? = 128,
        beforeStartUnix: Int? = nil
    ) throws -> [ContinuousActivityIntelligence.ContinuousSession] {
        guard !source.isEmpty else { return [] }
        let pageLimit = max(1, min(limit ?? 128, 256))
        let latestSt = try prepare("SELECT MAX(start_unix) FROM continuous_activity_session WHERE source = ?")
        defer { sqlite3_finalize(latestSt) }
        guard sqlite3_bind_text(latestSt, 1, source, -1, transient) == SQLITE_OK,
              sqlite3_step(latestSt) == SQLITE_ROW,
              sqlite3_column_type(latestSt, 0) != SQLITE_NULL else { return [] }
        let latest = sqlite3_column_int64(latestSt, 0)
        let cutoff: Int64 = maxAgeSeconds.map { max(0, latest - Int64(max(1, $0))) } ?? 0
        let upper: Int64 = beforeStartUnix.map { min(latest, Int64($0) - 1) } ?? latest
        guard upper >= cutoff else { return [] }
        let st = try prepare("""
            SELECT payload FROM continuous_activity_session
            WHERE source = ? AND start_unix BETWEEN ? AND ?
            ORDER BY start_unix DESC LIMIT ?
            """)
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(st, 2, cutoff) == SQLITE_OK,
              sqlite3_bind_int64(st, 3, upper) == SQLITE_OK,
              sqlite3_bind_int(st, 4, Int32(pageLimit)) == SQLITE_OK else { throw failure() }
        var out: [ContinuousActivityIntelligence.ContinuousSession] = []
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure() }
            out.append(try decoder.decode(ContinuousActivityIntelligence.ContinuousSession.self, from: blob(st, column: 0)))
        }
        out.reverse()
        return out
    }

    private func migrateShadowGymSetSchemaIfNeeded() throws {
        let ddl: String? = try {
            let st = try prepare("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'shadow_gym_set'")
            defer { sqlite3_finalize(st) }
            guard sqlite3_step(st) == SQLITE_ROW, let sqlPtr = sqlite3_column_text(st, 0) else { return nil }
            return String(cString: sqlPtr).lowercased().replacingOccurrences(of: " ", with: "")
        }()
        guard let ddl, !ddl.contains("primarykey(source,start_unix,exercise)") else { return }
        try execute("ALTER TABLE shadow_gym_set RENAME TO shadow_gym_set_legacy")
        try execute("CREATE TABLE shadow_gym_set (source TEXT NOT NULL, start_unix INTEGER NOT NULL, exercise TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(source, start_unix, exercise)) WITHOUT ROWID")
        try execute("""
            INSERT OR IGNORE INTO shadow_gym_set (source, start_unix, exercise, payload)
            SELECT source, start_unix, exercise, payload FROM shadow_gym_set_legacy
            """)
        try execute("DROP TABLE shadow_gym_set_legacy")
    }

    private static func shadowSetSourcePriority(_ source: String) -> Int {
        let low = source.lowercased()
        if low.contains("r21") { return 2 }
        if low.contains("r22") { return 1 }
        return 0
    }

    private static func shadowSetsMatch(
        _ existing: GymExerciseIntelligence.ExerciseSetSegment,
        _ cand: GymExerciseIntelligence.ExerciseSetSegment
    ) -> Bool {
        guard abs(existing.startUnix - cand.startUnix) <= 3.0 else { return false }
        if existing.exercise != cand.exercise && existing.exercise != .unknown && cand.exercise != .unknown {
            return false
        }
        let overlap = min(existing.endUnix, cand.endUnix) - max(existing.startUnix, cand.startUnix)
        let minDur = min(max(0.0, existing.endUnix - existing.startUnix), max(0.0, cand.endUnix - cand.startUnix))
        if minDur > 0.0 {
            return overlap >= 0.5 * minDur
        }
        return abs(existing.startUnix - cand.startUnix) <= 1.0 && abs(existing.endUnix - cand.endUnix) <= 1.0
    }

    private static func shouldReplaceShadowSet(
        existing: GymExerciseIntelligence.ExerciseSetSegment,
        cand: GymExerciseIntelligence.ExerciseSetSegment,
        authoritative: Bool
    ) -> Bool {
        if authoritative { return true }
        if existing.exercise == .unknown && cand.exercise != .unknown { return true }
        if existing.exercise != .unknown && cand.exercise == .unknown { return false }
        let candPri = shadowSetSourcePriority(cand.source)
        let exPri = shadowSetSourcePriority(existing.source)
        if candPri != exPri { return candPri > exPri }
        if cand.confidence > existing.confidence + 1e-6 { return true }
        if cand.confidence < existing.confidence - 1e-6 { return false }
        let candDur = max(0.0, cand.endUnix - cand.startUnix)
        let exDur = max(0.0, existing.endUnix - existing.startUnix)
        if candDur > exDur + 0.5 { return true }
        if candDur < exDur - 0.5 { return false }
        return true
    }

    /// Persists shadow-only gym exercise sets with exercise-aware dedup and authoritative correction support (`O(new)` memory).
    func persistShadowGymSets(
        source: String,
        sets: [GymExerciseIntelligence.ExerciseSetSegment],
        authoritative: Bool = false
    ) throws {
        guard !source.isEmpty, !sets.isEmpty, sqlite3_db_readonly(db, "main") == 0 else { return }
        let minWin = Int64(max(0.0, (sets.map(\.startUnix).min() ?? 0.0) - 60.0))
        let maxWin = Int64((sets.map(\.endUnix).max() ?? 0.0) + 60.0)
        try transaction {
            var merged: [GymExerciseIntelligence.ExerciseSetSegment] = try {
                let exSt = try prepare("SELECT payload FROM shadow_gym_set WHERE source = ? AND start_unix BETWEEN ? AND ? ORDER BY start_unix ASC, exercise ASC")
                defer { sqlite3_finalize(exSt) }
                guard sqlite3_bind_text(exSt, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(exSt, 2, minWin) == SQLITE_OK,
                      sqlite3_bind_int64(exSt, 3, maxWin) == SQLITE_OK else { throw failure() }
                var existingRows: [GymExerciseIntelligence.ExerciseSetSegment] = []
                while true {
                    let st = sqlite3_step(exSt)
                    if st == SQLITE_DONE { break }
                    guard st == SQLITE_ROW else { throw failure() }
                    existingRows.append(try decoder.decode(GymExerciseIntelligence.ExerciseSetSegment.self, from: blob(exSt, column: 0)))
                }
                return existingRows
            }()
            for cand in sets {
                if let idx = merged.firstIndex(where: { Self.shadowSetsMatch($0, cand) }) {
                    if Self.shouldReplaceShadowSet(existing: merged[idx], cand: cand, authoritative: authoritative) {
                        merged[idx] = cand
                    }
                } else {
                    merged.append(cand)
                }
            }
            try {
                let del = try prepare("DELETE FROM shadow_gym_set WHERE source = ? AND start_unix BETWEEN ? AND ?")
                defer { sqlite3_finalize(del) }
                guard sqlite3_bind_text(del, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(del, 2, minWin) == SQLITE_OK,
                      sqlite3_bind_int64(del, 3, maxWin) == SQLITE_OK,
                      sqlite3_step(del) == SQLITE_DONE else { throw failure() }
            }()
            let ins = try prepare("INSERT OR REPLACE INTO shadow_gym_set (source, start_unix, exercise, payload) VALUES (?, ?, ?, ?)")
            defer { sqlite3_finalize(ins) }
            for row in merged.sorted(by: {
                if $0.startUnix != $1.startUnix { return $0.startUnix < $1.startUnix }
                return $0.exercise.rawValue < $1.exercise.rawValue
            }) {
                let encoded = try encoder.encode(row)
                sqlite3_reset(ins); sqlite3_clear_bindings(ins)
                guard sqlite3_bind_text(ins, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(ins, 2, Int64(row.startUnix.rounded())) == SQLITE_OK,
                      sqlite3_bind_text(ins, 3, row.exercise.rawValue, -1, transient) == SQLITE_OK else { throw failure() }
                let bs = encoded.withUnsafeBytes { sqlite3_bind_blob(ins, 4, $0.baseAddress, Int32(encoded.count), transient) }
                guard bs == SQLITE_OK, sqlite3_step(ins) == SQLITE_DONE else { throw failure() }
            }
        }
    }

    func queryShadowGymSets(
        source: String,
        limit: Int? = 128,
        beforeStartUnix: Int? = nil,
        beforeExercise: GymExerciseIntelligence.ExerciseKind? = nil
    ) throws -> [GymExerciseIntelligence.ExerciseSetSegment] {
        guard !source.isEmpty else { return [] }
        let pageLimit = max(1, min(limit ?? 128, 256))
        let st: OpaquePointer
        if let beforeStartUnix, let beforeExercise {
            st = try prepare("SELECT payload FROM shadow_gym_set WHERE source = ? AND (start_unix < ? OR (start_unix = ? AND exercise < ?)) ORDER BY start_unix DESC, exercise DESC LIMIT ?")
            guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(st, 2, Int64(beforeStartUnix)) == SQLITE_OK,
                  sqlite3_bind_int64(st, 3, Int64(beforeStartUnix)) == SQLITE_OK,
                  sqlite3_bind_text(st, 4, beforeExercise.rawValue, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int(st, 5, Int32(pageLimit)) == SQLITE_OK else {
                sqlite3_finalize(st)
                throw failure()
            }
        } else {
            let upper: Int64 = beforeStartUnix.map { Int64($0) - 1 } ?? Int64.max
            st = try prepare("SELECT payload FROM shadow_gym_set WHERE source = ? AND start_unix <= ? ORDER BY start_unix DESC, exercise DESC LIMIT ?")
            guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(st, 2, upper) == SQLITE_OK,
                  sqlite3_bind_int(st, 3, Int32(pageLimit)) == SQLITE_OK else {
                sqlite3_finalize(st)
                throw failure()
            }
        }
        defer { sqlite3_finalize(st) }
        var out: [GymExerciseIntelligence.ExerciseSetSegment] = []
        while true {
            let s = sqlite3_step(st)
            if s == SQLITE_DONE { break }
            guard s == SQLITE_ROW else { throw failure() }
            out.append(try decoder.decode(GymExerciseIntelligence.ExerciseSetSegment.self, from: blob(st, column: 0)))
        }
        out.reverse()
        return out
    }

    private func insertRevisionEvidenceChunked(
        source: String,
        frames: [[UInt8]],
        provenance: String = "runtime"
    ) throws -> RevisionInsertOutcome {
        guard !frames.isEmpty else { return RevisionInsertOutcome() }
        var total = RevisionInsertOutcome()
        var chunk: [[UInt8]] = []
        var chunkBytes = 0
        chunk.reserveCapacity(min(256, frames.count))
        for frame in frames {
            if frame.count > 4096 || frame.count < 13 {
                throw Failure(message: "Invalid revision evidence batch")
            }
            if !chunk.isEmpty && (chunk.count >= 256 || chunkBytes + frame.count > 1_048_576) {
                total.merge(try insertRevisionEvidenceValidated(source: source, frames: chunk, provenance: provenance))
                chunk.removeAll(keepingCapacity: true)
                chunkBytes = 0
            }
            chunk.append(frame)
            chunkBytes += frame.count
        }
        if !chunk.isEmpty {
            total.merge(try insertRevisionEvidenceValidated(source: source, frames: chunk, provenance: provenance))
        }
        return total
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
            let outcome = try insertRevisionEvidenceValidated(source: source, frames: frames)
            if outcome.opticalDirtyTouched,
               let minU = outcome.opticalMinUnix,
               let maxU = outcome.opticalMaxUnix {
                try markOpticalRespiratoryBurstDirty(source: source, minUnix: minU, maxUnix: maxU)
            }
            return outcome.totalInserted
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
        try commitRevisionEvidenceBatchedAudited(source: source, frames: frames).totalInserted
    }

    /// Audited batched commit returning detailed per-category persistence accounting.
    /// Rejections are filtered prior to transaction entry when `rejectInvalid` is true;
    /// otherwise throws and rolls back atomically on invalid frames.
    func commitRevisionEvidenceBatchedAudited(
        source: String,
        frames: [[UInt8]],
        filterInvalid: Bool = false,
        provenance: String = "runtime"
    ) throws -> RevisionInsertOutcome {
        guard !frames.isEmpty else { return RevisionInsertOutcome() }
        var outcome = RevisionInsertOutcome()
        var validFrames: [[UInt8]] = []
        if filterInvalid {
            validFrames.reserveCapacity(frames.count)
            for frame in frames {
                switch Self.validateRevisionFrame(frame) {
                case .valid:
                    validFrames.append(frame)
                case .rejected(let reason):
                    outcome.attemptedRecords += 1
                    outcome.rejectedRecords += 1
                    outcome.rejectedByReason[reason, default: 0] += 1
                }
            }
            guard !validFrames.isEmpty else { return outcome }
        } else {
            validFrames = frames
        }
        let persisted = try transaction {
            let chunkOutcome = try insertRevisionEvidenceChunked(source: source, frames: validFrames, provenance: provenance)
            if chunkOutcome.opticalDirtyTouched,
               let minU = chunkOutcome.opticalMinUnix,
               let maxU = chunkOutcome.opticalMaxUnix {
                try markOpticalRespiratoryBurstDirty(source: source, minUnix: minU, maxUnix: maxU)
            }
            return chunkOutcome
        }
        outcome.merge(persisted)
        return outcome
    }

    func revisionEvidenceConflictCount(source: String) throws -> Int {
        guard !source.isEmpty else { return 0 }
        let st = try prepare("SELECT COUNT(*) FROM revision_evidence_conflict WHERE source = ?")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK else { throw failure() }
        guard sqlite3_step(st) == SQLITE_ROW else { throw failure() }
        return Int(sqlite3_column_int64(st, 0))
    }

    func revisionEvidenceConflicts(source: String, limit: Int = 64) throws -> [RevisionConflictRecord] {
        guard !source.isEmpty else { return [] }
        let st = try prepare("""
            SELECT source, revision, packet_type, epoch, subsec, sequence,
                   first_payload_sha256, conflicting_payload_sha256, detected_unix
            FROM revision_evidence_conflict
            WHERE source = ?
            ORDER BY epoch DESC, subsec DESC, sequence DESC
            LIMIT ?
            """)
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
              sqlite3_bind_int(st, 2, Int32(max(1, min(limit, 512)))) == SQLITE_OK else { throw failure() }
        var rows: [RevisionConflictRecord] = []
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW else { throw failure() }
            let src = sqlite3_column_text(st, 0).map { String(cString: $0) } ?? source
            let rev = UInt8(clamping: Int(sqlite3_column_int(st, 1)))
            let pkt = UInt8(clamping: Int(sqlite3_column_int(st, 2)))
            let epoch = UInt32(max(0, sqlite3_column_int64(st, 3)))
            let subsec = UInt16(clamping: Int(sqlite3_column_int(st, 4)))
            let seq = UInt32(max(0, sqlite3_column_int64(st, 5)))
            let firstHash = sqlite3_column_text(st, 6).map { String(cString: $0) } ?? ""
            let confHash = sqlite3_column_text(st, 7).map { String(cString: $0) } ?? ""
            let detected = Int(sqlite3_column_int64(st, 8))
            rows.append(RevisionConflictRecord(
                source: src, revision: rev, packetType: pkt, epoch: epoch, subsec: subsec, sequence: seq,
                firstPayloadSHA256: firstHash, conflictingPayloadSHA256: confHash, detectedUnix: detected
            ))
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
    /// Cross-transport copies (0x2B + 0x2F) share identity and are deduplicated here (preferring 0x2F)
    /// so consumer pipelines never double-count identical seconds.
    func latestRevisionFrames(source: String,
                              revisions: [UInt8],
                              limitPerRevision: Int = 64,
                              shouldContinue: () -> Bool = { true }) throws -> [[UInt8]] {
        guard shouldContinue() else { throw CancellationError() }
        guard !source.isEmpty else { return [] }
        let limit = max(1, min(limitPerRevision, 512))
        let fetchLimit = limit * 2
        struct RowKey: Hashable {
            let revision: UInt8
            let epoch: Int64
            let subsec: Int
            let seq: Int64
        }
        var rows: [(epoch: Int64, subsec: Int, seq: Int64, bytes: [UInt8])] = []
        let sql = "SELECT epoch, subsec, sequence, payload FROM revision_evidence WHERE source = ? AND revision = ? ORDER BY epoch DESC, subsec DESC, sequence DESC LIMIT ?"
        let st = try prepare(sql)
        defer { sqlite3_finalize(st) }
        for rev in revisions {
            sqlite3_reset(st)
            sqlite3_clear_bindings(st)
            guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int(st, 2, Int32(rev)) == SQLITE_OK,
                  sqlite3_bind_int(st, 3, Int32(fetchLimit)) == SQLITE_OK else { throw failure() }
            // ORDER BY epoch/subsec/sequence makes each identity contiguous.
            // Deduplicate at the tail instead of retaining a dictionary and an
            // ordered key array for every revision. Preserve first-row tie
            // behavior and the original preference for historical transport.
            var lastKey: RowKey?
            var accepted = 0
            var scanned = 0
            while true {
                if scanned.isMultiple(of: 256), !shouldContinue() { throw CancellationError() }
                let status = sqlite3_step(st)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                scanned += 1
                let epoch = sqlite3_column_int64(st, 0)
                let subsec = Int(sqlite3_column_int(st, 1))
                let seq = sqlite3_column_int64(st, 2)
                let key = RowKey(revision: rev, epoch: epoch, subsec: subsec, seq: seq)
                if lastKey != key {
                    if accepted >= limit { break }
                    let bytes = try autoreleasepool { [UInt8](try blob(st, column: 3)) }
                    rows.append((epoch, subsec, seq, bytes))
                    accepted += 1
                    lastKey = key
                } else if rows.last?.bytes.first != 0x2F {
                    let bytes = try autoreleasepool { [UInt8](try blob(st, column: 3)) }
                    if bytes.first == 0x2F {
                        rows[rows.count - 1] = (epoch, subsec, seq, bytes)
                    }
                }
            }
        }
        guard shouldContinue() else { throw CancellationError() }
        rows.sort {
            if $0.epoch != $1.epoch { return $0.epoch < $1.epoch }
            if $0.subsec != $1.subsec { return $0.subsec < $1.subsec }
            return $0.seq < $1.seq
        }
        guard shouldContinue() else { throw CancellationError() }
        return rows.map(\.bytes)
    }

    /// O(1)-per-revision B-tree lookup of the newest persisted epoch for `source`.
    func latestRevisionEpoch(source: String, revisions: [UInt8]) throws -> Int64? {
        guard !source.isEmpty, !revisions.isEmpty else { return nil }
        let st = try prepare("SELECT epoch FROM revision_evidence WHERE source = ? AND revision = ? ORDER BY epoch DESC LIMIT 1")
        defer { sqlite3_finalize(st) }
        var newest: Int64?
        for rev in revisions {
            sqlite3_reset(st)
            sqlite3_clear_bindings(st)
            guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int(st, 2, Int32(rev)) == SQLITE_OK else { throw failure() }
            let status = sqlite3_step(st)
            if status == SQLITE_ROW {
                let epoch = sqlite3_column_int64(st, 0)
                if newest.map({ epoch > $0 }) ?? true { newest = epoch }
            } else if status != SQLITE_DONE {
                throw failure()
            }
        }
        return newest
    }

    /// Bounded exact-window query over `revision_evidence` using the `(source, revision, epoch, subsec, sequence)`
    /// primary key B-tree. Deduplicates cross-transport copies (`0x2B` vs `0x2F`, preferring `0x2F`)
    /// and returns chronological frames without the 300/512-frame tail truncation.
    func revisionFramesInWindow(source: String,
                                revisions: [UInt8],
                                startUnix: Int64,
                                endUnixExclusive: Int64,
                                maxFramesPerRevision: Int = 36_000,
                                shouldContinue: () -> Bool = { true }) throws -> [[UInt8]] {
        guard shouldContinue() else { throw CancellationError() }
        guard !source.isEmpty, !revisions.isEmpty, endUnixExclusive > startUnix else { return [] }
        let limit = max(1, min(maxFramesPerRevision, 86_400))
        let fetchLimit = limit * 2
        struct RowKey: Hashable {
            let revision: UInt8
            let epoch: Int64
            let subsec: Int
            let seq: Int64
        }
        var rows: [(epoch: Int64, subsec: Int, seq: Int64, bytes: [UInt8])] = []
        let sql = """
            SELECT epoch, subsec, sequence, payload
            FROM revision_evidence
            WHERE source = ? AND revision = ? AND epoch >= ? AND epoch < ?
            ORDER BY epoch ASC, subsec ASC, sequence ASC
            LIMIT ?
            """
        let st = try prepare(sql)
        defer { sqlite3_finalize(st) }
        for rev in revisions {
            sqlite3_reset(st)
            sqlite3_clear_bindings(st)
            guard sqlite3_bind_text(st, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int(st, 2, Int32(rev)) == SQLITE_OK,
                  sqlite3_bind_int64(st, 3, startUnix) == SQLITE_OK,
                  sqlite3_bind_int64(st, 4, endUnixExclusive) == SQLITE_OK,
                  sqlite3_bind_int(st, 5, Int32(fetchLimit)) == SQLITE_OK else { throw failure() }
            // ORDER BY epoch/subsec/sequence makes each identity contiguous.
            // Deduplicate at the tail instead of retaining a dictionary and an
            // ordered key array for every revision. Preserve first-row tie
            // behavior and the original preference for historical transport.
            var lastKey: RowKey?
            var accepted = 0
            var scanned = 0
            while true {
                if scanned.isMultiple(of: 256), !shouldContinue() { throw CancellationError() }
                let status = sqlite3_step(st)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                scanned += 1
                let epoch = sqlite3_column_int64(st, 0)
                let subsec = Int(sqlite3_column_int(st, 1))
                let seq = sqlite3_column_int64(st, 2)
                let key = RowKey(revision: rev, epoch: epoch, subsec: subsec, seq: seq)
                if lastKey != key {
                    if accepted >= limit { break }
                    let bytes = try autoreleasepool { [UInt8](try blob(st, column: 3)) }
                    rows.append((epoch, subsec, seq, bytes))
                    accepted += 1
                    lastKey = key
                } else if rows.last?.bytes.first != 0x2F {
                    let bytes = try autoreleasepool { [UInt8](try blob(st, column: 3)) }
                    if bytes.first == 0x2F {
                        rows[rows.count - 1] = (epoch, subsec, seq, bytes)
                    }
                }
            }
        }
        guard shouldContinue() else { throw CancellationError() }
        rows.sort {
            if $0.epoch != $1.epoch { return $0.epoch < $1.epoch }
            if $0.subsec != $1.subsec { return $0.subsec < $1.subsec }
            return $0.seq < $1.seq
        }
        guard shouldContinue() else { throw CancellationError() }
        return rows.map(\.bytes)
    }

    // MARK: - Persistent capture inventory, verified source attribution, & byte-offset checkpoints

    struct OwnerLegacyBackfillProgress: Equatable {
        let registeredFiles: Int
        let scannedFiles: Int
        let insertedRecords: Int
        let exactDuplicates: Int
        let crossTransportDuplicates: Int
        let conflicts: Int
        let rejectedRecords: Int
        let failedTransactions: Int

        var pendingFiles: Int { max(0, registeredFiles - scannedFiles) }
    }

    /// Durable, source-scoped replay counters, not estimated archive coverage.
    /// "Scanned" means replay completed, not that every raw frame was usable.
    func ownerLegacyBackfillProgress(source: String) throws -> OwnerLegacyBackfillProgress {
        let s = try prepare("""
            SELECT COUNT(*), COALESCE(SUM(CASE WHEN revision_complete = 1 AND status = 'completed' THEN 1 ELSE 0 END), 0),
                   COALESCE(SUM(newly_inserted_records), 0),
                   COALESCE(SUM(exact_duplicates), 0),
                   COALESCE(SUM(cross_transport_duplicates), 0),
                   COALESCE(SUM(conflicting_payloads), 0),
                   COALESCE(SUM(rejected_records), 0),
                   COALESCE(SUM(failed_transactions), 0)
            FROM capture_inventory
            WHERE source = ? AND source_confidence = 'owner_confirmed_same_band'
            """)
        defer { sqlite3_finalize(s) }
        guard sqlite3_bind_text(s, 1, source, -1, transient) == SQLITE_OK,
              sqlite3_step(s) == SQLITE_ROW else { throw failure() }
        func count(_ column: Int32) -> Int {
            Int(clamping: max(0, sqlite3_column_int64(s, column)))
        }
        return OwnerLegacyBackfillProgress(
            registeredFiles: count(0), scannedFiles: count(1), insertedRecords: count(2),
            exactDuplicates: count(3), crossTransportDuplicates: count(4),
            conflicts: count(5), rejectedRecords: count(6), failedTransactions: count(7))
    }

    /// A local owner attestation may repair missing capture identity, but never
    /// override contradictory durable evidence or infer ownership from a timestamp.
    func validateOwnerLegacyBackfillSource(_ source: String) throws {
        guard !source.isEmpty, source.utf8.count <= 128, !source.utf8.contains(0),
              try latestSyncCheckpoint()?.deviceIdentifier == source else {
            throw Failure(message: "A history checkpoint for the currently paired band is required.")
        }
        for table in ["revision_evidence", "revision_evidence_conflict", "capture_inventory"] {
            let statement = try prepare("SELECT 1 FROM \(table) WHERE source IS NOT NULL AND source != ? LIMIT 1")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_bind_text(statement, 1, source, -1, transient) == SQLITE_OK else { throw failure() }
            let status = sqlite3_step(statement)
            if status == SQLITE_ROW {
                throw Failure(message: "More than one device source is present. Bulk legacy recovery is unsafe.")
            }
            guard status == SQLITE_DONE else { throw failure() }
        }
    }

    /// Bind an explicit owner attestation to a closed capture's observed size and
    /// modification time. Reset revision replay checkpoints atomically, without
    /// touching V18 completion, BLE acknowledgement or trim state.
    func registerOwnerConfirmedLegacySources(
        captures: [(filename: String, size: Int64, modified: Double)], source: String
    ) throws -> Int {
        guard captures.count <= 8192, Set(captures.map { $0.filename }).count == captures.count,
              captures.allSatisfy({ !$0.filename.isEmpty && $0.filename.utf8.count <= 255
                  && !$0.filename.utf8.contains(0) && !$0.filename.contains("/")
                  && !$0.filename.contains("\\") && $0.size > 0
                  && $0.modified.isFinite && $0.modified > 0 }) else {
            throw Failure(message: "Invalid legacy capture selection.")
        }
        return try transaction {
            try validateOwnerLegacyBackfillSource(source)
            let reset = try prepare("""
                UPDATE capture_inventory SET revision_complete = 0, byte_offset = 0,
                    decoded_offset = 0, committed_offset = 0,
                    v18_complete = CASE WHEN file_size = ? AND ABS(modified_unix - ?) <= 0.001
                        THEN v18_complete ELSE 0 END,
                    file_size = ?, retained_bytes = ?, modified_unix = ?, status = 'pending',
                    attempted_records = 0, valid_records = 0, unattributed_records = 0,
                    rejected_records = 0, newly_inserted_records = 0, exact_duplicates = 0,
                    cross_transport_duplicates = 0, conflicting_payloads = 0,
                    durably_persisted_records = 0, failed_transactions = 0, last_error = NULL
                WHERE filename = ? AND source = ?
                """)
            defer { sqlite3_finalize(reset) }
            var registered = 0
            for capture in captures {
                if let existing = try attributedSource(forCapture: capture.filename) {
                    guard existing == source else { throw Failure(message: "Capture ownership changed.") }
                    continue
                }
                try registerCaptureSource(filename: capture.filename, source: source,
                                          confidence: "owner_confirmed_same_band")
                guard sqlite3_bind_int64(reset, 1, capture.size) == SQLITE_OK,
                      sqlite3_bind_double(reset, 2, capture.modified) == SQLITE_OK,
                      sqlite3_bind_int64(reset, 3, capture.size) == SQLITE_OK,
                      sqlite3_bind_int64(reset, 4, capture.size) == SQLITE_OK,
                      sqlite3_bind_double(reset, 5, capture.modified) == SQLITE_OK,
                      sqlite3_bind_text(reset, 6, capture.filename, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(reset, 7, source, -1, transient) == SQLITE_OK,
                      sqlite3_step(reset) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw failure() }
                sqlite3_reset(reset)
                sqlite3_clear_bindings(reset)
                try setMetadata("raw-rev-replay-v1:" + capture.filename, value: "owner-confirmed-rescan")
                registered += 1
            }
            return registered
        }
    }

    private func revisionEvidenceColumns() throws -> Set<String> {
        let st = try prepare("PRAGMA table_info(revision_evidence)")
        defer { sqlite3_finalize(st) }
        var cols: Set<String> = []
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return cols }
            guard status == SQLITE_ROW else { throw failure() }
            if let name = sqlite3_column_text(st, 1) {
                cols.insert(String(cString: name))
            }
        }
    }

    private func migrateRevisionEvidenceSchemaIfNeeded() throws {
        let cols = try revisionEvidenceColumns()
        if !cols.contains("provenance") {
            try execute("ALTER TABLE revision_evidence ADD COLUMN provenance TEXT NOT NULL DEFAULT 'runtime'")
        }
    }

    private func captureInventoryColumns() throws -> Set<String> {
        let st = try prepare("PRAGMA table_info(capture_inventory)")
        defer { sqlite3_finalize(st) }
        var cols: Set<String> = []
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return cols }
            guard status == SQLITE_ROW else { throw failure() }
            if let name = sqlite3_column_text(st, 1) {
                cols.insert(String(cString: name))
            }
        }
    }

    private func migrateCaptureInventorySchemaIfNeeded() throws {
        let cols = try captureInventoryColumns()
        if !cols.contains("retained_bytes") {
            try execute("ALTER TABLE capture_inventory ADD COLUMN retained_bytes INTEGER NOT NULL DEFAULT 0")
            try execute("UPDATE capture_inventory SET retained_bytes = MAX(file_size, 0)")
        }
        if !cols.contains("prefix_bytes") {
            try execute("ALTER TABLE capture_inventory ADD COLUMN prefix_bytes INTEGER NOT NULL DEFAULT 0")
        }
        if !cols.contains("prefix_sha256") {
            try execute("ALTER TABLE capture_inventory ADD COLUMN prefix_sha256 TEXT")
        }
        if !cols.contains("decoded_offset") {
            try execute("ALTER TABLE capture_inventory ADD COLUMN decoded_offset INTEGER NOT NULL DEFAULT 0")
            try execute("""
                UPDATE capture_inventory
                SET decoded_offset = CASE
                    WHEN v18_complete = 1 OR revision_complete = 1 OR status = 'completed' OR attempted_records > 0
                    THEN MAX(byte_offset, 0)
                    ELSE 0
                END
                """)
        }
        if !cols.contains("committed_offset") {
            try execute("ALTER TABLE capture_inventory ADD COLUMN committed_offset INTEGER NOT NULL DEFAULT 0")
            try execute("""
                UPDATE capture_inventory
                SET committed_offset = CASE
                    WHEN v18_complete = 1 OR revision_complete = 1 OR status = 'completed' OR attempted_records > 0
                    THEN MAX(byte_offset, 0)
                    ELSE 0
                END
                """)
            try execute("""
                UPDATE capture_inventory
                SET byte_offset = committed_offset
                WHERE v18_complete = 0 AND revision_complete = 0 AND status != 'completed' AND attempted_records = 0
                """)
        }
        if !cols.contains("anchor_checked_revision_count") {
            try execute("ALTER TABLE capture_inventory ADD COLUMN anchor_checked_revision_count INTEGER NOT NULL DEFAULT 0")
        }
    }

    func totalRevisionEvidenceRowCount() throws -> Int64 {
        let st = try prepare("SELECT COUNT(*) FROM revision_evidence")
        defer { sqlite3_finalize(st) }
        guard sqlite3_step(st) == SQLITE_ROW else { throw failure() }
        return sqlite3_column_int64(st, 0)
    }

    func matchRevisionPayloadAnchor(_ frame: [UInt8]) throws -> PayloadAnchorMatch {
        guard case .valid(let revision, _, let epoch, let subsec, let sequence, _) = Self.validateRevisionFrame(frame),
              revision != 18 else {
            return .none
        }
        let conflictSt = try prepare("SELECT 1 FROM revision_evidence_conflict WHERE revision = ? AND epoch = ? AND subsec = ? AND sequence = ? LIMIT 1")
        defer { sqlite3_finalize(conflictSt) }
        guard sqlite3_bind_int(conflictSt, 1, Int32(revision)) == SQLITE_OK,
              sqlite3_bind_int64(conflictSt, 2, Int64(epoch)) == SQLITE_OK,
              sqlite3_bind_int(conflictSt, 3, Int32(subsec)) == SQLITE_OK,
              sqlite3_bind_int64(conflictSt, 4, Int64(sequence)) == SQLITE_OK else { throw failure() }
        let conflictStatus = sqlite3_step(conflictSt)
        if conflictStatus == SQLITE_ROW {
            return .conflictedOrAmbiguous
        }
        guard conflictStatus == SQLITE_DONE else { throw failure() }

        let st = try prepare("SELECT source, payload, provenance FROM revision_evidence WHERE revision = ? AND epoch = ? AND subsec = ? AND sequence = ?")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_int(st, 1, Int32(revision)) == SQLITE_OK,
              sqlite3_bind_int64(st, 2, Int64(epoch)) == SQLITE_OK,
              sqlite3_bind_int(st, 3, Int32(subsec)) == SQLITE_OK,
              sqlite3_bind_int64(st, 4, Int64(sequence)) == SQLITE_OK else { throw failure() }

        func isEquivalent(_ stored: [UInt8], _ candidate: [UInt8]) -> Bool {
            if stored == candidate { return true }
            return candidate.count > 1 && candidate[1] == 21 && stored.count == candidate.count
                && ((stored[0] == 0x2B && candidate[0] == 0x2F) || (stored[0] == 0x2F && candidate[0] == 0x2B))
                && stored.dropFirst() == candidate.dropFirst()
        }

        var rows: [(source: String, payload: [UInt8], provenance: String)] = []
        var matchingAllSources: Set<String> = []
        var matchingRuntimeSources: Set<String> = []
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure() }
            guard let ptr = sqlite3_column_text(st, 0) else { continue }
            let rowSource = String(cString: ptr)
            let rowPayload = [UInt8](try blob(st, column: 1))
            let rowProvenance = sqlite3_column_text(st, 2).map { String(cString: $0) } ?? "runtime"
            rows.append((rowSource, rowPayload, rowProvenance))
            if !rowSource.isEmpty && isEquivalent(rowPayload, frame) {
                matchingAllSources.insert(rowSource)
                if rowProvenance == "runtime" {
                    matchingRuntimeSources.insert(rowSource)
                }
            }
        }
        if matchingAllSources.count > 1 || matchingRuntimeSources.count > 1 {
            return .conflictedOrAmbiguous
        }
        if let matchedSource = matchingRuntimeSources.first {
            let hasContradiction = rows.contains { $0.source == matchedSource && !isEquivalent($0.payload, frame) }
            if hasContradiction {
                return .conflictedOrAmbiguous
            }
            return .matched(
                source: matchedSource,
                key: RevisionAnchorKey(revision: revision, epoch: epoch, subsec: subsec, sequence: sequence)
            )
        }
        let hasContradictionOnly = rows.contains { !isEquivalent($0.payload, frame) }
        return hasContradictionOnly ? .conflictedOrAmbiguous : .none
    }

    func registerCaptureSource(filename: String, source: String, confidence: String = "explicit_runtime") throws {
        guard Self.isValidCaptureFilename(filename), Self.isValidCaptureSource(source) else {
            throw Failure(message: "Invalid capture source registration.")
        }
        let nowUnix = Date().timeIntervalSince1970
        var conflictMessage: String?
        try transaction {
            let lookup = try prepare("SELECT source FROM capture_inventory WHERE filename = ?")
            defer { sqlite3_finalize(lookup) }
            guard sqlite3_bind_text(lookup, 1, filename, -1, transient) == SQLITE_OK else { throw failure() }
            let status = sqlite3_step(lookup)
            if status == SQLITE_ROW {
                if let ptr = sqlite3_column_text(lookup, 0) {
                    let existing = String(cString: ptr)
                    if !existing.isEmpty {
                        if existing != source {
                            let markErr = try prepare("UPDATE capture_inventory SET last_error = ?, updated_unix = ? WHERE filename = ?")
                            defer { sqlite3_finalize(markErr) }
                            guard sqlite3_bind_text(markErr, 1, "Conflicting capture source registration rejected", -1, transient) == SQLITE_OK,
                                  sqlite3_bind_double(markErr, 2, nowUnix) == SQLITE_OK,
                                  sqlite3_bind_text(markErr, 3, filename, -1, transient) == SQLITE_OK,
                                  sqlite3_step(markErr) == SQLITE_DONE else { throw failure() }
                            conflictMessage = "Conflicting capture source for \(filename)."
                        }
                        return
                    }
                }
                let update = try prepare("UPDATE capture_inventory SET source = ?, source_confidence = ?, updated_unix = ? WHERE filename = ?")
                defer { sqlite3_finalize(update) }
                guard sqlite3_bind_text(update, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(update, 2, confidence, -1, transient) == SQLITE_OK,
                      sqlite3_bind_double(update, 3, nowUnix) == SQLITE_OK,
                      sqlite3_bind_text(update, 4, filename, -1, transient) == SQLITE_OK,
                      sqlite3_step(update) == SQLITE_DONE else { throw failure() }
            } else if status == SQLITE_DONE {
                let insert = try prepare("INSERT INTO capture_inventory(filename, source, source_confidence, updated_unix) VALUES (?, ?, ?, ?)")
                defer { sqlite3_finalize(insert) }
                guard sqlite3_bind_text(insert, 1, filename, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 2, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 3, confidence, -1, transient) == SQLITE_OK,
                      sqlite3_bind_double(insert, 4, nowUnix) == SQLITE_OK,
                      sqlite3_step(insert) == SQLITE_DONE else { throw failure() }
            } else {
                throw failure()
            }
        }
        if let conflictMessage {
            throw Failure(message: conflictMessage)
        }
    }

    func checkpointCaptureFileMetadata(
        filename: String,
        source: String,
        fileSize: Int64,
        modifiedUnix: Double,
        prefixBytes: Int64,
        prefixSha256: String?,
        status: String,
        priorPrefixVerified: Bool = false
    ) throws {
        guard Self.isValidCaptureFilename(filename), Self.isValidCaptureSource(source),
              fileSize >= 0, prefixBytes >= 0, prefixBytes <= fileSize, modifiedUnix.isFinite else {
            throw Failure(message: "Invalid capture checkpoint metadata.")
        }
        let normalizedPrefixSha = prefixSha256?.isEmpty == false ? prefixSha256 : nil
        if prefixBytes > 0 && normalizedPrefixSha == nil {
            throw Failure(message: "Missing prefix digest for verified prefix length.")
        }
        if prefixBytes == 0 && normalizedPrefixSha != nil {
            throw Failure(message: "Unexpected prefix digest for zero-length prefix.")
        }
        let safeStatus = (status == "completed") ? "pending" : status
        let nowUnix = Date().timeIntervalSince1970
        var conflictMessage: String?
        try transaction {
            if let existing = try captureInventoryEntry(filename: filename) {
                if let existingSource = existing.source, !existingSource.isEmpty, existingSource != source {
                    let markErr = try prepare("UPDATE capture_inventory SET last_error = ?, updated_unix = ? WHERE filename = ?")
                    defer { sqlite3_finalize(markErr) }
                    guard sqlite3_bind_text(markErr, 1, "Conflicting capture source checkpoint rejected", -1, transient) == SQLITE_OK,
                          sqlite3_bind_double(markErr, 2, nowUnix) == SQLITE_OK,
                          sqlite3_bind_text(markErr, 3, filename, -1, transient) == SQLITE_OK,
                          sqlite3_step(markErr) == SQLITE_DONE else { throw failure() }
                    conflictMessage = "Conflicting capture source for \(filename)."
                    return
                }
                if existing.prefixBytes > 0 && fileSize < existing.prefixBytes {
                    throw Failure(message: "Capture file shrunk after checkpoint: \(filename).")
                }
                if prefixBytes > 0 && existing.prefixBytes > 0 {
                    if prefixBytes < existing.prefixBytes {
                        throw Failure(message: "Verified prefix shrunk for \(filename).")
                    }
                    if prefixBytes == existing.prefixBytes,
                       let existingSha = existing.prefixSha256, !existingSha.isEmpty,
                       let normalizedPrefixSha, existingSha != normalizedPrefixSha {
                        let markErr = try prepare("UPDATE capture_inventory SET last_error = ?, updated_unix = ? WHERE filename = ?")
                        defer { sqlite3_finalize(markErr) }
                        guard sqlite3_bind_text(markErr, 1, "Capture prefix changed at same length", -1, transient) == SQLITE_OK,
                              sqlite3_bind_double(markErr, 2, nowUnix) == SQLITE_OK,
                              sqlite3_bind_text(markErr, 3, filename, -1, transient) == SQLITE_OK,
                              sqlite3_step(markErr) == SQLITE_DONE else { throw failure() }
                        conflictMessage = "Capture prefix digest changed at same length for \(filename)."
                        return
                    }
                    if prefixBytes > existing.prefixBytes, existing.prefixSha256 != nil, !priorPrefixVerified {
                        throw Failure(message: "Prior prefix must be verified before advancing verified prefix for \(filename).")
                    }
                }
            }
            let st = try prepare("""
                INSERT INTO capture_inventory(
                    filename, source, source_confidence, file_size, retained_bytes, modified_unix, byte_offset,
                    decoded_offset, committed_offset, v18_complete, revision_complete, status, updated_unix, prefix_bytes, prefix_sha256
                ) VALUES (?, ?, 'explicit_runtime', ?, ?, ?, 0, 0, 0, 0, 0, ?, ?, ?, ?)
                ON CONFLICT(filename) DO UPDATE SET
                    source = CASE
                        WHEN capture_inventory.source IS NOT NULL AND capture_inventory.source != '' THEN capture_inventory.source
                        ELSE excluded.source
                    END,
                    source_confidence = CASE
                        WHEN capture_inventory.source IS NOT NULL AND capture_inventory.source != '' THEN capture_inventory.source_confidence
                        ELSE excluded.source_confidence
                    END,
                    file_size = excluded.file_size,
                    retained_bytes = excluded.retained_bytes,
                    modified_unix = excluded.modified_unix,
                    byte_offset = capture_inventory.byte_offset,
                    decoded_offset = capture_inventory.decoded_offset,
                    committed_offset = capture_inventory.committed_offset,
                    v18_complete = CASE
                        WHEN excluded.file_size != capture_inventory.file_size THEN 0
                        ELSE capture_inventory.v18_complete
                    END,
                    revision_complete = CASE
                        WHEN excluded.file_size != capture_inventory.file_size THEN 0
                        ELSE capture_inventory.revision_complete
                    END,
                    status = CASE
                        WHEN excluded.file_size != capture_inventory.file_size THEN excluded.status
                        WHEN capture_inventory.status = 'completed' THEN capture_inventory.status
                        ELSE excluded.status
                    END,
                    updated_unix = excluded.updated_unix,
                    prefix_bytes = CASE
                        WHEN excluded.prefix_sha256 IS NOT NULL AND excluded.prefix_bytes >= capture_inventory.prefix_bytes THEN excluded.prefix_bytes
                        ELSE capture_inventory.prefix_bytes
                    END,
                    prefix_sha256 = CASE
                        WHEN excluded.prefix_sha256 IS NOT NULL AND excluded.prefix_bytes >= capture_inventory.prefix_bytes THEN excluded.prefix_sha256
                        ELSE capture_inventory.prefix_sha256
                    END
                """)
            defer { sqlite3_finalize(st) }
            guard sqlite3_bind_text(st, 1, filename, -1, transient) == SQLITE_OK,
                  sqlite3_bind_text(st, 2, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(st, 3, fileSize) == SQLITE_OK,
                  sqlite3_bind_int64(st, 4, fileSize) == SQLITE_OK,
                  sqlite3_bind_double(st, 5, modifiedUnix) == SQLITE_OK,
                  sqlite3_bind_text(st, 6, safeStatus, -1, transient) == SQLITE_OK,
                  sqlite3_bind_double(st, 7, nowUnix) == SQLITE_OK,
                  sqlite3_bind_int64(st, 8, normalizedPrefixSha != nil ? prefixBytes : 0) == SQLITE_OK else { throw failure() }
            if let normalizedPrefixSha {
                guard sqlite3_bind_text(st, 9, normalizedPrefixSha, -1, transient) == SQLITE_OK else { throw failure() }
            } else {
                guard sqlite3_bind_null(st, 9) == SQLITE_OK else { throw failure() }
            }
            guard sqlite3_step(st) == SQLITE_DONE else { throw failure() }
        }
        if let conflictMessage {
            throw Failure(message: conflictMessage)
        }
    }

    func attributedSource(forCapture filename: String) throws -> String? {
        guard !filename.isEmpty else { return nil }
        let st = try prepare("SELECT source FROM capture_inventory WHERE filename = ?")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, filename, -1, transient) == SQLITE_OK else { throw failure() }
        let status = sqlite3_step(st)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        guard let ptr = sqlite3_column_text(st, 0) else { return nil }
        let value = String(cString: ptr)
        return value.isEmpty ? nil : value
    }

    func captureInventoryEntry(filename: String) throws -> CaptureInventoryEntry? {
        guard !filename.isEmpty else { return nil }
        let st = try prepare("""
            SELECT filename, source, source_confidence, file_size, modified_unix, byte_offset,
                   v18_complete, revision_complete, status,
                   attempted_records, valid_records, newly_inserted_records, exact_duplicates,
                   cross_transport_duplicates, conflicting_payloads, rejected_records,
                   failed_transactions, unattributed_records, durably_persisted_records,
                   last_error, updated_unix, retained_bytes, prefix_bytes, prefix_sha256,
                   decoded_offset, committed_offset, anchor_checked_revision_count
            FROM capture_inventory
            WHERE filename = ?
            """)
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, filename, -1, transient) == SQLITE_OK else { throw failure() }
        let status = sqlite3_step(st)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        return Self.decodeCaptureInventoryRow(st)
    }

    func allCaptureInventoryEntries() throws -> [CaptureInventoryEntry] {
        let st = try prepare("""
            SELECT filename, source, source_confidence, file_size, modified_unix, byte_offset,
                   v18_complete, revision_complete, status,
                   attempted_records, valid_records, newly_inserted_records, exact_duplicates,
                   cross_transport_duplicates, conflicting_payloads, rejected_records,
                   failed_transactions, unattributed_records, durably_persisted_records,
                   last_error, updated_unix, retained_bytes, prefix_bytes, prefix_sha256,
                   decoded_offset, committed_offset, anchor_checked_revision_count
            FROM capture_inventory
            ORDER BY modified_unix DESC, filename DESC
            """)
        defer { sqlite3_finalize(st) }
        var entries: [CaptureInventoryEntry] = []
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return entries }
            guard status == SQLITE_ROW else { throw failure() }
            entries.append(Self.decodeCaptureInventoryRow(st))
        }
    }

    private static func decodeCaptureInventoryRow(_ st: OpaquePointer?) -> CaptureInventoryEntry {
        let filename = sqlite3_column_text(st, 0).map { String(cString: $0) } ?? ""
        let source = sqlite3_column_text(st, 1).map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }
        let confidence = sqlite3_column_text(st, 2).map { String(cString: $0) } ?? "unattributed"
        return CaptureInventoryEntry(
            filename: filename,
            source: source,
            sourceConfidence: confidence,
            fileSize: sqlite3_column_int64(st, 3),
            modifiedUnix: sqlite3_column_double(st, 4),
            byteOffset: sqlite3_column_int64(st, 5),
            v18Complete: sqlite3_column_int(st, 6) != 0,
            revisionComplete: sqlite3_column_int(st, 7) != 0,
            status: sqlite3_column_text(st, 8).map { String(cString: $0) } ?? "pending",
            attemptedRecords: Int(sqlite3_column_int64(st, 9)),
            validRecords: Int(sqlite3_column_int64(st, 10)),
            newlyInsertedRecords: Int(sqlite3_column_int64(st, 11)),
            exactDuplicates: Int(sqlite3_column_int64(st, 12)),
            crossTransportDuplicates: Int(sqlite3_column_int64(st, 13)),
            conflictingPayloads: Int(sqlite3_column_int64(st, 14)),
            rejectedRecords: Int(sqlite3_column_int64(st, 15)),
            failedTransactions: Int(sqlite3_column_int64(st, 16)),
            unattributedRecords: Int(sqlite3_column_int64(st, 17)),
            durablyPersistedRecords: Int(sqlite3_column_int64(st, 18)),
            lastError: sqlite3_column_text(st, 19).map { String(cString: $0) },
            updatedUnix: sqlite3_column_double(st, 20),
            retainedBytes: sqlite3_column_int64(st, 21),
            prefixBytes: sqlite3_column_int64(st, 22),
            prefixSha256: sqlite3_column_text(st, 23).map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 },
            decodedOffset: sqlite3_column_int64(st, 24),
            committedOffset: sqlite3_column_int64(st, 25),
            anchorCheckedRevisionCount: sqlite3_column_int64(st, 26)
        )
    }

    /// Preserve readable, known capture identity and its original prefix/error.
    /// Derived replay completion and offsets belong to the rebuilt archive and
    /// are reset, so an unchanged file is re-evaluated rather than skipped.
    func salvageCaptureInventoryRow(_ statement: OpaquePointer) throws {
        let trustedConfidences: Set<String> = [
            "explicit_runtime", "verified_registry", "owner_confirmed_same_band", "verified_payload_anchor"
        ]
        let failed = HistoryCorruptionRecovery.AuthorityBlocked(reason: "History recovery cannot verify capture ownership metadata")
        guard let confidence = Self.salvageText(statement, column: 2, maxBytes: 128) else { throw failed }
        // Retain the old policy: unattributed/unverified entries never become an
        // owner claim. Their bytes remain in the immutable original evidence.
        guard trustedConfidences.contains(confidence) else { return }
        guard let filename = Self.salvageText(statement, column: 0, maxBytes: 255),
              let source = Self.salvageText(statement, column: 1, maxBytes: 128),
              Self.isValidCaptureFilename(filename), Self.isValidCaptureSource(source),
              Self.salvageText(statement, column: 8, maxBytes: 128) != nil,
              [4, 20].allSatisfy({ sqlite3_column_type(statement, $0) == SQLITE_FLOAT
                  || sqlite3_column_type(statement, $0) == SQLITE_INTEGER }),
              ([3, 5, 6, 7] + Array(9...18) + [21, 22, 24, 25, 26]).allSatisfy({
                  sqlite3_column_type(statement, Int32($0)) == SQLITE_INTEGER
                      && sqlite3_column_int64(statement, Int32($0)) >= 0
              }) else { throw failed }
        guard sqlite3_column_type(statement, 19) == SQLITE_NULL
                || Self.salvageText(statement, column: 19, maxBytes: 4096) != nil,
              sqlite3_column_type(statement, 23) == SQLITE_NULL
                || Self.salvageText(statement, column: 23, maxBytes: 64) != nil else { throw failed }
        var entry = Self.decodeCaptureInventoryRow(statement)
        guard entry.modifiedUnix.isFinite, entry.updatedUnix.isFinite,
              sqlite3_column_int(statement, 6) <= 1, sqlite3_column_int(statement, 7) <= 1,
              entry.byteOffset <= entry.fileSize, entry.committedOffset <= entry.fileSize,
              entry.decodedOffset <= entry.fileSize,
              entry.prefixBytes <= entry.fileSize,
              (entry.prefixBytes == 0 && sqlite3_column_type(statement, 23) == SQLITE_NULL)
                  || (entry.prefixBytes > 0 && entry.prefixSha256?.utf8.count == 64
                      && entry.prefixSha256?.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) == true),
              confidence != "owner_confirmed_same_band" || (entry.fileSize > 0 && entry.modifiedUnix > 0)
        else { throw failed }
        // A predecessor prefixless registration remains exactly prefixless; this
        // cannot manufacture a new verified digest or claim a new source.
        entry.byteOffset = 0
        entry.committedOffset = 0
        entry.decodedOffset = 0
        entry.anchorCheckedRevisionCount = 0
        entry.v18Complete = false
        entry.revisionComplete = false
        if entry.status == "completed" || entry.status == "completed_v18_only" { entry.status = "pending" }

        if var existing = try captureInventoryEntry(filename: filename) {
            // Different evidence copies cannot silently overwrite ownership or
            // erase an earlier prefix/rejection. Exact repeated copies are safe.
            guard existing.source == source, existing.sourceConfidence == confidence,
                  existing.fileSize == entry.fileSize, existing.modifiedUnix == entry.modifiedUnix,
                  existing.prefixBytes == entry.prefixBytes, existing.prefixSha256 == entry.prefixSha256,
                  existing.lastError == nil || entry.lastError == nil || existing.lastError == entry.lastError
            else { throw failed }
            existing.lastError = existing.lastError ?? entry.lastError
            try upsertCaptureInventoryCheckpoint(existing)
        } else {
            try upsertCaptureInventoryCheckpoint(entry)
        }
    }

    func upsertCaptureInventoryCheckpoint(_ entry: CaptureInventoryEntry) throws {
        if let existing = try attributedSource(forCapture: entry.filename),
           let nextSource = entry.source, !nextSource.isEmpty, existing != nextSource {
            throw Failure(message: "Conflicting capture source for \(entry.filename).")
        }
        let st = try prepare("""
            INSERT INTO capture_inventory(
                filename, source, source_confidence, file_size, modified_unix, byte_offset,
                v18_complete, revision_complete, status,
                attempted_records, valid_records, newly_inserted_records, exact_duplicates,
                cross_transport_duplicates, conflicting_payloads, rejected_records,
                failed_transactions, unattributed_records, durably_persisted_records,
                last_error, updated_unix, retained_bytes, prefix_bytes, prefix_sha256,
                decoded_offset, committed_offset, anchor_checked_revision_count
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(filename) DO UPDATE SET
                source = CASE
                    WHEN capture_inventory.source IS NOT NULL AND capture_inventory.source != '' THEN capture_inventory.source
                    ELSE NULLIF(excluded.source, '')
                END,
                source_confidence = CASE
                    WHEN capture_inventory.source IS NOT NULL AND capture_inventory.source != '' THEN capture_inventory.source_confidence
                    ELSE excluded.source_confidence
                END,
                file_size = excluded.file_size,
                modified_unix = excluded.modified_unix,
                byte_offset = excluded.byte_offset,
                v18_complete = excluded.v18_complete,
                revision_complete = excluded.revision_complete,
                status = excluded.status,
                attempted_records = excluded.attempted_records,
                valid_records = excluded.valid_records,
                newly_inserted_records = excluded.newly_inserted_records,
                exact_duplicates = excluded.exact_duplicates,
                cross_transport_duplicates = excluded.cross_transport_duplicates,
                conflicting_payloads = excluded.conflicting_payloads,
                rejected_records = excluded.rejected_records,
                failed_transactions = excluded.failed_transactions,
                unattributed_records = excluded.unattributed_records,
                durably_persisted_records = excluded.durably_persisted_records,
                last_error = excluded.last_error,
                updated_unix = excluded.updated_unix,
                retained_bytes = excluded.retained_bytes,
                prefix_bytes = excluded.prefix_bytes,
                prefix_sha256 = excluded.prefix_sha256,
                decoded_offset = excluded.decoded_offset,
                committed_offset = excluded.committed_offset,
                anchor_checked_revision_count = excluded.anchor_checked_revision_count
            """)
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, entry.filename, -1, transient) == SQLITE_OK else { throw failure() }
        if let src = entry.source, !src.isEmpty {
            guard sqlite3_bind_text(st, 2, src, -1, transient) == SQLITE_OK else { throw failure() }
        } else {
            guard sqlite3_bind_null(st, 2) == SQLITE_OK else { throw failure() }
        }
        guard sqlite3_bind_text(st, 3, entry.sourceConfidence, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(st, 4, entry.fileSize) == SQLITE_OK,
              sqlite3_bind_double(st, 5, entry.modifiedUnix) == SQLITE_OK,
              sqlite3_bind_int64(st, 6, entry.byteOffset) == SQLITE_OK,
              sqlite3_bind_int(st, 7, entry.v18Complete ? 1 : 0) == SQLITE_OK,
              sqlite3_bind_int(st, 8, entry.revisionComplete ? 1 : 0) == SQLITE_OK,
              sqlite3_bind_text(st, 9, entry.status, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(st, 10, Int64(entry.attemptedRecords)) == SQLITE_OK,
              sqlite3_bind_int64(st, 11, Int64(entry.validRecords)) == SQLITE_OK,
              sqlite3_bind_int64(st, 12, Int64(entry.newlyInsertedRecords)) == SQLITE_OK,
              sqlite3_bind_int64(st, 13, Int64(entry.exactDuplicates)) == SQLITE_OK,
              sqlite3_bind_int64(st, 14, Int64(entry.crossTransportDuplicates)) == SQLITE_OK,
              sqlite3_bind_int64(st, 15, Int64(entry.conflictingPayloads)) == SQLITE_OK,
              sqlite3_bind_int64(st, 16, Int64(entry.rejectedRecords)) == SQLITE_OK,
              sqlite3_bind_int64(st, 17, Int64(entry.failedTransactions)) == SQLITE_OK,
              sqlite3_bind_int64(st, 18, Int64(entry.unattributedRecords)) == SQLITE_OK,
              sqlite3_bind_int64(st, 19, Int64(entry.durablyPersistedRecords)) == SQLITE_OK else { throw failure() }
        if let err = entry.lastError {
            guard sqlite3_bind_text(st, 20, err, -1, transient) == SQLITE_OK else { throw failure() }
        } else {
            guard sqlite3_bind_null(st, 20) == SQLITE_OK else { throw failure() }
        }
        guard sqlite3_bind_double(st, 21, entry.updatedUnix) == SQLITE_OK,
              sqlite3_bind_int64(st, 22, entry.retainedBytes) == SQLITE_OK,
              sqlite3_bind_int64(st, 23, entry.prefixBytes) == SQLITE_OK else { throw failure() }
        if let sha = entry.prefixSha256, !sha.isEmpty {
            guard sqlite3_bind_text(st, 24, sha, -1, transient) == SQLITE_OK else { throw failure() }
        } else {
            guard sqlite3_bind_null(st, 24) == SQLITE_OK else { throw failure() }
        }
        guard sqlite3_bind_int64(st, 25, entry.decodedOffset) == SQLITE_OK,
              sqlite3_bind_int64(st, 26, entry.committedOffset) == SQLITE_OK,
              sqlite3_bind_int64(st, 27, entry.anchorCheckedRevisionCount) == SQLITE_OK,
              sqlite3_step(st) == SQLITE_DONE else { throw failure() }
    }

    /// Atomically commits V18 samples, validated revision frames, optical dirty tracking,
    /// completion metadata keys, and the file's byte-offset inventory checkpoint inside one
    /// SQLite transaction. Any SQLite error rolls back all writes together.
    func commitReplayBatchAtomically(
        v18Samples: [V18Sample],
        revisionSource: String?,
        revisionFrames: [[UInt8]],
        inventoryCheckpoint: CaptureInventoryEntry,
        completionMetaKeys: [(key: String, fingerprint: String)] = [],
        revisionProvenance: String = "runtime"
    ) throws -> (v18Inserted: Int, revisionOutcome: RevisionInsertOutcome) {
        try transaction {
            var v18Inserted = 0
            if !v18Samples.isEmpty {
                // Legacy capture attribution is not an authenticated step
                // admission. Exact existing payload replay leaves its prior
                // proof alone; newly selected / conflicting raw is unowned.
                v18Inserted = try insert(v18Samples).changed
            }
            var revisionOutcome = RevisionInsertOutcome()
            if !revisionFrames.isEmpty, let src = revisionSource, !src.isEmpty {
                revisionOutcome = try insertRevisionEvidenceChunked(
                    source: src,
                    frames: revisionFrames,
                    provenance: revisionProvenance
                )
                if revisionOutcome.opticalDirtyTouched,
                   let minU = revisionOutcome.opticalMinUnix,
                   let maxU = revisionOutcome.opticalMaxUnix {
                    try markOpticalRespiratoryBurstDirty(source: src, minUnix: minU, maxUnix: maxU)
                }
            }
            var finalEntry = inventoryCheckpoint
            finalEntry.attemptedRecords += revisionOutcome.attemptedRecords
            finalEntry.validRecords += revisionOutcome.structurallyValidRecords
            finalEntry.newlyInsertedRecords += revisionOutcome.newlyInsertedRecords
            finalEntry.exactDuplicates += revisionOutcome.exactDuplicates
            finalEntry.crossTransportDuplicates += revisionOutcome.crossTransportDuplicates
            finalEntry.conflictingPayloads += revisionOutcome.conflictingPayloads
            finalEntry.durablyPersistedRecords += revisionOutcome.durablyPersistedRecords
            finalEntry.updatedUnix = Date().timeIntervalSince1970
            try upsertCaptureInventoryCheckpoint(finalEntry)
            for item in completionMetaKeys {
                try setMetadata(item.key, value: item.fingerprint)
            }
            return (v18Inserted, revisionOutcome)
        }
    }

    // MARK: - Full-night optical respiratory burst persistence (RR-4, versioned)

    enum OpticalBurstDirtyState: Equatable {
        case full
        case range(minUnix: UInt32, maxUnix: UInt32)
    }

    private static let maxContiguousRunBoundarySteps = 65_536
    private static let maxFullOpticalRebuildFrames = 131_072

    private static func opticalBurstRecipeMetaKey(source: String) -> String {
        "optical_respiratory_burst_recipe:" + source
    }

    private static func opticalBurstDirtyMetaKey(source: String) -> String {
        "optical_respiratory_burst_dirty:" + source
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

    func opticalRespiratoryBurstDirtyState(source: String) throws -> OpticalBurstDirtyState? {
        guard !source.isEmpty,
              let raw = try metadata(Self.opticalBurstDirtyMetaKey(source: source)) else { return nil }
        if raw == "full" { return .full }
        let parts = raw.split(separator: ":", maxSplits: 1)
        if parts.count == 2, let lo = UInt32(parts[0]), let hi = UInt32(parts[1]), lo <= hi {
            return .range(minUnix: lo, maxUnix: hi)
        }
        return .full
    }

    func markOpticalRespiratoryBurstDirty(source: String, minUnix: UInt32? = nil, maxUnix: UInt32? = nil) throws {
        guard !source.isEmpty else { return }
        let key = Self.opticalBurstDirtyMetaKey(source: source)
        let existing = try opticalRespiratoryBurstDirtyState(source: source)
        let encoded: String
        if let minUnix, let maxUnix {
            let lo = min(minUnix, maxUnix)
            let hi = max(minUnix, maxUnix)
            switch existing {
            case .full:
                encoded = "full"
            case .range(let prevLo, let prevHi):
                encoded = "\(min(prevLo, lo)):\(max(prevHi, hi))"
            case nil:
                encoded = "\(lo):\(hi)"
            }
        } else {
            encoded = "full"
        }
        try setMetadata(key, value: encoded)
    }

    private func clearOpticalRespiratoryBurstDirty(source: String) throws {
        guard !source.isEmpty else { return }
        let st = try prepare("DELETE FROM history_meta WHERE key = ?")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_text(st, 1, Self.opticalBurstDirtyMetaKey(source: source), -1, transient) == SQLITE_OK else {
            throw failure()
        }
        guard sqlite3_step(st) == SQLITE_DONE else { throw failure() }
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
        if let injectedError = opticalBurstRebuildErrorForTesting {
            throw injectedError
        }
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
        maxPerRevision: Int = 2048,
        clearDirtyIfCurrent: Bool = false
    ) throws -> Int {
        guard !source.isEmpty, source.utf8.count <= 128, !source.utf8.contains(0), recipe >= 1 else { return 0 }
        let hasBursts = !v26.isEmpty || !v20.isEmpty
        guard hasBursts || clearDirtyIfCurrent else { return 0 }
        return try transaction {
            let changed = hasBursts
                ? try upsertOpticalRespiratoryBursts(
                    source: source, v26: v26, v20: v20, recipe: recipe, maxPerRevision: maxPerRevision
                )
                : 0
            if recipe == Self.opticalRespiratoryBurstRecipe {
                if clearDirtyIfCurrent {
                    try clearOpticalRespiratoryBurstDirty(source: source)
                    try setMetadata(Self.opticalBurstRecipeMetaKey(source: source), value: String(recipe))
                } else if try metadata(Self.opticalBurstRecipeMetaKey(source: source)) == nil {
                    try setMetadata(Self.opticalBurstRecipeMetaKey(source: source), value: String(recipe))
                }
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

    private enum ContiguousRunLookup {
        case empty
        case range(UInt32, UInt32)
        case exceededBound
    }

    /// Finds contiguous 1 Hz `[runStartUnix ... runEndUnix]` containing `[dirtyMinUnix ... dirtyMaxUnix]`
    /// using the clustered primary key on `(source, revision, epoch)`.
    private func contiguousOpticalRunBounds(
        source: String,
        revision: Int,
        dirtyMinUnix: UInt32,
        dirtyMaxUnix: UInt32,
        shouldContinue: () -> Bool
    ) throws -> ContiguousRunLookup {
        let probeMin = dirtyMinUnix > 0 ? dirtyMinUnix - 1 : 0
        let probeMax = dirtyMaxUnix < UInt32.max ? dirtyMaxUnix + 1 : UInt32.max
        let seedStmt = try prepare("""
            SELECT MIN(epoch), MAX(epoch) FROM revision_evidence
            WHERE source = ? AND revision = ? AND epoch BETWEEN ? AND ?
            """)
        defer { sqlite3_finalize(seedStmt) }
        sqlite3_bind_text(seedStmt, 1, source, -1, transient)
        sqlite3_bind_int(seedStmt, 2, Int32(revision))
        sqlite3_bind_int64(seedStmt, 3, Int64(probeMin))
        sqlite3_bind_int64(seedStmt, 4, Int64(probeMax))
        guard sqlite3_step(seedStmt) == SQLITE_ROW else { throw failure() }
        guard sqlite3_column_type(seedStmt, 0) != SQLITE_NULL,
              sqlite3_column_type(seedStmt, 1) != SQLITE_NULL else {
            return .empty
        }
        var runStart = UInt32(max(0, sqlite3_column_int64(seedStmt, 0)))
        var runEnd = UInt32(max(0, sqlite3_column_int64(seedStmt, 1)))

        let downStmt = try prepare("""
            SELECT epoch FROM revision_evidence
            WHERE source = ? AND revision = ? AND epoch < ?
            ORDER BY epoch DESC
            """)
        defer { sqlite3_finalize(downStmt) }
        sqlite3_bind_text(downStmt, 1, source, -1, transient)
        sqlite3_bind_int(downStmt, 2, Int32(revision))
        sqlite3_bind_int64(downStmt, 3, Int64(runStart))
        var steps = 0
        while true {
            guard shouldContinue() else { throw CancellationError() }
            let status = sqlite3_step(downStmt)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure() }
            let epoch = UInt32(max(0, sqlite3_column_int64(downStmt, 0)))
            if epoch == runStart { continue }
            if runStart - epoch > 1 { break }
            runStart = epoch
            steps += 1
            if steps > Self.maxContiguousRunBoundarySteps { return .exceededBound }
        }

        let upStmt = try prepare("""
            SELECT epoch FROM revision_evidence
            WHERE source = ? AND revision = ? AND epoch > ?
            ORDER BY epoch ASC
            """)
        defer { sqlite3_finalize(upStmt) }
        sqlite3_bind_text(upStmt, 1, source, -1, transient)
        sqlite3_bind_int(upStmt, 2, Int32(revision))
        sqlite3_bind_int64(upStmt, 3, Int64(runEnd))
        steps = 0
        while true {
            guard shouldContinue() else { throw CancellationError() }
            let status = sqlite3_step(upStmt)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure() }
            let epoch = UInt32(max(0, sqlite3_column_int64(upStmt, 0)))
            if epoch == runEnd { continue }
            if epoch - runEnd > 1 { break }
            runEnd = epoch
            steps += 1
            if steps > Self.maxContiguousRunBoundarySteps { return .exceededBound }
        }

        return .range(runStart, runEnd)
    }

    private func boundedMinEpochForRevision(source: String, revision: Int) throws -> UInt32? {
        let st = try prepare("""
            SELECT MIN(epoch) FROM (
                SELECT epoch FROM revision_evidence
                WHERE source = ? AND revision = ?
                ORDER BY epoch DESC, subsec DESC, sequence DESC
                LIMIT ?
            )
            """)
        defer { sqlite3_finalize(st) }
        sqlite3_bind_text(st, 1, source, -1, transient)
        sqlite3_bind_int(st, 2, Int32(revision))
        sqlite3_bind_int(st, 3, Int32(Self.maxFullOpticalRebuildFrames))
        guard sqlite3_step(st) == SQLITE_ROW else { throw failure() }
        guard sqlite3_column_type(st, 0) != SQLITE_NULL else { return nil }
        return UInt32(max(0, sqlite3_column_int64(st, 0)))
    }

    private func streamRebuildOpticalRevision(
        source: String,
        revision: Int,
        minEpoch: UInt32?,
        maxEpoch: UInt32?,
        maxRetained: Int,
        v26Resp: inout V26RespiratoryEvidence,
        v20Resp: inout V20OpticalRespiratoryEvidence,
        retainedV26: inout [V26RespiratoryEvidence.Candidate],
        retainedV20: inout [V20OpticalRespiratoryEvidence.Candidate],
        shouldContinue: () -> Bool
    ) throws {
        var sql = """
            SELECT raw.payload, EXISTS (
                SELECT 1 FROM revision_evidence_conflict AS conflict
                WHERE conflict.source = raw.source AND conflict.revision = raw.revision
                  AND conflict.epoch = raw.epoch
            ) FROM revision_evidence AS raw WHERE raw.source = ? AND raw.revision = ?
            """
        if minEpoch != nil { sql += " AND raw.epoch >= ?" }
        if maxEpoch != nil { sql += " AND raw.epoch <= ?" }
        sql += " ORDER BY raw.epoch ASC, raw.subsec ASC, raw.sequence ASC"

        let st = try prepare(sql)
        defer { sqlite3_finalize(st) }
        var bindIdx: Int32 = 1
        sqlite3_bind_text(st, bindIdx, source, -1, transient); bindIdx += 1
        sqlite3_bind_int(st, bindIdx, Int32(revision)); bindIdx += 1
        if let minEpoch { sqlite3_bind_int64(st, bindIdx, Int64(minEpoch)); bindIdx += 1 }
        if let maxEpoch { sqlite3_bind_int64(st, bindIdx, Int64(maxEpoch)); bindIdx += 1 }

        var curUnix: UInt32?
        var curV20Rec: Gen5V20Record?
        var curV26Rec: Gen5V26Record?
        var curBytes: [UInt8]?
        var curConflicted = false
        var lastRetainedV20End: UInt32?
        var lastRetainedV26End: UInt32?

        func flushCurrent() {
            if !curConflicted {
                if revision == 20, let rec = curV20Rec {
                    v20Resp.ingest(rec)
                    if let cand = v20Resp.acceptedBursts.last,
                       lastRetainedV20End.map({ cand.endUnix > $0 }) ?? true {
                        retainedV20.append(cand)
                        lastRetainedV20End = cand.endUnix
                        if retainedV20.count > maxRetained { retainedV20.removeFirst() }
                    }
                } else if revision == 26, let rec = curV26Rec {
                    v26Resp.ingest(rec)
                    if let cand = v26Resp.acceptedBursts.last,
                       lastRetainedV26End.map({ cand.endUnix > $0 }) ?? true {
                        retainedV26.append(cand)
                        lastRetainedV26End = cand.endUnix
                        if retainedV26.count > maxRetained { retainedV26.removeFirst() }
                    }
                }
            }
            curUnix = nil; curV20Rec = nil; curV26Rec = nil; curBytes = nil; curConflicted = false
        }

        while true {
            guard shouldContinue() else { throw CancellationError() }
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw failure() }
            let bytes = try [UInt8](blob(st, column: 0))
            if revision == 20, let rec = Gen5V20Record.decode(bytes) {
                if let pending = curUnix {
                    if rec.header.unix == pending {
                        if curBytes != bytes { curConflicted = true }
                        continue
                    }
                    flushCurrent()
                }
                curUnix = rec.header.unix; curV20Rec = rec; curBytes = bytes
                curConflicted = sqlite3_column_int(st, 1) != 0
            } else if revision == 26, let rec = Gen5V26Record.decode(bytes) {
                if let pending = curUnix {
                    if rec.header.unix == pending {
                        if curBytes != bytes { curConflicted = true }
                        continue
                    }
                    flushCurrent()
                }
                curUnix = rec.header.unix; curV26Rec = rec; curBytes = bytes
                curConflicted = sqlite3_column_int(st, 1) != 0
            }
        }
        flushCurrent()
    }

    private func seedOpticalTailStateIfNeeded(
        source: String,
        rebuiltMaxEndV20: UInt32?,
        rebuiltMaxEndV26: UInt32?,
        v20Resp: inout V20OpticalRespiratoryEvidence,
        v26Resp: inout V26RespiratoryEvidence,
        shouldContinue: () -> Bool
    ) throws {
        if let rebuiltMaxEndV20,
           let latest = try revisionEvidenceLatest(source: source, revision: 20),
           UInt32(latest) > rebuiltMaxEndV20 {
            let tailStart = UInt32(max(0, Int64(latest) - 80))
            var tailV20 = V20OpticalRespiratoryEvidence()
            var dummyV26 = V26RespiratoryEvidence()
            var dummyR26: [V26RespiratoryEvidence.Candidate] = []
            var dummyR20: [V20OpticalRespiratoryEvidence.Candidate] = []
            try streamRebuildOpticalRevision(
                source: source,
                revision: 20,
                minEpoch: tailStart,
                maxEpoch: nil,
                maxRetained: 64,
                v26Resp: &dummyV26,
                v20Resp: &tailV20,
                retainedV26: &dummyR26,
                retainedV20: &dummyR20,
                shouldContinue: shouldContinue
            )
            v20Resp = tailV20
        }
        if let rebuiltMaxEndV26,
           let latest = try revisionEvidenceLatest(source: source, revision: 26),
           UInt32(latest) > rebuiltMaxEndV26 {
            let tailStart = UInt32(max(0, Int64(latest) - 80))
            var dummyV20 = V20OpticalRespiratoryEvidence()
            var tailV26 = V26RespiratoryEvidence()
            var dummyR26: [V26RespiratoryEvidence.Candidate] = []
            var dummyR20: [V20OpticalRespiratoryEvidence.Candidate] = []
            try streamRebuildOpticalRevision(
                source: source,
                revision: 26,
                minEpoch: tailStart,
                maxEpoch: nil,
                maxRetained: 64,
                v26Resp: &tailV26,
                v20Resp: &dummyV20,
                retainedV26: &dummyR26,
                retainedV20: &dummyR20,
                shouldContinue: shouldContinue
            )
            v26Resp = tailV26
        }
    }

    /// Deterministically rebuild derived V20/V26 respiratory burst candidates for `source`
    /// by streaming immutable `revision_evidence` in chronological `(epoch, subsec, sequence)` order.
    /// Deletes only derived bursts for `source`, preserving `revision_evidence` and `history_sample`.
    @discardableResult
    func rebuildOpticalRespiratoryBurstsFromRevisionEvidence(
        source: String,
        recipe: Int = HistoryDatabase.opticalRespiratoryBurstRecipe,
        maxPerRevision: Int = 2048,
        dirtyRange: (minUnix: UInt32, maxUnix: UInt32)? = nil,
        shouldContinue: () -> Bool = { true }
    ) throws -> (v26: V26RespiratoryEvidence, v20: V20OpticalRespiratoryEvidence) {
        guard !source.isEmpty else { return (V26RespiratoryEvidence(), V20OpticalRespiratoryEvidence()) }
        let cap = max(64, min(maxPerRevision, 4096))
        if let injectedError = opticalBurstRebuildErrorForTesting {
            throw injectedError
        }
        opticalBurstRebuildCount += 1
        var v26Resp = V26RespiratoryEvidence()
        var v20Resp = V20OpticalRespiratoryEvidence()
        try transaction {
            var retainedV26: [V26RespiratoryEvidence.Candidate] = []
            var retainedV20: [V20OpticalRespiratoryEvidence.Candidate] = []
            let recorded = try opticalRespiratoryBurstRecipe(source: source)
            let dirtyState = try opticalRespiratoryBurstDirtyState(source: source)
            let rangeToUse: (UInt32, UInt32)?
            if let dirtyRange {
                rangeToUse = dirtyRange
            } else if recorded == recipe, case .range(let dMin, let dMax) = dirtyState {
                rangeToUse = (dMin, dMax)
            } else {
                rangeToUse = nil
            }

            var partialEndV20: UInt32?
            var partialEndV26: UInt32?

            if let (dMin, dMax) = rangeToUse, recorded == recipe {
                for rev in [20, 26] {
                    let bounds = try contiguousOpticalRunBounds(
                        source: source, revision: rev, dirtyMinUnix: dMin, dirtyMaxUnix: dMax,
                        shouldContinue: shouldContinue
                    )
                    switch bounds {
                    case .empty:
                        continue
                    case .range(let runStart, let runEnd):
                        if rev == 20 { partialEndV20 = runEnd } else { partialEndV26 = runEnd }
                        let del = try prepare("""
                            DELETE FROM optical_respiratory_burst
                            WHERE source = ? AND revision = ? AND (recipe != ? OR end_unix BETWEEN ? AND ?)
                            """)
                        defer { sqlite3_finalize(del) }
                        sqlite3_bind_text(del, 1, source, -1, transient)
                        sqlite3_bind_int(del, 2, Int32(rev))
                        sqlite3_bind_int(del, 3, Int32(recipe))
                        sqlite3_bind_int64(del, 4, Int64(runStart))
                        sqlite3_bind_int64(del, 5, Int64(runEnd))
                        guard sqlite3_step(del) == SQLITE_DONE else { throw failure() }
                        try streamRebuildOpticalRevision(
                            source: source,
                            revision: rev,
                            minEpoch: runStart,
                            maxEpoch: runEnd,
                            maxRetained: cap,
                            v26Resp: &v26Resp,
                            v20Resp: &v20Resp,
                            retainedV26: &retainedV26,
                            retainedV20: &retainedV20,
                            shouldContinue: shouldContinue
                        )
                    case .exceededBound:
                        let minEpoch = try boundedMinEpochForRevision(source: source, revision: rev)
                        let del = try prepare("DELETE FROM optical_respiratory_burst WHERE source = ? AND revision = ?")
                        defer { sqlite3_finalize(del) }
                        sqlite3_bind_text(del, 1, source, -1, transient)
                        sqlite3_bind_int(del, 2, Int32(rev))
                        guard sqlite3_step(del) == SQLITE_DONE else { throw failure() }
                        if minEpoch != nil {
                            try streamRebuildOpticalRevision(
                                source: source,
                                revision: rev,
                                minEpoch: minEpoch,
                                maxEpoch: nil,
                                maxRetained: cap,
                                v26Resp: &v26Resp,
                                v20Resp: &v20Resp,
                                retainedV26: &retainedV26,
                                retainedV20: &retainedV20,
                                shouldContinue: shouldContinue
                            )
                        }
                    }
                }
            } else {
                let del = try prepare("DELETE FROM optical_respiratory_burst WHERE source = ?")
                defer { sqlite3_finalize(del) }
                sqlite3_bind_text(del, 1, source, -1, transient)
                guard sqlite3_step(del) == SQLITE_DONE else { throw failure() }

                for rev in [20, 26] {
                    guard let minEpoch = try boundedMinEpochForRevision(source: source, revision: rev) else {
                        continue
                    }
                    try streamRebuildOpticalRevision(
                        source: source,
                        revision: rev,
                        minEpoch: minEpoch,
                        maxEpoch: nil,
                        maxRetained: cap,
                        v26Resp: &v26Resp,
                        v20Resp: &v20Resp,
                        retainedV26: &retainedV26,
                        retainedV20: &retainedV20,
                        shouldContinue: shouldContinue
                    )
                }
            }

            guard shouldContinue() else { throw CancellationError() }
            _ = try upsertOpticalRespiratoryBursts(
                source: source,
                v26: retainedV26,
                v20: retainedV20,
                recipe: recipe,
                maxPerRevision: cap
            )
            try clearOpticalRespiratoryBurstDirty(source: source)
            try setMetadata(Self.opticalBurstRecipeMetaKey(source: source), value: String(recipe))
            try seedOpticalTailStateIfNeeded(
                source: source,
                rebuiltMaxEndV20: partialEndV20,
                rebuiltMaxEndV26: partialEndV26,
                v20Resp: &v20Resp,
                v26Resp: &v26Resp,
                shouldContinue: shouldContinue
            )
        }
        return (v26Resp, v20Resp)
    }

    /// Upgrade / restart consistency guard: invalidates stale-recipe derived candidates
    /// and deterministically rebuilds from `revision_evidence` when recipe changes or dirty state is pending.
    @discardableResult
    func ensureOpticalRespiratoryBurstsCurrent(
        source: String,
        targetRecipe: Int = HistoryDatabase.opticalRespiratoryBurstRecipe,
        shouldContinue: () -> Bool = { true }
    ) throws -> (didRebuildFromRaw: Bool, v26: V26RespiratoryEvidence, v20: V20OpticalRespiratoryEvidence)? {
        guard !source.isEmpty else { return nil }
        guard shouldContinue() else { throw CancellationError() }
        let recorded = try opticalRespiratoryBurstRecipe(source: source)
        let dirty = try opticalRespiratoryBurstDirtyState(source: source)
        guard recorded != targetRecipe || dirty != nil else { return nil }
        if try hasOpticalRevisionEvidence(source: source) {
            let dirtyRange: (UInt32, UInt32)?
            if recorded == targetRecipe, case .range(let dMin, let dMax) = dirty {
                dirtyRange = (dMin, dMax)
            } else {
                dirtyRange = nil
            }
            let rebuilt = try rebuildOpticalRespiratoryBurstsFromRevisionEvidence(
                source: source,
                recipe: targetRecipe,
                dirtyRange: dirtyRange,
                shouldContinue: shouldContinue
            )
            return (true, rebuilt.v26, rebuilt.v20)
        }
        _ = try invalidateStaleOpticalRespiratoryBursts(source: source, keepingRecipe: targetRecipe)
        try transaction {
            try clearOpticalRespiratoryBurstDirty(source: source)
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
        guard try opticalBurstTableHasRecipeColumn() else {
            throw Failure(message: "Optical respiratory burst schema requires migration before reading")
        }
        if recipe == Self.opticalRespiratoryBurstRecipe {
            if let dirty = try opticalRespiratoryBurstDirtyState(source: source) {
                throw Failure(message: "Optical respiratory bursts for \(source) have pending dirty state (\(dirty)); rebuild required")
            }
            if let recorded = try opticalRespiratoryBurstRecipe(source: source), recorded != recipe {
                throw Failure(message: "Optical respiratory bursts for \(source) are on stale recipe \(recorded); rebuild required")
            }
            if try opticalRespiratoryBurstRecipe(source: source) == nil,
               try hasOpticalRevisionEvidence(source: source) {
                throw Failure(message: "Optical respiratory bursts for \(source) have unmigrated raw evidence; rebuild required")
            }
        }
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

    private func migrateStressMinuteDeviceColumnIfNeeded() throws {
        let ddl: String? = try {
            let st = try prepare("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'stress_minute'")
            defer { sqlite3_finalize(st) }
            guard sqlite3_step(st) == SQLITE_ROW, let sqlPtr = sqlite3_column_text(st, 0) else { return nil }
            return String(cString: sqlPtr).lowercased().replacingOccurrences(of: " ", with: "")
        }()
        guard let ddl else { return }
        if ddl.contains("primarykey(model_version,device_id,unix)") {
            return
        }
        var hasDeviceID = false
        do {
            let st = try prepare("PRAGMA table_info(stress_minute)")
            defer { sqlite3_finalize(st) }
            while true {
                let status = sqlite3_step(st)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                if let namePtr = sqlite3_column_text(st, 1), String(cString: namePtr) == "device_id" {
                    hasDeviceID = true
                    break
                }
            }
        }
        try execute("ALTER TABLE stress_minute RENAME TO stress_minute_legacy")
        try execute("CREATE TABLE stress_minute (model_version INTEGER NOT NULL, device_id TEXT NOT NULL DEFAULT '', unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY (model_version, device_id, unix))")
        if hasDeviceID {
            try execute("INSERT OR IGNORE INTO stress_minute (model_version, device_id, unix, payload) SELECT model_version, device_id, unix, payload FROM stress_minute_legacy")
        } else {
            try execute("INSERT OR IGNORE INTO stress_minute (model_version, device_id, unix, payload) SELECT model_version, '', unix, payload FROM stress_minute_legacy")
        }
        try execute("DROP TABLE stress_minute_legacy")
    }

    private static func normalizedStressDeviceID(_ deviceID: String?) -> String? {
        guard let trimmed = deviceID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    @discardableResult
    func commitStressMinutes(_ minutes: [StressEngineV2.StressMinute],
                             modelVersion: Int,
                             deviceID: String? = nil) throws -> Int {
        guard !minutes.isEmpty else { return 0 }
        let normalizedDevice = Self.normalizedStressDeviceID(deviceID) ?? ""
        return try transaction {
            // BEGIN IMMEDIATE serializes the comparison and write. Read only
            // the exact key, never the wildcard device view or an unbounded range.
            let existing = try prepare("SELECT payload FROM stress_minute WHERE model_version = ? AND unix = ? AND device_id = ?")
            defer { sqlite3_finalize(existing) }
            let statement = try prepare("""
                INSERT INTO stress_minute (model_version, unix, payload, device_id) VALUES (?, ?, ?, ?)
                ON CONFLICT(model_version, device_id, unix) DO UPDATE SET payload = excluded.payload
                """)
            defer { sqlite3_finalize(statement) }
            var changed = 0
            for minute in minutes {
                sqlite3_reset(existing)
                sqlite3_bind_int64(existing, 1, Int64(modelVersion))
                sqlite3_bind_int64(existing, 2, Int64(minute.unix))
                sqlite3_bind_text(existing, 3, normalizedDevice, -1, transient)
                let status = sqlite3_step(existing)
                if status == SQLITE_ROW {
                    let old = try decoder.decode(StressEngineV2.StressMinute.self, from: blob(existing, column: 0))
                    guard minute.improves(on: old) else { continue }
                } else if status != SQLITE_DONE {
                    throw failure()
                }
                sqlite3_reset(existing)
                sqlite3_reset(statement); sqlite3_clear_bindings(statement)
                sqlite3_bind_int64(statement, 1, Int64(modelVersion))
                sqlite3_bind_int64(statement, 2, Int64(minute.unix))
                bind(try encoder.encode(minute), to: statement, column: 3)
                sqlite3_bind_text(statement, 4, normalizedDevice, -1, transient)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
                changed += Int(sqlite3_changes(db))
            }
            return changed
        }
    }

    /// Load durable stress minutes for a model version within an inclusive
    /// range, ordered chronologically. Used for replay and historical continuity.
    func stressMinutes(modelVersion: Int, from start: Int, through end: Int,
                       deviceID: String? = nil) throws -> [StressEngineV2.StressMinute] {
        try stressMinutes(inDeviceScope: Self.normalizedStressDeviceID(deviceID),
                          modelVersion: modelVersion, from: start, through: end)
    }

    func commitStressArchive(_ result: StressEngineV2.Result, deviceID: String?) throws -> Int {
        guard result.diagnostics.modelVersion == StressEngineV2.modelVersion else { return 0 }
        return try transaction {
            let personal = try StressStore.persistPersonalArchive(result, to: self)
            guard let device = Self.normalizedStressDeviceID(deviceID),
                  let token = result.liveEvidenceToken,
                  token == LiveRRRecord.stressDeviceToken(device) else { return personal }
            return try personal + commitStressMinutes(result.minutes.filter { $0.usesLiveTransport },
                modelVersion: StressEngineV2.modelVersion, deviceID: device)
        }
    }

    /// Shared R18 rows have no provable band identity. Only retained live RR
    /// minutes from the matching device namespace can supplement them.
    func stressHistoryForDisplay(from start: Int, through end: Int, deviceID: String?) throws
        -> [StressEngineV2.StressMinute] {
        let version = StressEngineV2.modelVersion
        let personal = try personalStressMinutes(modelVersion: version, from: start, through: end)
            .filter { !$0.usesLiveTransport && $0.qualifiesForHistory }
        guard let device = Self.normalizedStressDeviceID(deviceID),
              try hasTable("stress_minute") else { return personal }
        let columns = try prepare("SELECT 1 FROM pragma_table_info('stress_minute') WHERE name = 'device_id'")
        defer { sqlite3_finalize(columns) }
        let status = sqlite3_step(columns)
        if status == SQLITE_DONE { return personal }
        guard status == SQLITE_ROW else { throw failure() }
        let live = try stressMinutes(inDeviceScope: device, modelVersion: version, from: start, through: end)
            .filter { $0.usesLiveTransport && $0.qualifiesForHistory }
        return personal + live
    }

    /// Personal/legacy account history uses the empty scope, not all scopes.
    func personalStressMinutes(modelVersion: Int, from start: Int, through end: Int)
        throws -> [StressEngineV2.StressMinute] {
        guard try hasTable("stress_minute") else { return [] }
        // Cold relaunch can read an old, unpartitioned backup before the
        // writer performs the schema migration. That table is personal-only
        // by construction, never the wildcard case of a partitioned table.
        let column = try prepare("SELECT COUNT(*) FROM pragma_table_info('stress_minute') WHERE name = 'device_id'")
        defer { sqlite3_finalize(column) }
        guard sqlite3_step(column) == SQLITE_ROW else { throw failure() }
        if sqlite3_column_int(column, 0) > 0 {
            return try stressMinutes(inDeviceScope: "", modelVersion: modelVersion, from: start, through: end)
        }
        // Never invoke the wildcard reader even here. This statement can
        // return rows only from the old, unpartitioned schema.
        let legacy = try prepare("""
            SELECT payload FROM stress_minute WHERE model_version = ? AND unix BETWEEN ? AND ?
            AND NOT EXISTS (SELECT 1 FROM pragma_table_info('stress_minute') WHERE name = 'device_id')
            ORDER BY unix
            """)
        defer { sqlite3_finalize(legacy) }
        sqlite3_bind_int64(legacy, 1, Int64(modelVersion))
        sqlite3_bind_int64(legacy, 2, Int64(start))
        sqlite3_bind_int64(legacy, 3, Int64(end))
        var rows: [StressEngineV2.StressMinute] = []
        while true {
            let status = sqlite3_step(legacy)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW else { throw failure() }
            rows.append(try decoder.decode(StressEngineV2.StressMinute.self, from: blob(legacy, column: 0)))
        }
    }

    private func stressMinutes(inDeviceScope normalizedDevice: String?,
                               modelVersion: Int, from start: Int, through end: Int)
        throws -> [StressEngineV2.StressMinute] {
        let sql = normalizedDevice == nil
            ? "SELECT payload FROM stress_minute WHERE model_version = ? AND unix BETWEEN ? AND ? ORDER BY unix"
            : "SELECT payload FROM stress_minute WHERE model_version = ? AND device_id = ? AND unix BETWEEN ? AND ? ORDER BY unix"
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(modelVersion))
        if let normalizedDevice {
            sqlite3_bind_text(statement, 2, normalizedDevice, -1, transient)
            sqlite3_bind_int64(statement, 3, Int64(start))
            sqlite3_bind_int64(statement, 4, Int64(end))
        } else {
            sqlite3_bind_int64(statement, 2, Int64(start))
            sqlite3_bind_int64(statement, 3, Int64(end))
        }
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
    func latestStressMinute(modelVersion: Int, atOrBefore unix: Int,
                            deviceID: String? = nil) throws -> StressEngineV2.StressMinute? {
        let normalizedDevice = Self.normalizedStressDeviceID(deviceID)
        let sql = normalizedDevice == nil
            ? "SELECT payload FROM stress_minute WHERE model_version = ? AND unix <= ? ORDER BY unix DESC LIMIT 1"
            : "SELECT payload FROM stress_minute WHERE model_version = ? AND device_id = ? AND unix <= ? ORDER BY unix DESC LIMIT 1"
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(modelVersion))
        if let normalizedDevice {
            sqlite3_bind_text(statement, 2, normalizedDevice, -1, transient)
            sqlite3_bind_int64(statement, 3, Int64(unix))
        } else {
            sqlite3_bind_int64(statement, 2, Int64(unix))
        }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        return try decoder.decode(StressEngineV2.StressMinute.self, from: blob(statement, column: 0))
    }

    func stressMinuteCount(modelVersion: Int, deviceID: String? = nil) throws -> Int {
        let normalizedDevice = Self.normalizedStressDeviceID(deviceID)
        let sql = normalizedDevice == nil
            ? "SELECT COUNT(*) FROM stress_minute WHERE model_version = ?"
            : "SELECT COUNT(*) FROM stress_minute WHERE model_version = ? AND device_id = ?"
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(modelVersion))
        if let normalizedDevice {
            sqlite3_bind_text(statement, 2, normalizedDevice, -1, transient)
        }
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

    // Backup provenance only. These private history_meta receipts never authorize a
    // history ACK, change capture attribution, or affect normal raw transaction admission.
    enum BackupCaptureMetadataKind: String, Codable { case registration, checkpoint }
    enum BackupCaptureMetadataFailure: String, Codable { case retryable, rejectedSource, rejectedPrefix }
    struct BackupCapturePrefixAnchor: Codable, Equatable {
        let bytes: Int64
        let digest: String

        var valid: Bool {
            bytes > 0 && digest.utf8.count == 64
                && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }
    struct BackupCaptureMetadataIssue: Codable {
        private(set) var version = 1
        let sourceDigest: String
        private(set) var requiredPrefixBytes: Int64
        private(set) var anchors: [BackupCapturePrefixAnchor]
        private(set) var requiresReview: Bool
        private(set) var failure: BackupCaptureMetadataFailure

        static let maximumAnchors = 4

        var valid: Bool {
            version == 1 && sourceDigest.utf8.count == 64 && requiredPrefixBytes >= 0
                && sourceDigest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
                && anchors.count <= Self.maximumAnchors && anchors.allSatisfy { $0.valid }
        }

        init(sourceDigest: String, requiredPrefixBytes: Int64, anchors: [BackupCapturePrefixAnchor],
             failure: BackupCaptureMetadataFailure) {
            self.sourceDigest = sourceDigest
            self.requiredPrefixBytes = requiredPrefixBytes
            self.anchors = []
            self.failure = failure
            self.requiresReview = false
            merge(sourceDigest: sourceDigest, requiredPrefixBytes: requiredPrefixBytes,
                  anchors: anchors, failure: failure)
        }

        mutating func merge(sourceDigest: String, requiredPrefixBytes: Int64,
                            anchors: [BackupCapturePrefixAnchor], failure: BackupCaptureMetadataFailure) {
            // A different asserted owner is not resolved by a later assertion that
            // merely happens to match one of the competing sources.
            if sourceDigest != self.sourceDigest { requiresReview = true }
            self.requiredPrefixBytes = max(self.requiredPrefixBytes, requiredPrefixBytes)
            for anchor in anchors {
                guard anchor.valid else { requiresReview = true; continue }
                if self.anchors.contains(anchor) { continue }
                if self.anchors.contains(where: { $0.bytes == anchor.bytes && $0.digest != anchor.digest }) {
                    requiresReview = true
                }
                // Bounded evidence; overflowing cannot turn uncertainty into success.
                guard self.anchors.count < Self.maximumAnchors else { requiresReview = true; continue }
                self.anchors.append(anchor)
            }
            if failure != .retryable { self.failure = failure }
            if failure == .rejectedPrefix,
               !anchors.contains(where: { $0.bytes == requiredPrefixBytes && $0.valid }) {
                // The rejected target's original content was never verified.
                // A later file of the same length alone cannot resolve that evidence.
                requiresReview = true
            }
        }
    }

    struct BackupCaptureMetadataIssueReceipt {
        let issue: BackupCaptureMetadataIssue
        fileprivate let key: String
        fileprivate let encoded: String
    }

    private static let backupCaptureIssuePrefix = "backup-capture-metadata-v1:"

    static func backupCaptureDigest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func backupCaptureIssueKey(filename: String, kind: BackupCaptureMetadataKind) -> String {
        backupCaptureIssuePrefix + kind.rawValue + ":" + backupCaptureDigest(filename)
    }

    func backupCaptureMetadataIssue(filename: String, kind: BackupCaptureMetadataKind) throws
        -> BackupCaptureMetadataIssueReceipt? {
        let key = Self.backupCaptureIssueKey(filename: filename, kind: kind)
        let statement = try prepare("SELECT value FROM history_meta WHERE key = ?")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK else { throw failure() }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        let bytes = Int(sqlite3_column_bytes(statement, 0))
        guard bytes <= 4096, let raw = sqlite3_column_text(statement, 0) else {
            throw Failure(message: "Unverified backup capture metadata receipt.")
        }
        let encoded = String(cString: raw)
        guard encoded.utf8.count == bytes,
              let issue = try? decoder.decode(BackupCaptureMetadataIssue.self, from: Data(encoded.utf8)),
              issue.valid,
              kind == .registration
                  ? issue.requiredPrefixBytes == 0 && issue.anchors.isEmpty && issue.failure != .rejectedPrefix
                  : issue.requiredPrefixBytes > 0 else {
            throw Failure(message: "Unverified backup capture metadata receipt.")
        }
        return BackupCaptureMetadataIssueReceipt(issue: issue, key: key, encoded: encoded)
    }

    /// The receipt preserves failed metadata requirements without overwriting a raw
    /// row or an earlier, contradictory assertion. One small row per file and kind.
    func recordBackupCaptureMetadataIssue(filename: String, source: String, kind: BackupCaptureMetadataKind,
                                          requiredPrefixBytes: Int64, anchors: [BackupCapturePrefixAnchor],
                                          failure reason: BackupCaptureMetadataFailure) throws {
        guard Self.isValidCaptureFilename(filename), Self.isValidCaptureSource(source),
              kind == .registration
                  ? requiredPrefixBytes == 0 && anchors.isEmpty && reason != .rejectedPrefix
                  : requiredPrefixBytes > 0 else {
            throw Failure(message: "Invalid backup capture metadata requirement.")
        }
        let sourceDigest = Self.backupCaptureDigest(source)
        let key = Self.backupCaptureIssueKey(filename: filename, kind: kind)
        try transaction {
            var issue = try backupCaptureMetadataIssue(filename: filename, kind: kind)?.issue
                ?? BackupCaptureMetadataIssue(sourceDigest: sourceDigest,
                    requiredPrefixBytes: requiredPrefixBytes, anchors: [], failure: .retryable)
            issue.merge(sourceDigest: sourceDigest, requiredPrefixBytes: requiredPrefixBytes,
                        anchors: anchors, failure: reason)
            guard issue.valid,
                  let encoded = String(data: try encoder.encode(issue), encoding: .utf8),
                  encoded.utf8.count <= 4096 else {
                throw Failure(message: "Cannot retain backup capture metadata requirement.")
            }
            try setMetadata(key, value: encoded)
        }
    }

    /// Caller has verified the exact durable source/prefix, including saved anchors.
    /// CAS prevents a later unresolved assertion from being accidentally removed.
    func clearVerifiedBackupCaptureMetadataIssue(filename: String, source: String,
                                                  kind: BackupCaptureMetadataKind,
                                                  receipt: BackupCaptureMetadataIssueReceipt,
                                                  verifiedPrefixBytes: Int64 = 0,
                                                  verifiedPrefixSha256: String? = nil) throws {
        let key = Self.backupCaptureIssueKey(filename: filename, kind: kind)
        guard !receipt.issue.requiresReview, receipt.key == key,
              receipt.issue.sourceDigest == Self.backupCaptureDigest(source) else { return }
        try transaction {
            // Recheck the durable proof in the same transaction that clears the
            // marker; another connection cannot swap the verified metadata under us.
            guard let entry = try captureInventoryEntry(filename: filename), entry.source == source,
                  BackupCaptureVerification.trustedConfidences.contains(entry.sourceConfidence) else { return }
            if kind == .checkpoint {
                guard verifiedPrefixBytes >= receipt.issue.requiredPrefixBytes,
                      entry.prefixBytes == verifiedPrefixBytes,
                      let verifiedPrefixSha256, entry.prefixSha256 == verifiedPrefixSha256 else { return }
            }
            let statement = try prepare("DELETE FROM history_meta WHERE key = ? AND value = ?")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK,
                  sqlite3_bind_text(statement, 2, receipt.encoded, -1, transient) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
        }
    }

    /// Read-only archives predating history_meta have no recorded issue receipts.
    /// Unknown/corrupt issue contents still count as unresolved rather than success.
    func unresolvedBackupCaptureMetadataCount() throws -> Int {
        guard !(try tableColumns("history_meta")).isEmpty else { return 0 }
        let statement = try prepare("SELECT COUNT(*) FROM history_meta WHERE substr(key, 1, ?) = ?")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_int(statement, 1, Int32(Self.backupCaptureIssuePrefix.utf8.count)) == SQLITE_OK,
              sqlite3_bind_text(statement, 2, Self.backupCaptureIssuePrefix, -1, transient) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// Older backups can have no capture inventory or the known predecessor
    /// schema (before the six prefix/offset additions). Do not manufacture
    /// current proof for those legacy rows, or treat an unknown schema/SQL
    /// failure as a valid empty inventory. Present prefix evidence or a runtime
    /// source assertion requires the current complete schema; malformed pairs
    /// are never classified as prefixless legacy evidence.
    func backupCaptureInventoryEntry(filename: String, requiresCurrentSchema: Bool) throws -> CaptureInventoryEntry? {
        let columns = try tableColumns("capture_inventory")
        if columns.isEmpty {
            if requiresCurrentSchema { throw BackupCaptureVerification.Failure(reason: .unverifiedCapture) }
            return nil
        }
        let legacy: Set<String> = [
            "filename", "source", "source_confidence", "file_size", "modified_unix", "byte_offset",
            "v18_complete", "revision_complete", "status", "attempted_records", "valid_records",
            "newly_inserted_records", "exact_duplicates", "cross_transport_duplicates",
            "conflicting_payloads", "rejected_records", "failed_transactions", "unattributed_records",
            "durably_persisted_records", "last_error", "updated_unix"
        ]
        let additions: Set<String> = [
            "retained_bytes", "prefix_bytes", "prefix_sha256", "decoded_offset",
            "committed_offset", "anchor_checked_revision_count"
        ]
        let current = legacy.union(additions)
        let isCurrent = columns == current
        guard isCurrent || (!requiresCurrentSchema && legacy.isSubset(of: columns) && columns.isSubset(of: current)) else {
            throw BackupCaptureVerification.Failure(reason: .unverifiedCapture)
        }
        let prefixColumn = columns.contains("prefix_bytes") ? "prefix_bytes" : "0"
        let digestColumn = columns.contains("prefix_sha256") ? "prefix_sha256" : "NULL"
        let statement = try prepare("SELECT source, last_error, \(prefixColumn), \(digestColumn) FROM capture_inventory WHERE filename = ?")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, filename, -1, transient) == SQLITE_OK else { throw failure() }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw failure() }
        let lastError = sqlite3_column_text(statement, 1).map { String(cString: $0) }
        if BackupCaptureVerification.hasRejectedProvenanceError(lastError) {
            throw BackupCaptureVerification.Failure(reason: .metadataRejected)
        }
        if let source = sqlite3_column_text(statement, 0), !String(cString: source).isEmpty {
            // Check the original SQL pair before the ordinary inventory decoder
            // normalizes empty digest strings. Only integer zero and NULL are
            // genuinely prefixless; a malformed half-pair is not legacy.
            let lengthType = sqlite3_column_type(statement, 2)
            let length = sqlite3_column_int64(statement, 2)
            let digestType = sqlite3_column_type(statement, 3)
            let genuinelyPrefixless = lengthType == SQLITE_INTEGER && length == 0 && digestType == SQLITE_NULL
            let currentPrefixShape = isCurrent && lengthType == SQLITE_INTEGER && length > 0 && digestType == SQLITE_TEXT
            guard genuinelyPrefixless || currentPrefixShape else {
                throw BackupCaptureVerification.Failure(reason: .unverifiedCapture)
            }
        }
        return isCurrent ? try captureInventoryEntry(filename: filename) : nil
    }

    /// Fixed-category, redacted summary used solely for strict backup admission.
    /// Read one bounded receipt at a time; a corrupt receipt is unresolved,
    /// never a reason to ignore provenance.
    func backupCaptureMetadataIssueSummary() throws -> (retryable: Int, rejected: Int) {
        guard !(try tableColumns("history_meta")).isEmpty else { return (0, 0) }
        let statement = try prepare("SELECT value FROM history_meta WHERE substr(key, 1, ?) = ?")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_int(statement, 1, Int32(Self.backupCaptureIssuePrefix.utf8.count)) == SQLITE_OK,
              sqlite3_bind_text(statement, 2, Self.backupCaptureIssuePrefix, -1, transient) == SQLITE_OK else {
            throw failure()
        }
        var retryable = 0, rejected = 0
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return (retryable, rejected) }
            guard status == SQLITE_ROW else { throw failure() }
            if sqlite3_column_bytes(statement, 0) <= 4096,
               let raw = sqlite3_column_text(statement, 0),
               let issue = try? decoder.decode(BackupCaptureMetadataIssue.self, from: Data(String(cString: raw).utf8)),
               issue.valid, !issue.requiresReview, issue.failure == .retryable {
                retryable += 1
            } else {
                rejected += 1
            }
        }
    }

    // Read-only current archive evidence. No open, migration, raw file read,
    // backup flush, sample or metadata mutation. Caller owns serial connection.
    struct RecoveryDatabaseObservation: Equatable, Sendable {
        let connection: UUID
        let dataVersion: Int64
        let totalChanges: Int64
        let row: CaptureInventoryEntry
        static func ==(a: Self, b: Self) -> Bool {
            a.connection == b.connection && a.dataVersion == b.dataVersion && a.totalChanges == b.totalChanges &&
            a.row == b.row && Self.bytesEqual(a.row.filename,b.row.filename) &&
            Self.optionalBytesEqual(a.row.source,b.row.source) &&
            Self.bytesEqual(a.row.sourceConfidence,b.row.sourceConfidence) &&
            Self.bytesEqual(a.row.status,b.row.status) &&
            Self.optionalBytesEqual(a.row.lastError,b.row.lastError) &&
            Self.optionalBytesEqual(a.row.prefixSha256,b.row.prefixSha256) &&
            a.row.modifiedUnix.bitPattern == b.row.modifiedUnix.bitPattern &&
            a.row.updatedUnix.bitPattern == b.row.updatedUnix.bitPattern
        }
        private static func bytesEqual(_ a: String,_ b: String) -> Bool { Data(a.utf8) == Data(b.utf8) }
        private static func optionalBytesEqual(_ a: String?,_ b: String?) -> Bool {
            switch (a,b) { case (nil,nil): return true;case (.some(let a),.some(let b)): return bytesEqual(a,b);default: return false }
        }
    }
    /// Reads the exact privately materialized prior history file only. The
    /// caller has independently verified its inner and outer receipt-bound
    /// digests and quick_check, and must recheck hash/stamp after this call.
    /// Never open the live archive with immutable mode. No migration or writes.
    private final class PriorCaptureEvidenceProbe {
        let shouldCancel: () -> Bool
        init(_ shouldCancel: @escaping () -> Bool) { self.shouldCancel = shouldCancel }
        func check() throws { if shouldCancel() { throw CancellationError() } }
    }
    static func readVerifiedPriorCaptureRow(_ url: URL, filename: String,
        shouldCancel: @escaping () -> Bool) throws -> CaptureInventoryEntry? {
        let probe=PriorCaptureEvidenceProbe(shouldCancel)
        try probe.check()
        var row: CaptureInventoryEntry?
        do {
            try withVerifiedStandaloneRestoreSource(url) { incoming in
                guard let handle=incoming.db else { throw incoming.failure() }
                sqlite3_progress_handler(handle,4096,{ context in
                    guard let context else { return 1 }
                    return Unmanaged<PriorCaptureEvidenceProbe>.fromOpaque(context).takeUnretainedValue().shouldCancel() ? 1 : 0
                },Unmanaged.passUnretained(probe).toOpaque())
                defer { sqlite3_progress_handler(handle,0,nil,nil) }
                try probe.check()
                try incoming.recoveryRequireKnownCaptureInventory()
                try incoming.recoveryRequireClearTypedJournal()
                row=try incoming.recoveryObservedRow(filename)
                try probe.check()
            }
        } catch {
            try probe.check()
            throw Failure(message: "Prior history recovery evidence is unavailable.")
        }
        try probe.check()
        return row
    }

    private static let recoveryCaptureInventoryDDL = """
        CREATE TABLE capture_inventory (
        filename TEXT PRIMARY KEY,
        source TEXT,
        source_confidence TEXT NOT NULL DEFAULT 'unattributed',
        file_size INTEGER NOT NULL DEFAULT 0,
        modified_unix REAL NOT NULL DEFAULT 0,
        byte_offset INTEGER NOT NULL DEFAULT 0,
        v18_complete INTEGER NOT NULL DEFAULT 0,
        revision_complete INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'pending',
        attempted_records INTEGER NOT NULL DEFAULT 0,
        valid_records INTEGER NOT NULL DEFAULT 0,
        newly_inserted_records INTEGER NOT NULL DEFAULT 0,
        exact_duplicates INTEGER NOT NULL DEFAULT 0,
        cross_transport_duplicates INTEGER NOT NULL DEFAULT 0,
        conflicting_payloads INTEGER NOT NULL DEFAULT 0,
        rejected_records INTEGER NOT NULL DEFAULT 0,
        failed_transactions INTEGER NOT NULL DEFAULT 0,
        unattributed_records INTEGER NOT NULL DEFAULT 0,
        durably_persisted_records INTEGER NOT NULL DEFAULT 0,
        last_error TEXT,
        updated_unix REAL NOT NULL DEFAULT 0,
        retained_bytes INTEGER NOT NULL DEFAULT 0,
        prefix_bytes INTEGER NOT NULL DEFAULT 0,
        prefix_sha256 TEXT,
        decoded_offset INTEGER NOT NULL DEFAULT 0,
        committed_offset INTEGER NOT NULL DEFAULT 0,
        anchor_checked_revision_count INTEGER NOT NULL DEFAULT 0
        )
        """
    private final class RecoveryObservationBudget {
        let cancellation: BackupRecoveryReadCancellation
        let deadline: TimeInterval
        init(_ cancellation: BackupRecoveryReadCancellation) {
            self.cancellation = cancellation
            deadline = ProcessInfo.processInfo.systemUptime + 0.5
        }
        var stopped: Bool { cancellation.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline }
        var reason: BackupRecoveryReadHold { cancellation.isCancelled ? .cancelled : .budget }
        func check() throws { if stopped { throw reason } }
    }
    // This evidence belongs to the durable main archive, never a TEMP
    // shadow or another attached database. Ordinary hydration stays unchanged.
    private func recoveryMainDataVersion() throws -> Int64 {
        let statement = try prepare("PRAGMA main.data_version")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_count(statement) == 1,
              sqlite3_column_type(statement, 0) == SQLITE_INTEGER else { throw failure() }
        let value = sqlite3_column_int64(statement, 0)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
        return value
    }
    func observeBackupRecoveryCurrentRow(filename: String,
        cancellation: BackupRecoveryReadCancellation) throws -> RecoveryDatabaseObservation {
        guard BackupRecoveryReadHold.supportedName(filename) else { throw BackupRecoveryReadHold.filename }
        let budget = RecoveryObservationBudget(cancellation)
        try budget.check()
        guard let handle = db, transactionDepth == 0, !recoveryStepScopeStarted,
              sqlite3_get_autocommit(handle) != 0 else { throw BackupRecoveryReadHold.archiveUnavailable }
        // Only a quiescent existing connection, no active statements/transaction.
        // No BEGIN/COMMIT or busy-timeout changes; an external connection commit
        // will change data_version across our discrete finalized SELECT reads.
        var statement = sqlite3_next_stmt(handle,nil), checked = 0
        while let active = statement {
            guard sqlite3_stmt_busy(active) == 0, checked < 1024 else { throw BackupRecoveryReadHold.archiveUnavailable }
            checked += 1
            statement = sqlite3_next_stmt(handle,active)
        }
        sqlite3_progress_handler(handle,4096,{ context in
            guard let context else { return 1 }
            return Unmanaged<RecoveryObservationBudget>.fromOpaque(context).takeUnretainedValue().stopped ? 1 : 0
        },Unmanaged.passUnretained(budget).toOpaque())
        defer { sqlite3_progress_handler(handle,0,nil,nil) }
        do {
            try budget.check()
            let before = try recoveryMainDataVersion()
            let ownBefore = sqlite3_total_changes64(handle)
            try recoveryRequireKnownCaptureInventory()
            try recoveryRequireClearTypedJournal()
            guard let row = try recoveryObservedRow(filename) else { throw BackupRecoveryReadHold.noCurrentEntry }
            try budget.check()
            let after = try recoveryMainDataVersion()
            let ownAfter = sqlite3_total_changes64(handle)
            guard before == after, ownBefore == ownAfter, sqlite3_get_autocommit(handle) != 0 else {
                throw BackupRecoveryReadHold.changed
            }
            let source = row.source
            guard let source, Self.isValidCaptureSource(source),
                  ["explicit_runtime","verified_registry"].contains(row.sourceConfidence) else {
                throw BackupRecoveryReadHold.owner
            }
            guard row.status == "completed", row.v18Complete, row.revisionComplete,
                  row.lastError == nil, row.rejectedRecords == 0, row.failedTransactions == 0,
                  row.unattributedRecords == 0, row.conflictingPayloads == 0,
                  row.fileSize > 0, row.retainedBytes == row.fileSize,
                  row.byteOffset == row.fileSize, row.committedOffset == row.fileSize,
                  row.decodedOffset == row.fileSize else { throw BackupRecoveryReadHold.checkpoint }
            guard row.prefixBytes >= 0, row.prefixBytes <= row.fileSize else { throw BackupRecoveryReadHold.prefix }
            if row.prefixBytes == 0 {
                guard row.prefixSha256 == nil else { throw BackupRecoveryReadHold.prefix }
            } else {
                guard let digest = row.prefixSha256, digest.utf8.count == 64,
                      digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                    throw BackupRecoveryReadHold.prefix
                }
                guard row.prefixBytes < row.fileSize else { throw BackupRecoveryReadHold.alreadyFull }
            }
            try budget.check()
            return RecoveryDatabaseObservation(connection:recoveryObservationConnection,
                dataVersion:after,totalChanges:ownAfter,row:row)
        } catch {
            if budget.stopped { throw budget.reason }
            if let hold = error as? BackupRecoveryReadHold { throw hold }
            throw BackupRecoveryReadHold.schemaOrJournal
        }
    }

    /// Bounded candidate selection only. Never interprets an unsupported row
    /// as repaired, and never reads any raw capture or opens another database.
    /// The selected name is private and must be freshly observed under lease.
    func firstBackupRecoveryCandidate(cancellation: BackupRecoveryReadCancellation) throws -> String? {
        let budget = RecoveryObservationBudget(cancellation)
        try budget.check()
        guard let handle = db, transactionDepth == 0, !recoveryStepScopeStarted,
              sqlite3_get_autocommit(handle) != 0 else { throw BackupRecoveryReadHold.archiveUnavailable }
        var statement = sqlite3_next_stmt(handle,nil), checked = 0
        while let active = statement {
            guard sqlite3_stmt_busy(active) == 0, checked < 1024 else { throw BackupRecoveryReadHold.archiveUnavailable }
            checked += 1
            statement = sqlite3_next_stmt(handle,active)
        }
        sqlite3_progress_handler(handle,4096,{ context in
            guard let context else { return 1 }
            return Unmanaged<RecoveryObservationBudget>.fromOpaque(context).takeUnretainedValue().stopped ? 1 : 0
        },Unmanaged.passUnretained(budget).toOpaque())
        defer { sqlite3_progress_handler(handle,0,nil,nil) }
        do {
            let before = try recoveryMainDataVersion(), own = sqlite3_total_changes64(handle)
            try recoveryRequireKnownCaptureInventory()
            try recoveryRequireClearTypedJournal()
            let selected: String? = try {
                let query = try prepare("""
                    SELECT CASE WHEN typeof(filename)='text' AND length(CAST(filename AS BLOB))<=255 THEN filename ELSE NULL END
                    FROM main.capture_inventory
                    WHERE typeof(source)='text' AND length(CAST(source AS BLOB)) BETWEEN 1 AND 128
                      AND typeof(source_confidence)='text' AND length(CAST(source_confidence AS BLOB))<=32
                      AND source_confidence COLLATE BINARY IN ('explicit_runtime','verified_registry')
                      AND typeof(status)='text' AND length(CAST(status AS BLOB))<=32 AND status COLLATE BINARY='completed'
                      AND typeof(file_size)='integer' AND file_size>0
                      AND typeof(prefix_bytes)='integer' AND prefix_bytes>=0 AND prefix_bytes<file_size
                      AND typeof(v18_complete)='integer' AND v18_complete=1
                      AND typeof(revision_complete)='integer' AND revision_complete=1
                      AND typeof(retained_bytes)='integer' AND retained_bytes=file_size
                      AND typeof(byte_offset)='integer' AND byte_offset=file_size
                      AND typeof(decoded_offset)='integer' AND decoded_offset=file_size
                      AND typeof(committed_offset)='integer' AND committed_offset=file_size
                      AND typeof(last_error)='null'
                    ORDER BY filename COLLATE BINARY LIMIT 1
                    """)
                defer { sqlite3_finalize(query) }
                let step = sqlite3_step(query)
                if step == SQLITE_DONE { return nil }
                guard step == SQLITE_ROW, sqlite3_column_type(query,0) == SQLITE_TEXT,
                      let raw = sqlite3_column_text(query,0),
                      let name = String(data: Data(bytes:raw,count:Int(sqlite3_column_bytes(query,0))),encoding:.utf8),
                      BackupRecoveryReadHold.supportedName(name), sqlite3_step(query) == SQLITE_DONE else {
                    throw BackupRecoveryReadHold.filename
                }
                return name
            }()
            try budget.check()
            guard try recoveryMainDataVersion() == before,
                  sqlite3_total_changes64(handle)==own, sqlite3_get_autocommit(handle) != 0 else {
                throw BackupRecoveryReadHold.changed
            }
            return selected
        } catch {
            if budget.stopped { throw budget.reason }
            if let hold = error as? BackupRecoveryReadHold { throw hold }
            throw BackupRecoveryReadHold.schemaOrJournal
        }
    }

    // Strict observer only; existing ordinary row decoder remains unchanged.
    // No mutation, no SQLite coercion, no unbounded column materialization.
    private func recoveryObservedRow(_ name:String) throws -> CaptureInventoryEntry? {
        let names = ["filename","source","source_confidence","file_size","modified_unix","byte_offset",
            "v18_complete","revision_complete","status","attempted_records","valid_records","newly_inserted_records",
            "exact_duplicates","cross_transport_duplicates","conflicting_payloads","rejected_records",
            "failed_transactions","unattributed_records","durably_persisted_records","last_error","updated_unix",
            "retained_bytes","prefix_bytes","prefix_sha256","decoded_offset","committed_offset","anchor_checked_revision_count"]
        // Exact known DDL/xinfo was checked by observer before this query.
        // Narrow initial proof: inspect bounded ASCII names, reject ambiguous case alias
        // even on a case-sensitive host (native APFS may be case-insensitive).
        let census=try prepare("SELECT CASE WHEN typeof(filename)='text' AND length(CAST(filename AS BLOB))<=255 THEN filename ELSE NULL END FROM main.capture_inventory LIMIT 100001")
        defer {sqlite3_finalize(census)}
        var seen=0, matching=0
        while true {
            let rc=sqlite3_step(census)
            if rc==SQLITE_DONE {break}
            guard rc==SQLITE_ROW,seen<100000,sqlite3_column_type(census,0)==SQLITE_TEXT,
                  let p=sqlite3_column_text(census,0) else {throw Failure(message:"names")}
            let b=Data(bytes:p,count:Int(sqlite3_column_bytes(census,0)))
            guard b.allSatisfy({(33...126).contains($0)}),let candidate=String(data:b,encoding:.utf8),
                  Self.isValidCaptureFilename(candidate) else {throw Failure(message:"names")}
            seen+=1
            if candidate.lowercased()==name.lowercased(){
                matching+=1
                guard b==Data(name.utf8),matching==1 else {throw Failure(message:"name alias")}
            }
        }
        // The exact current database must be a real table; future mutation CAS
        // additionally validates known schema and trigger set under transaction.
        let kind=try prepare("SELECT type FROM main.sqlite_schema WHERE name COLLATE BINARY='capture_inventory' COLLATE BINARY")
        defer {sqlite3_finalize(kind)}
        guard sqlite3_step(kind)==SQLITE_ROW, let kt=sqlite3_column_text(kind,0),
              String(cString:kt)=="table",sqlite3_step(kind)==SQLITE_DONE else {throw Failure(message:"table")}
        let texts:[Int:Int] = [0:255,1:128,2:64,8:64,19:512,23:64]
        let optional:Set<Int> = [1,19,23], doubles:Set<Int> = [4,20], booleans:Set<Int> = [6,7]
        // SQLite computes exact type/length guards before crossing its API.
        // NULL projection is permitted only when original column is NULL.
        let projections = names.enumerated().map { i,n -> String in
            if let cap=texts[i] {
                return "CASE WHEN typeof(\(n))='text' AND length(CAST(\(n) AS BLOB))<=\(cap) THEN \(n) ELSE NULL END, typeof(\(n))"
            }
            if doubles.contains(i) { return "CASE WHEN typeof(\(n))='real' THEN \(n) ELSE NULL END, typeof(\(n))" }
            return "CASE WHEN typeof(\(n))='integer' THEN \(n) ELSE NULL END, typeof(\(n))"
        }
        // Interleaved guard columns, values are bounded and decoded here rather than coercive legacy getter.
        let st=try prepare("SELECT "+projections.joined(separator:",")+" FROM main.capture_inventory WHERE filename COLLATE BINARY = ? COLLATE BINARY LIMIT 2")
        defer {sqlite3_finalize(st)}
        guard sqlite3_bind_text(st,1,name,-1,transient)==SQLITE_OK else {throw failure()}
        let rc=sqlite3_step(st)
        if rc==SQLITE_DONE {return nil}
        guard rc==SQLITE_ROW else {throw failure()}
        var ts:[Int:String]=[:], ints:[Int:Int64]=[:], ds:[Int:Double]=[:]
        for i in names.indices {
            let c=Int32(i*2)
            let type=sqlite3_column_text(st,c+1).map{String(cString:$0)} ?? ""
            if optional.contains(i),type=="null" {guard sqlite3_column_type(st,c)==SQLITE_NULL else {throw Failure(message:"type")};continue}
            if texts[i] != nil {
                guard type=="text",sqlite3_column_type(st,c)==SQLITE_TEXT,
                      let src=sqlite3_column_text(st,c) else {throw Failure(message:"type")}
                let bytes=Data(bytes:src,count:Int(sqlite3_column_bytes(st,c)))
                guard !bytes.contains(0),let value=String(data:bytes,encoding:.utf8),!value.isEmpty else {throw Failure(message:"text")}
                ts[i]=value
            } else if doubles.contains(i) {
                let v=sqlite3_column_double(st,c)
                guard type=="real",sqlite3_column_type(st,c)==SQLITE_FLOAT,v.isFinite,v>=0 else {throw Failure(message:"real")}
                ds[i]=v
            } else {
                let v=sqlite3_column_int64(st,c)
                guard type=="integer",sqlite3_column_type(st,c)==SQLITE_INTEGER,v>=0,
                      !booleans.contains(i) || v==0 || v==1 else {throw Failure(message:"integer")}
                ints[i]=v
            }
        }
        guard sqlite3_step(st)==SQLITE_DONE, let fn=ts[0],Data(fn.utf8)==Data(name.utf8) else {throw Failure(message:"ambiguous")}
        return CaptureInventoryEntry(filename:fn,source:ts[1],sourceConfidence:ts[2]!,fileSize:ints[3]!,modifiedUnix:ds[4]!,byteOffset:ints[5]!,
            v18Complete:ints[6]==1,revisionComplete:ints[7]==1,status:ts[8]!,
            attemptedRecords:Int(ints[9]!),validRecords:Int(ints[10]!),newlyInsertedRecords:Int(ints[11]!),
            exactDuplicates:Int(ints[12]!),crossTransportDuplicates:Int(ints[13]!),conflictingPayloads:Int(ints[14]!),
            rejectedRecords:Int(ints[15]!),failedTransactions:Int(ints[16]!),unattributedRecords:Int(ints[17]!),
            durablyPersistedRecords:Int(ints[18]!),lastError:ts[19],updatedUnix:ds[20]!,retainedBytes:ints[21]!,
            prefixBytes:ints[22]!,prefixSha256:ts[23],decodedOffset:ints[24]!,committedOffset:ints[25]!,anchorCheckedRevisionCount:ints[26]!)
    }
    // Strict tokenization for read-only observer. Mandatory token boundaries retained
    // (TEXTPRIMARYKEY is not TEXT PRIMARY KEY). No unrecognized bytes/comments.
    private func recoverySQLTokens(_ sql:String)throws->[String] {
        let pattern="[A-Za-z_][A-Za-z0-9_]*|[0-9]+|'(?:''|[^'])*'|[(),]"
        let regex=try NSRegularExpression(pattern:pattern)
        let ns=sql as NSString
        var out:[String]=[], cursor=0
        for match in regex.matches(in:sql,range:NSRange(location:0,length:ns.length)) {
            guard ns.substring(with:NSRange(location:cursor,length:match.range.location-cursor)).allSatisfy({$0.isWhitespace}) else {throw failure()}
            let token=ns.substring(with:match.range)
            out.append(token.hasPrefix("'") ? token:token.lowercased())
            cursor=match.range.location+match.range.length
        }
        guard ns.substring(from:cursor).allSatisfy({$0.isWhitespace}) else {throw failure()}
        return out
    }
    private func recoveryRequireKnownTable(_ table:String,expected:String,columns:[(String,String,Int,String?,Int)])throws {
        let stmt=try prepare("SELECT name,type,CASE WHEN typeof(sql)='text' AND length(CAST(sql AS BLOB))<=16384 THEN sql ELSE NULL END FROM main.sqlite_schema WHERE name COLLATE NOCASE = ? COLLATE NOCASE LIMIT 2")
        defer {sqlite3_finalize(stmt)}
        guard sqlite3_bind_text(stmt,1,table,-1,transient)==SQLITE_OK,
              sqlite3_step(stmt)==SQLITE_ROW,
              sqlite3_column_type(stmt,0)==SQLITE_TEXT,sqlite3_column_type(stmt,1)==SQLITE_TEXT,sqlite3_column_type(stmt,2)==SQLITE_TEXT,
              let nm=sqlite3_column_text(stmt,0),let tp=sqlite3_column_text(stmt,1),let raw=sqlite3_column_text(stmt,2),
              Data(bytes:nm,count:Int(sqlite3_column_bytes(stmt,0)))==Data(table.utf8),
              Data(bytes:tp,count:Int(sqlite3_column_bytes(stmt,1)))==Data("table".utf8) else {throw failure()}
        let b=Data(bytes:raw,count:Int(sqlite3_column_bytes(stmt,2)))
        guard b.allSatisfy({(32...126).contains($0)||[9,10,13].contains($0)}),
              let actual=String(data:b,encoding:.utf8),
              try recoverySQLTokens(actual)==recoverySQLTokens(expected),sqlite3_step(stmt)==SQLITE_DONE else {throw failure()}
        let xinfo=try prepare("PRAGMA main.table_xinfo("+table+")")
        defer {sqlite3_finalize(xinfo)}
        for (i,c) in columns.enumerated() {
            guard sqlite3_step(xinfo)==SQLITE_ROW,sqlite3_column_count(xinfo)==7,
                  [0,3,5,6].allSatisfy({sqlite3_column_type(xinfo,Int32($0))==SQLITE_INTEGER}),
                  sqlite3_column_type(xinfo,1)==SQLITE_TEXT,sqlite3_column_type(xinfo,2)==SQLITE_TEXT,
                  sqlite3_column_int(xinfo,0)==i,let n=sqlite3_column_text(xinfo,1),let t=sqlite3_column_text(xinfo,2),
                  Data(bytes:n,count:Int(sqlite3_column_bytes(xinfo,1)))==Data(c.0.utf8),
                  let decl=String(data:Data(bytes:t,count:Int(sqlite3_column_bytes(xinfo,2))),encoding:.utf8),
                  decl.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }),decl.uppercased()==c.1,
                  sqlite3_column_int(xinfo,3)==c.2,sqlite3_column_int(xinfo,5)==c.4,sqlite3_column_int(xinfo,6)==0 else {throw failure()}
            if let d=c.3 {
                guard sqlite3_column_type(xinfo,4)==SQLITE_TEXT,let v=sqlite3_column_text(xinfo,4),
                      Data(bytes:v,count:Int(sqlite3_column_bytes(xinfo,4)))==Data(d.utf8) else {throw failure()}
            } else {guard sqlite3_column_type(xinfo,4)==SQLITE_NULL else {throw failure()}}
        }
        guard sqlite3_step(xinfo)==SQLITE_DONE else {throw failure()}
        let trigger=try prepare("SELECT 1 FROM main.sqlite_schema WHERE type='trigger' AND tbl_name COLLATE NOCASE = ? COLLATE NOCASE LIMIT 1")
        defer {sqlite3_finalize(trigger)}
        guard sqlite3_bind_text(trigger,1,table,-1,transient)==SQLITE_OK,sqlite3_step(trigger)==SQLITE_DONE else {throw failure()}
    }
    private func recoveryRequireKnownCaptureInventory()throws {
        let names=["filename","source","source_confidence","file_size","modified_unix","byte_offset","v18_complete",
                   "revision_complete","status","attempted_records","valid_records","newly_inserted_records","exact_duplicates",
                   "cross_transport_duplicates","conflicting_payloads","rejected_records","failed_transactions","unattributed_records",
                   "durably_persisted_records","last_error","updated_unix","retained_bytes","prefix_bytes","prefix_sha256",
                   "decoded_offset","committed_offset","anchor_checked_revision_count"]
        let text:Set<Int>=[0,1,2,8,19,23],real:Set<Int>=[4,20],nullable:Set<Int>=[0,1,19,23]
        let columns:[(String,String,Int,String?,Int)]=names.enumerated().map { (i,n) in
            (n,text.contains(i) ? "TEXT":real.contains(i) ? "REAL":"INTEGER",nullable.contains(i) ? 0:1,
                nullable.contains(i) ? nil:i==2 ? "'unattributed'":i==8 ? "'pending'":"0",i==0 ? 1:0)
        }
        try recoveryRequireKnownTable("capture_inventory",expected:Self.recoveryCaptureInventoryDDL,columns:columns)
    }
    private func recoveryRequireClearTypedJournal()throws {
        try recoveryRequireKnownTable("history_meta",
            expected:"CREATE TABLE history_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)",
            columns:[("key","TEXT",0,nil,1),("value","TEXT",1,nil,0)])
        // No unbounded SQL -> Swift values. Query key/value types and bytes
        // before materializing (bounded). Hold any malformed entry, unknown
        // journal-family marker/case alias or excessive inventory.
        let st=try prepare("""
            SELECT CASE WHEN typeof(key)='text' AND length(CAST(key AS BLOB)) BETWEEN 1 AND 1024 THEN key ELSE NULL END,
                   CASE WHEN typeof(value)='text' AND length(CAST(value AS BLOB))<=16384 THEN value ELSE NULL END
            FROM main.history_meta LIMIT 100001
            """)
        defer {sqlite3_finalize(st)}
        var count=0
        while true {
            let rc=sqlite3_step(st)
            if rc==SQLITE_DONE {return}
            guard rc==SQLITE_ROW,count<100000,
                  sqlite3_column_type(st,0)==SQLITE_TEXT,sqlite3_column_type(st,1)==SQLITE_TEXT,
                  let k=sqlite3_column_text(st,0),let v=sqlite3_column_text(st,1) else {throw failure()}
            let key=Data(bytes:k,count:Int(sqlite3_column_bytes(st,0)))
            let value=Data(bytes:v,count:Int(sqlite3_column_bytes(st,1)))
            guard !key.isEmpty,key.allSatisfy({(33...126).contains($0)}),
                  let name=String(data:key,encoding:.utf8),
                  !value.contains(0),String(data:value,encoding:.utf8) != nil,
                  !name.lowercased().hasPrefix("backup-capture-metadata") else {throw failure()}
            count+=1
        }
    }
    private func setMetadata(_ key: String, value: String) throws {
        let s = try prepare("INSERT INTO history_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value WHERE history_meta.value IS NOT excluded.value")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, key, -1, transient); sqlite3_bind_text(s, 2, value, -1, transient)
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure() }
    }
    private func transaction<T>(_ body: () throws -> T) throws -> T {
        let depth = transactionDepth
        if depth == 0 {
            try execute("BEGIN IMMEDIATE")
        } else {
            try execute("SAVEPOINT strap_sp_\(depth)")
        }
        transactionDepth += 1
        defer { transactionDepth -= 1 }
        do {
            let result = try body()
            if depth == 0 {
                try execute("COMMIT")
            } else {
                try execute("RELEASE SAVEPOINT strap_sp_\(depth)")
            }
            return result
        } catch {
            if depth == 0 {
                try? execute("ROLLBACK")
            } else {
                try? execute("ROLLBACK TO SAVEPOINT strap_sp_\(depth)")
                try? execute("RELEASE SAVEPOINT strap_sp_\(depth)")
            }
            throw error
        }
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


// Phase A/B1 only. Private, verified standalone source census; not invoked by
// restore, live replay, backup writers, or corruption recovery.
extension HistoryDatabase {
    private final class RestoreOriginCensusCancellation {
        let shouldCancel: () -> Bool
        init(_ shouldCancel: @escaping () -> Bool) { self.shouldCancel = shouldCancel }
    }

    static func readRestoreCaptureOriginCensus(privateArchive url: URL) throws -> RestoreCaptureOriginPlanner.Census {
        try readRestoreCaptureOriginCensus(privateArchive: url, shouldCancel: { false })
    }

    /// The callback is a monotonic cancellation observation, never a writer
    /// or source authority. SQLite is still an immutable pathname reader.
    static func readRestoreCaptureOriginCensus(privateArchive url: URL,
                                               shouldCancel: @escaping () -> Bool) throws -> RestoreCaptureOriginPlanner.Census {
        if shouldCancel() { throw CancellationError() }
        try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(url, shouldCancel: shouldCancel)
        var census: RestoreCaptureOriginPlanner.Census?
        do {
            try withVerifiedStandaloneRestoreSource(url) { archive in
                guard let handle = archive.db else { throw RestoreCaptureOriginPlanner.Failure.malformedInventory }
                let probe = RestoreOriginCensusCancellation(shouldCancel)
                sqlite3_progress_handler(handle, 4096, { context in
                    guard let context else { return 1 }
                    return Unmanaged<RestoreOriginCensusCancellation>.fromOpaque(context).takeUnretainedValue().shouldCancel() ? 1 : 0
                }, Unmanaged.passUnretained(probe).toOpaque())
                defer {
                    sqlite3_progress_handler(handle, 0, nil, nil)
                    withExtendedLifetime(probe) {}
                }
                census = try archive.readRestoreCaptureOriginCensus(shouldCancel: shouldCancel)
            }
        } catch {
            if shouldCancel() { throw CancellationError() }
            throw error
        }
        if shouldCancel() { throw CancellationError() }
        guard let census else { throw RestoreCaptureOriginPlanner.Failure.malformedInventory }
        return census
    }

    private func readRestoreCaptureOriginCensus(shouldCancel: () -> Bool) throws -> RestoreCaptureOriginPlanner.Census {
        typealias Planner = RestoreCaptureOriginPlanner
        func checkCancelled() throws { if shouldCancel() { throw CancellationError() } }
        try checkCancelled()
        // A missing table is a predecessor, but a view, case alias, generated
        // column, unknown schema, or SQL failure is not an empty inventory.
        let object = try prepare("""
            SELECT type, name, CASE WHEN typeof(sql)='text' AND length(CAST(sql AS BLOB))<=16384 THEN sql END
            FROM main.sqlite_schema WHERE name COLLATE NOCASE = 'capture_inventory' LIMIT 2
            """)
        defer { sqlite3_finalize(object) }
        let first = sqlite3_step(object)
        if first == SQLITE_DONE {
            try checkCancelled()
            return .init(schema: .absent, authorityJournalClear: false, rows: [])
        }
        guard first == SQLITE_ROW, Self.salvageText(object, column: 0, maxBytes: 16) == "table",
              Self.salvageText(object, column: 1, maxBytes: 128) == "capture_inventory",
              let ddl = Self.salvageText(object, column: 2, maxBytes: 16384),
              !ddl.uppercased().contains("VIRTUAL TABLE"), sqlite3_step(object) == SQLITE_DONE else {
            throw Planner.Failure.unsupportedInventory
        }

        let columnsStatement = try prepare("PRAGMA main.table_xinfo(capture_inventory)")
        defer { sqlite3_finalize(columnsStatement) }
        let texts: Set<String> = ["filename", "source", "source_confidence", "status", "last_error", "prefix_sha256"]
        let reals: Set<String> = ["modified_unix", "updated_unix"]
        let nullable: Set<String> = ["filename", "source", "last_error", "prefix_sha256"]
        var columns = Set<String>()
        while true {
            try checkCancelled()
            let rc = sqlite3_step(columnsStatement)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW, columns.count < Planner.currentColumns.count,
                  sqlite3_column_count(columnsStatement) == 7,
                  [0, 3, 5, 6].allSatisfy({ sqlite3_column_type(columnsStatement, Int32($0)) == SQLITE_INTEGER }),
                  let name = Self.salvageText(columnsStatement, column: 1, maxBytes: 128),
                  Planner.currentColumns.contains(name), columns.insert(name).inserted,
                  let declaration = Self.salvageText(columnsStatement, column: 2, maxBytes: 16),
                  declaration.uppercased() == (texts.contains(name) ? "TEXT" : reals.contains(name) ? "REAL" : "INTEGER"),
                  sqlite3_column_int(columnsStatement, 3) == (nullable.contains(name) ? 0 : 1),
                  sqlite3_column_int(columnsStatement, 5) == (name == "filename" ? 1 : 0),
                  sqlite3_column_int(columnsStatement, 6) == 0 else {
                throw Planner.Failure.unsupportedInventory
            }
        }
        let schema = try Planner.Schema.known(columns)
        let trigger = try prepare("SELECT 1 FROM main.sqlite_schema WHERE type='trigger' AND tbl_name COLLATE NOCASE = 'capture_inventory' LIMIT 1")
        defer { sqlite3_finalize(trigger) }
        guard sqlite3_step(trigger) == SQLITE_DONE else { throw Planner.Failure.unsupportedInventory }

        var clear = false
        if schema == .current {
            try checkCancelled()
            // Use the existing exact DDL/column/default contract rather than
            // silently qualifying a lookalike complete column set.
            try recoveryRequireKnownCaptureInventory()
            do {
                try recoveryRequireClearTypedJournal()
                clear = true
            } catch {
                // Preserve readable descriptive rows, but no positive authority
                // on an unresolved or unverified provenance journal.
                try checkCancelled()
                clear = false
            }
        }

        try checkCancelled()
        let read = try prepare(Planner.projectionSQL(schema))
        defer { sqlite3_finalize(read) }
        var rows = [Planner.PriorRow]()
        var textBytes = 0
        while true {
            try checkCancelled()
            let rc = sqlite3_step(read)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW, rows.count < Planner.maxFiles,
                  sqlite3_column_count(read) == Int32(Planner.fields.count * 2) else {
                throw Planner.Failure.malformedInventory
            }
            func kind(_ field: Int) throws -> String {
                guard let value = Self.salvageText(read, column: Int32(field * 2), maxBytes: 8) else {
                    throw Planner.Failure.malformedInventory
                }
                return value
            }
            func text(_ field: Int, optional: Bool) throws -> String? {
                let type = try kind(field)
                let column = Int32(field * 2 + 1)
                if optional, (type == "null" || type == "absent"), sqlite3_column_type(read, column) == SQLITE_NULL {
                    return nil
                }
                guard case let .text(limit) = Planner.fields[field].kind, type == "text",
                      let value = Self.salvageText(read, column: column, maxBytes: limit) else {
                    throw Planner.Failure.malformedInventory
                }
                textBytes += value.utf8.count
                guard textBytes <= Planner.maxTextBytes else { throw Planner.Failure.capacity }
                return value
            }
            func integer(_ field: Int, absentAllowed: Bool = false) throws -> Int64? {
                let type = try kind(field)
                let column = Int32(field * 2 + 1)
                if absentAllowed, type == "absent", sqlite3_column_type(read, column) == SQLITE_NULL { return nil }
                guard type == "integer", sqlite3_column_type(read, column) == SQLITE_INTEGER else {
                    throw Planner.Failure.malformedInventory
                }
                return sqlite3_column_int64(read, column)
            }
            let modifiedKind = try kind(4)
            let modifiedColumn: Int32 = 9
            guard modifiedKind == "integer" || modifiedKind == "real",
                  sqlite3_column_type(read, modifiedColumn) == SQLITE_INTEGER
                    || sqlite3_column_type(read, modifiedColumn) == SQLITE_FLOAT,
                  let name = try text(0, optional: false), Planner.safeComponent(name),
                  let confidence = try text(2, optional: false),
                  let size = try integer(3), let offset = try integer(5),
                  let status = try text(6, optional: false) else {
                throw Planner.Failure.malformedInventory
            }
            let modified = sqlite3_column_double(read, modifiedColumn)
            guard modified.isFinite else { throw Planner.Failure.malformedInventory }
            rows.append(.init(filename: name, source: try text(1, optional: true), confidence: confidence,
                              fileSize: size, modifiedUnix: modified, byteOffset: offset, status: status,
                              lastError: try text(7, optional: true), retainedBytes: try integer(8, absentAllowed: true),
                              prefixBytes: try integer(9, absentAllowed: true), prefixSHA256: try text(10, optional: true),
                              decodedOffset: try integer(11, absentAllowed: true), committedOffset: try integer(12, absentAllowed: true)))
        }
        try checkCancelled()
        return .init(schema: schema, authorityJournalClear: clear, rows: rows)
    }
}

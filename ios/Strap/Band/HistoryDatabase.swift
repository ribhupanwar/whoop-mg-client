import CryptoKit
import Foundation
import SQLite3

/// One connection per worker, never shared across queues. Keep raw history on
/// disk and load only the bounded window needed by current analysis.
final class HistoryDatabase {
    // Recipe 4 also isolates V26 acquisition counter/state boundaries.
    // Recipe 3 excluded zero-drive V20 slots. Rebuild only derived evidence
    // from retained raw revisions; never reuse stale optical candidates.
    // Recipe 5 also separates raw V20 AFE/collection/block-flag changes.
    // Recipe 6 includes the independent fourth-block header routing flag.
    static let opticalRespiratoryBurstRecipe = 6

    private var db: OpaquePointer?
    private var historyStatements: [HistoryStatement: OpaquePointer] = [:]
    private var transactionDepth = 0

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
            // Bound recycled WAL space. Active readers can pin pages until
            // their snapshot ends, and FULL durability remains in force.
            try execute("PRAGMA wal_autocheckpoint=1000")
            try execute("PRAGMA journal_size_limit=8388608")
            // One durable schema commit, rather than a FULL fsync for every
            // table during the first morning sync or retry on a slow device.
            try transaction {
                try execute("CREATE TABLE IF NOT EXISTS history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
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
                try execute("CREATE TABLE IF NOT EXISTS stress_minute (model_version INTEGER NOT NULL, unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY (model_version, unix))")
                try execute("CREATE INDEX IF NOT EXISTS stress_minute_unix ON stress_minute(unix)")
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
            guard let unix = window.expectedArchiveUnix, window.contains(unix) else { continue }
            guard sqlite3_bind_text(lookup, 1, receipt.device, -1, transient) == SQLITE_OK else { throw failure() }
            sqlite3_bind_int64(lookup, 2, Int64(index))
            sqlite3_bind_int64(lookup, 3, Int64(unix))
            while true {
                let status = sqlite3_step(lookup)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                let payload = try blob(lookup, column: 0)
                if let sample = try matchingStoredSample(payload),
                   window.matchesArchive(unix: sample.unix, subsecQ15: sample.header.subsecQ15) {
                    matches[index, default: []].insert(payload)
                }
            }
            reset(lookup)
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
                                 burst: BurstCommit? = nil) throws -> CommitProgress {
        guard !rows.isEmpty || token != nil || checkpoint != nil || revisionBatches.contains(where: { !$0.frames.isEmpty }) else {
            return CommitProgress()
        }
        func commitBatch() throws -> CommitProgress {
            let started = Date()
            var result = try transaction {
                var progress = try insert(rows)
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
                    try writeSyncCheckpoint(checkpoint)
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
    func newestHistoryUnix() throws -> Int? {
        let statement = try historyStatement(.tail)
        defer { reset(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(statement, 0))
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

    /// Read only the requested canonical time window; no raw replay, writes,
    /// physiological calculations or changes to history acknowledgement state.
    /// Preserve every retained non-V18 revision, including opaque layouts.
    /// V18 already has its own canonical history_sample table. Header epoch
    /// selects the half-open window; dedicated routes have no verified clock.
    /// Preserve capture identity and order so decoders cannot stitch streams.
    func visitRecordedSensorEvidence(startUnix: Int, endUnix: Int,
                                     _ visit: (String, [UInt8]) throws -> Bool) throws -> Bool {
        guard startUnix >= 0, endUnix > startUnix,
              endUnix - startUnix <= 26 * 3600 else {
            throw Failure(message: "Invalid recorded sensor window")
        }
        let st = try prepare("SELECT source, payload FROM revision_evidence WHERE revision != 18 AND epoch >= ? AND epoch < ? ORDER BY source, revision, epoch, subsec, sequence, payload")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_int64(st, 1, Int64(startUnix)) == SQLITE_OK,
              sqlite3_bind_int64(st, 2, Int64(endUnix)) == SQLITE_OK else { throw failure() }
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return true }
            guard status == SQLITE_ROW, let source = sqlite3_column_text(st, 0),
                  (13...4096).contains(Int(sqlite3_column_bytes(st, 1))) else { throw failure() }
            if try !visit(String(cString: source), [UInt8](blob(st, column: 1))) { return false }
        }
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
                        documentsCapturesDirectory: URL? = nil,
                        backupCapturesDirectory: URL? = nil,
                        legacyLiveRRImported: Bool = false,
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
                _ = try insert(missing)
            }
            // The last lookup may still be positioned on SQLITE_ROW. Reset
            // it before temporary-schema DDL in the legacy savepoint.
            sqlite3_reset(lookup)
            if let legacyJSON {
                try restoreLegacyJSON(at: legacyJSON, allowMalformed: allowMalformedLegacy)
            }
            try liveRRStream { _ = try insertLiveRR($0) }
            if let revisionArchive {
                try restoreRevisionEvidence(
                    from: HistoryDatabase(url: revisionArchive, readOnly: true),
                    documentsCapturesDirectory: documentsCapturesDirectory,
                    backupCapturesDirectory: backupCapturesDirectory
                )
            }
            if legacyLiveRRImported, try metadata("legacy_live_rr_preferences_imported") == nil {
                try setMetadata("legacy_live_rr_preferences_imported", value: "1")
            }
            try accompanyingWrites()
            try setMetadata("restore:" + token, value: "committed")
        }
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

    private func restoreRevisionEvidence(
        from archive: HistoryDatabase,
        documentsCapturesDirectory: URL? = nil,
        backupCapturesDirectory: URL? = nil
    ) throws {
        if try archive.hasTable("revision_evidence") {
            let hasProvenance = try archive.tableColumns("revision_evidence").contains("provenance")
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
                guard let row = try archive.backupRevisionFrame(read) else { continue }
                let rowProvenance = sqlite3_column_text(read, 6).map { String(cString: $0) }
                let normalizedProv = (rowProvenance == "inferred_anchor") ? "inferred_anchor" : "runtime"
                if source != row.source || provenance != normalizedProv || batch.count == 256 { try flush() }
                source = row.source
                provenance = normalizedProv
                batch.append(row.frame)
            }
            try flush()
        }
        if try archive.hasTable("revision_evidence_conflict") {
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
        let insert = try prepare("""
            INSERT OR IGNORE INTO revision_evidence_conflict(
                source, revision, epoch, subsec, sequence, conflicting_payload,
                packet_type, first_payload_sha256, conflicting_payload_sha256, detected_unix
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
        defer { sqlite3_finalize(insert) }
        while true {
            let status = sqlite3_step(read)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else { throw archive.failure() }
            guard let row = try archive.backupRevisionFrame(read),
                  Int64(row.frame[0]) == sqlite3_column_int64(read, 6),
                  sqlite3_column_bytes(read, 7) == 64, let first = sqlite3_column_text(read, 7),
                  sqlite3_column_bytes(read, 8) == 64, let alternate = sqlite3_column_text(read, 8) else { continue }
            let firstHash = String(cString: first)
            let alternateHash = String(cString: alternate)
            guard firstHash.utf8.count == 64, firstHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  alternateHash == Self.sha256Hex(row.frame), alternateHash != firstHash else { continue }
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
        }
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

    private func insert(_ rows: [V18Sample]) throws -> CommitProgress {
        // Fast-path insert with conflict bypass: 99.9% of incoming sync records are new timestamps.
        // Inserting directly with ON CONFLICT DO NOTHING avoids redundant SELECT queries and
        // expensive JSON deserialization for every non-conflicting row.
        guard !rows.isEmpty else { return CommitProgress() }
        let rows = Self.ascendingByUnix(rows)
        let tryInsert = try historyStatement(.insert)
        defer { reset(tryInsert) }
        let lookup = try historyStatement(.lookup)
        defer { reset(lookup) }
        let update = try historyStatement(.update)
        defer { reset(update) }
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
                    continue
                }
                let old = try? autoreleasepool(invoking: { try decoder.decode(V18Sample.self, from: blob(lookup, column: 0)) })
                // A stored row that cannot be decoded holds no usable history, so the
                // valid incoming row replaces it. Skipping it would let the commit
                // succeed and the band be acknowledged for a second that is not stored.
                if old.map({ HistoricalRecordSelection.prefers(row, over: $0) }) ?? true {
                    sqlite3_reset(update); sqlite3_clear_bindings(update)
                    bind(data, to: update, column: 1)
                    sqlite3_bind_int64(update, 2, Int64(row.unix))
                    guard sqlite3_step(update) == SQLITE_DONE else { throw failure() }
                    progress.changed += 1
                    progress.earliestChangedUnix = min(progress.earliestChangedUnix ?? row.unix, row.unix)
                }
            } else if status != SQLITE_DONE {
                throw failure()
            }
        }
        return progress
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

    struct CaptureInventoryEntry: Equatable {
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
            targetHasher.update(data: chunk)
            offset += Int64(chunk.count)
            if expectedPriorBytes > 0 && offset == expectedPriorBytes {
                let priorDigest = priorHasher.finalize().map { String(format: "%02x", $0) }.joined()
                guard priorDigest == expectedPriorSha256 else {
                    throw Failure(message: "Capture prefix digest mismatch — existing prefix modified.")
                }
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

        let targetDigest = targetHasher.finalize().map { String(format: "%02x", $0) }.joined()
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

    /// Incremental O(new) durable persistence of continuous automatic workouts.
    /// Queries & deduplicates only the overlapping time window [minStart-600, maxEnd+600]
    /// so historical workouts older than 72h are preserved without unbounded RAM growth.
    func persistContinuousWorkouts(
        source: String,
        sessions: [ContinuousActivityIntelligence.ContinuousSession]
    ) throws {
        guard !source.isEmpty, !sessions.isEmpty, sqlite3_db_readonly(db, "main") == 0 else { return }
        let minWin = (sessions.map(\.startUnix).min() ?? 0) - 600
        let maxWin = (sessions.map(\.endUnix).max() ?? 0) + 600
        try transaction {
            let existingSt = try prepare("""
                SELECT payload FROM continuous_activity_session
                WHERE source = ? AND start_unix BETWEEN ? AND ?
                ORDER BY start_unix ASC
                """)
            defer { sqlite3_finalize(existingSt) }
            guard sqlite3_bind_text(existingSt, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(existingSt, 2, Int64(max(0, minWin))) == SQLITE_OK,
                  sqlite3_bind_int64(existingSt, 3, Int64(maxWin)) == SQLITE_OK else { throw failure() }
            var merged: [ContinuousActivityIntelligence.ContinuousSession] = []
            while true {
                let status = sqlite3_step(existingSt)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                merged.append(try decoder.decode(ContinuousActivityIntelligence.ContinuousSession.self, from: blob(existingSt, column: 0)))
            }
            for cand in sessions {
                var replaced = false
                for idx in merged.indices {
                    let prev = merged[idx]
                    let inter = max(0, min(prev.endUnix, cand.endUnix) - max(prev.startUnix, cand.startUnix) + 1)
                    let union = max(prev.endUnix, cand.endUnix) - min(prev.startUnix, cand.startUnix) + 1
                    if abs(prev.startUnix - cand.startUnix) <= 60 || (union > 0 && Double(inter) / Double(union) >= 0.5) {
                        let rankCand = cand.provenance == .r21Primary ? 3 : (cand.provenance == .r22Tag6Fallback ? 2 : 1)
                        let rankPrev = prev.provenance == .r21Primary ? 3 : (prev.provenance == .r22Tag6Fallback ? 2 : 1)
                        // Allow delayed R21/R22 backfill evidence to refine prior V18-only detections
                        if rankCand > rankPrev || (rankCand == rankPrev && (cand.durationS > prev.durationS || (cand.durationS == prev.durationS && cand.confidence >= prev.confidence))) {
                            merged[idx] = cand
                        }
                        replaced = true
                        break
                    }
                }
                if !replaced { merged.append(cand) }
            }
            let ordered = merged.sorted { $0.startUnix < $1.startUnix }
            let maxEnd = ordered.map(\.endUnix).max() ?? 0
            let del = try prepare("DELETE FROM continuous_activity_session WHERE source = ? AND start_unix BETWEEN ? AND ?")
            defer { sqlite3_finalize(del) }
            guard sqlite3_bind_text(del, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(del, 2, Int64(max(0, minWin))) == SQLITE_OK,
                  sqlite3_bind_int64(del, 3, Int64(maxWin)) == SQLITE_OK,
                  sqlite3_step(del) == SQLITE_DONE else { throw failure() }

            let ins = try prepare("INSERT OR REPLACE INTO continuous_activity_session (source, start_unix, sport, payload) VALUES (?, ?, ?, ?)")
            defer { sqlite3_finalize(ins) }
            for row in ordered {
                let encoded = try encoder.encode(row)
                sqlite3_reset(ins); sqlite3_clear_bindings(ins)
                guard sqlite3_bind_text(ins, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(ins, 2, Int64(row.startUnix)) == SQLITE_OK,
                      sqlite3_bind_text(ins, 3, row.sport.rawValue, -1, transient) == SQLITE_OK else { throw failure() }
                let bStat = encoded.withUnsafeBytes {
                    sqlite3_bind_blob(ins, 4, $0.baseAddress, Int32(encoded.count), transient)
                }
                guard bStat == SQLITE_OK, sqlite3_step(ins) == SQLITE_DONE else { throw failure() }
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


    // MARK: - #525 Live RR and revision evidence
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
        // The historical envelope, not a known decoder number, authorizes
        // raw evidence storage. Unknown revisions remain opaque and can
        // never enter canonical V18 history or its ACK frontier.
        func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        func u32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(u16(b, i)) | UInt32(u16(b, i + 2)) << 16 }
        guard frames.allSatisfy({ $0[0] == 0x2f && u16($0, 11) < 32768 }) else {
            throw Failure(message: "Unrecognized revision evidence envelope")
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

    /// Read only the requested canonical time window; no raw replay, writes,
    /// physiological calculations or changes to history acknowledgement state.
    /// Preserve every retained non-V18 revision, including opaque layouts.
    /// V18 already has its own canonical history_sample table. Header epoch
    /// selects the half-open window; dedicated routes have no verified clock.
    /// Preserve capture identity and order so decoders cannot stitch streams.
    func visitRecordedSensorEvidence(startUnix: Int, endUnix: Int,
                                     _ visit: (String, [UInt8]) throws -> Bool) throws -> Bool {
        guard startUnix >= 0, endUnix > startUnix,
              endUnix - startUnix <= 26 * 3600 else {
            throw Failure(message: "Invalid recorded sensor window")
        }
        let st = try prepare("SELECT source, payload FROM revision_evidence WHERE revision != 18 AND epoch >= ? AND epoch < ? ORDER BY source, revision, epoch, subsec, sequence, payload")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_int64(st, 1, Int64(startUnix)) == SQLITE_OK,
              sqlite3_bind_int64(st, 2, Int64(endUnix)) == SQLITE_OK else { throw failure() }
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return true }
            guard status == SQLITE_ROW, let source = sqlite3_column_text(st, 0),
                  (13...4096).contains(Int(sqlite3_column_bytes(st, 1))) else { throw failure() }
            if try !visit(String(cString: source), [UInt8](blob(st, column: 1))) { return false }
        }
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
                        documentsCapturesDirectory: URL? = nil,
                        backupCapturesDirectory: URL? = nil,
                        legacyLiveRRImported: Bool = false,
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
                _ = try insert(missing)
            }
            // The last lookup may still be positioned on SQLITE_ROW. Reset
            // it before temporary-schema DDL in the legacy savepoint.
            sqlite3_reset(lookup)
            if let legacyJSON {
                try restoreLegacyJSON(at: legacyJSON, allowMalformed: allowMalformedLegacy)
            }
            try liveRRStream { _ = try insertLiveRR($0) }
            if let revisionArchive {
                try restoreRevisionEvidence(
                    from: HistoryDatabase(url: revisionArchive, readOnly: true),
                    documentsCapturesDirectory: documentsCapturesDirectory,
                    backupCapturesDirectory: backupCapturesDirectory
                )
            }
            if legacyLiveRRImported, try metadata("legacy_live_rr_preferences_imported") == nil {
                try setMetadata("legacy_live_rr_preferences_imported", value: "1")
            }
            try accompanyingWrites()
            try setMetadata("restore:" + token, value: "committed")
        }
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

    private func restoreRevisionEvidence(
        from archive: HistoryDatabase,
        documentsCapturesDirectory: URL? = nil,
        backupCapturesDirectory: URL? = nil
    ) throws {
        if try archive.hasTable("revision_evidence") {
            let hasProvenance = try archive.tableColumns("revision_evidence").contains("provenance")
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
                guard let row = try archive.backupRevisionFrame(read) else { continue }
                let rowProvenance = sqlite3_column_text(read, 6).map { String(cString: $0) }
                let normalizedProv = (rowProvenance == "inferred_anchor") ? "inferred_anchor" : "runtime"
                if source != row.source || provenance != normalizedProv || batch.count == 256 { try flush() }
                source = row.source
                provenance = normalizedProv
                batch.append(row.frame)
            }
            try flush()
        }
        if try archive.hasTable("revision_evidence_conflict") {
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
        let insert = try prepare("""
            INSERT OR IGNORE INTO revision_evidence_conflict(
                source, revision, epoch, subsec, sequence, conflicting_payload,
                packet_type, first_payload_sha256, conflicting_payload_sha256, detected_unix
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
        defer { sqlite3_finalize(insert) }
        while true {
            let status = sqlite3_step(read)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else { throw archive.failure() }
            guard let row = try archive.backupRevisionFrame(read),
                  Int64(row.frame[0]) == sqlite3_column_int64(read, 6),
                  sqlite3_column_bytes(read, 7) == 64, let first = sqlite3_column_text(read, 7),
                  sqlite3_column_bytes(read, 8) == 64, let alternate = sqlite3_column_text(read, 8) else { continue }
            let firstHash = String(cString: first)
            let alternateHash = String(cString: alternate)
            guard firstHash.utf8.count == 64, firstHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  alternateHash == Self.sha256Hex(row.frame), alternateHash != firstHash else { continue }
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
        }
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

    private func insert(_ rows: [V18Sample]) throws -> CommitProgress {
        // Fast-path insert with conflict bypass: 99.9% of incoming sync records are new timestamps.
        // Inserting directly with ON CONFLICT DO NOTHING avoids redundant SELECT queries and
        // expensive JSON deserialization for every non-conflicting row.
        guard !rows.isEmpty else { return CommitProgress() }
        let rows = Self.ascendingByUnix(rows)
        let tryInsert = try historyStatement(.insert)
        defer { reset(tryInsert) }
        let lookup = try historyStatement(.lookup)
        defer { reset(lookup) }
        let update = try historyStatement(.update)
        defer { reset(update) }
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
                    continue
                }
                let old = try? autoreleasepool(invoking: { try decoder.decode(V18Sample.self, from: blob(lookup, column: 0)) })
                // A stored row that cannot be decoded holds no usable history, so the
                // valid incoming row replaces it. Skipping it would let the commit
                // succeed and the band be acknowledged for a second that is not stored.
                if old.map({ HistoricalRecordSelection.prefers(row, over: $0) }) ?? true {
                    sqlite3_reset(update); sqlite3_clear_bindings(update)
                    bind(data, to: update, column: 1)
                    sqlite3_bind_int64(update, 2, Int64(row.unix))
                    guard sqlite3_step(update) == SQLITE_DONE else { throw failure() }
                    progress.changed += 1
                    progress.earliestChangedUnix = min(progress.earliestChangedUnix ?? row.unix, row.unix)
                }
            } else if status != SQLITE_DONE {
                throw failure()
            }
        }
        return progress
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

    struct CaptureInventoryEntry: Equatable {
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
            targetHasher.update(data: chunk)
            offset += Int64(chunk.count)
            if expectedPriorBytes > 0 && offset == expectedPriorBytes {
                let priorDigest = priorHasher.finalize().map { String(format: "%02x", $0) }.joined()
                guard priorDigest == expectedPriorSha256 else {
                    throw Failure(message: "Capture prefix digest mismatch — existing prefix modified.")
                }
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

        let targetDigest = targetHasher.finalize().map { String(format: "%02x", $0) }.joined()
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

    /// Incremental O(new) durable persistence of continuous automatic workouts.
    /// Queries & deduplicates only the overlapping time window [minStart-600, maxEnd+600]
    /// so historical workouts older than 72h are preserved without unbounded RAM growth.
    func persistContinuousWorkouts(
        source: String,
        sessions: [ContinuousActivityIntelligence.ContinuousSession]
    ) throws {
        guard !source.isEmpty, !sessions.isEmpty, sqlite3_db_readonly(db, "main") == 0 else { return }
        let minWin = (sessions.map(\.startUnix).min() ?? 0) - 600
        let maxWin = (sessions.map(\.endUnix).max() ?? 0) + 600
        try transaction {
            let existingSt = try prepare("""
                SELECT payload FROM continuous_activity_session
                WHERE source = ? AND start_unix BETWEEN ? AND ?
                ORDER BY start_unix ASC
                """)
            defer { sqlite3_finalize(existingSt) }
            guard sqlite3_bind_text(existingSt, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(existingSt, 2, Int64(max(0, minWin))) == SQLITE_OK,
                  sqlite3_bind_int64(existingSt, 3, Int64(maxWin)) == SQLITE_OK else { throw failure() }
            var merged: [ContinuousActivityIntelligence.ContinuousSession] = []
            while true {
                let status = sqlite3_step(existingSt)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                merged.append(try decoder.decode(ContinuousActivityIntelligence.ContinuousSession.self, from: blob(existingSt, column: 0)))
            }
            for cand in sessions {
                var replaced = false
                for idx in merged.indices {
                    let prev = merged[idx]
                    let inter = max(0, min(prev.endUnix, cand.endUnix) - max(prev.startUnix, cand.startUnix) + 1)
                    let union = max(prev.endUnix, cand.endUnix) - min(prev.startUnix, cand.startUnix) + 1
                    if abs(prev.startUnix - cand.startUnix) <= 60 || (union > 0 && Double(inter) / Double(union) >= 0.5) {
                        let rankCand = cand.provenance == .r21Primary ? 3 : (cand.provenance == .r22Tag6Fallback ? 2 : 1)
                        let rankPrev = prev.provenance == .r21Primary ? 3 : (prev.provenance == .r22Tag6Fallback ? 2 : 1)
                        // Allow delayed R21/R22 backfill evidence to refine prior V18-only detections
                        if rankCand > rankPrev || (rankCand == rankPrev && (cand.durationS > prev.durationS || (cand.durationS == prev.durationS && cand.confidence >= prev.confidence))) {
                            merged[idx] = cand
                        }
                        replaced = true
                        break
                    }
                }
                if !replaced { merged.append(cand) }
            }
            let ordered = merged.sorted { $0.startUnix < $1.startUnix }
            let maxEnd = ordered.map(\.endUnix).max() ?? 0
            let del = try prepare("DELETE FROM continuous_activity_session WHERE source = ? AND start_unix BETWEEN ? AND ?")
            defer { sqlite3_finalize(del) }
            guard sqlite3_bind_text(del, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(del, 2, Int64(max(0, minWin))) == SQLITE_OK,
                  sqlite3_bind_int64(del, 3, Int64(maxWin)) == SQLITE_OK,
                  sqlite3_step(del) == SQLITE_DONE else { throw failure() }

            let ins = try prepare("INSERT OR REPLACE INTO continuous_activity_session (source, start_unix, sport, payload) VALUES (?, ?, ?, ?)")
            defer { sqlite3_finalize(ins) }
            for row in ordered {
                let encoded = try encoder.encode(row)
                sqlite3_reset(ins); sqlite3_clear_bindings(ins)
                guard sqlite3_bind_text(ins, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(ins, 2, Int64(row.startUnix)) == SQLITE_OK,
                      sqlite3_bind_text(ins, 3, row.sport.rawValue, -1, transient) == SQLITE_OK else { throw failure() }
                let bStat = encoded.withUnsafeBytes {
                    sqlite3_bind_blob(ins, 4, $0.baseAddress, Int32(encoded.count), transient)
                }
                guard bStat == SQLITE_OK, sqlite3_step(ins) == SQLITE_DONE else { throw failure() }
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

    /// Read only the requested canonical time window; no raw replay, writes,
    /// physiological calculations or changes to history acknowledgement state.
    /// Preserve every retained non-V18 revision, including opaque layouts.
    /// V18 already has its own canonical history_sample table. Header epoch
    /// selects the half-open window; dedicated routes have no verified clock.
    /// Preserve capture identity and order so decoders cannot stitch streams.
    func visitRecordedSensorEvidence(startUnix: Int, endUnix: Int,
                                     _ visit: (String, [UInt8]) throws -> Bool) throws -> Bool {
        guard startUnix >= 0, endUnix > startUnix,
              endUnix - startUnix <= 26 * 3600 else {
            throw Failure(message: "Invalid recorded sensor window")
        }
        let st = try prepare("SELECT source, payload FROM revision_evidence WHERE revision != 18 AND epoch >= ? AND epoch < ? ORDER BY source, revision, epoch, subsec, sequence, payload")
        defer { sqlite3_finalize(st) }
        guard sqlite3_bind_int64(st, 1, Int64(startUnix)) == SQLITE_OK,
              sqlite3_bind_int64(st, 2, Int64(endUnix)) == SQLITE_OK else { throw failure() }
        while true {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return true }
            guard status == SQLITE_ROW, let source = sqlite3_column_text(st, 0),
                  (13...4096).contains(Int(sqlite3_column_bytes(st, 1))) else { throw failure() }
            if try !visit(String(cString: source), [UInt8](blob(st, column: 1))) { return false }
        }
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
                        documentsCapturesDirectory: URL? = nil,
                        backupCapturesDirectory: URL? = nil,
                        legacyLiveRRImported: Bool = false,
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
                _ = try insert(missing)
            }
            // The last lookup may still be positioned on SQLITE_ROW. Reset
            // it before temporary-schema DDL in the legacy savepoint.
            sqlite3_reset(lookup)
            if let legacyJSON {
                try restoreLegacyJSON(at: legacyJSON, allowMalformed: allowMalformedLegacy)
            }
            try liveRRStream { _ = try insertLiveRR($0) }
            if let revisionArchive {
                try restoreRevisionEvidence(
                    from: HistoryDatabase(url: revisionArchive, readOnly: true),
                    documentsCapturesDirectory: documentsCapturesDirectory,
                    backupCapturesDirectory: backupCapturesDirectory
                )
            }
            if legacyLiveRRImported, try metadata("legacy_live_rr_preferences_imported") == nil {
                try setMetadata("legacy_live_rr_preferences_imported", value: "1")
            }
            try accompanyingWrites()
            try setMetadata("restore:" + token, value: "committed")
        }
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

    private func restoreRevisionEvidence(
        from archive: HistoryDatabase,
        documentsCapturesDirectory: URL? = nil,
        backupCapturesDirectory: URL? = nil
    ) throws {
        if try archive.hasTable("revision_evidence") {
            let hasProvenance = try archive.tableColumns("revision_evidence").contains("provenance")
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
                guard let row = try archive.backupRevisionFrame(read) else { continue }
                let rowProvenance = sqlite3_column_text(read, 6).map { String(cString: $0) }
                let normalizedProv = (rowProvenance == "inferred_anchor") ? "inferred_anchor" : "runtime"
                if source != row.source || provenance != normalizedProv || batch.count == 256 { try flush() }
                source = row.source
                provenance = normalizedProv
                batch.append(row.frame)
            }
            try flush()
        }
        if try archive.hasTable("revision_evidence_conflict") {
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
        let insert = try prepare("""
            INSERT OR IGNORE INTO revision_evidence_conflict(
                source, revision, epoch, subsec, sequence, conflicting_payload,
                packet_type, first_payload_sha256, conflicting_payload_sha256, detected_unix
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
        defer { sqlite3_finalize(insert) }
        while true {
            let status = sqlite3_step(read)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else { throw archive.failure() }
            guard let row = try archive.backupRevisionFrame(read),
                  Int64(row.frame[0]) == sqlite3_column_int64(read, 6),
                  sqlite3_column_bytes(read, 7) == 64, let first = sqlite3_column_text(read, 7),
                  sqlite3_column_bytes(read, 8) == 64, let alternate = sqlite3_column_text(read, 8) else { continue }
            let firstHash = String(cString: first)
            let alternateHash = String(cString: alternate)
            guard firstHash.utf8.count == 64, firstHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  alternateHash == Self.sha256Hex(row.frame), alternateHash != firstHash else { continue }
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
        }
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

    private func insert(_ rows: [V18Sample]) throws -> CommitProgress {
        // Fast-path insert with conflict bypass: 99.9% of incoming sync records are new timestamps.
        // Inserting directly with ON CONFLICT DO NOTHING avoids redundant SELECT queries and
        // expensive JSON deserialization for every non-conflicting row.
        guard !rows.isEmpty else { return CommitProgress() }
        let rows = Self.ascendingByUnix(rows)
        let tryInsert = try historyStatement(.insert)
        defer { reset(tryInsert) }
        let lookup = try historyStatement(.lookup)
        defer { reset(lookup) }
        let update = try historyStatement(.update)
        defer { reset(update) }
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
                    continue
                }
                let old = try? autoreleasepool(invoking: { try decoder.decode(V18Sample.self, from: blob(lookup, column: 0)) })
                // A stored row that cannot be decoded holds no usable history, so the
                // valid incoming row replaces it. Skipping it would let the commit
                // succeed and the band be acknowledged for a second that is not stored.
                if old.map({ HistoricalRecordSelection.prefers(row, over: $0) }) ?? true {
                    sqlite3_reset(update); sqlite3_clear_bindings(update)
                    bind(data, to: update, column: 1)
                    sqlite3_bind_int64(update, 2, Int64(row.unix))
                    guard sqlite3_step(update) == SQLITE_DONE else { throw failure() }
                    progress.changed += 1
                    progress.earliestChangedUnix = min(progress.earliestChangedUnix ?? row.unix, row.unix)
                }
            } else if status != SQLITE_DONE {
                throw failure()
            }
        }
        return progress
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

    struct CaptureInventoryEntry: Equatable {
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
            targetHasher.update(data: chunk)
            offset += Int64(chunk.count)
            if expectedPriorBytes > 0 && offset == expectedPriorBytes {
                let priorDigest = priorHasher.finalize().map { String(format: "%02x", $0) }.joined()
                guard priorDigest == expectedPriorSha256 else {
                    throw Failure(message: "Capture prefix digest mismatch — existing prefix modified.")
                }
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

        let targetDigest = targetHasher.finalize().map { String(format: "%02x", $0) }.joined()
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

    /// Incremental O(new) durable persistence of continuous automatic workouts.
    /// Queries & deduplicates only the overlapping time window [minStart-600, maxEnd+600]
    /// so historical workouts older than 72h are preserved without unbounded RAM growth.
    func persistContinuousWorkouts(
        source: String,
        sessions: [ContinuousActivityIntelligence.ContinuousSession]
    ) throws {
        guard !source.isEmpty, !sessions.isEmpty, sqlite3_db_readonly(db, "main") == 0 else { return }
        let minWin = (sessions.map(\.startUnix).min() ?? 0) - 600
        let maxWin = (sessions.map(\.endUnix).max() ?? 0) + 600
        try transaction {
            let existingSt = try prepare("""
                SELECT payload FROM continuous_activity_session
                WHERE source = ? AND start_unix BETWEEN ? AND ?
                ORDER BY start_unix ASC
                """)
            defer { sqlite3_finalize(existingSt) }
            guard sqlite3_bind_text(existingSt, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(existingSt, 2, Int64(max(0, minWin))) == SQLITE_OK,
                  sqlite3_bind_int64(existingSt, 3, Int64(maxWin)) == SQLITE_OK else { throw failure() }
            var merged: [ContinuousActivityIntelligence.ContinuousSession] = []
            while true {
                let status = sqlite3_step(existingSt)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                merged.append(try decoder.decode(ContinuousActivityIntelligence.ContinuousSession.self, from: blob(existingSt, column: 0)))
            }
            for cand in sessions {
                var replaced = false
                for idx in merged.indices {
                    let prev = merged[idx]
                    let inter = max(0, min(prev.endUnix, cand.endUnix) - max(prev.startUnix, cand.startUnix) + 1)
                    let union = max(prev.endUnix, cand.endUnix) - min(prev.startUnix, cand.startUnix) + 1
                    if abs(prev.startUnix - cand.startUnix) <= 60 || (union > 0 && Double(inter) / Double(union) >= 0.5) {
                        let rankCand = cand.provenance == .r21Primary ? 3 : (cand.provenance == .r22Tag6Fallback ? 2 : 1)
                        let rankPrev = prev.provenance == .r21Primary ? 3 : (prev.provenance == .r22Tag6Fallback ? 2 : 1)
                        // Allow delayed R21/R22 backfill evidence to refine prior V18-only detections
                        if rankCand > rankPrev || (rankCand == rankPrev && (cand.durationS > prev.durationS || (cand.durationS == prev.durationS && cand.confidence >= prev.confidence))) {
                            merged[idx] = cand
                        }
                        replaced = true
                        break
                    }
                }
                if !replaced { merged.append(cand) }
            }
            let ordered = merged.sorted { $0.startUnix < $1.startUnix }
            let maxEnd = ordered.map(\.endUnix).max() ?? 0
            let del = try prepare("DELETE FROM continuous_activity_session WHERE source = ? AND start_unix BETWEEN ? AND ?")
            defer { sqlite3_finalize(del) }
            guard sqlite3_bind_text(del, 1, source, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(del, 2, Int64(max(0, minWin))) == SQLITE_OK,
                  sqlite3_bind_int64(del, 3, Int64(maxWin)) == SQLITE_OK,
                  sqlite3_step(del) == SQLITE_DONE else { throw failure() }

            let ins = try prepare("INSERT OR REPLACE INTO continuous_activity_session (source, start_unix, sport, payload) VALUES (?, ?, ?, ?)")
            defer { sqlite3_finalize(ins) }
            for row in ordered {
                let encoded = try encoder.encode(row)
                sqlite3_reset(ins); sqlite3_clear_bindings(ins)
                guard sqlite3_bind_text(ins, 1, source, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(ins, 2, Int64(row.startUnix)) == SQLITE_OK,
                      sqlite3_bind_text(ins, 3, row.sport.rawValue, -1, transient) == SQLITE_OK else { throw failure() }
                let bStat = encoded.withUnsafeBytes {
                    sqlite3_bind_blob(ins, 4, $0.baseAddress, Int32(encoded.count), transient)
                }
                guard bStat == SQLITE_OK, sqlite3_step(ins) == SQLITE_DONE else { throw failure() }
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

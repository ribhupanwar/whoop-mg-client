import Darwin
import Foundation
import SQLite3

/// Rebuilds a corrupt history database without discarding the original.
///
/// A marker records the phase: `building` rebuilds only when any abandoned
/// stage is proven redundant, `promoting` finishes a verified atomic rename.
/// Salvaged rows go through the normal insert paths, so they never replace a
/// better record. Readable, verified capture ownership is salvaged; other
/// capture metadata is rebuilt by replay in `additionalRecovery`.
enum HistoryCorruptionRecovery {
    struct Pending: LocalizedError {
        var errorDescription: String? { "History database recovery was interrupted and must finish first" }
    }

    /// The pre-existing recovery marker and immutable evidence are retained.
    /// A caller can distinguish unverifiable authority from transient I/O errors.
    struct AuthorityBlocked: LocalizedError {
        let reason: String
        var errorDescription: String? {
            "\(reason); original and quarantine retained. Verified recovery evidence is required before continuing."
        }
    }

    struct Salvage: Codable, Equatable {
        var samples = 0
        var liveRR = 0
        var revisionFrames = 0
        var unreadableRows = 0
        var unreadableSources = 0
        var complete: Bool { unreadableRows == 0 && unreadableSources == 0 }
    }

    /// Optional in the predecessor JSON marker. Only this recovery policy
    /// emits it, after verified authority salvage, replay, integrity and fsync.
    /// Bind the exact evidence membership and expected count to the full
    /// sealed database digest; this is crash/version proof, not authentication
    /// against an attacker who can replace the marker and every file.
    private struct AuthoritySeal: Codable {
        let policyVersion: Int
        let databaseSHA256: String
        let evidence: [String]
        let rows: Int
    }

    private struct Marker: Codable {
        enum Phase: String, Codable { case building, promoting }
        var phase: Phase
        var evidence: [String]
        var salvage: Salvage
        var rows: Int
        var authoritySeal: AuthoritySeal? = nil
    }

    private static let batchSize = 1024
    // Construction stages created by the current archive schema. Unknown
    // columns/keys are not interchangeable with known recovery data.
    private static let stageShapes: [String: (fields: String, key: String)] = [
        "history_sample": ("unix payload", "unix"),
        "live_rr_record": ("source_id unix payload", "source_id"),
        "revision_evidence": ("source revision epoch subsec sequence payload provenance", "source revision epoch subsec sequence payload"),
        "revision_evidence_conflict": ("source revision packet_type epoch subsec sequence first_payload_sha256 conflicting_payload_sha256 conflicting_payload detected_unix", "source revision packet_type epoch subsec sequence conflicting_payload"),
        "capture_inventory": ("filename source source_confidence file_size modified_unix byte_offset v18_complete revision_complete status attempted_records valid_records newly_inserted_records exact_duplicates cross_transport_duplicates conflicting_payloads rejected_records failed_transactions unattributed_records durably_persisted_records last_error updated_unix retained_bytes prefix_bytes prefix_sha256 decoded_offset committed_offset anchor_checked_revision_count", "filename"),
        "optical_respiratory_burst": ("recipe source revision end_unix payload", "recipe source revision end_unix"),
        "imu_second_summary": ("source unix payload", "source unix"),
        "firmware_second_summary": ("source unix payload", "source unix"),
        "continuous_activity_session": ("source start_unix sport payload", "source start_unix"),
        "shadow_gym_set": ("source start_unix exercise payload", "source start_unix exercise"),
        "history_meta": ("key value", "key"),
        "analysis_checkpoint": ("key fingerprint result", "key"),
        "stress_minute": ("model_version device_id unix payload", "model_version device_id unix"),
        "history_sequence_evidence": ("device sequence unix inner", "device sequence unix inner"),
        "history_burst_receipt": ("device payload recovery_pending", "device"),
        "history_sync_checkpoint": ("id last_token checkpoint_sequence device_identifier firmware_revision received_records durable_records acknowledged_records record_epoch last_record_index newest_unix oldest_unix contiguous_durable_unix missing_packets recovered_records sequence_gaps corrupt_frames unknown_records missing_ranges_summary incomplete_reason updated_unix", "id"),
        "research_revision_evidence": ("source revision epoch subsec sequence payload", "source revision epoch subsec sequence payload"),
        "supplemental_route": ("source ordinal payload", "source ordinal payload"),
        "durable_step_observation_v1": ("unix device_identifier state counter selector", "unix")
    ]
    private static let knownTables = Set(stageShapes.keys)
    // #726 added identity metadata to newly constructed shadow-gym tables.
    // Only the complete, empty current shape is newly admitted. Occupied
    // current tables may contain retained corrections that are not certified
    // by the recovery salvage policy and must remain held.
    private static let currentShadowGymFields = [
        "source", "start_unix", "exercise", "payload",
        "session_id", "set_id", "revision", "provenance"
    ]

    static func markerURL(for databaseURL: URL) -> URL {
        URL(fileURLWithPath: databaseURL.path + ".recovery-pending")
    }

    static func isPending(_ databaseURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: markerURL(for: databaseURL).path)
    }

    /// Call only while no writer of this database is committing.
    static func recover(
        databaseURL: URL,
        report: (Salvage) -> Void = { _ in },
        additionalRecovery: (HistoryDatabase) throws -> Void = { _ in }
    ) throws -> HistoryDatabase.SafeRecoveryOutcome {
        let files = FileManager.default
        let parent = databaseURL.deletingLastPathComponent()
        let directory = HistoryCorruptionEvidence.quarantineDirectory(for: databaseURL)
        let markerFile = markerURL(for: databaseURL)
        let staged = parent.appendingPathComponent("recovering-" + databaseURL.lastPathComponent)
        let work = parent.appendingPathComponent("salvaging-" + databaseURL.lastPathComponent)

        var marker: Marker
        if files.fileExists(atPath: markerFile.path) {
            marker = try readMarker(markerFile, databaseName: databaseURL.lastPathComponent)
        } else {
            guard files.fileExists(atPath: databaseURL.path) else { return .healthy }
            let check = HistoryDatabase.quickCheckIntegrity(at: databaseURL)
            if check.ok { return .healthy }
            guard check.isCorruption else { return .transientLockPreserved }
            marker = Marker(phase: .building, evidence: [], salvage: Salvage(), rows: 0)
        }

        if marker.phase == .building {
            if files.fileExists(atPath: databaseURL.path) {
                let name = try HistoryCorruptionEvidence.preserve(databaseURL: databaseURL).lastPathComponent
                if !marker.evidence.contains(name) { marker.evidence.append(name) }
            }
            try write(marker, to: markerFile)
            try prepareInterruptedBuild(at: staged, evidenceDirectory: directory,
                                        databaseName: databaseURL.lastPathComponent, marker: marker)
            var salvage = Salvage()
            do {
                do {
                    let rebuilt = try HistoryDatabase(url: staged)
                    try rebuilt.prepareRecoveryStepEvidence()
                    for name in marker.evidence {
                        try salvageRows(from: directory.appendingPathComponent(name), databaseName: databaseURL.lastPathComponent,
                                        work: work, into: rebuilt, result: &salvage)
                    }
                    try rebuilt.finishRecoveryStepEvidence()
                    try additionalRecovery(rebuilt)
                }
                marker.rows = try seal(staged)
            } catch {
                // A failed callback may already have committed raw/revision
                // data that exists only here. Keep the original, stage and
                // marker. A later retry must prove this stage redundant.
                throw error
            }
            // A hash/read failure after a successful rebuild must not
            // immediately discard the just-sealed candidate.
            marker.authoritySeal = AuthoritySeal(
                policyVersion: 1, databaseSHA256: try HistoryCorruptionEvidence.sealedDatabaseSHA256(at: staged),
                evidence: marker.evidence, rows: marker.rows)
            marker.salvage = salvage
            marker.phase = .promoting
            try write(marker, to: markerFile)
        }

        // Verify the retained originals now, in both a new and a resumed
        // promoting pass. Working copies were checked during salvage, but a
        // missing retained member must never authorize removing live sidecars
        // or clearing the marker even when the rebuilt stage is intact.
        for name in marker.evidence {
            try HistoryCorruptionEvidence.verifyPreservedPair(
                at: directory.appendingPathComponent(name), evidenceName: name, databaseName: databaseURL.lastPathComponent)
        }

        // Check the identical sealed bytes, not only a matching V18 count.
        // A predecessor stage could have already lost conflict/provenance
        // authority before an upgrade. An unproven stage must stay untouched:
        // it may contain additional replayed raw data, so it is not disposable.
        let hasStage = files.fileExists(atPath: staged.path)
        try verifyPromotion(at: hasStage ? staged : databaseURL, marker: marker)

        if hasStage {
            if marker.authoritySeal != nil {
                try HistoryCorruptionEvidence.verifyLiveOriginalForPromotion(
                    at: databaseURL, evidenceDirectory: directory, evidenceNames: marker.evidence)
            } else {
                try HistoryCorruptionEvidence.verifyLegacyOriginalForPromotion(at: databaseURL, staged: staged)
            }
            for suffix in ["-wal", "-shm"] {
                let sidecar = URL(fileURLWithPath: databaseURL.path + suffix)
                if files.fileExists(atPath: sidecar.path) { try files.removeItem(at: sidecar) }
            }
            // rename(2) replaces atomically: the database path is never absent.
            guard rename(staged.path, databaseURL.path) == 0 else {
                throw HistoryCorruptionEvidence.Failure(message: "Could not promote the rebuilt database")
            }
            try HistoryCorruptionEvidence.synchronize(parent)
        }
        try files.removeItem(at: markerFile)
        try HistoryCorruptionEvidence.synchronize(parent)
        report(marker.salvage)
        let evidence = marker.evidence.last.map { directory.appendingPathComponent($0) } ?? directory
        return .recovered(quarantinedURL: evidence, restoredRows: marker.rows)
    }

    private static func readMarker(_ url: URL, databaseName: String) throws -> Marker {
        // Do not guess recovery ownership from unrelated historical quarantines
        // after a damaged marker. Preserve the files for explicit recovery.
        guard let data = try? Data(contentsOf: url),
              let marker = try? JSONDecoder().decode(Marker.self, from: data),
              marker.rows >= 0,
              marker.phase != .building || marker.authoritySeal == nil,
              marker.evidence.allSatisfy({
                  $0.hasPrefix("evidence-") && $0.hasSuffix("-" + databaseName)
                    && !$0.contains("/") && !$0.contains("\\")
              }) else {
            throw HistoryCorruptionEvidence.Failure(message: "Invalid recovery marker; original and quarantine preserved")
        }
        return marker
    }

    private static func write(_ marker: Marker, to url: URL) throws {
        try JSONEncoder().encode(marker).write(to: url, options: .atomic)
        try HistoryCorruptionEvidence.synchronize(url)
        try HistoryCorruptionEvidence.synchronize(url.deletingLastPathComponent())
    }

    /// Removes only this type's own temporary databases.
    private static func removeDatabaseFiles(_ url: URL) throws {
        for suffix in ["", "-wal", "-shm"] {
            let path = url.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.removeItem(atPath: path)
            }
        }
    }

    /// Never adopt an unsealed stage as recovery authority. Keep its exact
    /// main/WAL as separate evidence before inspecting a disposable copy.
    /// An ordinary retry may remove the work files only if the stage is empty
    /// or every logical row is already present in ONE verified original pair.
    private static func prepareInterruptedBuild(at staged: URL, evidenceDirectory: URL,
                                                databaseName: String, marker: Marker) throws {
        let failed = AuthorityBlocked(reason: "Interrupted history rebuild contains unverified data; staged database and journals retained")
        let files = FileManager.default
        let abandoned = try HistoryCorruptionEvidence.preserveAbandonedStage(at: staged)
        // The marker's authority members remain distinct from the abandoned
        // stage. Validate all originals even if the stage is empty.
        for name in marker.evidence {
            try HistoryCorruptionEvidence.verifyPreservedPair(at: evidenceDirectory.appendingPathComponent(name),
                                                               evidenceName: name, databaseName: databaseName)
        }
        if let abandoned {
            let scratch = staged.deletingLastPathComponent().appendingPathComponent(
                "recovery-inspection-" + UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: scratch, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: scratch) }
            let copy = scratch.appendingPathComponent("stage.sqlite")
            let walBytes = try copyEvidence(abandoned, to: copy, databaseName: staged.lastPathComponent)
            if try HistoryCorruptionEvidence.size(of: copy) != 0 || walBytes != 0 {
                // An incomplete/corrupt header is not a readable empty stage.
                guard try HistoryCorruptionEvidence.size(of: copy) >= 100 else { throw failed }
                var handle: OpaquePointer?
                let opened = sqlite3_open_v2(copy.path, &handle, SQLITE_OPEN_READWRITE, nil)
                defer { if let handle { sqlite3_close(handle) } }
                guard opened == SQLITE_OK, let handle else { throw failed }
                var check: OpaquePointer?
                guard sqlite3_prepare_v2(handle, "PRAGMA integrity_check(1)", -1, &check, nil) == SQLITE_OK,
                      let check else { throw failed }
                do {
                    defer { sqlite3_finalize(check) }
                    guard sqlite3_step(check) == SQLITE_ROW,
                          sqlite3_column_text(check, 0).map({ String(cString: $0) }) == "ok",
                          sqlite3_step(check) == SQLITE_DONE else { throw failed }
                }
                // The completed integrity read initializes SQLite's WAL
                // state before the C checkpoint API reports its frame count.
                try verifyAbandonedWAL(handle, bytes: walBytes)
                let stageTables = try inspectionTables(handle, schema: "main")
                if let raw = stageTables["history_sample"] {
                    guard raw.declaration.lowercased().filter({ !$0.isWhitespace })
                            == "createtablehistory_sample(unixintegerprimarykey,payloadblobnotnull)" else { throw failed }
                    try verifyLegacyRawSchema(handle)
                }
                let occupied = try stageTables.filter { name, table in
                    try hasRows(handle, table: "main." + quoteIdentifier(name), columns: Set(table.fields))
                }
                guard !occupied.values.contains(where: { $0.currentShadowIdentityShape }) else {
                    throw AuthorityBlocked(reason: "Interrupted history rebuild contains unverified shadow set identity evidence")
                }
                // SQLite rowid-table TEXT/composite primary keys can contain
                // NULL; an existence query alone would not prove multiplicity
                // for duplicated NULL keys. Such rows remain unverified.
                for (name, table) in occupied {
                    let nullKeys = table.primaryKey.map { quoteIdentifier($0) + " IS NULL" }.joined(separator: " OR ")
                    guard try !queryHasRow(handle, "SELECT 1 FROM main." + quoteIdentifier(name) + " WHERE " + nullKeys + " LIMIT 1") else { throw failed }
                }
                if !occupied.isEmpty {
                    var redundant = false
                    for name in marker.evidence {
                        // Each proof uses one exact pair, not a mixture of
                        // rows from snapshots with potentially different trust.
                        let prior = scratch.appendingPathComponent("prior.sqlite")
                        let source = evidenceDirectory.appendingPathComponent(name)
                        _ = try copyEvidence(source, to: prior, databaseName: databaseName)
                        let path = prior.path.replacingOccurrences(of: "'", with: "''")
                        guard sqlite3_exec(handle, "ATTACH DATABASE '\(path)' AS retained", nil, nil, nil) == SQLITE_OK else {
                            throw failed
                        }
                        do {
                            redundant = try isRedundantStage(handle, occupied: occupied)
                        } catch {
                            // A damaged/nonmatching pair is not a proof.
                            redundant = false
                        }
                        guard sqlite3_exec(handle, "DETACH DATABASE retained", nil, nil, nil) == SQLITE_OK else {
                            throw failed
                        }
                        try removeDatabaseFiles(prior)
                        if redundant { break }
                    }
                    guard redundant else { throw failed }
                }
            }
            // Inspection did not modify the actual stage or original pairs.
            try HistoryCorruptionEvidence.verifyAbandonedStage(at: staged, retained: abandoned)
        }
        // These are the known construction work files only. A zero rollback
        // journal is harmless; any nonempty one was rejected above.
        for suffix in ["-wal", "-shm", "-journal", ""] {
            let path = staged.path + suffix
            if files.fileExists(atPath: path) { try files.removeItem(atPath: path) }
        }
    }

    private static func copyEvidence(_ evidence: URL, to copy: URL, databaseName: String) throws -> Int64 {
        let files = FileManager.default
        try HistoryCorruptionEvidence.verifyPreservedPair(at: evidence, evidenceName: evidence.lastPathComponent,
                                                           databaseName: databaseName)
        try files.copyItem(at: evidence, to: copy)
        let wal = URL(fileURLWithPath: evidence.path + "-wal")
        let copiedWAL = URL(fileURLWithPath: copy.path + "-wal")
        if files.fileExists(atPath: wal.path) { try files.copyItem(at: wal, to: copiedWAL) }
        try HistoryCorruptionEvidence.verifyPreservedPair(at: copy, evidenceName: evidence.lastPathComponent,
                                                           databaseName: databaseName)
        return files.fileExists(atPath: copiedWAL.path) ? try HistoryCorruptionEvidence.size(of: copiedWAL) : 0
    }

    /// SQLite's logical committed view must account for the whole retained
    /// nonempty stage WAL. A torn/unvalidated tail or an ignored foreign WAL
    /// is not an empty/redundant stage. Only this disposable copy checkpoints.
    private static func verifyAbandonedWAL(_ handle: OpaquePointer, bytes: Int64) throws {
        guard bytes != 0 else { return }
        let failed = AuthorityBlocked(reason: "Interrupted history rebuild has an unverified write-ahead log")
        var pageSize: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA main.page_size", -1, &pageSize, nil) == SQLITE_OK,
              let pageSize else { throw failed }
        let size: Int64
        do {
            defer { sqlite3_finalize(pageSize) }
            guard sqlite3_step(pageSize) == SQLITE_ROW else { throw failed }
            size = sqlite3_column_int64(pageSize, 0)
            guard sqlite3_step(pageSize) == SQLITE_DONE, (512...65536).contains(size) else { throw failed }
        }
        var frames: Int32 = 0
        var checkpointed: Int32 = 0
        guard sqlite3_wal_checkpoint_v2(handle, "main", SQLITE_CHECKPOINT_PASSIVE, &frames, &checkpointed) == SQLITE_OK,
              frames > 0, checkpointed == frames,
              32 + Int64(frames) * (size + 24) == bytes else { throw failed }
    }

    private struct InspectionTable {
        let declaration: String
        let fields: [String]
        let primaryKey: [String]
        let currentShadowIdentityShape: Bool
    }

    private static func quoteIdentifier(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Only the explicitly supported ordinary schemas are proof inputs.
    /// No views, triggers, generated/hidden columns, or unknown tables.
    /// Metadata is bounded by the small approved table set.
    private static func inspectionTables(_ handle: OpaquePointer, schema: String) throws -> [String: InspectionTable] {
        let failed = AuthorityBlocked(reason: "Interrupted history rebuild has an unverified schema")
        var catalog: OpaquePointer?
        let sql = "SELECT type, name, sql FROM \(schema).sqlite_master WHERE type IN ('table','view','trigger')"
        guard sqlite3_prepare_v2(handle, sql, -1, &catalog, nil) == SQLITE_OK,
              let catalog else { throw failed }
        defer { sqlite3_finalize(catalog) }
        var tables: [String: InspectionTable] = [:]
        while true {
            let status = sqlite3_step(catalog)
            if status == SQLITE_DONE { return tables }
            guard status == SQLITE_ROW,
                  sqlite3_column_text(catalog, 0).map({ String(cString: $0) }) == "table",
                  let name = sqlite3_column_text(catalog, 1).map({ String(cString: $0) }),
                  knownTables.contains(name), tables[name] == nil,
                  let declaration = sqlite3_column_text(catalog, 2).map({ String(cString: $0) }),
                  declaration.uppercased().hasPrefix("CREATE TABLE "),
                  !declaration.uppercased().contains("VIRTUAL TABLE")
            else { throw failed }

            var statement: OpaquePointer?
            let pragma = "PRAGMA \(schema).table_xinfo(\(quoteIdentifier(name)))"
            guard sqlite3_prepare_v2(handle, pragma, -1, &statement, nil) == SQLITE_OK,
                  let statement else { throw failed }
            var fields: [String] = []
            var primaryKey: [(order: Int32, field: String)] = []
            do {
                defer { sqlite3_finalize(statement) }
                while true {
                    let status = sqlite3_step(statement)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW, sqlite3_column_count(statement) >= 7,
                          sqlite3_column_int(statement, 6) == 0,
                          let field = sqlite3_column_text(statement, 1).map({ String(cString: $0) }),
                          !fields.contains(field) else { throw failed }
                    fields.append(field)
                    let order = sqlite3_column_int(statement, 5)
                    if order > 0 { primaryKey.append((order, field)) }
                }
            }
            guard !fields.isEmpty, !primaryKey.isEmpty else { throw failed }
            let orderedKey = primaryKey.sorted { $0.order < $1.order }.map { $0.field }
            var currentShadowIdentityShape = false
            if schema == "main" {
                guard let shape = stageShapes[name],
                      orderedKey == shape.key.split(separator: " ").map(String.init),
                      !declaration.uppercased().contains("COLLATE") else { throw failed }
                if name == "shadow_gym_set", fields == currentShadowGymFields {
                    try verifyCurrentEmptyShadowGymShape(handle, declaration: declaration)
                    currentShadowIdentityShape = true
                } else {
                    guard Set(fields) == Set(shape.fields.split(separator: " ").map(String.init)) else {
                        throw failed
                    }
                }
            }
            tables[name] = InspectionTable(declaration: declaration, fields: fields, primaryKey: orderedKey,
                                           currentShadowIdentityShape: currentShadowIdentityShape)
        }
    }

    private static func verifyCurrentEmptyShadowGymShape(_ handle: OpaquePointer,
                                                         declaration: String) throws {
        let failed = AuthorityBlocked(reason: "Interrupted history rebuild has an unverified schema")
        // The actual HistoryDatabase CREATE TABLE plus the four ordered
        // ALTER TABLE ADD COLUMN operations. Do not accept partial schemas,
        // different constraints, noncanonical keys or extra columns.
        let expected = """
            CREATE TABLE shadow_gym_set (
                source TEXT NOT NULL, start_unix INTEGER NOT NULL,
                exercise TEXT NOT NULL, payload BLOB NOT NULL,
                session_id TEXT NOT NULL DEFAULT '', set_id TEXT NOT NULL DEFAULT '',
                revision INTEGER NOT NULL DEFAULT 0, provenance TEXT NOT NULL DEFAULT '',
                PRIMARY KEY(source, start_unix, exercise)
            ) WITHOUT ROWID
            """
        func normalized(_ sql: String) -> String {
            sql.lowercased().filter { !$0.isWhitespace }
        }
        guard normalized(declaration) == normalized(expected) else { throw failed }

        let columns: [(name: String, type: String, defaultSQL: String?, key: Int32)] = [
            ("source", "TEXT", nil, 1), ("start_unix", "INTEGER", nil, 2),
            ("exercise", "TEXT", nil, 3), ("payload", "BLOB", nil, 0),
            ("session_id", "TEXT", "''", 0), ("set_id", "TEXT", "''", 0),
            ("revision", "INTEGER", "0", 0), ("provenance", "TEXT", "''", 0)
        ]
        var info: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA main.table_xinfo(shadow_gym_set)", -1, &info, nil) == SQLITE_OK,
              let info else { throw failed }
        do {
            defer { sqlite3_finalize(info) }
            for (offset, column) in columns.enumerated() {
                guard sqlite3_step(info) == SQLITE_ROW,
                      sqlite3_column_count(info) >= 7,
                      sqlite3_column_int(info, 0) == Int32(offset),
                      sqlite3_column_text(info, 1).map({ String(cString: $0) }) == column.name,
                      sqlite3_column_text(info, 2).map({ String(cString: $0).uppercased() }) == column.type,
                      sqlite3_column_int(info, 3) == 1,
                      sqlite3_column_int(info, 5) == column.key,
                      sqlite3_column_int(info, 6) == 0 else { throw failed }
                let defaultSQL: String?
                if sqlite3_column_type(info, 4) == SQLITE_NULL {
                    defaultSQL = nil
                } else {
                    guard let value = sqlite3_column_text(info, 4) else { throw failed }
                    defaultSQL = String(cString: value)
                }
                guard defaultSQL == column.defaultSQL else { throw failed }
            }
            guard sqlite3_step(info) == SQLITE_DONE else { throw failed }
        }
        // The current constructor also creates this one explicit identity
        // index. The WITHOUT ROWID primary key has already been proven.
        var index: OpaquePointer?
        let indexSQL = "SELECT name, sql FROM main.sqlite_master WHERE type = 'index' AND tbl_name = 'shadow_gym_set' AND sql IS NOT NULL"
        guard sqlite3_prepare_v2(handle, indexSQL, -1, &index, nil) == SQLITE_OK,
              let index else { throw failed }
        do {
            defer { sqlite3_finalize(index) }
            guard sqlite3_step(index) == SQLITE_ROW,
                  sqlite3_column_text(index, 0).map({ String(cString: $0) }) == "shadow_gym_set_identity_idx",
                  let sql = sqlite3_column_text(index, 1).map({ String(cString: $0) }),
                  normalized(sql) == normalized("CREATE INDEX shadow_gym_set_identity_idx ON shadow_gym_set(source, session_id, set_id)"),
                  sqlite3_step(index) == SQLITE_DONE else { throw failed }
        }
        guard try !queryHasRow(handle, "SELECT 1 FROM main.shadow_gym_set LIMIT 1") else {
            throw AuthorityBlocked(reason: "Interrupted history rebuild contains unverified shadow set identity evidence")
        }
    }

    private static func isRedundantStage(_ handle: OpaquePointer, occupied: [String: InspectionTable]) throws -> Bool {
        let originals = try inspectionTables(handle, schema: "retained")
        let resetFields: Set<String> = ["byte_offset", "committed_offset", "decoded_offset",
                                       "anchor_checked_revision_count", "v18_complete", "revision_complete"]
        for (name, table) in occupied {
            guard let original = originals[name], original.declaration == table.declaration,
                  original.fields == table.fields, original.primaryKey == table.primaryKey else { return false }
            // Match all stored values with the same SQLite storage class and
            // binary collation (including NULL). Exact primary-key equality
            // permits indexed lookup; no whole-archive rows are materialized.
            let predicates = table.fields.map { field -> String in
                let column = quoteIdentifier(field)
                let s = "s." + column
                let p = "p." + column
                let exact = "(typeof(\(s))=typeof(\(p)) AND \(s) COLLATE BINARY IS \(p) COLLATE BINARY)"
                if name == "capture_inventory" && resetFields.contains(field) {
                    let priorCheck = (field == "v18_complete" || field == "revision_complete")
                        ? "\(p) IN (0,1)" : "\(p)>=0"
                    return "(\(exact) OR (typeof(\(s))='integer' AND \(s)=0 AND typeof(\(p))='integer' AND \(priorCheck)))"
                }
                if name == "capture_inventory" && field == "status" {
                    return "(\(exact) OR (typeof(\(s))='text' AND \(s) COLLATE BINARY='pending' AND typeof(\(p))='text' AND \(p) COLLATE BINARY IN ('completed','completed_v18_only')))"
                }
                return exact
            }.joined(separator: " AND ")
            let tableName = quoteIdentifier(name)
            let sql = "SELECT 1 FROM main.\(tableName) AS s NOT INDEXED WHERE NOT EXISTS (SELECT 1 FROM retained.\(tableName) AS p WHERE \(predicates)) LIMIT 1"
            if try queryHasRow(handle, sql) { return false }
        }
        return true
    }

    private static func queryHasRow(_ handle: OpaquePointer, _ sql: String) throws -> Bool {
        let failed = AuthorityBlocked(reason: "Interrupted history rebuild rows cannot be verified")
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw failed }
        defer { sqlite3_finalize(statement) }
        let status = sqlite3_step(statement)
        if status == SQLITE_ROW { return true }
        guard status == SQLITE_DONE else { throw failed }
        return false
    }

    /// Checkpoints, counts and integrity-checks the rebuilt database.
    private static func seal(_ staged: URL) throws -> Int {
        let failed = HistoryCorruptionEvidence.Failure(message: "Replacement database failed verification")
        var count = 0
        do {
            var handle: OpaquePointer?
            let status = sqlite3_open_v2(staged.path, &handle, SQLITE_OPEN_READWRITE, nil)
            defer { if let handle { sqlite3_close(handle) } }
            guard status == SQLITE_OK, let handle else { throw failed }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM history_sample", -1, &statement, nil) == SQLITE_OK,
                  let statement else { throw failed }
            let step = sqlite3_step(statement)
            count = Int(sqlite3_column_int64(statement, 0))
            sqlite3_finalize(statement)
            guard step == SQLITE_ROW,
                  sqlite3_wal_checkpoint_v2(handle, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK
            else { throw failed }
            // Reset staged header out of WAL before atomic rename so read-only
            // validators never fail looking for unpromoted sidecars; HistoryDatabase
            // re-enables WAL on next open.
            var modeStmt: OpaquePointer?
            if sqlite3_prepare_v2(handle, "PRAGMA journal_mode=DELETE;", -1, &modeStmt, nil) == SQLITE_OK,
               let modeStmt {
                _ = sqlite3_step(modeStmt)
                sqlite3_finalize(modeStmt)
            }
        }
        let log = URL(fileURLWithPath: staged.path + "-wal")
        if FileManager.default.fileExists(atPath: log.path) {
            guard try HistoryCorruptionEvidence.size(of: log) == 0 else { throw failed }
        }
        guard HistoryDatabase.quickCheckIntegrity(at: staged).ok else { throw failed }
        try HistoryCorruptionEvidence.synchronize(staged)
        return count
    }

    /// Verify without reopening the candidate writable or resealing it after
    /// its digest was recorded. This works on both sides of the atomic rename.
    private static func verifyPromotion(at url: URL, marker: Marker) throws {
        let failed = AuthorityBlocked(reason: "History recovery cannot verify the sealed promotion database")
        try HistoryCorruptionEvidence.requireSealedDatabaseFiles(at: url)
        if let seal = marker.authoritySeal {
            guard seal.policyVersion == 1, seal.evidence == marker.evidence, seal.rows == marker.rows,
                  seal.databaseSHA256.count == 64,
                  seal.databaseSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { throw failed }
        } else if !marker.evidence.isEmpty {
            throw AuthorityBlocked(reason: "An older recovery stage has no verified authority seal")
        }

        do {
            let escaped = url.path
                .replacingOccurrences(of: "%", with: "%25")
                .replacingOccurrences(of: "?", with: "%3F")
                .replacingOccurrences(of: "#", with: "%23")
            var handle: OpaquePointer?
            // Immutable read-only: even WAL-header legacy V18-only databases
            // with no nonempty WAL can be inspected without sidecar creation.
            let status = sqlite3_open_v2("file:\(escaped)?immutable=1", &handle,
                                         SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
            defer { if let handle { sqlite3_close(handle) } }
            guard status == SQLITE_OK, let handle else { throw failed }

            let integrity = "PRAGMA quick_check(1)"
            var check: OpaquePointer?
            guard sqlite3_prepare_v2(handle, integrity, -1, &check, nil) == SQLITE_OK,
                  let check else { throw failed }
            defer { sqlite3_finalize(check) }
            guard sqlite3_step(check) == SQLITE_ROW,
                  sqlite3_column_text(check, 0).map({ String(cString: $0) }) == "ok",
                  sqlite3_step(check) == SQLITE_DONE else { throw failed }

            var count: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM history_sample", -1, &count, nil) == SQLITE_OK,
                  let count else { throw failed }
            defer { sqlite3_finalize(count) }
            guard sqlite3_step(count) == SQLITE_ROW,
                  sqlite3_column_int64(count, 0) == Int64(marker.rows),
                  sqlite3_step(count) == SQLITE_DONE else { throw failed }

            if marker.authoritySeal == nil {
                try verifyLegacyRawOnly(handle)
            }
        }

        // Hash the actual file that will be renamed (or has already been
        // renamed), after the non-mutating database inspection.
        if let seal = marker.authoritySeal {
            guard try HistoryCorruptionEvidence.sealedDatabaseSHA256(at: url) == seal.databaseSHA256 else { throw failed }
        } else {
            try HistoryCorruptionEvidence.requireSealedDatabaseFiles(at: url)
        }
    }

    /// A predecessor marker without a policy seal may certify only the
    /// known raw V18 table, never token/derived/source metadata. Require all
    /// other known tables empty and reject unexpected schema objects, rather
    /// than assuming that an incomplete list of authority tables is exhaustive.
    private static func verifyLegacyRawOnly(_ handle: OpaquePointer) throws {
        let failed = AuthorityBlocked(reason: "An older recovery stage contains unverified data or source authority")

        var catalog: OpaquePointer?
        let sql = "SELECT type, name, sql FROM sqlite_master WHERE type IN ('table','view','trigger') AND name NOT GLOB 'sqlite_*'"
        guard sqlite3_prepare_v2(handle, sql, -1, &catalog, nil) == SQLITE_OK,
              let catalog else { throw failed }
        defer { sqlite3_finalize(catalog) }
        var seenRaw = false
        while true {
            let result = sqlite3_step(catalog)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW,
                  sqlite3_column_text(catalog, 0).map({ String(cString: $0) }) == "table",
                  let name = sqlite3_column_text(catalog, 1).map({ String(cString: $0) }),
                  knownTables.contains(name) else { throw failed }
            let fields = try columns(handle, in: name)
            guard !fields.isEmpty else { throw failed }
            if name == "history_sample" {
                // The predecessor's actual raw table declaration. A table
                // with matching names but non-unique unix, different types,
                // CHECKs or extra constraints is not a usable canonical archive.
                guard fields == ["unix", "payload"],
                      let declaration = sqlite3_column_text(catalog, 2).map({ String(cString: $0) }),
                      declaration.lowercased().filter({ !$0.isWhitespace })
                          == "createtablehistory_sample(unixintegerprimarykey,payloadblobnotnull)"
                else { throw failed }
                try verifyLegacyRawSchema(handle)
                seenRaw = true
            } else {
                guard try !hasRows(handle, table: name, columns: fields) else { throw failed }
            }
        }
        guard seenRaw else { throw failed }
    }

    private static func verifyLegacyRawSchema(_ handle: OpaquePointer) throws {
        let failed = AuthorityBlocked(reason: "An older recovery stage does not contain a verified raw-only V18 schema")
        // Verify the actual canonical primary key and non-null BLOB declaration.
        // No existing extra index may impose a different uniqueness constraint
        // on later ON CONFLICT(unix) writes.
        var info: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA table_info(history_sample)", -1, &info, nil) == SQLITE_OK,
              let info else { throw failed }
        defer { sqlite3_finalize(info) }
        for (cid, name, type, required, pk) in [(0, "unix", "INTEGER", 0, 1), (1, "payload", "BLOB", 1, 0)] {
            guard sqlite3_step(info) == SQLITE_ROW, sqlite3_column_int(info, 0) == Int32(cid),
                  sqlite3_column_text(info, 1).map({ String(cString: $0) }) == name,
                  sqlite3_column_text(info, 2).map({ String(cString: $0).uppercased() }) == type,
                  sqlite3_column_int(info, 3) == Int32(required), sqlite3_column_type(info, 4) == SQLITE_NULL,
                  sqlite3_column_int(info, 5) == Int32(pk) else { throw failed }
        }
        guard sqlite3_step(info) == SQLITE_DONE else { throw failed }

        var indexes: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA index_list(history_sample)", -1, &indexes, nil) == SQLITE_OK,
              let indexes else { throw failed }
        defer { sqlite3_finalize(indexes) }
        guard sqlite3_step(indexes) == SQLITE_DONE else { throw failed }

        // SQLite is dynamically typed: the declared BLOB affinity alone
        // does not prove every stored raw value is actually a BLOB.
        var check: OpaquePointer?
        let sql = "SELECT 1 FROM history_sample WHERE typeof(unix) <> 'integer' OR typeof(payload) <> 'blob' LIMIT 1"
        guard sqlite3_prepare_v2(handle, sql, -1, &check, nil) == SQLITE_OK,
              let check else { throw failed }
        defer { sqlite3_finalize(check) }
        guard sqlite3_step(check) == SQLITE_DONE else { throw failed }
    }

    /// Reads a disposable copy, so the preserved evidence is never written.
    /// Damage in the source is counted; failure to write the target throws.
    private static func salvageRows(from evidence: URL, databaseName: String, work: URL,
                                    into target: HistoryDatabase, result: inout Salvage) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: evidence.path) else {
            throw AuthorityBlocked(reason: "History recovery is missing required preserved database evidence")
        }
        try removeDatabaseFiles(work)
        defer { try? removeDatabaseFiles(work) }
        try files.copyItem(at: evidence, to: work)
        if files.fileExists(atPath: evidence.path + "-wal") {
            try files.copyItem(atPath: evidence.path + "-wal", toPath: work.path + "-wal")
        }
        // Validate the bytes of the actual working pair, before SQLite can
        // apply/checkpoint it. A missing previously named WAL is not an
        // originally WAL-free database, and a missing older member is not
        // evidence that its conflicts never existed.
        try HistoryCorruptionEvidence.verifyPreservedPair(at: work, evidenceName: evidence.lastPathComponent, databaseName: databaseName)
        // A verified destroyed file shorter than even the SQLite header,
        // with no nonempty WAL, cannot contain readable database authority.
        // Preserve it and report the existing incomplete raw-capture fallback.
        let workWAL = URL(fileURLWithPath: work.path + "-wal")
        if try HistoryCorruptionEvidence.size(of: work) < 100 {
            let walBytes = files.fileExists(atPath: workWAL.path) ? try HistoryCorruptionEvidence.size(of: workWAL) : 0
            if walBytes == 0 {
                result.unreadableSources += 1
                return
            }
        }

        var handle: OpaquePointer?
        let status = sqlite3_open_v2(work.path, &handle, SQLITE_OPEN_READWRITE, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard status == SQLITE_OK, let handle else {
            // An open failure of a required database is not an empty conflict
            // ledger or proof that any other preserved primary is trustworthy.
            throw AuthorityBlocked(reason: "History recovery cannot open required preserved database evidence")
        }
        let decoder = JSONDecoder()

        // Validate the entire optional step receipt table before admitting
        // any original source proof. No old global V18 attribution is allowed.
        let stepColumns = try columns(handle, in: "durable_step_observation_v1")
        let hasStepReceipts = try hasRows(handle, table: "durable_step_observation_v1", columns: stepColumns)
        let stepError = AuthorityBlocked(reason: "History recovery cannot verify all original step receipt evidence")
        // A view or unsupported raw table is not an absent predecessor table.
        // It cannot prove a stored receipt, or absence of competing raw data
        // in another original. Keep the ordinary incomplete raw fallback
        // only when no positive receipt authority depends on that source.
        let rawFields: Set<String>
        var rawSourceUnverified = false
        do {
            rawFields = try columns(handle, in: "history_sample")
        } catch {
            if hasStepReceipts { throw stepError }
            rawSourceUnverified = true
            target.noteRecoveryRawUnverified()
            rawFields = []
        }
        let requiredRawFields: Set<String> = ["unix", "payload"]
        if !rawFields.isEmpty && !requiredRawFields.isSubset(of: rawFields) {
            rawSourceUnverified = true
            target.noteRecoveryRawUnverified()
        }
        if hasStepReceipts && !requiredRawFields.isSubset(of: rawFields) { throw stepError }
        let stepSelect = """
            SELECT e.unix, e.device_identifier, e.state, e.counter, e.selector, h.payload, h.unix
            FROM durable_step_observation_v1 AS e
            LEFT JOIN history_sample AS h ON h.unix = e.unix
            """
        var stepLookup: OpaquePointer?
        var validatedStepReceiptCount = 0
        var encounteredStepReceiptCount = 0
        defer { if let stepLookup { sqlite3_finalize(stepLookup) } }
        if !stepColumns.isEmpty {
            try target.verifyRecoveryStepSchema(in: handle)
        }
        if hasStepReceipts {
            var read: OpaquePointer?
            guard sqlite3_prepare_v2(handle, stepSelect + " ORDER BY e.unix", -1, &read, nil) == SQLITE_OK,
                  let read else { throw stepError }
            do {
                defer { sqlite3_finalize(read) }
                var previousUnix: Int?
                while true {
                    let status = sqlite3_step(read)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw stepError }
                    let verified = try target.verifyRecoveryStepReceiptRow(read)
                    let unix = verified.observation.unix
                    guard previousUnix.map({ $0 < unix }) ?? true else { throw stepError }
                    previousUnix = unix
                    validatedStepReceiptCount += 1
                }
            }
            guard validatedStepReceiptCount > 0,
                  sqlite3_prepare_v2(handle, stepSelect + " WHERE e.unix = ?", -1, &stepLookup, nil) == SQLITE_OK,
                  stepLookup != nil else { throw stepError }
        }

        var samples: [(sample: V18Sample, payload: Data, receipt: DurableStepObservation?)] = []
        let samplesRead = try scan(handle, table: "history_sample", columns: "unix, payload",
                                   ascending: "unix", descending: "unix DESC") { statement in
            guard let data = blob(statement, 1),
                  let sample = autoreleasepool(invoking: { try? decoder.decode(V18Sample.self, from: data) })
            else {
                target.noteRecoveryRawUnverified()
                result.unreadableRows += 1
                return
            }
            let rawIdentityMatches = sqlite3_column_type(statement, 0) == SQLITE_INTEGER
                && sqlite3_column_type(statement, 1) == SQLITE_BLOB
                && sqlite3_column_int64(statement, 0) == Int64(sample.unix)
            if !rawIdentityMatches {
                rawSourceUnverified = true
                target.noteRecoveryRawUnverified()
            }
            var receipt: DurableStepObservation?
            if let stepLookup, rawIdentityMatches {
                sqlite3_reset(stepLookup); sqlite3_clear_bindings(stepLookup)
                guard sqlite3_bind_int64(stepLookup, 1, Int64(sample.unix)) == SQLITE_OK else { throw stepError }
                switch sqlite3_step(stepLookup) {
                case SQLITE_DONE: break
                case SQLITE_ROW:
                    let verified = try target.verifyRecoveryStepReceiptRow(stepLookup)
                    guard verified.payload == data, sqlite3_step(stepLookup) == SQLITE_DONE else { throw stepError }
                    receipt = verified.observation
                    encounteredStepReceiptCount += 1
                default: throw stepError
                }
            }
            samples.append((sample, data, receipt))
            if samples.count >= batchSize {
                result.samples += try target.commitRecoveredStepSamples(samples)
                samples.removeAll(keepingCapacity: true)
            }
        }
        if !samples.isEmpty { result.samples += try target.commitRecoveredStepSamples(samples) }
        // A complete receipt preflight is not a complete raw replay. A
        // skipped receipt or duplicated visit during damaged-page retry must
        // hold, not silently certify only a subset of original observations.
        guard encounteredStepReceiptCount == validatedStepReceiptCount else { throw stepError }
        if !samplesRead {
            target.noteRecoveryRawUnverified()
            // A partial original raw scan cannot prove that every verified
            // receipt-linked raw record was carried over into the rebuild.
            if hasStepReceipts { throw stepError }
        }

        var beats: [LiveRRRecord] = []
        let beatsRead = try scan(handle, table: "live_rr_record", columns: "payload",
                                 ascending: "rowid", descending: "rowid DESC") { statement in
            guard let data = blob(statement, 0),
                  let record = try? decoder.decode(LiveRRRecord.self, from: data) else {
                result.unreadableRows += 1
                return
            }
            beats.append(record)
            if beats.count >= batchSize {
                result.liveRR += try target.commitLiveRR(beats)
                beats.removeAll(keepingCapacity: true)
            }
        }
        if !beats.isEmpty { result.liveRR += try target.commitLiveRR(beats) }

        // Unlike raw V18 salvage, partial revision authority can make an
        // ambiguous/inferred observation become a positive source anchor. Do
        // not promote if a nonempty old schema or damaged ledger cannot prove
        // the exact labels/conflicts. The original + verified pair and building
        // marker remain, with an explicit error; an empty legacy archive still
        // permits ordinary V18 salvage.
        let authorityError = AuthorityBlocked(reason: "Revision provenance could not be verified during history recovery")
        let revisionColumns = try columns(handle, in: "revision_evidence")
        let conflictColumns = try columns(handle, in: "revision_evidence_conflict")
        let hasRevisionRows = try hasRows(handle, table: "revision_evidence", columns: revisionColumns)
        let revisionRequired: Set<String> = ["source", "revision", "epoch", "subsec", "sequence", "payload", "provenance"]
        let conflictRequired: Set<String> = ["source", "revision", "epoch", "subsec", "sequence", "conflicting_payload",
                                             "packet_type", "first_payload_sha256", "conflicting_payload_sha256", "detected_unix"]
        if hasRevisionRows && (!revisionRequired.isSubset(of: revisionColumns) || !conflictRequired.isSubset(of: conflictColumns)) {
            throw authorityError
        }
        if !conflictColumns.isEmpty {
            guard conflictRequired.isSubset(of: conflictColumns) else { throw authorityError }
            let conflictsRead = try scan(handle, table: "revision_evidence_conflict",
                columns: "source, revision, epoch, subsec, sequence, conflicting_payload, packet_type, first_payload_sha256, conflicting_payload_sha256, detected_unix",
                ascending: "source, revision, epoch", descending: "source DESC, revision DESC, epoch DESC") { statement in
                try target.salvageRevisionConflictRow(statement)
            }
            guard conflictsRead else { throw authorityError }
        }

        if hasRevisionRows {
            var source = ""
            var provenance = ""
            var frames: [[UInt8]] = []
            func flushFrames() throws {
                guard !frames.isEmpty else { return }
                let outcome = try target.commitRevisionEvidenceBatchedAudited(
                    source: source, frames: frames, filterInvalid: true, provenance: provenance)
                // Rows were structurally and provenance validated above. If the
                // destination could not retain them, do not promote partial trust.
                guard outcome.rejectedRecords == 0 else { throw authorityError }
                result.revisionFrames += outcome.totalInserted
                frames.removeAll(keepingCapacity: true)
            }
            let framesRead = try scan(handle, table: "revision_evidence",
                columns: "source, revision, epoch, subsec, sequence, payload, provenance",
                ascending: "source, revision, epoch", descending: "source DESC, revision DESC, epoch DESC") { statement in
                guard let row = try target.verifiedSalvageRevisionRow(statement) else { throw authorityError }
                if row.source != source || row.provenance != provenance || frames.count >= 256 {
                    try flushFrames()
                    source = row.source
                    provenance = row.provenance
                }
                frames.append(row.frame)
            }
            guard framesRead else { throw authorityError }
            try flushFrames()
        }

        let inventoryColumns = try columns(handle, in: "capture_inventory")
        if try hasRows(handle, table: "capture_inventory", columns: inventoryColumns) {
            // Legacy schemas had no prefix/retained/decoded fields. Preserve
            // genuine prefixless registrations as such. If only one prefix
            // column exists, read its real value: malformed half-pairs cannot
            // be flattened into a legacy no-proof record.
            let common = ["filename", "source", "source_confidence", "file_size", "modified_unix", "byte_offset",
                          "v18_complete", "revision_complete", "status", "attempted_records", "valid_records",
                          "newly_inserted_records", "exact_duplicates", "cross_transport_duplicates",
                          "conflicting_payloads", "rejected_records", "failed_transactions", "unattributed_records",
                          "durably_persisted_records", "last_error", "updated_unix"]
            guard Set(common).isSubset(of: inventoryColumns) else { throw authorityError }
            let optional: [(String, String)] = [
                ("retained_bytes", "file_size"), ("prefix_bytes", "0"), ("prefix_sha256", "NULL"),
                ("decoded_offset", "byte_offset"), ("committed_offset", "byte_offset"),
                ("anchor_checked_revision_count", "0")
            ]
            let selected = common + optional.map { inventoryColumns.contains($0.0) ? $0.0 : $0.1 }
            let inventoryRead = try scan(handle, table: "capture_inventory",
                columns: selected.joined(separator: ", "),
                ascending: "filename", descending: "filename DESC") { statement in
                try target.salvageCaptureInventoryRow(statement)
            }
            guard inventoryRead else { throw authorityError }
        }
        // A permissive raw-only fallback must not report complete salvage
        // simply because an unsupported view looked like an absent table.
        if !(samplesRead && beatsRead) || rawSourceUnverified { result.unreadableSources += 1 }
    }

    /// Fixed internal table names only. A metadata read error is not absence.
    private static func columns(_ handle: OpaquePointer, in table: String) throws -> Set<String> {
        let failed = AuthorityBlocked(reason: "History recovery cannot read the source schema")
        // PRAGMA table_info also describes views, while scan deliberately
        // reads real tables only. Treating a present view as absent would
        // silently discard its conflict witnesses and elevate its primaries.
        do {
            var lookup: OpaquePointer?
            let catalog = "SELECT type, name, sql FROM sqlite_master WHERE name = '\(table)' COLLATE NOCASE AND type IN ('table','view')"
            guard sqlite3_prepare_v2(handle, catalog, -1, &lookup, nil) == SQLITE_OK,
                  let lookup else { throw failed }
            defer { sqlite3_finalize(lookup) }
            let status = sqlite3_step(lookup)
            if status == SQLITE_DONE { return [] }
            guard status == SQLITE_ROW,
                  sqlite3_column_text(lookup, 0).map({ String(cString: $0) }) == "table",
                  sqlite3_column_text(lookup, 1).map({ String(cString: $0) }) == table,
                  let sql = sqlite3_column_text(lookup, 2).map({ String(cString: $0) }),
                  !sql.uppercased().contains("VIRTUAL TABLE"),
                  sqlite3_step(lookup) == SQLITE_DONE else { throw failed }
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK,
              let statement else { throw failed }
        defer { sqlite3_finalize(statement) }
        var result: Set<String> = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return result }
            guard status == SQLITE_ROW, let name = sqlite3_column_text(statement, 1) else { throw failed }
            result.insert(String(cString: name))
        }
    }

    private static func hasRows(_ handle: OpaquePointer, table: String, columns: Set<String>) throws -> Bool {
        guard !columns.isEmpty else { return false }
        let failed = AuthorityBlocked(reason: "History recovery cannot read the source evidence table")
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT 1 FROM \(table) LIMIT 1", -1, &statement, nil) == SQLITE_OK,
              let statement else { throw failed }
        defer { sqlite3_finalize(statement) }
        let status = sqlite3_step(statement)
        if status == SQLITE_ROW { return true }
        guard status == SQLITE_DONE else { throw failed }
        return false
    }

    /// Reads until the end or the first damaged page, then from the other end
    /// to reach rows beyond the damage. Returns true only for a complete read.
    private static func scan(_ handle: OpaquePointer, table: String, columns: String,
                             ascending: String, descending: String,
                             row: (OpaquePointer) throws -> Void) throws -> Bool {
        var lookup: OpaquePointer?
        let query = "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = '\(table)'"
        guard sqlite3_prepare_v2(handle, query, -1, &lookup, nil) == SQLITE_OK, let lookup else { return false }
        let found = sqlite3_step(lookup)
        let count = sqlite3_column_int(lookup, 0)
        sqlite3_finalize(lookup)
        guard found == SQLITE_ROW else { return false }
        if count == 0 { return true }

        for order in [ascending, descending] {
            var statement: OpaquePointer?
            let select = "SELECT \(columns) FROM \(table) NOT INDEXED ORDER BY \(order)"
            guard sqlite3_prepare_v2(handle, select, -1, &statement, nil) == SQLITE_OK,
                  let statement else { return false }
            defer { sqlite3_finalize(statement) }
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                try row(statement)
                status = sqlite3_step(statement)
            }
            if status == SQLITE_DONE { return true }
        }
        return false
    }

    private static func blob(_ statement: OpaquePointer, _ column: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(statement, column) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
}

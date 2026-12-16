import Darwin
import Foundation
import SQLite3

/// Rebuilds a corrupt history database without discarding the original.
///
/// A marker records the phase, so termination at any point resumes: `building`
/// rebuilds from the preserved evidence, `promoting` finishes the atomic rename.
/// Salvaged rows go through the normal insert paths, so they never replace a
/// better record. Readable, verified capture ownership is salvaged; other
/// capture metadata is rebuilt by replay in `additionalRecovery`.
enum HistoryCorruptionRecovery {
    struct Pending: LocalizedError {
        var errorDescription: String? { "History database recovery was interrupted and must finish first" }
    }

    struct Salvage: Codable, Equatable {
        var samples = 0
        var liveRR = 0
        var revisionFrames = 0
        var unreadableRows = 0
        var unreadableSources = 0
        var complete: Bool { unreadableRows == 0 && unreadableSources == 0 }
    }

    private struct Marker: Codable {
        enum Phase: String, Codable { case building, promoting }
        var phase: Phase
        var evidence: [String]
        var salvage: Salvage
        var rows: Int
    }

    private static let batchSize = 1024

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
            try removeDatabaseFiles(staged)
            var salvage = Salvage()
            do {
                do {
                    let rebuilt = try HistoryDatabase(url: staged)
                    for name in marker.evidence {
                        try salvageRows(from: directory.appendingPathComponent(name), work: work,
                                        into: rebuilt, result: &salvage)
                    }
                    try additionalRecovery(rebuilt)
                }
                marker.rows = try seal(staged)
            } catch {
                // The original is untouched and the marker stays for a retry.
                try? removeDatabaseFiles(staged)
                throw error
            }
            marker.salvage = salvage
            marker.phase = .promoting
            try write(marker, to: markerFile)
        }

        // Revalidate before destructive sidecar removal; a missing staged file
        // alone does not prove that promotion completed.
        if files.fileExists(atPath: staged.path) {
            guard try seal(staged) == marker.rows else {
                throw HistoryCorruptionEvidence.Failure(message: "Staged recovery row count changed")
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
        } else {
            guard files.fileExists(atPath: databaseURL.path),
                  HistoryDatabase.quickCheckIntegrity(at: databaseURL).ok else {
                throw HistoryCorruptionEvidence.Failure(message: "Recovery promotion cannot be verified; evidence retained")
            }
            let promoted = try HistoryDatabase(url: databaseURL, readOnly: true)
            guard try promoted.historySampleCount() == marker.rows else {
                throw HistoryCorruptionEvidence.Failure(message: "Promoted recovery row count does not match marker")
            }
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

    /// Reads a disposable copy, so the preserved evidence is never written.
    /// Damage in the source is counted; failure to write the target throws.
    private static func salvageRows(from evidence: URL, work: URL, into target: HistoryDatabase,
                                    result: inout Salvage) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: evidence.path) else {
            result.unreadableSources += 1
            return
        }
        try removeDatabaseFiles(work)
        defer { try? removeDatabaseFiles(work) }
        try files.copyItem(at: evidence, to: work)
        if files.fileExists(atPath: evidence.path + "-wal") {
            try files.copyItem(atPath: evidence.path + "-wal", toPath: work.path + "-wal")
        }
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(work.path, &handle, SQLITE_OPEN_READWRITE, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard status == SQLITE_OK, let handle else {
            result.unreadableSources += 1
            return
        }
        let decoder = JSONDecoder()

        var samples: [V18Sample] = []
        let samplesRead = try scan(handle, table: "history_sample", columns: "payload",
                                   ascending: "unix", descending: "unix DESC") { statement in
            guard let data = blob(statement, 0),
                  let sample = autoreleasepool(invoking: { try? decoder.decode(V18Sample.self, from: data) })
            else {
                result.unreadableRows += 1
                return
            }
            samples.append(sample)
            if samples.count >= batchSize {
                result.samples += try target.commit(samples)
                samples.removeAll(keepingCapacity: true)
            }
        }
        if !samples.isEmpty { result.samples += try target.commit(samples) }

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

        var source = ""
        var frames: [[UInt8]] = []
        func flushFrames() throws {
            guard !frames.isEmpty, !source.isEmpty else { return }
            let outcome = try target.commitRevisionEvidenceBatchedAudited(
                source: source, frames: frames, filterInvalid: true)
            result.revisionFrames += outcome.totalInserted
            result.unreadableRows += outcome.rejectedRecords
            frames.removeAll(keepingCapacity: true)
        }
        let framesRead = try scan(handle, table: "revision_evidence", columns: "source, payload",
                                  ascending: "source, revision, epoch",
                                  descending: "source DESC, revision DESC, epoch DESC") { statement in
            guard let text = sqlite3_column_text(statement, 0), let data = blob(statement, 1) else {
                result.unreadableRows += 1
                return
            }
            let next = String(cString: text)
            if next != source || frames.count >= 256 {
                try flushFrames()
                source = next
            }
            frames.append([UInt8](data))
        }
        try flushFrames()

        let trustedConfidences: Set<String> = [
            "explicit_runtime",
            "verified_registry",
            "owner_confirmed_same_band",
            "verified_payload_anchor"
        ]
        let inventoryRead = try scan(handle, table: "capture_inventory",
                                     columns: "filename, source, source_confidence",
                                     ascending: "filename", descending: "filename DESC") { statement in
            guard let fnPtr = sqlite3_column_text(statement, 0),
                  let srcPtr = sqlite3_column_text(statement, 1),
                  let confPtr = sqlite3_column_text(statement, 2) else {
                return
            }
            let filename = String(cString: fnPtr)
            let captureSource = String(cString: srcPtr)
            let confidence = String(cString: confPtr)
            guard HistoryDatabase.isValidCaptureFilename(filename),
                  HistoryDatabase.isValidCaptureSource(captureSource),
                  trustedConfidences.contains(confidence) else {
                return
            }
            do {
                try target.registerCaptureSource(filename: filename, source: captureSource, confidence: confidence)
            } catch {
                result.unreadableRows += 1
            }
        }

        if !(samplesRead && beatsRead && framesRead && inventoryRead) { result.unreadableSources += 1 }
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

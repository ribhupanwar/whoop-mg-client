import Foundation
import SQLite3

/// Canonical derived metrics in a small independent SQLite store. Keep raw
/// history separate: a history repair must never erase a settled sleep snapshot.
/// The legacy JSON keys remain the backup interchange format.
enum BandMetricsStorage {
    static let filename = "strap-band-metrics-v1.sqlite"
    static let daysKey = "strap.days.v1"
    static let summaryKey = "strap.capture.summary.v1"
    static let analysisKey = "strap.sleep.analysis.v1"
    static let estimateKey = "strap.band.metrics.estimated_sleep_performance.v1"
    static let legacySnapshotKey = "strap.band.metrics.snapshot.v1"
    static let keys: Set<String> = [daysKey, summaryKey, analysisKey, estimateKey]
    static let legacyKeys = keys.union([legacySnapshotKey])
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func failure(_ db: OpaquePointer?) -> PersistenceDiagnostics.Failure {
        .init(message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot open metrics storage")
    }

    private static func open(support: URL, readOnly: Bool) throws -> OpaquePointer {
        if !readOnly { try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true) }
        var db: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(support.appendingPathComponent(filename).path, &db, flags | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let db else {
            let error = failure(db); sqlite3_close(db); throw error
        }
        sqlite3_busy_timeout(db, 5000)
        return db
    }

    private static func execute(_ sql: String, _ db: OpaquePointer) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure(db) }
    }

    private static func prepare(_ sql: String, _ db: OpaquePointer) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure(db) }
        return statement
    }

    private static func hasSnapshotTable(_ db: OpaquePointer) throws -> Bool {
        let statement = try prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='snapshot'", db)
        defer { sqlite3_finalize(statement) }
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw failure(db)
        }
    }

    private static func value(_ key: String, database: OpaquePointer) throws -> Data? {
        let statement = try prepare("SELECT payload FROM snapshot WHERE key = ?", database)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK else { throw failure(database) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else { throw failure(database) }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
    }

    /// One consistent read transaction during backup; no JSON re-encoding.
    static func rawPreferences(support: URL) throws -> [String: Data]? {
        guard FileManager.default.fileExists(atPath: support.appendingPathComponent(filename).path) else { return nil }
        let db = try open(support: support, readOnly: true)
        defer { sqlite3_close(db) }
        try execute("BEGIN", db)
        defer { try? execute("ROLLBACK", db) }
        // An interrupted first save can leave an empty SQLite file with no
        // table. Its legacy defaults are still authoritative; never invent rows.
        guard try hasSnapshotTable(db), let days = try value(daysKey, database: db) else { return nil }
        var values = [daysKey: days]
        for key in keys where key != daysKey {
            if let data = try value(key, database: db) { values[key] = data }
        }
        return values
    }

    /// Committed metric payloads inside one read transaction, read through
    /// SQLite incremental blob I/O in bounded pieces. Backup uses this instead of
    /// `rawPreferences` so no payload (up to several MB each) is materialized
    /// whole, and all keys still come from the same consistent snapshot.
    final class RawPreferenceSnapshot {
        private let db: OpaquePointer
        private let rowids: [String: Int64]
        private let sizes: [String: Int]
        fileprivate init(db: OpaquePointer, rowids: [String: Int64], sizes: [String: Int]) {
            self.db = db; self.rowids = rowids; self.sizes = sizes
        }
        var keys: [String] { rowids.keys.sorted() }
        func byteCount(of key: String) -> Int? { sizes[key] }

        func forEachChunk(of key: String, chunkSize: Int = 256 * 1024, _ body: (Data) throws -> Void) throws {
            guard let rowid = rowids[key], let total = sizes[key], total > 0 else { return }
            var blob: OpaquePointer?
            guard sqlite3_blob_open(db, "main", "snapshot", "payload", rowid, 0, &blob) == SQLITE_OK, let blob else {
                throw BandMetricsStorage.failure(db)
            }
            defer { sqlite3_blob_close(blob) }
            var buffer = [UInt8](repeating: 0, count: min(max(chunkSize, 1), total))
            var offset = 0
            while offset < total {
                let count = min(buffer.count, total - offset)
                guard sqlite3_blob_read(blob, &buffer, Int32(count), Int32(offset)) == SQLITE_OK else {
                    throw BandMetricsStorage.failure(db)
                }
                // Foundation's base64 encoder creates autoreleased temporary
                // objects.  Draining them for every bounded SQLite read keeps a
                // large payload from accumulating until the outer key-level
                // autorelease pool is released.
                try autoreleasepool { try body(Data(buffer[0..<count])) }
                offset += count
            }
        }

        /// Only for payloads already known to be small (inventory below its limit).
        func data(of key: String) throws -> Data {
            var output = Data()
            output.reserveCapacity(sizes[key] ?? 0)
            try forEachChunk(of: key) { output.append($0) }
            return output
        }
    }

    /// Same visibility rule as `rawPreferences`: nil when the store, its table or
    /// the days payload is absent, so the legacy defaults stay authoritative.
    static func withRawPreferenceSnapshot<R>(support: URL, _ body: (RawPreferenceSnapshot?) throws -> R) throws -> R {
        guard FileManager.default.fileExists(atPath: support.appendingPathComponent(filename).path) else { return try body(nil) }
        let db = try open(support: support, readOnly: true)
        defer { sqlite3_close(db) }
        // System SQLite on macOS/iOS may map most of a large blob even when it
        // is consumed through sqlite3_blob_read. That makes process footprint
        // scale with the payload despite bounded Swift buffers. Backups are a
        // sequential, read-only workload, so disable mmap and cap the pager to
        // 1 MiB before pinning the snapshot transaction.
        try execute("PRAGMA query_only=ON; PRAGMA mmap_size=0; PRAGMA cache_size=-1024", db)
        try execute("BEGIN", db)
        defer { try? execute("ROLLBACK", db) }
        guard try hasSnapshotTable(db) else { return try body(nil) }
        var rowids: [String: Int64] = [:]
        var sizes: [String: Int] = [:]
        let statement = try prepare("SELECT key, rowid, length(payload) FROM snapshot", db)
        defer { sqlite3_finalize(statement) }
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw failure(db) }
            guard let text = sqlite3_column_text(statement, 0) else { continue }
            let key = String(cString: text)
            guard keys.contains(key) else { continue }
            rowids[key] = sqlite3_column_int64(statement, 1)
            sizes[key] = Int(sqlite3_column_int64(statement, 2))
        }
        guard rowids[daysKey] != nil else { return try body(nil) }
        return try body(RawPreferenceSnapshot(db: db, rowids: rowids, sizes: sizes))
    }

    static func load(support: URL) throws -> SavedBandMetrics? {
        guard let values = try rawPreferences(support: support), let days = values[daysKey] else { return nil }
        let decoder = JSONDecoder()
        return try autoreleasepool {
            SavedBandMetrics(
                days: try decoder.decode([DayMetrics].self, from: days),
                summary: try values[summaryKey].map { try decoder.decode(CaptureSummary.self, from: $0) },
                sleepAnalysis: try values[analysisKey].map { try decoder.decode(SleepAnalysis.self, from: $0) },
                estimatedSleepPerformance: try values[estimateKey].map { try decoder.decode(Double.self, from: $0) })
        }
    }

    static func savedSummary(support: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: support.appendingPathComponent(filename).path) else { return nil }
        let db = try open(support: support, readOnly: true)
        defer { sqlite3_close(db) }
        guard try hasSnapshotTable(db) else { return nil }
        return try value(summaryKey, database: db)
    }

    static func save(_ snapshot: SavedBandMetrics, support: URL,
                     defaults: UserDefaults = .standard, removeLegacy: Bool = true) throws {
        let db = try open(support: support, readOnly: false)
        defer { sqlite3_close(db) }
        try execute("PRAGMA synchronous=FULL", db)
        try execute("BEGIN IMMEDIATE", db)
        let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
        do {
            try execute("CREATE TABLE IF NOT EXISTS snapshot (key TEXT PRIMARY KEY, payload BLOB NOT NULL)", db)
            let encoder = JSONEncoder()
            // Stable JSON avoids rewriting identical snapshots and creating
            // redundant recovery-vault copies solely from key ordering.
            encoder.outputFormatting = [.sortedKeys]
            func saveValue<T: Encodable>(_ value: T?, key: String) throws {
                try autoreleasepool {
                    let data = try value.map { try encoder.encode($0) }
                    let previous = try BandMetricsStorage.value(key, database: db)
                    guard previous != data else { return }
                    if let previous { try SleepRecoveryVault.preserve(previous, key: key, directory: vault, compress: true) }
                    if let data {
                        let statement = try prepare("INSERT INTO snapshot(key,payload) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET payload=excluded.payload", db)
                        defer { sqlite3_finalize(statement) }
                        guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK else { throw failure(db) }
                        guard data.count <= Int(Int32.max) else { throw PersistenceDiagnostics.Failure(message: "Metrics snapshot exceeds SQLite payload limit") }
                        let bound = data.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient) }
                        guard bound == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw failure(db) }
                    } else {
                        let statement = try prepare("DELETE FROM snapshot WHERE key = ?", db)
                        defer { sqlite3_finalize(statement) }
                        guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK else { throw failure(db) }
                        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure(db) }
                    }
                }
            }
            try saveValue(Optional(snapshot.days), key: daysKey)
            try saveValue(snapshot.summary, key: summaryKey)
            try saveValue(snapshot.sleepAnalysis, key: analysisKey)
            try saveValue(snapshot.estimatedSleepPerformance, key: estimateKey)
            try execute("COMMIT", db)
        } catch {
            try? execute("ROLLBACK", db)
            throw error
        }
        // Retain the original legacy bytes in the append-only vault BEFORE
        // removing any preference. A failed save never erases the old keys.
        if removeLegacy {
            for key in legacyKeys {
                try autoreleasepool {
                    if let original = defaults.data(forKey: key) {
                        try SleepRecoveryVault.preserve(original, key: key, directory: vault, compress: false)
                    }
                }
            }
            for key in legacyKeys { defaults.removeObject(forKey: key) }
        }
    }
}

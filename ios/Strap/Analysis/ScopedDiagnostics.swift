import Foundation
import SQLite3

/// Calendar selections are captured on the caller's timezone. SQLite timestamps
/// are integer Unix seconds; the end is exclusive, including on DST transitions.
struct DiagnosticDateScope: Codable, Equatable, Sendable {
    enum Selection: String, CaseIterable, Identifiable, Codable, Sendable {
        case lastSevenDays = "Last 7 days"
        case last24Hours = "Last 24 hours"
        case custom = "From / To"
        case fullHistory = "Full history"
        var id: String { rawValue }
    }

    // Both export entry points start with the smallest useful existing
    // rolling range. Longer/full history remains an explicit choice.
    static let defaultSelection: Selection = .last24Hours

    let selection: Selection
    let timezone: String
    // Integer-second SQLite membership uses ceiling on both half-open
    // endpoints. Fractional log receipts must use the original instants.
    let startUnix: Int64
    let endExclusiveUnix: Int64
    // Optional for reading previously exported diagnostic receipts.
    let exactStartUnix: Double?
    let exactEndExclusiveUnix: Double?

    private var startInstant: Double { exactStartUnix ?? Double(startUnix) }
    private var endInstant: Double { exactEndExclusiveUnix ?? Double(endExclusiveUnix) }

    static func make(_ selection: Selection, from: Date, through: Date,
                     now: Date = Date(), timezone: TimeZone = .current) throws -> Self? {
        if selection == .fullHistory { return nil }
        // Date can represent invalid floating-point instants. Reject before
        // passing them to Calendar or converting to integer Unix timestamps.
        func representable(_ date: Date) -> Bool {
            let seconds = date.timeIntervalSince1970
            return seconds.isFinite && Int64(exactly: ceil(seconds)) != nil
        }
        if selection == .custom {
            guard representable(from), representable(through) else {
                throw PersistenceDiagnostics.Failure(message: "Invalid diagnostic calendar date.")
            }
        } else {
            guard representable(now) else {
                throw PersistenceDiagnostics.Failure(message: "Cannot calculate diagnostic dates.")
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let start: Date
        let end: Date
        switch selection {
        case .last24Hours:
            end = now
            start = now.addingTimeInterval(-86400)
        case .lastSevenDays:
            // Some local days begin after 00:00 (midnight DST transition).
            // Adding/subtracting a day from that shifted wall time can retain
            // the hour on ordinary dates. Normalize each day independently.
            guard let today = calendar.dateInterval(of: .day, for: now),
                  let earlier = calendar.date(byAdding: .day, value: -6, to: today.start),
                  let first = calendar.dateInterval(of: .day, for: earlier) else {
                throw PersistenceDiagnostics.Failure(message: "Cannot calculate diagnostic dates.")
            }
            start = first.start
            end = today.end
        case .custom:
            guard let first = calendar.dateInterval(of: .day, for: from),
                  let last = calendar.dateInterval(of: .day, for: through) else {
                throw PersistenceDiagnostics.Failure(message: "Invalid diagnostic calendar date.")
            }
            start = first.start
            end = last.end
        case .fullHistory:
            return nil
        }
        let exactStart = start.timeIntervalSince1970
        let exactEnd = end.timeIntervalSince1970
        guard let lower = Int64(exactly: ceil(exactStart)),
              let upper = Int64(exactly: ceil(exactEnd)),
              lower < upper else {
            throw PersistenceDiagnostics.Failure(message: "Choose a From date on or before the To date.")
        }
        return Self(selection: selection, timezone: timezone.identifier,
                    startUnix: lower, endExclusiveUnix: upper,
                    exactStartUnix: exactStart, exactEndExclusiveUnix: exactEnd)
    }

    func contains(_ date: Date) -> Bool {
        let unix = date.timeIntervalSince1970
        return unix >= startInstant && unix < endInstant
    }

    /// Day aggregates retain their existing local wake/day attribution. A rolling
    /// partial-day range must not export a whole day's aggregate. Calendar-date
    /// scopes retain an attributed night as a whole, never clipped/recalculated.
    func containsDayKey(_ key: String) -> Bool {
        guard let zone = TimeZone(identifier: timezone) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        // Parse the civil date, rather than requiring a literal midnight
        // that might not exist. Anchor inside the date and round-trip the
        // components: invalid or entirely skipped dates must not normalize
        // into another day's data.
        let fields = key.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0].utf8.count == 4,
              fields[1].utf8.count == 2, fields[2].utf8.count == 2,
              fields.allSatisfy({ field in field.utf8.allSatisfy { $0 >= 48 && $0 <= 57 } }),
              let year = Int(fields[0]), year > 0,
              let month = Int(fields[1]), let day = Int(fields[2]),
              let anchor = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) else { return false }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: anchor)
        guard roundTrip.year == year, roundTrip.month == month, roundTrip.day == day,
              let interval = calendar.dateInterval(of: .day, for: anchor) else { return false }
        return interval.start.timeIntervalSince1970 >= startInstant
            && interval.end.timeIntervalSince1970 <= endInstant
    }
}

/// Diagnostic subset, not a portable restore database or a new archive writer.
enum ScopedDiagnostics {
    struct Receipt: Codable, Equatable {
        let range: DiagnosticDateScope
        var rowsByTable: [String: Int64] = [:]
        var omittedTables: [String] = []
        var dailyMetricsAvailable = false
        var includedDayRows = 0
        var excludedDayRows = 0
        var logLines = 0
        var unscopedLogLines = 0
        var omittedCaptureFiles = 0
        var omittedAncillaryCollections: [String] = []
        var limitations: [String] = [
            "Raw rows use their stored Unix timestamp. Daily metrics use their existing complete local-day/wake-date attribution, including the whole nightly aggregate.",
            "Raw capture chunks can mix historical sensor dates with relative reception times; whole captures, legacy history JSON, GPS, sleep recovery vaults, untimestamped caches and other unscopable collections are omitted. Use explicit Full history or share a complete incident capture separately.",
            "Range exports are diagnostic projections, not restorable backups. The diagnostics context describes current export-time device/app state; the sensor archive and derived metrics are independently committed snapshots, not one cross-store transaction. Missing/unavailable evidence is never synthesized."
        ]
    }

    // Explicitly timestamp-indexed rows. Opaque caches and mixed-interval
    // payloads are deliberately not copied or partially rewritten.
    static let timestampColumns: [(String, String)] = [
        ("history_sample", "unix"), ("live_rr_record", "unix"),
        ("revision_evidence", "epoch"), ("revision_evidence_conflict", "epoch"),
        ("research_revision_evidence", "epoch"), ("history_sequence_evidence", "unix"),
        ("imu_second_summary", "unix"), ("firmware_second_summary", "unix"),
        ("stress_minute", "unix")
    ]

    static func projectHistory(source: URL, destination: URL, range: DiagnosticDateScope,
                               cancellation: Progress?, receipt: inout Receipt) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path), source.standardizedFileURL != destination.standardizedFileURL else {
            throw PersistenceDiagnostics.Failure(message: "Diagnostic projection requires a new file.")
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(destination.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              let db else {
            sqlite3_close(db)
            throw PersistenceDiagnostics.Failure(message: "Cannot create diagnostic history projection.")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5000)
        if let cancellation {
            sqlite3_progress_handler(db, 4096, { context in
                guard let context else { return 0 }
                return Unmanaged<Progress>.fromOpaque(context).takeUnretainedValue().isCancelled ? 1 : 0
            }, Unmanaged.passUnretained(cancellation).toOpaque())
        }
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func failure() -> Error {
            if cancellation?.isCancelled == true { return CancellationError() }
            return PersistenceDiagnostics.Failure(message: "Cannot create the scoped history snapshot; source retained.")
        }
        func execute(_ sql: String, bind: (OpaquePointer) throws -> Void = { _ in }) throws {
            if cancellation?.isCancelled == true { throw CancellationError() }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
            defer { sqlite3_finalize(statement) }
            try bind(statement)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
        }
        // ATTACH via a bound read-only URI, not interpolated path or a migrating
        // writer. The destination is fresh, so out-of-range bytes never enter
        // it (not even deleted/freelist pages).
        let uri = source.absoluteURL.absoluteString + "?mode=ro"
        try execute("ATTACH DATABASE ? AS retained") { st in
            guard sqlite3_bind_text(st, 1, uri, -1, transient) == SQLITE_OK else { throw failure() }
        }
        guard sqlite3_db_readonly(db, "retained") == 1 else { throw failure() }
        // Keep the read-side pager bounded as in BandMetricsStorage's exporter.
        guard sqlite3_exec(db, "PRAGMA mmap_size=0; PRAGMA retained.mmap_size=0; PRAGMA cache_size=-2048; PRAGMA retained.cache_size=-2048; PRAGMA temp_store=FILE", nil, nil, nil) == SQLITE_OK else {
            throw failure()
        }
        try execute("BEGIN")
        var committed = false
        defer { if !committed { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) } }
        func names() throws -> Set<String> {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT name FROM retained.sqlite_master WHERE type='table'", -1, &st, nil) == SQLITE_OK,
                  let st else { throw failure() }
            defer { sqlite3_finalize(st) }
            var result = Set<String>()
            while true {
                let resultCode = sqlite3_step(st)
                if resultCode == SQLITE_DONE { return result }
                guard resultCode == SQLITE_ROW, let name = sqlite3_column_text(st, 0) else { throw failure() }
                result.insert(String(cString: name))
            }
        }
        // This first read pins the retained WAL snapshot before any table copy.
        let available = try names()
        guard available.contains("history_sample") else { throw failure() }
        for (table, timestamp) in timestampColumns where available.contains(table) {
            // Fixed allowlist identifiers; source data is never SQL.
            try execute("CREATE TABLE main.\(table) AS SELECT * FROM retained.\(table) WHERE \(timestamp) >= ? AND \(timestamp) < ?") { st in
                guard sqlite3_bind_int64(st, 1, range.startUnix) == SQLITE_OK,
                      sqlite3_bind_int64(st, 2, range.endExclusiveUnix) == SQLITE_OK else { throw failure() }
            }
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM main.\(table)", -1, &st, nil) == SQLITE_OK,
                  let st else { throw failure() }
            defer { sqlite3_finalize(st) }
            guard sqlite3_step(st) == SQLITE_ROW else { throw failure() }
            receipt.rowsByTable[table] = sqlite3_column_int64(st, 0)
        }
        receipt.omittedTables = available.subtracting(receipt.rowsByTable.keys).sorted()
        try execute("CREATE INDEX diagnostic_history_unix ON history_sample(unix)")
        if available.contains("live_rr_record") {
            try execute("CREATE INDEX diagnostic_rr_unix ON live_rr_record(unix)")
        }
        try execute("COMMIT")
        committed = true
    }

    /// Stream the raw JSON array one complete object at a time. Each element
    /// has a hard size cap; even an oversized/corrupt source cannot disclose
    /// other days or turn partial JSON into a successful export.
    final class DayArrayFilter {
        private enum State: Equatable { case opening, firstOrEnd, object, commaOrEnd, next, finished }
        private var state: State = .opening
        private var depth = 0
        private var inString = false
        private var escaped = false
        private var buffer = Data()
        private let range: DiagnosticDateScope
        private let output: (Data) throws -> Void
        private(set) var included = 0
        private(set) var excluded = 0

        init(range: DiagnosticDateScope, output: @escaping (Data) throws -> Void) {
            self.range = range
            self.output = output
        }

        func start() throws { try output(Data("[".utf8)) }
        private func invalid() -> Error {
            PersistenceDiagnostics.Failure(message: "Stored daily metrics are not a valid bounded array; original retained.")
        }
        func consume(_ bytes: Data) throws {
            for b in bytes {
                if state == .object {
                    buffer.append(b)
                    guard buffer.count <= 1024 * 1024 else { throw invalid() }
                    if inString {
                        if escaped { escaped = false }
                        else if b == 92 { escaped = true }
                        else if b == 34 { inString = false }
                    } else if b == 34 { inString = true }
                    else if b == 123 || b == 91 { depth += 1 }
                    else if b == 125 || b == 93 {
                        depth -= 1
                        guard depth >= 0 else { throw invalid() }
                        if depth == 0 {
                            // Parse only the completed object, never the day array.
                            let wasIncluded = try autoreleasepool { () -> Bool in
                                guard let row = try JSONSerialization.jsonObject(with: buffer) as? [String: Any],
                                      let key = row["dateKey"] as? String else { throw invalid() }
                                if range.containsDayKey(key) {
                                    if included > 0 { try output(Data(",".utf8)) }
                                    try output(buffer)
                                    return true
                                }
                                return false
                            }
                            if wasIncluded { included += 1 } else { excluded += 1 }
                            buffer.removeAll(keepingCapacity: false)
                            state = .commaOrEnd
                        }
                    }
                    continue
                }
                if b == 32 || b == 9 || b == 10 || b == 13 { continue }
                switch state {
                case .opening where b == 91: state = .firstOrEnd
                case .firstOrEnd where b == 93: state = .finished
                case .commaOrEnd where b == 93: state = .finished
                case .commaOrEnd where b == 44: state = .next
                case .firstOrEnd, .next:
                    guard b == 123 else { throw invalid() }
                    state = .object
                    depth = 1
                    buffer.append(b)
                default: throw invalid()
                }
            }
        }
        func finish() throws {
            guard state == .finished else { throw invalid() }
            try output(Data("]".utf8))
        }
    }

    static func writeDays(source: PersistenceDiagnostics.PreferenceSource, support: URL, to target: URL,
                          range: DiagnosticDateScope, checkCancellation: () throws -> Void,
                          receipt: inout Receipt) throws {
        let key = BandMetricsStorage.daysKey
        let writer = try StreamingPreferencePlistWriter(url: target)
        var finished = false
        defer { if !finished { writer.abandon() } }
        try BandMetricsStorage.withRawPreferenceSnapshot(support: support) { stored in
            if let stored, stored.keys.contains(key) {
                receipt.dailyMetricsAvailable = true
                try writer.beginData(key: key)
                let filter = DayArrayFilter(range: range) { try writer.append($0) }
                try filter.start()
                try stored.forEachChunk(of: key) { bytes in
                    try checkCancellation()
                    try filter.consume(bytes)
                }
                try filter.finish()
                try writer.endData()
                receipt.includedDayRows = filter.included
                receipt.excludedDayRows = filter.excluded
            } else if source.keys.contains(key), let data = try source.load(key) {
                guard let data = data as? Data,
                      data.count <= PersistenceDiagnostics.maximumInventoryJSONBytes else {
                    receipt.limitations.append("Legacy day metrics omitted (unknown encoding or size limit).")
                    return
                }
                receipt.dailyMetricsAvailable = true
                try writer.beginData(key: key)
                let filter = DayArrayFilter(range: range) { try writer.append($0) }
                try filter.start()
                var offset = data.startIndex
                while offset < data.endIndex {
                    try checkCancellation()
                    let next = min(data.endIndex, offset + 64 * 1024)
                    try filter.consume(data[offset..<next])
                    offset = next
                }
                try filter.finish()
                try writer.endData()
                receipt.includedDayRows = filter.included
                receipt.excludedDayRows = filter.excluded
            }
        }
        try checkCancellation()
        try writer.finish()
        finished = true
    }

    /// Record the excluded file namespaces without reading, copying, or
    /// deleting their contents. Do not claim a raw-capture census is complete
    /// if the directory cannot be enumerated.
    static func countOmissions(support: URL, documents: URL, cancellation: Progress?,
                               receipt: inout Receipt) throws {
        let fm = FileManager.default
        for (label, url) in [
            ("legacy history JSON", support.appendingPathComponent("strap-history-v18.json")),
            ("GPS run collection", support.appendingPathComponent("Strap/gps-runs-v2.json")),
            ("sleep recovery vault", support.appendingPathComponent("sleep-recovery")),
            ("calorie shadow captures", WorkoutCalorieShadowCapture.directory(support: support)),
            ("opaque derived metrics database", support.appendingPathComponent(BandMetricsStorage.filename))
        ] where fm.fileExists(atPath: url.path) {
            receipt.omittedAncillaryCollections.append(label)
        }
        let captures = documents.appendingPathComponent("captures", isDirectory: true)
        guard fm.fileExists(atPath: captures.path) else { return }
        var incomplete = false
        guard let entries = fm.enumerator(at: captures,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            errorHandler: { _, _ in incomplete = true; return false }) else {
            receipt.limitations.append("Capture omission count unavailable.")
            return
        }
        for case let url as URL in entries {
            if cancellation?.isCancelled == true { throw CancellationError() }
            let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if attrs.isRegularFile == true, attrs.isSymbolicLink != true {
                receipt.omittedCaptureFiles += 1
            }
        }
        if incomplete { receipt.limitations.append("Capture omission count incomplete.") }
    }

    /// Timestamped BLE lines only; a malformed or unterminated line is never
    /// appended to a different date. The live writer's serial queue gives a
    /// stable view of the bounded current and rotated logs.
    static func writeLogs(documents: URL, to target: URL, range: DiagnosticDateScope,
                          cancellation: Progress?, receipt: inout Receipt) throws -> Bool {
        let fm = FileManager.default
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return try BLEDiagnosticLog.shared.withStableExportFiles(documents: documents) { urls in
            let present = urls.filter { fm.fileExists(atPath: $0.path) }
            guard !present.isEmpty else { return false }
            guard fm.createFile(atPath: target.path, contents: nil) else {
                throw PersistenceDiagnostics.Failure(message: "Cannot create scoped BLE log.")
            }
            let out = try FileHandle(forWritingTo: target)
            defer { try? out.close() }
            for url in present {
                let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else {
                    throw PersistenceDiagnostics.Failure(message: "Unsupported BLE log file.")
                }
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                var line = Data()
                var oversized = false
                while let bytes = try input.read(upToCount: 64 * 1024), !bytes.isEmpty {
                    if cancellation?.isCancelled == true { throw CancellationError() }
                    for b in bytes {
                        if b != 10 {
                            if line.count < 256 * 1024 { line.append(b) } else { oversized = true }
                            continue
                        }
                        if !oversized, let space = line.firstIndex(of: 32),
                           let stamp = String(data: line[..<space], encoding: .utf8),
                           let observed = fractional.date(from: stamp) ?? plain.date(from: stamp) {
                            if range.contains(observed) {
                                try out.write(contentsOf: line)
                                try out.write(contentsOf: Data([10]))
                                receipt.logLines += 1
                            }
                        } else { receipt.unscopedLogLines += 1 }
                        line.removeAll(keepingCapacity: true)
                        oversized = false
                    }
                }
                if !line.isEmpty || oversized { receipt.unscopedLogLines += 1 }
            }
            try out.synchronize()
            return true
        }
    }
}

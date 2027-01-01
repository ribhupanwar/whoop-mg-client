import Foundation
import SQLite3

/// A structural SQLite check for a closed, private backup copy only. This is
/// not a live archive health probe, a sensor assessment, or a full logical
/// row/index/foreign-key validation. Existing digests, source proof and restore
/// validation remain independent requirements.
enum BackupSQLiteIntegrity {
    enum Failure: LocalizedError, Equatable {
        case damaged
        case unverifiable

        var errorDescription: String? {
            switch self {
            case .damaged:
                return "The saved history copy failed SQLite's structural integrity check. Backup not published; existing data and backups are unchanged."
            case .unverifiable:
                return "Could not verify the saved history copy's SQLite structure. Backup not published; existing data and backups are unchanged."
            }
        }
    }

    /// Only call on a standalone copy owned by the current backup staging
    /// operation. Reject sidecars rather than ignoring a possible WAL or hot
    /// rollback journal. Do not open a live database with this helper.
    static func requireStandaloneFile(_ file: URL) throws {
        let fm = FileManager.default
        do {
            let attributes = try fm.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attributes[.size] as? NSNumber,
                  bytes.int64Value >= 512 else { throw Failure.unverifiable }
        } catch {
            throw Failure.unverifiable
        }
        for suffix in ["-wal", "-shm", "-journal"] {
            do {
                // attributesOfItem also observes a symbolic link, including
                // one without a target; fileExists alone can miss that case.
                _ = try fm.attributesOfItem(atPath: file.path + suffix)
                throw Failure.unverifiable
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                continue
            } catch {
                throw Failure.unverifiable
            }
        }
    }

    private final class CancellationProbe {
        let shouldCancel: () -> Bool
        init(_ shouldCancel: @escaping () -> Bool) { self.shouldCancel = shouldCancel }

        func check() throws {
            if shouldCancel() { throw CancellationError() }
        }
    }

    private static func failure(_ code: Int32) -> Failure {
        switch code & 0xff {
        case SQLITE_CORRUPT, SQLITE_NOTADB: return .damaged
        default: return .unverifiable
        }
    }

    static func requireVerifiedPrivateCopy(_ file: URL, cancellation: Progress? = nil) throws {
        try requireVerifiedPrivateCopy(file, shouldCancel: { cancellation?.isCancelled == true })
    }

    /// The synchronous cancellation predicate is sampled both at boundaries
    /// and from SQLite's progress handler on this same worker connection.
    /// No raw SQLite complaint or contents are exposed to the UI.
    static func requireVerifiedPrivateCopy(_ file: URL, shouldCancel: @escaping () -> Bool) throws {
        let probe = CancellationProbe(shouldCancel)
        try probe.check()
        try requireStandaloneFile(file)
        guard file.isFileURL,
              var components = URLComponents(url: file, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil else { throw Failure.unverifiable }
        // The checked staging file is private and cannot be written by the
        // live archive writer. Immutable read-only URI avoids SQLite creating
        // WAL/SHM files even for a self-contained legacy WAL-header database.
        components.queryItems = [URLQueryItem(name: "immutable", value: "1")]
        guard let uri = components.string else { throw Failure.unverifiable }
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI, nil)
        guard opened == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close(handle) }
            try probe.check()
            throw failure(opened)
        }
        var closed = false
        defer {
            if !closed {
                sqlite3_progress_handler(db, 0, nil, nil)
                sqlite3_close(db)
            }
        }
        guard sqlite3_busy_timeout(db, 250) == SQLITE_OK else { throw Failure.unverifiable }
        sqlite3_progress_handler(db, 4096, { context in
            guard let context else { return 1 }
            return Unmanaged<CancellationProbe>.fromOpaque(context).takeUnretainedValue().shouldCancel() ? 1 : 0
        }, Unmanaged.passUnretained(probe).toOpaque())

        try probe.check()
        try quickCheck(db, probe: probe)
        sqlite3_progress_handler(db, 0, nil, nil)
        closed = sqlite3_close(db) == SQLITE_OK
        guard closed else { throw Failure.unverifiable }
        try probe.check()
        // This check is not a repair path. Never delete an unexpected
        // companion to make a structurally unverified copy look standalone.
        try requireStandaloneFile(file)
    }

    private static func quickCheck(_ db: OpaquePointer, probe: CancellationProbe) throws {
        var statement: OpaquePointer?
        defer { if let statement { sqlite3_finalize(statement) } }
        let prepared = sqlite3_prepare_v2(db, "PRAGMA main.quick_check(1);", -1, &statement, nil)
        try probe.check()
        guard prepared == SQLITE_OK, let row = statement else { throw failure(prepared) }
        let first = sqlite3_step(row)
        try probe.check()
        guard first == SQLITE_ROW else { throw failure(first) }
        // A verdict must be exactly one textual ok row followed by DONE.
        // Comparing two bytes avoids allocating a potentially huge malformed
        // SQLite error string. A non-ok text row is a structural complaint.
        guard sqlite3_column_count(row) == 1, sqlite3_column_type(row, 0) == SQLITE_TEXT,
              let text = sqlite3_column_text(row, 0) else { throw Failure.unverifiable }
        guard sqlite3_column_bytes(row, 0) == 2, text[0] == 111, text[1] == 107 else {
            throw Failure.damaged
        }
        let finished = sqlite3_step(row)
        try probe.check()
        guard finished == SQLITE_DONE else { throw failure(finished) }
        let finalized = sqlite3_finalize(row)
        statement = nil
        guard finalized == SQLITE_OK else { throw failure(finalized) }
    }
}

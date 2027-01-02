import Foundation
import SQLite3
import XCTest
#if os(iOS)
import Darwin
@testable import Strap

/// Characterization only. The existing online-backup API is exercised against
/// one preprotected, operation-owned destination in a disposable synthetic
/// fixture. Sampled auxiliary metadata and final absence do NOT establish
/// protection before the first auxiliary write or actual iPhone lock behavior.
final class BackupProtectedSQLiteDestinationCharacterizationTests: XCTestCase {
    private enum ProbeFailure: Error {
        case metadataUnavailable
        case fixtureIO
    }

    private func explicitlyUnsupported(_ error: NSError) -> Bool {
        (error.domain == NSCocoaErrorDomain && error.code == NSFeatureUnsupportedError)
            || (error.domain == NSPOSIXErrorDomain
                && (error.code == Int(ENOTSUP) || error.code == Int(ENOSYS)))
    }

    private func markAndReadBack(_ url: URL, directory: Bool) throws {
        var fresh = URL(fileURLWithPath: url.path, isDirectory: directory)
        let category: String
        do {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try fresh.setResourceValues(values)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                ofItemAtPath: fresh.path)
            category = try readProtection(fresh, directory: directory)
        } catch let error as NSError {
            guard explicitlyUnsupported(error) else { throw ProbeFailure.fixtureIO }
            throw ProbeFailure.metadataUnavailable
        }
        // Unsupported class/exclusion after actual successful metadata calls
        // is distinct from nonordinary paths or general fixture I/O.
        guard category != "nonordinary" else { throw ProbeFailure.fixtureIO }
        guard category == "complete-excluded" else { throw ProbeFailure.metadataUnavailable }
    }

    /// Fixed, redacted categories only; never attach paths, file contents,
    /// source rows, or raw filesystem errors.
    private func readProtection(_ url: URL, directory: Bool) throws -> String {
        let fresh = URL(fileURLWithPath: url.path, isDirectory: directory)
        let attributes = try FileManager.default.attributesOfItem(atPath: fresh.path)
        let required: FileAttributeType = directory ? .typeDirectory : .typeRegular
        guard attributes[.type] as? FileAttributeType == required else { return "nonordinary" }
        let protection = attributes[.protectionKey]
        let complete = (protection as? FileProtectionType) == .complete
            || (protection as? String) == FileProtectionType.complete.rawValue
        let excluded = try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        if complete && excluded == true { return "complete-excluded" }
        if complete { return "complete-exclusion-unconfirmed" }
        if excluded == true { return "class-unconfirmed-excluded" }
        return "metadata-unconfirmed"
    }

    private func exclusiveFile(_ parent: Int32, _ name: String) throws -> FileHandle {
        let fd = name.withCString { openat(parent, $0, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600)) }
        guard fd >= 0 else { throw ProbeFailure.fixtureIO }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private struct Node: Equatable {
        let device: UInt64
        let inode: UInt64
        init?(_ info: stat, directory: Bool = false) {
            guard (info.st_mode & mode_t(S_IFMT)) == mode_t(directory ? S_IFDIR : S_IFREG),
                  info.st_uid == geteuid(), info.st_ino != 0,
                  directory || info.st_nlink == 1 else { return nil }
            device = UInt64(truncatingIfNeeded: info.st_dev)
            inode = UInt64(truncatingIfNeeded: info.st_ino)
        }
    }

    private func boundNode(parent: Int32, name: String, creator: Int32) throws -> Node {
        var held = stat(), path = stat()
        guard fstat(creator, &held) == 0,
              name.withCString({ fstatat(parent, $0, &path, AT_SYMLINK_NOFOLLOW) }) == 0,
              (held.st_mode & mode_t(0o777)) == mode_t(0o600),
              (path.st_mode & mode_t(0o777)) == mode_t(0o600),
              let a = Node(held), let b = Node(path), a == b else { throw ProbeFailure.fixtureIO }
        return a
    }

    private func boundDirectory(_ url: URL, fd: Int32) throws -> Node {
        var held = stat(), path = stat()
        guard fstat(fd, &held) == 0, lstat(url.path, &path) == 0,
              (held.st_mode & mode_t(0o777)) == mode_t(0o700),
              (path.st_mode & mode_t(0o777)) == mode_t(0o700),
              let a = Node(held, directory: true), let b = Node(path, directory: true), a == b
        else { throw ProbeFailure.fixtureIO }
        return a
    }

    private func requireEmpty(_ fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size == 0,
              (info.st_mode & mode_t(0o777)) == mode_t(0o600) else { throw ProbeFailure.fixtureIO }
    }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw ProbeFailure.fixtureIO }
    }

    private func intQuery(_ db: OpaquePointer, _ sql: String) throws -> Int64 {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) == SQLITE_INTEGER else {
            throw ProbeFailure.fixtureIO
        }
        let value = sqlite3_column_int64(stmt, 0)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw ProbeFailure.fixtureIO }
        return value
    }

    private func textQuery(_ db: OpaquePointer, _ sql: String) throws -> String {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) == SQLITE_TEXT,
              let raw = sqlite3_column_text(stmt, 0) else { throw ProbeFailure.fixtureIO }
        let value = String(cString: raw)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw ProbeFailure.fixtureIO }
        return value
    }

    func testExistingSQLiteSnapshotRetainsPreprotectedOriginalCreatorWhenAvailable() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("protected-sqlite-characterization-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? fm.removeItem(at: root) }
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard rootFD >= 0 else { throw ProbeFailure.fixtureIO }
        defer { close(rootFD) }
        let rootNode = try boundDirectory(root, fd: rootFD)

        // Real empty metadata preflight only. No SQLite data has been created
        // and no destination admitted if the simulator lacks native support.
        let probeName = "empty-preflight"
        let probe = try exclusiveFile(rootFD, probeName)
        defer { try? probe.close() }
        try requireEmpty(probe.fileDescriptor)
        let probeNode = try boundNode(parent: rootFD, name: probeName, creator: probe.fileDescriptor)
        do {
            try markAndReadBack(root, directory: true)
            try markAndReadBack(root.appendingPathComponent(probeName), directory: false)
        } catch ProbeFailure.metadataUnavailable {
            // An empty unsupported-property result may only skip when the
            // original directory/creator still bind at exact mode and size.
            try requireEmpty(probe.fileDescriptor)
            guard try boundDirectory(root, fd: rootFD) == rootNode,
                  try boundNode(parent: rootFD, name: probeName, creator: probe.fileDescriptor) == probeNode
            else { throw ProbeFailure.fixtureIO }
            #if targetEnvironment(simulator)
            throw XCTSkip("Empty fixture cannot establish native Complete/exclusion on this simulator; physical SQLite gate remains unverified.")
            #else
            throw ProbeFailure.metadataUnavailable
            #endif
        }
        XCTAssertEqual(try boundDirectory(root, fd: rootFD), rootNode)
        XCTAssertEqual(try boundNode(parent: rootFD, name: probeName, creator: probe.fileDescriptor), probeNode)
        try requireEmpty(probe.fileDescriptor)
        guard try boundDirectory(root, fd: rootFD) == rootNode,
              try boundNode(parent: rootFD, name: probeName, creator: probe.fileDescriptor) == probeNode,
              try readProtection(root, directory: true) == "complete-excluded",
              try readProtection(root.appendingPathComponent(probeName), directory: false) == "complete-excluded"
        else { throw ProbeFailure.fixtureIO }

        let sourceDirectory = root.appendingPathComponent("source", isDirectory: true)
        let destinationDirectory = root.appendingPathComponent("destination", isDirectory: true)
        for directory in [sourceDirectory, destinationDirectory] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: NSNumber(value: 0o700)])
        }
        try markAndReadBack(destinationDirectory, directory: true)
        let parent = open(destinationDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw ProbeFailure.fixtureIO }
        defer { close(parent) }
        let parentNode = try boundDirectory(destinationDirectory, fd: parent)
        let name = "history.sqlite"
        let destination = destinationDirectory.appendingPathComponent(name)
        let creator = try exclusiveFile(parent, name)
        defer { try? creator.close() }
        try requireEmpty(creator.fileDescriptor)
        let original = try boundNode(parent: parent, name: name, creator: creator.fileDescriptor)
        try markAndReadBack(destination, directory: false)
        try requireEmpty(creator.fileDescriptor)
        XCTAssertEqual(try boundNode(parent: parent, name: name, creator: creator.fileDescriptor), original)
        XCTAssertEqual(try readProtection(destination, directory: false), "complete-excluded")
        XCTAssertEqual(try readProtection(destinationDirectory, directory: true), "complete-excluded")
        guard try boundDirectory(root, fd: rootFD) == rootNode,
              try boundDirectory(destinationDirectory, fd: parent) == parentNode,
              try boundNode(parent: parent, name: name, creator: creator.fileDescriptor) == original,
              try readProtection(root, directory: true) == "complete-excluded",
              try readProtection(destinationDirectory, directory: true) == "complete-excluded",
              try readProtection(destination, directory: false) == "complete-excluded"
        else { throw ProbeFailure.fixtureIO }

        // ~0.6 MiB logical payload. A fixed 1024-byte page size and >512
        // pages ensure the existing online-backup progress can witness a
        // committed source row after the read transaction was pinned.
        let source = sourceDirectory.appendingPathComponent("source.sqlite")
        var writer: OpaquePointer?
        guard sqlite3_open_v2(source.path, &writer,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
            let db = writer else {
            sqlite3_close(writer)
            throw ProbeFailure.fixtureIO
        }
        defer { sqlite3_close(db) }
        guard sqlite3_busy_timeout(db, 1000) == SQLITE_OK else { throw ProbeFailure.fixtureIO }
        try execute(db, """
            PRAGMA page_size=1024;
            PRAGMA journal_mode=WAL;
            PRAGMA wal_autocheckpoint=0;
            CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<600)
              INSERT INTO history_sample SELECT i, zeroblob(900) FROM n;
            """)
        XCTAssertEqual(try intQuery(db, "PRAGMA page_size"), 1024)
        XCTAssertGreaterThan(try intQuery(db, "PRAGMA page_count"), 512)
        XCTAssertEqual(try intQuery(db, "SELECT COUNT(*) FROM history_sample"), 600)
        XCTAssertEqual(try textQuery(db, "PRAGMA journal_mode"), "wal")
        XCTAssertEqual(try intQuery(db, "PRAGMA wal_autocheckpoint"), 0)
        guard try textQuery(db, "PRAGMA journal_mode") == "wal",
              try intQuery(db, "PRAGMA wal_autocheckpoint") == 0,
              try intQuery(db, "PRAGMA page_size") == 1024,
              try intQuery(db, "PRAGMA page_count") > 512,
              try intQuery(db, "SELECT COUNT(*) FROM history_sample") == 600
        else { throw ProbeFailure.fixtureIO }

        let cancellation = Progress(totalUnitCount: 0)
        var samples: [String] = []
        var lateCommit: Int32?
        var lostMetadata = false
        var observedCompanions = Set<String>()

        func sampleDestination() {
            // This is an observation after an actual backup_step progress
            // callback, not interception of xOpen/xWrite or first-write proof.
            guard samples.count < 512 else { lostMetadata = true; cancellation.cancel(); return }
            let main = (try? readProtection(destination, directory: false)) ?? "unavailable"
            let directory = (try? readProtection(destinationDirectory, directory: true)) ?? "unavailable"
            let rootProtection = (try? readProtection(root, directory: true)) ?? "unavailable"
            let creatorBound = (try? boundNode(parent: parent, name: name, creator: creator.fileDescriptor)) == original
            let rootBound = (try? boundDirectory(root, fd: rootFD)) == rootNode
            let parentBound = (try? boundDirectory(destinationDirectory, fd: parent)) == parentNode
            let bound = creatorBound && rootBound && parentBound
            samples.append("main=\(main) parent=\(directory) root=\(rootProtection) bound=\(bound)")
            if main != "complete-excluded" || directory != "complete-excluded"
                || rootProtection != "complete-excluded" || !bound { lostMetadata = true }
            for (role, suffix) in [("journal", "-journal"), ("wal", "-wal"), ("shm", "-shm")] {
                let url = destinationDirectory.appendingPathComponent(name + suffix)
                let result: String
                do { result = try readProtection(url, directory: false) }
                catch let error as NSError where error.domain == NSCocoaErrorDomain
                    && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                    result = "absent"
                } catch { result = "unavailable" }
                samples.append("\(role)=\(result)")
                if result != "absent" {
                    observedCompanions.insert(role)
                    if result != "complete-excluded" { lostMetadata = true }
                }
            }
            if let entries = try? fm.contentsOfDirectory(atPath: destinationDirectory.path),
               entries.allSatisfy({ [name, name + "-journal", name + "-wal", name + "-shm"].contains($0) }) {
                // Known sampled namespace only.
            } else { samples.append("namespace=unavailable-or-unexpected"); lostMetadata = true }
            if lostMetadata { cancellation.cancel() }
        }

        defer {
            let report = XCTAttachment(string: """
                Synthetic SQLite destination observations only.
                Roles observed: \(observedCompanions.sorted().joined(separator: ","))
                Absence at sampled instants/final close does not prove absence or file
                protection before any first auxiliary write, nor actual device locking.
                \(samples.joined(separator: "\n"))
                """)
            report.name = "sqlite-destination-characterization"
            report.lifetime = .keepAlways
            add(report)
        }
        // Recheck the original empty destination immediately before invoking
        // SQLite, not just before creating the independent source fixture.
        try requireEmpty(creator.fileDescriptor)
        guard try boundDirectory(root, fd: rootFD) == rootNode,
              try boundDirectory(destinationDirectory, fd: parent) == parentNode,
              try boundNode(parent: parent, name: name, creator: creator.fileDescriptor) == original,
              try readProtection(root, directory: true) == "complete-excluded",
              try readProtection(destinationDirectory, directory: true) == "complete-excluded",
              try readProtection(destination, directory: false) == "complete-excluded"
        else { throw ProbeFailure.fixtureIO }
        let record = try PersistenceDiagnostics.snapshot(source, to: destination, cancellation: cancellation) { stage in
            if case let .database(copied, total) = stage {
                sampleDestination()
                if !lostMetadata, copied > 0, copied < total, lateCommit == nil {
                    // SQLite itself writes via its original source connection;
                    // no raw source FD or checkpoint, no actual user data.
                    lateCommit = sqlite3_exec(db, "INSERT INTO history_sample VALUES(10000, zeroblob(900))", nil, nil, nil)
                    if lateCommit != SQLITE_OK { cancellation.cancel() }
                }
            }
        }
        XCTAssertFalse(samples.isEmpty)
        XCTAssertFalse(lostMetadata, "Sampled destination protection or binding was lost")
        XCTAssertEqual(lateCommit, SQLITE_OK, "Post-pin synthetic WAL commit must actually execute")
        XCTAssertEqual(record.rows, 600)
        XCTAssertEqual(record.oldestUnix, 1)
        XCTAssertEqual(record.latestUnix, 600)
        XCTAssertEqual(try intQuery(db, "SELECT COUNT(*) FROM history_sample"), 601)
        XCTAssertEqual(try intQuery(db, "SELECT MAX(unix) FROM history_sample"), 10_000)
        XCTAssertEqual(try textQuery(db, "PRAGMA journal_mode"), "wal")

        // All snapshot-internal SQLite connections have closed. Keep the
        // original creator descriptor through final identity and verification.
        XCTAssertEqual(try boundNode(parent: parent, name: name, creator: creator.fileDescriptor), original)
        XCTAssertEqual(try readProtection(destination, directory: false), "complete-excluded")
        XCTAssertEqual(try readProtection(destinationDirectory, directory: true), "complete-excluded")
        try creator.seek(toOffset: 0)
        let header = [UInt8](try creator.read(upToCount: 20) ?? Data())
        guard header.count == 20 else { throw ProbeFailure.fixtureIO }
        XCTAssertTrue(header.prefix(16).elementsEqual("SQLite format 3\0".utf8))
        XCTAssertEqual(header[18], 1)
        XCTAssertEqual(header[19], 1)
        try BackupSQLiteIntegrity.requireVerifiedPrivateCopy(destination)
        try BackupSQLiteIntegrity.requireStandaloneFile(destination)

        do {
            var copy: OpaquePointer?
            defer { sqlite3_close(copy) }
            guard sqlite3_open_v2(destination.path, &copy, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
                  let reader = copy else { throw ProbeFailure.fixtureIO }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(reader, "SELECT unix,payload FROM history_sample ORDER BY unix", -1, &stmt, nil) == SQLITE_OK
            else { throw ProbeFailure.fixtureIO }
            for expected in 1...600 {
                guard sqlite3_step(stmt) == SQLITE_ROW,
                      sqlite3_column_type(stmt, 0) == SQLITE_INTEGER,
                      sqlite3_column_type(stmt, 1) == SQLITE_BLOB,
                      sqlite3_column_bytes(stmt, 1) == 900,
                      let payload = sqlite3_column_blob(stmt, 1) else { throw ProbeFailure.fixtureIO }
                XCTAssertEqual(sqlite3_column_int64(stmt, 0), Int64(expected))
                XCTAssertTrue(UnsafeRawBufferPointer(start: payload, count: 900).allSatisfy { $0 == 0 })
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destinationDirectory.path), [name])
        XCTAssertEqual(try boundDirectory(root, fd: rootFD), rootNode)
        XCTAssertEqual(try boundDirectory(destinationDirectory, fd: parent), parentNode)
        XCTAssertEqual(try boundNode(parent: parent, name: name, creator: creator.fileDescriptor), original)
        XCTAssertEqual(try readProtection(destination, directory: false), "complete-excluded")
        XCTAssertEqual(try readProtection(destinationDirectory, directory: true), "complete-excluded")
        XCTAssertEqual(try readProtection(root, directory: true), "complete-excluded")
        guard try readProtection(destination, directory: false) == "complete-excluded",
              try readProtection(destinationDirectory, directory: true) == "complete-excluded",
              try readProtection(root, directory: true) == "complete-excluded"
        else { throw ProbeFailure.fixtureIO }
    }
}
#endif

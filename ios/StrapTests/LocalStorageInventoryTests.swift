import XCTest
@testable import Strap

final class LocalStorageInventoryTests: XCTestCase {
    private let fm = FileManager.default
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func root() throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("strap-storage-test-" + UUID().uuidString)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @discardableResult
    private func file(_ base: URL, _ path: String, bytes: Data, modified: Date? = nil) throws -> URL {
        let url = base.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        if let modified { try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        return url
    }

    func testStorageInventoryClassifiesAllKnownCopiesWithoutReadingOrDeletingThem() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let support = base.appendingPathComponent("support"), docs = base.appendingPathComponent("docs"),
            caches = base.appendingPathComponent("caches"), tmp = base.appendingPathComponent("tmp")
        let files: [(URL, String, Int, LocalStorageInventory.Category)] = [
            (support, "strap-history-v18.sqlite", 11, .history),
            (support, "strap-history-v18.sqlite-wal", 12, .historyCompanions),
            (support, "strap-history-v18.sqlite-shm", 13, .historyCompanions),
            (support, "strap-band-metrics-v1.sqlite", 14, .metrics),
            (support, "strap-history-v18.json", 15, .legacy),
            (support, "sleep-recovery/night.json", 16, .legacy),
            (support, "quarantine/evidence.sqlite", 17, .forensic),
            (support, "restore-rejected-x/history.sqlite", 18, .forensic),
            (support, "daily-backups/repository/chunks/aa/blob", 19, .automaticBackups),
            (support, "daily-backups/.pending-x/history.sqlite", 20, .automaticBackups),
            (support, "portable-backup-pending/snapshot/history.sqlite", 21, .pendingBackup),
            (support, ".portable-preparation-x/job.json", 22, .pendingBackup),
            (docs, "captures/old.jsonl", 23, .captures),
            (docs, "captures/activity-revisions/prior.json", 24, .captures),
            (docs, "ble-diagnostics.log.1", 25, .diagnosticExports),
            (tmp, "STRAP-large-backup-x.zip", 26, .backupExports),
            (tmp, "STRAP-backup-x.zip.partial", 27, .backupExports),
            (tmp, "restore-preview-x/history.sqlite", 28, .forensic),
            (tmp, "STRAP-diagnostics-x.zip", 29, .diagnosticExports),
            (caches, "activity-diagnostics/test.json", 30, .derivedReports),
            (support, "private-other.bin", 31, .other)
        ]
        var expected: [LocalStorageInventory.Category: UInt64] = [:]
        for (folder, name, size, category) in files {
            try file(folder, name, bytes: Data(repeating: 7, count: size))
            expected[category, default: 0] += UInt64(size)
        }
        let roots: [LocalStorageInventory.Root] = [
            .init(kind: .support, url: support), .init(kind: .documents, url: docs),
            .init(kind: .caches, url: caches), .init(kind: .temporary, url: tmp)]
        let report = LocalStorageInventory.scan(roots: roots)
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.usage.mapValues(\.logicalBytes), expected)
        XCTAssertEqual(report.logicalBytes, expected.values.reduce(0, +))
        XCTAssertEqual(report.usage.values.map(\.files).reduce(0, +), files.count)
        for (folder, name, size, _) in files {
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), Data(repeating: 7, count: size))
        }
    }

    func testInventoryBoundedCancellationSymlinkAndSparseFileAreTruthful() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let support = base.appendingPathComponent("support")
        let database = try file(support, "strap-history-v18.sqlite", bytes: Data([1]))
        let handle = try FileHandle(forWritingTo: database)
        try handle.truncate(atOffset: 1_500_000_000); try handle.close()
        let roots: [LocalStorageInventory.Root] = [.init(kind: .support, url: support)]
        XCTAssertEqual(LocalStorageInventory.scan(roots: roots).usage[.history]?.logicalBytes, 1_500_000_000)
        XCTAssertFalse(LocalStorageInventory.scan(roots: roots, maximumEntries: 0).complete)
        XCTAssertFalse(LocalStorageInventory.scan(roots: roots, shouldContinue: { false }).complete)
        let outside = try file(base, "outside.bin", bytes: Data(repeating: 9, count: 1234))
        try fm.createSymbolicLink(at: support.appendingPathComponent("outside-link"), withDestinationURL: outside)
        let report = LocalStorageInventory.scan(roots: roots)
        XCTAssertFalse(report.complete)
        XCTAssertEqual(report.usage[.history]?.logicalBytes, 1_500_000_000)
        XCTAssertEqual(try Data(contentsOf: outside), Data(repeating: 9, count: 1234))
        XCTAssertFalse(LocalStorageInventory.scan(roots: roots + roots).complete)
    }

    func testExactReportReusePreventsGrowthAndInvalidExistingCopyIsPreserved() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let directory = base.appendingPathComponent("activity-diagnostics")
        let data = Data(repeating: 42, count: 1_000_000)
        let first = try DerivedDiagnosticReportCache.write(data, kind: .activity,
            prefix: "activity-decisions", directory: directory)
        for _ in 0..<9 {
            XCTAssertEqual(try DerivedDiagnosticReportCache.write(data, kind: .activity,
                prefix: "activity-decisions", directory: directory), first)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path).count, 1)
        XCTAssertEqual(try Data(contentsOf: first), data)
        let different = try DerivedDiagnosticReportCache.write(Data([1]), kind: .activity,
            prefix: "activity-decisions", directory: directory)
        XCTAssertNotEqual(first, different)
        try Data([7]).write(to: first)
        let replacement = try DerivedDiagnosticReportCache.write(data, kind: .activity,
            prefix: "activity-decisions", directory: directory)
        XCTAssertNotEqual(replacement, first)
        XCTAssertEqual(try Data(contentsOf: replacement), data)
        XCTAssertEqual(try Data(contentsOf: first), Data([7]))
        XCTAssertThrowsError(try DerivedDiagnosticReportCache.write(data, kind: .activity,
            prefix: "unsafe/../../x", directory: directory))
    }

    func testExclusivePublicationDoesNotOverwriteSymlinkOrDirectory() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let directory = base.appendingPathComponent("pipeline-diagnostics")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let bytes = Data([1, 2, 3])
        let linkPath = directory.appendingPathComponent("raw-pipeline-diagnostics-sha256-" + PersistenceDiagnostics.digest(bytes) + ".json")
        let outside = try file(base, "original.bin", bytes: Data([99]))
        try fm.createSymbolicLink(at: linkPath, withDestinationURL: outside)
        let linked = try DerivedDiagnosticReportCache.write(bytes, kind: .pipeline,
            prefix: "raw-pipeline-diagnostics", directory: directory)
        XCTAssertNotEqual(linked, linkPath)
        XCTAssertEqual(try Data(contentsOf: linked), bytes)
        XCTAssertEqual(try Data(contentsOf: outside), Data([99]))
        XCTAssertEqual(try fm.attributesOfItem(atPath: linkPath.path)[.type] as? FileAttributeType, .typeSymbolicLink)
        let different = Data([4, 5, 6])
        let occupied = directory.appendingPathComponent("raw-pipeline-diagnostics-sha256-" + PersistenceDiagnostics.digest(different) + ".json")
        try fm.createDirectory(at: occupied, withIntermediateDirectories: false)
        let protected = try file(occupied, "unique-evidence.bin", bytes: Data([42]))
        // Different Foundation volumes may report the occupied directory as
        // EEXIST or a directory-write error. Neither may remove or replace it.
        do {
            let output = try DerivedDiagnosticReportCache.write(different, kind: .pipeline,
                prefix: "raw-pipeline-diagnostics", directory: directory)
            XCTAssertNotEqual(output, occupied)
            XCTAssertEqual(try Data(contentsOf: output), different)
        } catch let error as NSError {
            XCTAssertEqual(error.domain, NSCocoaErrorDomain)
        }
        XCTAssertEqual(try Data(contentsOf: protected), Data([42]))
        XCTAssertEqual(try fm.attributesOfItem(atPath: occupied.path)[.type] as? FileAttributeType, .typeDirectory)
    }
    private final class DelayedActivityIO: FileManager, @unchecked Sendable {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        override func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool,
                                     attributes: [FileAttributeKey: Any]? = nil) throws {
            entered.signal()
            release.wait()
            try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
        }
    }

    func testBlockedActivityFileIODoesNotBlockIndependentPipelineReport() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let activity = base.appendingPathComponent("activity-diagnostics")
        let pipeline = base.appendingPathComponent("pipeline-diagnostics")
        let slow = DelayedActivityIO()
        let activityDone = DispatchSemaphore(value: 0)
        let pipelineDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            defer { activityDone.signal() }
            _ = try? DerivedDiagnosticReportCache.write(Data([1]), kind: .activity,
                prefix: "activity-decisions", directory: activity, fileManager: slow)
        }
        guard slow.entered.wait(timeout: .now() + 5) == .success else {
            slow.release.signal()
            XCTFail("Background writer never reached the injected I/O.")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            defer { pipelineDone.signal() }
            _ = try? DerivedDiagnosticReportCache.write(Data([2]), kind: .pipeline,
                prefix: "raw-pipeline-diagnostics", directory: pipeline)
        }
        // The old global lock waits until activity is released; the pipeline
        // writer must complete while the other kind is *still blocked*.
        let completedBeforeRelease = pipelineDone.wait(timeout: .now() + 5) == .success
        slow.release.signal()
        XCTAssertEqual(activityDone.wait(timeout: .now() + 5), .success)
        if !completedBeforeRelease { _ = pipelineDone.wait(timeout: .now() + 5) }
        XCTAssertTrue(completedBeforeRelease)
        let files = try fm.contentsOfDirectory(at: pipeline, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try Data(contentsOf: files[0]), Data([2]))
    }

}
